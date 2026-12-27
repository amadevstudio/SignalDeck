#include "telemetry.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <dlfcn.h>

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

void sd_tel_ring_push(SDMetricRing *ring, double value) {
    if (!ring) return;
    ring->values[ring->head] = value;
    ring->head = (ring->head + 1) % SD_TEL_HISTORY_LEN;
    if (ring->count < SD_TEL_HISTORY_LEN) ring->count++;
}

void sd_tel_ring_format(const SDMetricRing *ring, char *out, size_t cap) {
    if (!out || cap == 0) return;
    out[0] = '\0';
    if (!ring || ring->count == 0) return;
    size_t pos = 0;
    size_t start = (ring->head + SD_TEL_HISTORY_LEN - ring->count) % SD_TEL_HISTORY_LEN;
    for (size_t i = 0; i < ring->count; i++) {
        double v = ring->values[(start + i) % SD_TEL_HISTORY_LEN];
        int w = snprintf(out + pos, cap - pos, "%s%.1f", i == 0 ? "" : ",", v);
        if (w < 0 || (size_t)w >= cap - pos) break;
        pos += (size_t)w;
    }
}

static int cmp_cpu(const void *a, const void *b) {
    const SDAppMetric *x = (const SDAppMetric *)a;
    const SDAppMetric *y = (const SDAppMetric *)b;
    if (x->cpu_pct < y->cpu_pct) return 1;
    if (x->cpu_pct > y->cpu_pct) return -1;
    return 0;
}

static int cmp_ram(const void *a, const void *b) {
    const SDAppMetric *x = (const SDAppMetric *)a;
    const SDAppMetric *y = (const SDAppMetric *)b;
    if (x->ram_bytes < y->ram_bytes) return 1;
    if (x->ram_bytes > y->ram_bytes) return -1;
    return 0;
}

static int cmp_energy(const void *a, const void *b) {
    const SDAppMetric *x = (const SDAppMetric *)a;
    const SDAppMetric *y = (const SDAppMetric *)b;
    if (x->energy_ns < y->energy_ns) return 1;
    if (x->energy_ns > y->energy_ns) return -1;
    return 0;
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

static void collect_cpu(SDTelemetrySnapshot *snap) {
    snap->p_cores = (uint32_t)read_sysctl_i32("hw.perflevel0.physicalcpu");
    snap->e_cores = (uint32_t)read_sysctl_i32("hw.perflevel1.physicalcpu");

    natural_t num_cpus = 0;
    processor_info_array_t cpu_info = NULL;
    mach_msg_type_number_t num_cpu_info = 0;
    kern_return_t kr = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &num_cpus, &cpu_info, &num_cpu_info);
    if (kr != KERN_SUCCESS || !cpu_info) return;

    uint32_t count = num_cpus;
    if (count > SD_TEL_MAX_CORES) count = SD_TEL_MAX_CORES;
    snap->total_cores = count;

    for (uint32_t i = 0; i < count; i++) {
        uint64_t u = (uint64_t)cpu_info[i * CPU_STATE_MAX + CPU_STATE_USER];
        uint64_t s = (uint64_t)cpu_info[i * CPU_STATE_MAX + CPU_STATE_SYSTEM];
        uint64_t id = (uint64_t)cpu_info[i * CPU_STATE_MAX + CPU_STATE_IDLE];
        uint64_t n = (uint64_t)cpu_info[i * CPU_STATE_MAX + CPU_STATE_NICE];
        if (g_prev_cores == count) {
            snap->core_load[i] = sd_tel_cpu_delta(g_prev_cpu[i][0], g_prev_cpu[i][1], g_prev_cpu[i][2], g_prev_cpu[i][3], u, s, id, n);
        } else {
            uint64_t busy = u + s + n;
            uint64_t tot = busy + id;
            snap->core_load[i] = tot > 0 ? ((double)busy * 100.0) / (double)tot : 0.0;
        }
        g_prev_cpu[i][0] = u;
        g_prev_cpu[i][1] = s;
        g_prev_cpu[i][2] = id;
        g_prev_cpu[i][3] = n;
    }
    g_prev_cores = count;
    vm_deallocate(mach_task_self(), (vm_address_t)cpu_info, (vm_size_t)(num_cpu_info * sizeof(integer_t)));
    sd_tel_compute_cluster_avgs(snap);
    sd_tel_ring_push(&snap->cpu_history, snap->cpu_total_pct);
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
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"));
    if (svc == 0) return;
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

        if (cf_to_int32(CFDictionaryGetValue(props, CFSTR("CurrentCapacity")), &current_cap) &&
            cf_to_int32(CFDictionaryGetValue(props, CFSTR("MaxCapacity")), &max_cap) && max_cap > 0) {
            snap->battery_pct = ((double)current_cap * 100.0) / (double)max_cap;
        }
        CFBooleanRef chg = (CFBooleanRef)CFDictionaryGetValue(props, CFSTR("IsCharging"));
        if (chg && CFGetTypeID(chg) == CFBooleanGetTypeID()) snap->is_charging = CFBooleanGetValue(chg) ? 1 : 0;

        if (cf_to_int32(CFDictionaryGetValue(props, CFSTR("Temperature")), &temp_raw) && temp_raw > 0) {
            snap->battery_temp_c = (double)temp_raw / 100.0;
        } else if (cf_to_int32(CFDictionaryGetValue(props, CFSTR("VirtualTemperature")), &temp_raw) && temp_raw > 0) {
            snap->battery_temp_c = (double)temp_raw / 100.0;
        } else if (bdata && cf_to_int32(CFDictionaryGetValue(bdata, CFSTR("Temperature")), &temp_raw) && temp_raw > 0) {
            snap->battery_temp_c = (double)temp_raw / 100.0;
        }
        if (cf_to_int32(CFDictionaryGetValue(props, CFSTR("Voltage")), &voltage) &&
            cf_to_int32(CFDictionaryGetValue(props, CFSTR("InstantAmperage")), &amperage)) {
            snap->battery_watts = sd_tel_power_watts(voltage, amperage);
        }
        CFTypeRef adapter = CFDictionaryGetValue(props, CFSTR("AdapterDetails"));
        if (adapter && CFGetTypeID(adapter) == CFDictionaryGetTypeID()) {
            double aw = 0.0;
            if (cf_to_double(CFDictionaryGetValue((CFDictionaryRef)adapter, CFSTR("Watts")), &aw)) {
                snap->adapter_watts = aw;
            }
        }
        CFTypeRef power_telem = CFDictionaryGetValue(props, CFSTR("PowerTelemetryData"));
        if (power_telem && CFGetTypeID(power_telem) == CFDictionaryGetTypeID()) {
            int64_t sys_mw = 0;
            if (cf_to_int64(CFDictionaryGetValue((CFDictionaryRef)power_telem, CFSTR("SystemPowerIn")), &sys_mw) && sys_mw > 0) {
                snap->system_watts = (double)sys_mw / 1000.0;
            }
        }
        if (snap->system_watts <= 0.0) {
            snap->system_watts = snap->battery_watts > 0.0 ? snap->battery_watts : 0.0;
        }
        sd_tel_ring_push(&snap->power_history, snap->system_watts);
        sd_tel_ring_push(&snap->battery_history, snap->battery_pct);
        CFRelease(props);
    }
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

