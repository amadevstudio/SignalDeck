#include "telemetry.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <dlfcn.h>
#include <errno.h>
#include <stdarg.h>
#include <mach/mach_time.h>
#include <sys/resource.h>

#include <mach/mach.h>
#include <mach/processor_info.h>
#include <mach/mach_host.h>
#include <sys/sysctl.h>
#include <libproc.h>
#include <sys/proc_info.h>

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/ps/IOPowerSources.h>
#include <IOKit/ps/IOPSKeys.h>

double sd_tel_cpu_delta(uint64_t prev_user, uint64_t prev_sys, uint64_t prev_idle, uint64_t prev_nice,
                        uint64_t cur_user, uint64_t cur_sys, uint64_t cur_idle, uint64_t cur_nice) {
    uint64_t du = cur_user >= prev_user ? cur_user - prev_user : 0;
    uint64_t ds = cur_sys >= prev_sys ? cur_sys - prev_sys : 0;
    uint64_t di = cur_idle >= prev_idle ? cur_idle - prev_idle : 0;
    uint64_t dn = cur_nice >= prev_nice ? cur_nice - prev_nice : 0;
    uint64_t busy = du + ds + dn;
    uint64_t total = busy + di;
    if (total == 0) return 0.0;
    double pct = ((double)busy * 100.0) / (double)total;
    if (pct < 0.0) return 0.0;
    if (pct > 100.0) return 100.0;
    return pct;
}

double sd_tel_battery_health(int32_t full_charge, int32_t design_capacity) {
    if (design_capacity <= 0 || full_charge < 0) return 0.0;
    return ((double)full_charge * 100.0) / (double)design_capacity;
}

double sd_tel_power_watts(int32_t voltage_mv, int32_t amperage_ma) {
    double v = (double)voltage_mv / 1000.0;
    double a = (double)amperage_ma / 1000.0;
    return fabs(v * a);
}

// Positive while charging.
static double battery_flow(const SDPowerReading *r) {
    return copysign(sd_tel_power_watts(r->battery_mv, r->battery_ma), r->battery_ma);
}

int sd_tel_total_power(const SDPowerReading *r, double *watts) {
    double total = 0;
    if (r->has_load && r->load_mw > 0) {
        total = (double)r->load_mw / 1000.0;
    } else {
        double battery = r->has_battery_flow ? battery_flow(r) : 0;
        if (r->external && r->has_input && r->input_mw > 0) total = (double)r->input_mw / 1000.0 - battery;
        else if (!r->external) total = -battery;
    }
    if (!isfinite(total) || total <= 0) return 0;
    *watts = total;
    return 1;
}

const char *sd_tel_format_charging(const SDChargeState *c, char *out, size_t cap) {
    if (!c->on_adapter) {
        snprintf(out, cap, "Not plugged in");
        return out;
    }
    if (!c->has_flow) snprintf(out, cap, "—");
    else if (c->battery_watts >= 0.05) snprintf(out, cap, "%.1f W", c->battery_watts);
    else if (c->battery_watts <= -0.05) snprintf(out, cap, "Battery adds %.1f W", -c->battery_watts);
    else snprintf(out, cap, "Not charging");
    return out;
}

const char *sd_tel_format_watts(double milliwatts, char *out, size_t cap) {
    double watts = milliwatts / 1000.0;
    if (watts < 0.01) snprintf(out, cap, "<0.01 W");
    else snprintf(out, cap, "%.2f W", watts);
    return out;
}

void sd_tel_ring_push(SDMetricRing *ring, double value) {
    sd_history_push(ring, value, sd_history_epoch_now());
}

void sd_tel_ring_format(const SDMetricRing *ring, char *out, size_t cap) {
    char times[SD_HISTORY_TIMES_CAP];
    sd_history_format(ring, SD_TEL_HISTORY_LEN, 1, out, cap, times, sizeof times);
}

void sd_tel_process_delta(const SDProcessSample *prev, const SDProcessSample *cur,
                          uint32_t numer, uint32_t denom, SDProcessDelta *out) {
    if (!out) return;
    *out = (SDProcessDelta){0};
    if (!prev || !cur || prev->pid <= 0 || prev->pid != cur->pid ||
        !prev->start_ticks || prev->start_ticks != cur->start_ticks ||
        cur->sampled_at_ns <= prev->sampled_at_ns) return;
    uint64_t elapsed_ns = cur->sampled_at_ns - prev->sampled_at_ns;
    // Do not average across a long idle, hidden panel or suspended period.
    if (elapsed_ns > SD_TEL_MAX_SAMPLE_GAP_NS) return;
    if (numer && denom && cur->user_ticks >= prev->user_ticks &&
        cur->system_ticks >= prev->system_ticks) {
        double ticks = (double)(cur->user_ticks - prev->user_ticks) +
                       (double)(cur->system_ticks - prev->system_ticks);
        out->cpu_pct = ticks * ((double)numer / (double)denom) * 100.0 / (double)elapsed_ns;
        out->cpu_valid = 1;
    }
    // A zero-initialized counter cannot establish hardware support. Only report
    // energy once both samples have evidence of a populated native counter.
    if (prev->has_energy && cur->has_energy && prev->energy_nj > 0 &&
        cur->energy_nj >= prev->energy_nj) {
        out->energy_mj_s = (double)(cur->energy_nj - prev->energy_nj) * 1000.0 /
                           (double)elapsed_ns;
        out->energy_valid = 1;
    }
}

int sd_tel_app_key(const char *path, char *out, size_t cap) {
    if (!out || !cap) return 0;
    out[0] = '\0';
    if (!path || path[0] != '/') return 0;
    const char *end = strcasestr(path, ".app/Contents/");
    if (!end || end == path || end[-1] == '/') return 0;
    size_t len = (size_t)(end - path) + 4;
    if (len >= cap) return 0;
    memcpy(out, path, len);
    out[len] = '\0';
    return 1;
}