typedef struct {
    pid_t pid;
    uint64_t total_ns;
} SDPrevProcCpu;

static SDPrevProcCpu g_prev_proc_cpu[2048];
static size_t g_prev_proc_cpu_count = 0;
static uint64_t g_prev_proc_sample_ns = 0;

static uint64_t lookup_prev_proc_cpu_ns(pid_t pid, int *found) {
    for (size_t i = 0; i < g_prev_proc_cpu_count; i++) {
        if (g_prev_proc_cpu[i].pid == pid) {
            if (found) *found = 1;
            return g_prev_proc_cpu[i].total_ns;
        }
    }
    if (found) *found = 0;
    return 0;
}

static void collect_top_apps(SDTelemetrySnapshot *snap) {
    int count = proc_listallpids(NULL, 0);
    if (count <= 0) return;
    if (count > 2048) count = 2048;
    pid_t *pids = calloc((size_t)count, sizeof(pid_t));
    if (!pids) return;
    int got = proc_listallpids(pids, count * (int)sizeof(pid_t));
    if (got <= 0) { free(pids); return; }

    size_t cap = (size_t)got;
    SDAppMetric *list = calloc(cap, sizeof(SDAppMetric));
    if (!list) { free(pids); return; }
    SDPrevProcCpu *next_prev = calloc(cap, sizeof(SDPrevProcCpu));
    size_t next_prev_n = 0;
    uint64_t now_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t elapsed_ns = (g_prev_proc_sample_ns > 0 && now_ns > g_prev_proc_sample_ns) ? (now_ns - g_prev_proc_sample_ns) : 0;
    size_t n = 0;

    for (int i = 0; i < got; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;
        struct proc_taskinfo ti;
        if (proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, sizeof(ti)) != (int)sizeof(ti)) continue;
        char name[64] = {0};
        if (proc_name(pid, name, sizeof(name)) <= 0 || name[0] == '\0') continue;
        SDAppMetric *m = &list[n++];
        strncpy(m->name, name, sizeof(m->name) - 1);
        m->pid = pid;
        m->ram_bytes = ti.pti_resident_size;
        uint64_t total_ns = ti.pti_total_user + ti.pti_total_system;
        m->energy_ns = total_ns;
        int found = 0;
        uint64_t prev_ns = lookup_prev_proc_cpu_ns(pid, &found);
        if (found && elapsed_ns > 0 && total_ns >= prev_ns) {
            m->cpu_pct = ((double)(total_ns - prev_ns) * 100.0) / (double)elapsed_ns;
        } else {
            m->cpu_pct = 0.0;
        }
        if (next_prev && next_prev_n < cap && next_prev_n < 2048) {
            next_prev[next_prev_n].pid = pid;
            next_prev[next_prev_n].total_ns = total_ns;
            next_prev_n++;
        }
    }
    if (next_prev) {
        memcpy(g_prev_proc_cpu, next_prev, next_prev_n * sizeof(SDPrevProcCpu));
        g_prev_proc_cpu_count = next_prev_n;
        g_prev_proc_sample_ns = now_ns;
        free(next_prev);
    }

    sd_tel_sort_by_cpu(list, n);
    snap->top_cpu_count = n < SD_TEL_MAX_APPS ? n : SD_TEL_MAX_APPS;
    for (size_t i = 0; i < snap->top_cpu_count; i++) snap->top_cpu[i] = list[i];

    sd_tel_sort_by_ram(list, n);
    snap->top_ram_count = n < SD_TEL_MAX_APPS ? n : SD_TEL_MAX_APPS;
    for (size_t i = 0; i < snap->top_ram_count; i++) snap->top_ram[i] = list[i];

    sd_tel_sort_by_energy(list, n);
    snap->top_energy_count = n < SD_TEL_MAX_APPS ? n : SD_TEL_MAX_APPS;
    for (size_t i = 0; i < snap->top_energy_count; i++) snap->top_energy[i] = list[i];

    free(list);
    free(pids);
}