static int cmp_app_tie(const SDAppMetric *x, const SDAppMetric *y) {
    int by_name = strcmp(x->name, y->name);
    if (by_name) return by_name;
    return (x->pid > y->pid) - (x->pid < y->pid);
}

static int cmp_cpu(const void *a, const void *b) {
    const SDAppMetric *x = (const SDAppMetric *)a;
    const SDAppMetric *y = (const SDAppMetric *)b;
    if (x->cpu_valid != y->cpu_valid) return y->cpu_valid - x->cpu_valid;
    if (x->cpu_pct < y->cpu_pct) return 1;
    if (x->cpu_pct > y->cpu_pct) return -1;
    return cmp_app_tie(x, y);
}

static int cmp_ram(const void *a, const void *b) {
    const SDAppMetric *x = (const SDAppMetric *)a;
    const SDAppMetric *y = (const SDAppMetric *)b;
    if (x->ram_bytes < y->ram_bytes) return 1;
    if (x->ram_bytes > y->ram_bytes) return -1;
    return cmp_app_tie(x, y);
}

static int cmp_energy(const void *a, const void *b) {
    const SDAppMetric *x = (const SDAppMetric *)a;
    const SDAppMetric *y = (const SDAppMetric *)b;
    if (x->energy_valid != y->energy_valid) return y->energy_valid - x->energy_valid;
    if (x->energy_mj_s < y->energy_mj_s) return 1;
    if (x->energy_mj_s > y->energy_mj_s) return -1;
    return cmp_app_tie(x, y);
}

void sd_tel_sort_by_cpu(SDAppMetric *apps, size_t count) {
    if (apps && count > 1) qsort(apps, count, sizeof(SDAppMetric), cmp_cpu);
}

void sd_tel_sort_by_ram(SDAppMetric *apps, size_t count) {
    if (apps && count > 1) qsort(apps, count, sizeof(SDAppMetric), cmp_ram);
}

void sd_tel_sort_by_energy(SDAppMetric *apps, size_t count) {
    if (apps && count > 1) qsort(apps, count, sizeof(SDAppMetric), cmp_energy);
}

void sd_tel_compute_cluster_avgs(SDTelemetrySnapshot *snap) {
    if (!snap || snap->total_cores == 0) return;
    double sum_all = 0.0;
    double sum_e = 0.0;
    double sum_p = 0.0;
    uint32_t e_n = 0, p_n = 0;
    for (uint32_t i = 0; i < snap->total_cores; i++) {
        sum_all += snap->core_load[i];
        // On Apple Silicon, E-cores are typically listed first (perflevel1) or match topology
        if (snap->e_cores > 0 && i < snap->e_cores) {
            sum_e += snap->core_load[i];
            e_n++;
        } else if (snap->p_cores > 0) {
            sum_p += snap->core_load[i];
            p_n++;
        }
    }
    snap->cpu_total_pct = sum_all / (double)snap->total_cores;
    snap->e_avg_pct = e_n > 0 ? sum_e / (double)e_n : 0.0;
    snap->p_avg_pct = p_n > 0 ? sum_p / (double)p_n : snap->cpu_total_pct;
}

static int cf_to_int32(CFTypeRef ref, int32_t *out) {
    if (!ref || CFGetTypeID(ref) != CFNumberGetTypeID()) return 0;
    return CFNumberGetValue((CFNumberRef)ref, kCFNumberSInt32Type, out) ? 1 : 0;
}

static int cf_to_int64(CFTypeRef ref, int64_t *out) {
    if (!ref || CFGetTypeID(ref) != CFNumberGetTypeID()) return 0;
    return CFNumberGetValue((CFNumberRef)ref, kCFNumberSInt64Type, out) ? 1 : 0;
}

static int cf_to_double(CFTypeRef ref, double *out) {
    if (!ref || CFGetTypeID(ref) != CFNumberGetTypeID()) return 0;
    return CFNumberGetValue((CFNumberRef)ref, kCFNumberDoubleType, out) ? 1 : 0;
}

static int32_t read_sysctl_i32(const char *name) {
    int32_t v = 0;
    size_t sz = sizeof(v);
    if (sysctlbyname(name, &v, &sz, NULL, 0) != 0) return 0;
    return v;
}

static uint64_t read_sysctl_u64(const char *name) {
    uint64_t v = 0;
    size_t sz = sizeof(v);
    if (sysctlbyname(name, &v, &sz, NULL, 0) != 0) return 0;
    return v;
}

static uint64_t g_prev_cpu[SD_TEL_MAX_CORES][4];
static uint32_t g_prev_cores = 0;

static uint64_t g_prev_cpu_ns = 0;