static int append_fmt(char *out, size_t cap, size_t *pos, const char *fmt, ...) {
    if (*pos >= cap) return -1;
    va_list ap;
    va_start(ap, fmt);
    int w = vsnprintf(out + *pos, cap - *pos, fmt, ap);
    va_end(ap);
    if (w < 0 || (size_t)w >= cap - *pos) return -1;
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
    if (snap->total_cores > 0) {
        char cores_csv[512] = {0};
        size_t cp = 0;
        for (uint32_t i = 0; i < snap->total_cores; i++) {
            int w = snprintf(cores_csv + cp, sizeof(cores_csv) - cp, "%s%.0f", i == 0 ? "" : ",", snap->core_load[i]);
            if (w < 0 || (size_t)w >= sizeof(cores_csv) - cp) break;
            cp += (size_t)w;
        }
        append_fmt(out, cap, &pos, "cores\t%u\t%u\t%s\n", snap->e_cores, snap->p_cores, cores_csv);
    }

    // 3. Hardware usage slim rounded bars
    append_fmt(out, cap, &pos, "pillbar\tCPU\t%.0f%% (%uP/%uE)\t%.0f\tcpu\n",
               snap->cpu_total_pct, snap->p_cores, snap->e_cores, snap->cpu_total_pct);
    append_fmt(out, cap, &pos, "pillbar\tE / P Cores\tE %.0f%%  ·  P %.0f%%\t%.0f\tcores\n",
               snap->e_avg_pct, snap->p_avg_pct, snap->p_avg_pct);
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
        append_fmt(out, cap, &pos, "kv\tPower\t%.1f W  ·  Adapter %.0f W\n", snap->system_watts, snap->adapter_watts);
    }

    // 6. History area sparklines
    char spark[512];
    if (snap->cpu_history.count > 1) {
        sd_tel_ring_format(&snap->cpu_history, spark, sizeof(spark));
        append_fmt(out, cap, &pos, "spark\tCPU History\t%s\tcpu\n", spark);
    }
    if (snap->power_history.count > 1) {
        sd_tel_ring_format(&snap->power_history, spark, sizeof(spark));
        append_fmt(out, cap, &pos, "spark\tPower (W)\t%s\tgpu\n", spark);
    }

    // 7. Top processes by RAM
    if (snap->top_ram_count > 0) {
        size_t lim = snap->top_ram_count < 4 ? snap->top_ram_count : 4;
        for (size_t i = 0; i < lim; i++) {
            double mb = (double)snap->top_ram[i].ram_bytes / (1024.0 * 1024.0);
            append_fmt(out, cap, &pos, "kv\t%s\t%.0f MB\n", snap->top_ram[i].name, mb);
        }
    }
    return (int)pos;
}

static SDTelemetrySnapshot g_snap;
static unsigned g_collect_tick = 0;

void sd_tel_collect(SDTelemetrySnapshot *snap) {
    if (!snap) return;
    collect_cpu(snap);
    collect_gpu(snap);
    collect_memory(snap);
    collect_battery_power(snap);
    collect_hid_temps(snap);
    if (g_collect_tick == 0 || (g_collect_tick % 3) == 0) {
        collect_top_apps(snap);
    }
    g_collect_tick++;
}

int32_t sd_telemetry_snapshot(uint8_t *out, size_t cap) {
    if (!out || cap == 0) return 0;
    sd_tel_collect(&g_snap);
    return (int32_t)sd_tel_format_snapshot(&g_snap, (char *)out, cap);
}