static void collect_cpu(SDTelemetrySnapshot *snap) {
    snap->has_cpu_sample = 0;
    snap->p_cores = (uint32_t)read_sysctl_i32("hw.perflevel0.physicalcpu");
    snap->e_cores = (uint32_t)read_sysctl_i32("hw.perflevel1.physicalcpu");
    natural_t num_cpus = 0;
    processor_info_array_t cpu_info = NULL;
    mach_msg_type_number_t num_cpu_info = 0;
    kern_return_t kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &num_cpus, &cpu_info, &num_cpu_info);
    if (kr != KERN_SUCCESS || !cpu_info || !num_cpus || num_cpus > SD_TEL_MAX_CORES || num_cpu_info < num_cpus*CPU_STATE_MAX) {
        if (cpu_info) vm_deallocate(mach_task_self(), (vm_address_t)cpu_info, (vm_size_t)(num_cpu_info * sizeof(integer_t)));
        g_prev_cores=0; g_prev_cpu_ns=0; snap->total_cores=0;
        sd_history_clear(&snap->cpu_history);
        return;
    }
    uint32_t count=num_cpus;
    snap->total_cores=count;
    uint64_t now=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    double epoch=sd_history_epoch_now();
    int valid=g_prev_cores==count && g_prev_cpu_ns && now>g_prev_cpu_ns && now-g_prev_cpu_ns<=SD_HISTORY_MAX_GAP_NS;
    for (uint32_t i=0; i<count; i++) {
        uint64_t cur[4] = {(uint32_t)cpu_info[i*CPU_STATE_MAX+CPU_STATE_USER], (uint32_t)cpu_info[i*CPU_STATE_MAX+CPU_STATE_SYSTEM],
                           (uint32_t)cpu_info[i*CPU_STATE_MAX+CPU_STATE_IDLE], (uint32_t)cpu_info[i*CPU_STATE_MAX+CPU_STATE_NICE]};
        uint64_t delta_sum=0;
        if (valid) for (unsigned j=0;j<4;j++) {
            if (cur[j]<g_prev_cpu[i][j]) { valid=0; break; }
            delta_sum+=cur[j]-g_prev_cpu[i][j];
        }
        if (valid && !delta_sum) valid=0;
        if (valid) snap->core_load[i]=sd_tel_cpu_delta(g_prev_cpu[i][0],g_prev_cpu[i][1],g_prev_cpu[i][2],g_prev_cpu[i][3],cur[0],cur[1],cur[2],cur[3]);
        memcpy(g_prev_cpu[i],cur,sizeof cur);
    }
    g_prev_cores=count; g_prev_cpu_ns=now;
    vm_deallocate(mach_task_self(), (vm_address_t)cpu_info, (vm_size_t)(num_cpu_info * sizeof(integer_t)));
    if (valid) {
        sd_tel_compute_cluster_avgs(snap);
        snap->has_cpu_sample=sd_history_push(&snap->cpu_history,snap->cpu_total_pct,epoch);
    }
    if (!snap->has_cpu_sample) {
        memset(snap->core_load,0,sizeof snap->core_load);
        snap->cpu_total_pct=snap->e_avg_pct=snap->p_avg_pct=0;
        sd_history_clear(&snap->cpu_history);
    }
}

static void collect_gpu(SDTelemetrySnapshot *snap) {
    io_iterator_t iter = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iter) != KERN_SUCCESS) return;
    io_registry_entry_t entry;
    while ((entry = IOIteratorNext(iter)) != 0) {
        CFTypeRef stats_ref = IORegistryEntryCreateCFProperty(entry, CFSTR("PerformanceStatistics"), kCFAllocatorDefault, 0);
        if (stats_ref && CFGetTypeID(stats_ref) == CFDictionaryGetTypeID()) {
            CFDictionaryRef stats = (CFDictionaryRef)stats_ref;
            int64_t util = 0;
            if (cf_to_int64(CFDictionaryGetValue(stats, CFSTR("Device Utilization %")), &util) ||
                cf_to_int64(CFDictionaryGetValue(stats, CFSTR("Renderer Utilization %")), &util)) {
                snap->has_gpu = 1;
                snap->gpu_pct = (double)util;
            }
        }
        if (stats_ref) CFRelease(stats_ref);
        IOObjectRelease(entry);
        if (snap->has_gpu) break;
    }
    IOObjectRelease(iter);
}

static void collect_memory(SDTelemetrySnapshot *snap) {
    snap->ram_total = read_sysctl_u64("hw.memsize");
    vm_size_t page_size = 4096;
    host_page_size(mach_host_self(), &page_size);
    vm_statistics64_data_t vm;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&vm, &count) == KERN_SUCCESS) {
        uint64_t active = (uint64_t)vm.active_count * page_size;
        uint64_t wire = (uint64_t)vm.wire_count * page_size;
        uint64_t comp = (uint64_t)vm.compressor_page_count * page_size;
        snap->ram_compressed = comp;
        snap->ram_used = active + wire + comp;
    }
    struct xsw_usage swap;
    size_t sz = sizeof(swap);
    if (sysctlbyname("vm.swapusage", &swap, &sz, NULL, 0) == 0) {
        snap->swap_used = swap.xsu_used;
        snap->swap_total = swap.xsu_total;
    }
    snap->memory_pressure = read_sysctl_i32("kern.memorystatus_vm_pressure_level");
}

static void collect_battery_power(SDTelemetrySnapshot *snap) {
    snap->has_battery=0; snap->has_power_sample=0; snap->system_watts=0;
    snap->charge=(SDChargeState){0};
    snap->battery_pct=snap->battery_health_pct=snap->battery_temp_c=0;
    snap->battery_cycles=snap->design_capacity=snap->full_charge_capacity=snap->is_charging=0;
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"));
    if (svc == 0) { sd_history_clear(&snap->power_history); sd_history_clear(&snap->battery_history); return; }
    CFMutableDictionaryRef props = NULL;
    if (IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
        snap->has_battery = 1;
        int32_t cycles = 0, design = 0, full = 0, current_cap = 0, max_cap = 0;
        int32_t voltage = 0, amperage = 0, temp_raw = 0;
        CFTypeRef bdata_ref = CFDictionaryGetValue(props, CFSTR("BatteryData"));
        CFDictionaryRef bdata = (bdata_ref && CFGetTypeID(bdata_ref) == CFDictionaryGetTypeID()) ? (CFDictionaryRef)bdata_ref : NULL;
        if (cf_to_int32(CFDictionaryGetValue(props, CFSTR("CycleCount")), &cycles)) snap->battery_cycles = cycles;
        if (cf_to_int32(CFDictionaryGetValue(props, CFSTR("DesignCapacity")), &design) ||
            (bdata && cf_to_int32(CFDictionaryGetValue(bdata, CFSTR("DesignCapacity")), &design))) {
            snap->design_capacity = design;
        }
        if (cf_to_int32(CFDictionaryGetValue(props, CFSTR("NominalChargeCapacity")), &full) ||
            cf_to_int32(CFDictionaryGetValue(props, CFSTR("AppleRawMaxCapacity")), &full) ||
            cf_to_int32(CFDictionaryGetValue(props, CFSTR("FullChargeCapacity")), &full) ||
            (bdata && (cf_to_int32(CFDictionaryGetValue(bdata, CFSTR("FullChargeCapacity")), &full) ||
                       cf_to_int32(CFDictionaryGetValue(bdata, CFSTR("AppleRawMaxCapacity")), &full) ||
                       cf_to_int32(CFDictionaryGetValue(bdata, CFSTR("NominalChargeCapacity")), &full)))) {
            snap->full_charge_capacity = full;
        }
        snap->battery_health_pct = sd_tel_battery_health(snap->full_charge_capacity, snap->design_capacity);

        int battery_valid=cf_to_int32(CFDictionaryGetValue(props, CFSTR("CurrentCapacity")), &current_cap) &&
            cf_to_int32(CFDictionaryGetValue(props, CFSTR("MaxCapacity")), &max_cap) && max_cap > 0 && current_cap>=0 && current_cap<=max_cap;
        if (battery_valid) snap->battery_pct = ((double)current_cap * 100.0) / (double)max_cap;
        CFBooleanRef chg = (CFBooleanRef)CFDictionaryGetValue(props, CFSTR("IsCharging"));
        if (chg && CFGetTypeID(chg) == CFBooleanGetTypeID()) snap->is_charging = CFBooleanGetValue(chg) ? 1 : 0;

        if (cf_to_int32(CFDictionaryGetValue(props, CFSTR("Temperature")), &temp_raw) && temp_raw > 0) {
            snap->battery_temp_c = (double)temp_raw / 100.0;
        } else if (cf_to_int32(CFDictionaryGetValue(props, CFSTR("VirtualTemperature")), &temp_raw) && temp_raw > 0) {
            snap->battery_temp_c = (double)temp_raw / 100.0;
        } else if (bdata && cf_to_int32(CFDictionaryGetValue(bdata, CFSTR("Temperature")), &temp_raw) && temp_raw > 0) {
            snap->battery_temp_c = (double)temp_raw / 100.0;
        }
        SDPowerReading reading = {0};
        reading.has_battery_flow = cf_to_int32(CFDictionaryGetValue(props, CFSTR("Voltage")), &voltage) && voltage>0 &&
            cf_to_int32(CFDictionaryGetValue(props, CFSTR("InstantAmperage")), &amperage);
        reading.battery_mv = voltage;
        reading.battery_ma = amperage;
        CFTypeRef external = CFDictionaryGetValue(props, CFSTR("ExternalConnected"));
        reading.external = external && CFGetTypeID(external) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)external);
        CFTypeRef adapter = CFDictionaryGetValue(props, CFSTR("AdapterDetails"));
        if (adapter && CFGetTypeID(adapter) == CFDictionaryGetTypeID()) {
            double aw = 0.0;
            if (cf_to_double(CFDictionaryGetValue((CFDictionaryRef)adapter, CFSTR("Watts")), &aw) && isfinite(aw) && aw>0)
                snap->charge.adapter_watts = aw;
        }
        CFTypeRef power_telem = CFDictionaryGetValue(props, CFSTR("PowerTelemetryData"));
        if (power_telem && CFGetTypeID(power_telem) == CFDictionaryGetTypeID()) {
            reading.has_load = cf_to_int64(CFDictionaryGetValue((CFDictionaryRef)power_telem, CFSTR("SystemLoad")), &reading.load_mw);
            reading.has_input = cf_to_int64(CFDictionaryGetValue((CFDictionaryRef)power_telem, CFSTR("SystemPowerIn")), &reading.input_mw);
        }
        snap->has_power_sample = sd_tel_total_power(&reading, &snap->system_watts);
        snap->charge.on_adapter = reading.external;
        snap->charge.has_flow = reading.has_battery_flow;
        if (reading.has_battery_flow) snap->charge.battery_watts = battery_flow(&reading);
        double epoch=sd_history_epoch_now();
        if (!snap->has_power_sample || !sd_history_push(&snap->power_history,snap->system_watts,epoch)) {
            snap->has_power_sample=0; sd_history_clear(&snap->power_history);
        }
        if (!battery_valid || !sd_history_push(&snap->battery_history,snap->battery_pct,epoch)) sd_history_clear(&snap->battery_history);
        CFRelease(props);
    }
    if (!snap->has_battery) { sd_history_clear(&snap->power_history); sd_history_clear(&snap->battery_history); }
    IOObjectRelease(svc);
}

// Dynamic lookup of private IOHID thermal APIs (gracefully skipped if unavailable)
static void collect_hid_temps(SDTelemetrySnapshot *snap) {
    typedef CFTypeRef (*CreateFn)(CFAllocatorRef);
    typedef CFArrayRef (*CopyServicesFn)(CFTypeRef);
    typedef CFTypeRef (*CopyPropFn)(CFTypeRef, CFStringRef);
    typedef CFTypeRef (*CopyEventFn)(CFTypeRef, int64_t, int32_t, int64_t);
    typedef double (*GetFloatFn)(CFTypeRef, int32_t);
    typedef int (*SetMatchFn)(CFTypeRef, CFDictionaryRef);

    static int resolved = 0;
    static CreateFn fn_create = NULL;
    static SetMatchFn fn_match = NULL;
    static CopyServicesFn fn_services = NULL;
    static CopyPropFn fn_prop = NULL;
    static CopyEventFn fn_event = NULL;
    static GetFloatFn fn_float = NULL;

    if (!resolved) {
        resolved = 1;
        void *h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
        if (h) {
            fn_create = (CreateFn)dlsym(h, "IOHIDEventSystemClientCreate");
            fn_match = (SetMatchFn)dlsym(h, "IOHIDEventSystemClientSetMatching");
            fn_services = (CopyServicesFn)dlsym(h, "IOHIDEventSystemClientCopyServices");
            fn_prop = (CopyPropFn)dlsym(h, "IOHIDServiceClientCopyProperty");
            fn_event = (CopyEventFn)dlsym(h, "IOHIDServiceClientCopyEvent");
            fn_float = (GetFloatFn)dlsym(h, "IOHIDEventGetFloatValue");
        }
    }
    if (!fn_create || !fn_match || !fn_services || !fn_prop || !fn_event || !fn_float) return;

    static CFTypeRef client = NULL;
    static CFDictionaryRef match = NULL;
    if (!client) {
        client = fn_create(kCFAllocatorDefault);
        if (!client) return;
        int page = 0xff00, usage = 5;
        CFNumberRef pnum = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &page);
        CFNumberRef unum = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &usage);
        const void *keys[2] = { CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage") };
        const void *vals[2] = { pnum, unum };
        match = CFDictionaryCreate(kCFAllocatorDefault, keys, vals, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        fn_match(client, match);
        CFRelease(pnum);
        CFRelease(unum);
    }
    CFArrayRef svcs = fn_services(client);
    if (svcs) {
        double cpu_sum = 0.0, gpu_sum = 0.0, bat_sum = 0.0;
        int cpu_n = 0, gpu_n = 0, bat_n = 0;
        CFIndex n = CFArrayGetCount(svcs);
        for (CFIndex i = 0; i < n; i++) {
            CFTypeRef s = CFArrayGetValueAtIndex(svcs, i);
            CFTypeRef name_ref = fn_prop(s, CFSTR("Product"));
            if (!name_ref || CFGetTypeID(name_ref) != CFStringGetTypeID()) {
                if (name_ref) CFRelease(name_ref);
                continue;
            }
            char name[128] = {0};
            CFStringGetCString((CFStringRef)name_ref, name, sizeof(name), kCFStringEncodingUTF8);
            CFRelease(name_ref);
            // kIOHIDEventTypeTemperature = 15, field = 15 << 16
            CFTypeRef ev = fn_event(s, 15, 0, 0);
            if (!ev) continue;
            double t = fn_float(ev, 15 << 16);
            CFRelease(ev);
            if (t <= 0.0 || t > 130.0) continue;
            if (strstr(name, "PMU tdie") || strstr(name, "CPU")) { cpu_sum += t; cpu_n++; }
            else if (strstr(name, "GPU") || strstr(name, "Tg") || strstr(name, "PMU tdev")) { gpu_sum += t; gpu_n++; }
            else if (strstr(name, "battery") || strstr(name, "Battery") || strstr(name, "BAT")) { bat_sum += t; bat_n++; }
        }
        if (cpu_n > 0) { snap->has_cpu_temp = 1; snap->cpu_temp_c = cpu_sum / (double)cpu_n; }
        if (gpu_n > 0) { snap->has_gpu_temp = 1; snap->gpu_temp_c = gpu_sum / (double)gpu_n; }
        if (bat_n > 0 && snap->battery_temp_c <= 0.0) { snap->battery_temp_c = bat_sum / (double)bat_n; }
        CFRelease(svcs);
    }
}

#define SD_MAX_PROC_SAMPLES 2048
// Sample baseline (tick 0) and first delta (tick 1) so CPU/energy rankings
// appear after one interval; afterwards sample every third System tick (or on
// the next tick for slow configured intervals up to 60s).
#define SD_TEL_MAX_RANK_INTERVAL_NS UINT64_C(15000000000)
int sd_tel_should_collect_apps(unsigned tick, uint64_t now_ns, uint64_t last_sample_ns) {
    return tick <= 1 || tick % 3 == 0 ||
           (now_ns > last_sample_ns && now_ns - last_sample_ns >= SD_TEL_MAX_RANK_INTERVAL_NS);
}

static SDProcessSample g_prev_proc_cpu[SD_MAX_PROC_SAMPLES];
static size_t g_prev_proc_cpu_count = 0;
static uint64_t g_prev_proc_sample_ns = 0;

typedef struct {
    char *bundle_key; // NULL => never merge unrelated processes
    uid_t uid;
    int uid_known;
    SDAppMetric metric;
    size_t members, cpu_observed, energy_observed;
} SDAppGroup;

static int cmp_sample_pid(const void *a, const void *b) {
    const SDProcessSample *x = a, *y = b;
    return (x->pid > y->pid) - (x->pid < y->pid);
}

static const SDProcessSample *lookup_prev_sample(pid_t pid) {
    SDProcessSample key = {.pid = pid};
    return bsearch(&key, g_prev_proc_cpu, g_prev_proc_cpu_count, sizeof(key), cmp_sample_pid);
}

static int read_process_sample(pid_t pid, SDProcessSample *sample, uint64_t *ram) {
    struct rusage_info_v6 r6 = {0};
    sample->pid = pid;
    sample->sampled_at_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&r6) == 0) {
        sample->start_ticks = r6.ri_proc_start_abstime;
        sample->user_ticks = r6.ri_user_time;
        sample->system_ticks = r6.ri_system_time;
        sample->energy_nj = r6.ri_energy_nj;
        sample->has_energy = r6.ri_energy_nj > 0;
        *ram = r6.ri_resident_size;
        return sample->start_ticks != 0;
    }
    // Older kernels without V6 still expose CPU/resident size and a start ID.
    // Permission failures must not be reinterpreted as zero or bypassed.
    if (errno != EINVAL && errno != ENOTSUP) return 0;
    struct rusage_info_v4 r4 = {0};
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&r4) != 0) return 0;
    sample->start_ticks = r4.ri_proc_start_abstime;
    sample->user_ticks = r4.ri_user_time;
    sample->system_ticks = r4.ri_system_time;
    *ram = r4.ri_resident_size;
    return sample->start_ticks != 0;
}

// Keep untrusted process names one TSV field. Preserve full UTF-8 code points
// when truncation is needed; malformed bytes and control characters are '?'.
static void safe_name(char *out, size_t cap, const char *src, size_t src_len) {
    size_t n = 0;
    for (size_t i = 0; i < src_len && src[i] && n + 1 < cap;) {
        unsigned char c = (unsigned char)src[i];
        size_t k = c < 0x80 ? 1 : (c >= 0xc2 && c <= 0xdf ? 2 :
                   (c >= 0xe0 && c <= 0xef ? 3 : (c >= 0xf0 && c <= 0xf4 ? 4 : 0)));
        if (k == 1) {
            out[n++] = c < 0x20 || c == 0x7f ? '?' : (char)c;
            ++i;
        } else {
            int ok = k && k <= src_len - i;
            for (size_t a = 1; ok && a < k; ++a)
                ok = ((unsigned char)src[i+a] & 0xc0) == 0x80;
            if (ok && k == 3) {
                unsigned char b = (unsigned char)src[i+1];
                ok = !(c == 0xe0 && b < 0xa0) && !(c == 0xed && b > 0x9f);
            }
            if (ok && k == 4) {
                unsigned char b = (unsigned char)src[i+1];
                ok = !(c == 0xf0 && b < 0x90) && !(c == 0xf4 && b > 0x8f);
            }
            if (!ok) { out[n++] = '?'; ++i; continue; }
            if (n + k >= cap) break;
            memcpy(out + n, src + i, k);
            n += k; i += k;
        }
    }
    out[n] = '\0';
}

static void group_name(SDAppMetric *m, const char *bundle, const char *process,
                       pid_t pid, int system) {
    if (bundle) {
        const char *base = strrchr(bundle, '/');
        base = base ? base + 1 : bundle;
        size_t len = strlen(base);
        safe_name(m->name, sizeof(m->name), base, len >= 4 ? len - 4 : len);
        return;
    }
    char suffix[32];
    snprintf(suffix, sizeof(suffix), system ? " [sys %d]" : " [PID %d]", pid);
    safe_name(m->name, sizeof(m->name) - strlen(suffix), process, strlen(process));
    strlcat(m->name, suffix, sizeof(m->name));
}

static SDAppGroup *find_or_create_group(SDAppGroup *groups, size_t *group_count,
                                      const char *bundle, int uid_known, uid_t uid,
                                      const char *name, pid_t pid) {
    if (bundle && uid_known) {
        for (size_t i = 0; i < *group_count; i++) {
            SDAppGroup *g = &groups[i];
            if (g->uid_known && g->uid == uid && g->bundle_key &&
                strcmp(g->bundle_key, bundle) == 0) return g;
        }
    }
    SDAppGroup *g = &groups[(*group_count)++];
    g->uid = uid;
    g->uid_known = uid_known;
    if (bundle && uid_known) g->bundle_key = strdup(bundle);
    g->metric.pid = pid;
    group_name(&g->metric, g->bundle_key, name, pid, uid_known && uid == 0);
    return g;
}

static void collect_top_apps(SDTelemetrySnapshot *snap) {
    snap->top_cpu_count = snap->top_ram_count = snap->top_energy_count = 0;
    snap->app_cpu_samples = snap->app_energy_samples = 0;
    snap->app_energy_mj_s_total = 0;
    int count = proc_listallpids(NULL, 0);
    if (count <= 0) return;
    // Allow headroom for processes started between the two enumeration calls.
    count = count > SD_MAX_PROC_SAMPLES - 32 ? SD_MAX_PROC_SAMPLES : count + 32;
    pid_t *pids = calloc((size_t)count, sizeof(pid_t));
    if (!pids) return;
    int got = proc_listallpids(pids, count * (int)sizeof(pid_t));
    if (got <= 0) { free(pids); return; }
    size_t cap = (size_t)(got <= count ? got : count);
    SDAppGroup *groups = calloc(cap, sizeof(SDAppGroup));
    SDAppMetric *list = calloc(cap, sizeof(SDAppMetric));
    SDProcessSample *next = calloc(cap, sizeof(SDProcessSample));
    if (!groups || !list || !next) {
        free(groups); free(list); free(next); free(pids);
        return;
    }
    mach_timebase_info_data_t tb = {0};
    mach_timebase_info(&tb);
    size_t group_count = 0, next_count = 0;
    for (size_t i = 0; i < cap; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;
        SDProcessSample sample = {0};
        uint64_t ram = 0;
        if (!read_process_sample(pid, &sample, &ram)) continue;
        char path[PROC_PIDPATHINFO_MAXSIZE] = {0}, key[PROC_PIDPATHINFO_MAXSIZE] = {0};
        char name[64] = {0};
        struct proc_bsdshortinfo bsd = {0};
        int uid_known = proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &bsd, sizeof(bsd)) == (int)sizeof(bsd);
        const char *bundle = proc_pidpath(pid, path, sizeof(path)) > 0 &&
                             sd_tel_app_key(path, key, sizeof(key)) ? key : NULL;
        if (proc_name(pid, name, sizeof(name)) <= 0 || !name[0]) strlcpy(name, "Process", sizeof(name));
        // A PID can be reused during metadata lookup. Check the same identity
        // again before attributing the measurements to an application.
        SDProcessSample confirmed = {0};
        if (!read_process_sample(pid, &confirmed, &ram) ||
            confirmed.start_ticks != sample.start_ticks) continue;
        sample = confirmed;
        SDProcessDelta delta;
        sd_tel_process_delta(lookup_prev_sample(pid), &sample, tb.numer, tb.denom, &delta);
        next[next_count++] = sample;
        SDAppGroup *g = find_or_create_group(groups, &group_count, bundle,
                                            uid_known, (uid_t)bsd.pbsi_uid, name, pid);
        SDAppMetric *m = &g->metric;
        g->members++;
        if (pid < m->pid) m->pid = pid;
        m->ram_bytes = UINT64_MAX - m->ram_bytes < ram ? UINT64_MAX : m->ram_bytes + ram;
        if (delta.cpu_valid) {
            m->cpu_pct += delta.cpu_pct;
            g->cpu_observed++;
            snap->app_cpu_samples++;
        }
        if (delta.energy_valid) {
            m->energy_mj_s += delta.energy_mj_s;
            g->energy_observed++;
            snap->app_energy_samples++;
            snap->app_energy_mj_s_total += delta.energy_mj_s;
        }
    }
    // Replace, rather than grow, the previous sample set: exited processes
    // and unreadable entries disappear immediately; reuse never spikes.
    qsort(next, next_count, sizeof(*next), cmp_sample_pid);
    memcpy(g_prev_proc_cpu, next, next_count * sizeof(*next));
    g_prev_proc_cpu_count = next_count;
    g_prev_proc_sample_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (size_t i = 0; i < group_count; ++i) {
        SDAppGroup *g = &groups[i];
        g->metric.cpu_valid = g->cpu_observed > 0;
        g->metric.energy_valid = g->energy_observed > 0;
        g->metric.cpu_partial = g->cpu_observed < g->members;
        g->metric.energy_partial = g->energy_observed < g->members;
        list[i] = g->metric;
        free(g->bundle_key);
    }
    sd_tel_sort_by_cpu(list, group_count);
    for (size_t i = 0; i < group_count && snap->top_cpu_count < SD_TEL_MAX_APPS; i++)
        if (list[i].cpu_valid && list[i].cpu_pct > 0.0)
            snap->top_cpu[snap->top_cpu_count++] = list[i];
    sd_tel_sort_by_ram(list, group_count);
    for (size_t i = 0; i < group_count && snap->top_ram_count < SD_TEL_MAX_APPS; i++)
        if (list[i].ram_bytes) snap->top_ram[snap->top_ram_count++] = list[i];
    sd_tel_sort_by_energy(list, group_count);
    for (size_t i = 0; i < group_count && snap->top_energy_count < SD_TEL_MAX_APPS; i++)
        if (list[i].energy_valid && list[i].energy_mj_s > 0.0)
            snap->top_energy[snap->top_energy_count++] = list[i];

    free(groups); free(list); free(next); free(pids);
}

static int append_fmt(char *out, size_t cap, size_t *pos, const char *fmt, ...) __attribute__((format(printf, 4, 5)));
static int append_fmt(char *out, size_t cap, size_t *pos, const char *fmt, ...) {
    if (*pos >= cap) return -1;
    va_list ap;
    va_start(ap, fmt);
    int w = vsnprintf(out + *pos, cap - *pos, fmt, ap);
    va_end(ap);
    if (w < 0 || (size_t)w >= cap - *pos) {
        // Never leak a partial TSV row into the UI.
        out[*pos] = '\0';
        return -1;
    }
    *pos += (size_t)w;
    return 0;
}

int sd_tel_format_snapshot(const SDTelemetrySnapshot *snap, char *out, size_t cap) {
    if (!snap || !out || cap == 0) return 0;
    size_t pos = 0;
    out[0] = '\0';
    double ram_gb_used = (double)snap->ram_used / (1024.0 * 1024.0 * 1024.0);
    double ram_gb_total = (double)snap->ram_total / (1024.0 * 1024.0 * 1024.0);
    double comp_gb = (double)snap->ram_compressed / (1024.0 * 1024.0 * 1024.0);
    double swap_gb = (double)snap->swap_used / (1024.0 * 1024.0 * 1024.0);
    double ram_pct = snap->ram_total > 0 ? ((double)snap->ram_used * 100.0) / (double)snap->ram_total : 0.0;

    // 1. Top temperature & power tiles (side-by-side rounded cards)
    char cpu_t[24] = "n/a", gpu_t[24] = "n/a", bat_t[24] = "n/a";
    if (snap->has_cpu_temp) snprintf(cpu_t, sizeof(cpu_t), "%.0f °C", snap->cpu_temp_c);
    if (snap->has_gpu_temp) snprintf(gpu_t, sizeof(gpu_t), "%.0f °C", snap->gpu_temp_c);
    if (snap->has_battery && snap->battery_temp_c > 0.0) snprintf(bat_t, sizeof(bat_t), "%.0f °C", snap->battery_temp_c);
    append_fmt(out, cap, &pos, "tiles\tCPU\t%s\tcpu\tGPU\t%s\tmemorychip\tBattery\t%s\tbattery.100\n", cpu_t, gpu_t, bat_t);

    // 2. Per-core mini bar chart (E-cores + P-cores)
    if (snap->has_cpu_sample && snap->total_cores > 0) {
        char cores_csv[512] = {0};
        size_t cp = 0;
        for (uint32_t i = 0; i < snap->total_cores; i++) {
            int w = snprintf(cores_csv + cp, sizeof(cores_csv) - cp, "%s%.1f", i == 0 ? "" : ",", snap->core_load[i]);
            if (w < 0 || (size_t)w >= sizeof(cores_csv) - cp) break;
            cp += (size_t)w;
        }
        append_fmt(out, cap, &pos, "cores\t%u\t%u\t%s\n", snap->e_cores, snap->p_cores, cores_csv);
    }

    // 3. Hardware usage slim rounded bars
    if (snap->has_cpu_sample) {
        append_fmt(out, cap, &pos, "pillbar\tCPU\t%.0f%% (%uP/%uE)\t%.0f\tcpu\n",
                   snap->cpu_total_pct, snap->p_cores, snap->e_cores, snap->cpu_total_pct);
        append_fmt(out, cap, &pos, "pillbar\tE / P Cores\tE %.0f%%  ·  P %.0f%%\t%.0f\tcores\n",
                   snap->e_avg_pct, snap->p_avg_pct, snap->p_avg_pct);
    } else {
        append_fmt(out, cap, &pos, "kv\tCPU\t— (warming up)\n");
        append_fmt(out, cap, &pos, "kv\tE / P Cores\t—\n");
    }
    if (snap->has_gpu) {
        append_fmt(out, cap, &pos, "pillbar\tGPU\t%.0f%%\t%.0f\tgpu\n", snap->gpu_pct, snap->gpu_pct);
    }

    // 4. Memory card with pressure pill
    const char *press = snap->memory_pressure == 4 ? "Critical" : (snap->memory_pressure == 2 ? "Warn" : "Normal");
    const char *press_color = snap->memory_pressure == 4 ? "red" : (snap->memory_pressure == 2 ? "amber" : "green");
    append_fmt(out, cap, &pos, "kvbadge\tMemory\t%.1f / %.0f GB\t%s\t%s\n", ram_gb_used, ram_gb_total, press, press_color);
    append_fmt(out, cap, &pos, "pillbar\tRAM\t%.0f%%\t%.0f\tmem\n", ram_pct, ram_pct);
    append_fmt(out, cap, &pos, "kv\tCompressed\t%.2f GB\n", comp_gb);
    append_fmt(out, cap, &pos, "kv\tSwap used\t%.2f GB\n", swap_gb);

    // 5. Battery & Power
    if (snap->has_battery) {
        append_fmt(out, cap, &pos, "pillbar\tBattery%s\t%.0f%%  ·  Health %.0f%%  ·  %d cyc\t%.0f\tbat\n",
                   snap->is_charging ? " (Charging)" : "",
                   snap->battery_pct, snap->battery_health_pct, snap->battery_cycles, snap->battery_pct);
        char power[32]="—", charging[40];
        if (snap->has_power_sample) snprintf(power,sizeof power,"%.1f W",snap->system_watts);
        append_fmt(out, cap, &pos, "kv\tPower\t%s\nkv\tCharging\t%s\n",power,
                   sd_tel_format_charging(&snap->charge,charging,sizeof charging));
        if (snap->charge.on_adapter && snap->charge.adapter_watts > 0)
            append_fmt(out, cap, &pos, "kv\tAdapter\t%.0f W\n",snap->charge.adapter_watts);
    }

    // 6. Real value/timestamp pairs, even an empty warming-up row.
    char spark[SD_HISTORY_VALUES_CAP], times[SD_HISTORY_TIMES_CAP];
    if (sd_history_format(&snap->cpu_history,SD_TEL_HISTORY_LEN,1,spark,sizeof spark,times,sizeof times))
        append_fmt(out,cap,&pos,"spark\tCPU History\t%s\tcpu\t%%\t%s\n",spark,times);
    if (sd_history_format(&snap->power_history,SD_TEL_HISTORY_LEN,1,spark,sizeof spark,times,sizeof times))
        append_fmt(out,cap,&pos,"spark\tPower (W)\t%s\tgpu\tW\t%s\n",spark,times);

    // 7. Interval rankings, with explicit denominator and units. A tilde
    // indicates some visible group members could not establish a delta yet.
    append_fmt(out, cap, &pos, "info\tTop CPU (1 core = 100%%)\n");
    if (snap->top_cpu_count == 0) {
        append_fmt(out, cap, &pos, "info\t%s\n", snap->app_cpu_samples ?
                   "No sampled CPU activity" : "CPU samples unavailable or warming up");
    } else {
        size_t lim = snap->top_cpu_count < 4 ? snap->top_cpu_count : 4;
        for (size_t i = 0; i < lim; i++) {
            const SDAppMetric *m = &snap->top_cpu[i];
            append_fmt(out, cap, &pos, "pillbar\t%s\t%s%.1f%%\t%.1f\tcpu\t%d\n",
                       m->name, m->cpu_partial ? "~" : "", m->cpu_pct, fmin(100, m->cpu_pct), m->pid);
        }
    }
    append_fmt(out, cap, &pos, "info\tTop CPU power (W)\n");
    if (snap->top_energy_count == 0) {
        append_fmt(out, cap, &pos, "info\t%s\n", snap->app_energy_samples ?
                   "No sampled CPU power" : "CPU power unavailable or warming up");
    } else {
        append_fmt(out, cap, &pos, "info\tCPU only · bars show the share of all apps\n");
        size_t lim = snap->top_energy_count < 4 ? snap->top_energy_count : 4;
        for (size_t i = 0; i < lim; i++) {
            const SDAppMetric *m = &snap->top_energy[i];
            double pct = snap->app_energy_mj_s_total > 0 ?
                         fmin(100, m->energy_mj_s * 100.0 / snap->app_energy_mj_s_total) : 0;
            char watts[24];
            append_fmt(out, cap, &pos, "pillbar\t%s\t%s%s\t%.1f\tgpu\t%d\n", m->name, m->energy_partial ? "~" : "",
                       sd_tel_format_watts(m->energy_mj_s, watts, sizeof watts), pct, m->pid);
        }
    }
    if (snap->top_ram_count > 0) {
        append_fmt(out, cap, &pos, "info\tTop resident memory (sum of RSS)\n");
        size_t lim = snap->top_ram_count < 4 ? snap->top_ram_count : 4;
        for (size_t i = 0; i < lim; i++) {
            double mb = (double)snap->top_ram[i].ram_bytes / (1024.0 * 1024.0);
            append_fmt(out, cap, &pos, "kv\t%s\t%.0f MB\t%d\n",
                       snap->top_ram[i].name, mb, snap->top_ram[i].pid);
        }
    }
    if (snap->top_cpu_count || snap->top_energy_count)
        append_fmt(out, cap, &pos, "info\tNo-root reading · ~ means some helper processes just started\n");
    return (int)pos;
}

static SDTelemetrySnapshot g_snap;
static unsigned g_collect_tick = 0;

void sd_tel_collect(SDTelemetrySnapshot *snap) {
    if (!snap) return;
    snap->has_gpu=0; snap->has_cpu_temp=0; snap->has_gpu_temp=0;
    collect_cpu(snap);
    collect_gpu(snap);
    collect_memory(snap);
    collect_battery_power(snap);
    collect_hid_temps(snap);
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (sd_tel_should_collect_apps(g_collect_tick, now, g_prev_proc_sample_ns)) {
        collect_top_apps(snap);
    }
    g_collect_tick++;
}

int32_t sd_telemetry_snapshot(uint8_t *out, size_t cap) {
    if (!out || cap == 0) return 0;
    sd_tel_collect(&g_snap);
    return (int32_t)sd_tel_format_snapshot(&g_snap, (char *)out, cap);
}

// Called on hidden/disabled/sleep transitions, never from a sampler worker.
void sd_telemetry_deactivate(void) {
    g_snap=(SDTelemetrySnapshot){0};
    g_prev_cores=0; g_prev_cpu_ns=0;
    g_prev_proc_cpu_count=0; g_prev_proc_sample_ns=0;
    g_collect_tick=0;
}
