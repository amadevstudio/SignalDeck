#include "disks.h"
#include "completion.h"
#include "metric_history.h"

#include <stdio.h>
#include <stdarg.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/param.h>
#include <sys/mount.h>
#include <sys/attr.h>
#include <unistd.h>
#include <time.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>
#include <DiskArbitration/DiskArbitration.h>

static char disk_base[8192];
static SDRateHistory g_disk_history;

static void format_disk_rate(double bps, char *out, size_t cap) {
    if (bps < 1024.0) snprintf(out, cap, "%.0f B/s", bps < 0 ? 0 : bps);
    else if (bps < 1024.0 * 1024.0) snprintf(out, cap, "%.1f KB/s", bps / 1024.0);
    else snprintf(out, cap, "%.1f MB/s", bps / (1024.0 * 1024.0));
}

static int read_purgeable_gb(double *out_gb) {
    if (!out_gb) return 0;
    *out_gb = 0.0;
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(kCFAllocatorDefault, (const UInt8 *)"/", 1, true);
    if (!url) return 0;
    CFNumberRef impRef = NULL, availRef = NULL;
    long long imp = 0, avail = 0;
    int ok = 0;
    if (CFURLCopyResourcePropertyForKey(url, kCFURLVolumeAvailableCapacityForImportantUsageKey, &impRef, NULL) && impRef &&
        CFURLCopyResourcePropertyForKey(url, kCFURLVolumeAvailableCapacityKey, &availRef, NULL) && availRef) {
        if (CFNumberGetValue(impRef, kCFNumberLongLongType, &imp) &&
            CFNumberGetValue(availRef, kCFNumberLongLongType, &avail) && imp > avail) {
            *out_gb = (double)(imp - avail) / (1024.0 * 1024.0 * 1024.0);
            ok = 1;
        }
    }
    if (impRef) CFRelease(impRef);
    if (availRef) CFRelease(availRef);
    CFRelease(url);
    return ok;
}

static int is_external_or_removable(const char *mount_path) {
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(kCFAllocatorDefault, (const UInt8 *)mount_path, (CFIndex)strlen(mount_path), true);
    if (!url) return 0;
    DASessionRef session = DASessionCreate(kCFAllocatorDefault);
    if (!session) { CFRelease(url); return 0; }
    DADiskRef disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url);
    int external = 0;
    if (disk) {
        CFDictionaryRef desc = DADiskCopyDescription(disk);
        if (desc) {
            CFBooleanRef internalRef = CFDictionaryGetValue(desc, kDADiskDescriptionDeviceInternalKey);
            CFBooleanRef removableRef = CFDictionaryGetValue(desc, kDADiskDescriptionMediaRemovableKey);
            CFBooleanRef ejectableRef = CFDictionaryGetValue(desc, kDADiskDescriptionMediaEjectableKey);
            if ((internalRef && !CFBooleanGetValue(internalRef)) ||
                (removableRef && CFBooleanGetValue(removableRef)) ||
                (ejectableRef && CFBooleanGetValue(ejectableRef))) {
                external = 1;
            }
            CFRelease(desc);
        }
        CFRelease(disk);
    }
    CFRelease(session);
    CFRelease(url);
    return external;
}

// Keep packed SDK structures out of parsing: every counter is little endian.
_Static_assert(sizeof(NVMeSMARTData) == SD_SMART_LOG_BYTES, "NVMe SMART log size");

static uint64_t read_le64(const uint8_t *p) {
    uint64_t value = 0;
    for (unsigned i = 0; i < 8; ++i) value |= (uint64_t)p[i] << (8 * i);
    return value;
}

static SDUInt128 read_le128(const uint8_t *p) {
    return (SDUInt128){.lo = read_le64(p), .hi = read_le64(p + 8)};
}

int sd_disk_decode_smart(const uint8_t *raw, size_t len, SDSmartInfo *out) {
    if (!out) return 0;
    *out = (SDSmartInfo){0};
    if (!raw || len < SD_SMART_LOG_BYTES) return 0;
    // Blank pages (including reserved-byte-only noise) aren't health reports.
    uint16_t kelvin = (uint16_t)raw[1] | (uint16_t)((uint16_t)raw[2] << 8);
    int known_temp = kelvin != 0 && kelvin != UINT16_MAX;
    int present = known_temp || raw[0] != 0 || raw[5] != 0 ||
                  (raw[3] > 0 && raw[3] <= 100) || (raw[4] > 0 && raw[4] <= 100);
    for (size_t i = 32; i < 192; ++i) present |= raw[i] != 0;
    if (!present) return 0;
    out->temp_known = known_temp;
    if (out->temp_known) out->temp_c = (double)kelvin - 273.15;
    out->critical_warning = raw[0];
    out->available_spare = raw[3];
    out->spare_threshold = raw[4];
    out->percentage_used = raw[5];
    out->data_units_read = read_le128(raw + 32);
    out->data_units_written = read_le128(raw + 48);
    out->controller_busy_minutes = read_le128(raw + 96);
    out->power_cycles = read_le128(raw + 112);
    out->power_on_hours = read_le128(raw + 128);
    out->unsafe_shutdowns = read_le128(raw + 144);
    out->media_errors = read_le128(raw + 160);
    out->error_log_entries = read_le128(raw + 176);
    out->available = 1;
    return 1;
}

typedef unsigned __int128 U128;
static U128 to_u128(SDUInt128 v) { return ((U128)v.hi << 64) | v.lo; }
static SDUInt128 from_u128(U128 v) { return (SDUInt128){.lo=(uint64_t)v, .hi=(uint64_t)(v >> 64)}; }

int sd_disk_u128_decimal(SDUInt128 v, char *out, size_t cap) {
    if (!out || !cap) return 0;
    out[0] = '\0';
    U128 n = to_u128(v);
    char backwards[40]; // max 39 decimal digits for u128
    size_t pos = 0;
    do {
        backwards[pos++] = (char)('0' + (unsigned)(n % 10));
        n /= 10;
    } while (n);
    if (pos >= cap) return 0;
    for (size_t i = 0; i < pos; i++) out[i] = backwards[pos - i - 1];
    out[pos] = '\0';
    return 1;
}

int sd_disk_units_tb(SDUInt128 units, char *out, size_t cap) {
    if (!out || !cap) return 0;
    out[0] = '\0';
    U128 n = to_u128(units);
    if (!n) {
        const char missing[] = "Unavailable";
        if (sizeof(missing) > cap) return 0;
        memcpy(out, missing, sizeof(missing));
        return 1;
    }
    // Thousandths of decimal TB = units * 512000 / 10^9. Divide the
    // input first so even the maximum 128-bit counter cannot overflow.
    const U128 divisor = UINT64_C(1000000000), multiplier = UINT64_C(512000);
    U128 scaled = (n / divisor) * multiplier +
                  ((n % divisor) * multiplier + divisor / 2) / divisor;
    char whole[40];
    if (!sd_disk_u128_decimal(from_u128(scaled / 1000), whole, sizeof(whole))) return 0;
    unsigned fractional = (unsigned)(scaled % 1000);
    int w = snprintf(out, cap, "%s.%03u", whole, fractional);
    if (w < 0 || (size_t)w >= cap) { out[0] = '\0'; return 0; }
    return 1;
}

// Do not hand incomplete TSV rows to AppKit when a caller's output is short.
static int append_row(char *out, size_t cap, size_t *n, const char *fmt, ...)
    __attribute__((format(printf, 4, 5)));
static int append_row(char *out, size_t cap, size_t *n, const char *fmt, ...) {
    if (*n >= cap) return 0;
    va_list ap; va_start(ap, fmt);
    int w = vsnprintf(out + *n, cap - *n, fmt, ap);
    va_end(ap);
    if (w < 0 || (size_t)w >= cap - *n) { out[*n] = '\0'; return 0; }
    *n += (size_t)w;
    return 1;
}

static void smart_counter_row(char *out, size_t cap, size_t *n,
                              const char *name, SDUInt128 value) {
    char text[40];
    if (sd_disk_u128_decimal(value, text, sizeof(text)))
        append_row(out, cap, n, "kv\t%s\t%s\n", name, text);
}

static void smart_tb_row(char *out, size_t cap, size_t *n, const char *name, SDUInt128 units) {
    char text[48];
    if (!sd_disk_units_tb(units, text, sizeof(text))) return;
    if (units.hi || units.lo)
        append_row(out, cap, n, "kv\t%s\t%s TB\n", name, text);
    else append_row(out, cap, n, "kv\t%s\tUnavailable\n", name);
}

static void format_smart_drive(const SDSmartInfo *info, unsigned drive, char *out, size_t cap, size_t *n) {
    if (!info || !info->available) {
        append_row(out, cap, n, "info\tNVMe drive %u: SMART unavailable\n", drive);
        return;
    }
    if (!append_row(out, cap, n, "info\tNVMe drive %u\n", drive)) return;
    if (info->temp_known) append_row(out, cap, n, "kv\tTemperature\t%.1f °C\n", info->temp_c);
    else append_row(out, cap, n, "kv\tTemperature\tUnavailable\n");
    unsigned used = info->percentage_used;
    unsigned remaining = used >= 100 ? 0 : 100 - used;
    append_row(out, cap, n, "kv\tEndurance remaining\t%u%% (estimate)\n", remaining);
    append_row(out, cap, n, "pillbar\tWear used\t%s%u%%\t%u\t%s\n",
               used == 255 ? "≥" : "", used, used >= 100 ? 100 : used,
               used >= 100 ? "red" : (used >= 80 ? "amber" : "bat"));
    if (info->available_spare <= 100 && info->spare_threshold <= 100)
        append_row(out, cap, n, "kv\tSpare / threshold\t%u%% / %u%%\n",
                   info->available_spare, info->spare_threshold);
    else {
        if (info->available_spare <= 100) append_row(out, cap, n, "kv\tAvailable spare\t%u%%\n", info->available_spare);
        else append_row(out, cap, n, "kv\tAvailable spare\tUnavailable\n");
        if (info->spare_threshold <= 100) append_row(out, cap, n, "kv\tSpare threshold\t%u%%\n", info->spare_threshold);
        else append_row(out, cap, n, "kv\tSpare threshold\tUnavailable\n");
    }
    uint8_t warnings = info->critical_warning;
    append_row(out, cap, n, "kvbadge\tCritical\t0x%02X\t%s\t%s\n", warnings,
               warnings ? "Warning" : "None", warnings ? "red" : "green");
    static const char *warning_text[] = {
        "Spare below threshold", "Temperature threshold", "Reliability degraded",
        "Media read-only", "Volatile backup failed", "Persistent memory region warning",
        "Reserved warning bit 6 set", "Reserved warning bit 7 set"
    };
    for (unsigned i = 0; i < sizeof(warning_text)/sizeof(*warning_text); ++i)
        if (warnings & (1u << i))
            append_row(out, cap, n, "info\t%s\n", warning_text[i]);
    smart_tb_row(out, cap, n, "Lifetime host read", info->data_units_read);
    smart_tb_row(out, cap, n, "Lifetime host written", info->data_units_written);
    smart_counter_row(out, cap, n, "Power-on hours", info->power_on_hours);
    smart_counter_row(out, cap, n, "Power cycles", info->power_cycles);
    smart_counter_row(out, cap, n, "Unsafe shutdowns", info->unsafe_shutdowns);
    smart_counter_row(out, cap, n, "Media errors", info->media_errors);
    smart_counter_row(out, cap, n, "Error log entries", info->error_log_entries);
    smart_counter_row(out, cap, n, "Controller busy (min)", info->controller_busy_minutes);
}

int32_t sd_disk_format_smart_drive(const SDSmartInfo *info, unsigned drive, uint8_t *out, size_t cap) {
    if (!out || !cap) return 0;
    out[0] = '\0'; size_t n = 0;
    format_smart_drive(info, drive, (char *)out, cap, &n);
    return (int32_t)n;
}

int sd_disk_smart_should_refresh(uint64_t now_ns, uint64_t last_completed_ns, int in_flight) {
    return !in_flight && (!last_completed_ns || now_ns < last_completed_ns ||
                          now_ns - last_completed_ns >= SD_SMART_REFRESH_NS);
}
int sd_disk_smart_timed_out(uint64_t now_ns, uint64_t started_ns, int in_flight) {
    return in_flight && now_ns >= started_ns && now_ns - started_ns >= SD_SMART_TIMEOUT_NS;
}

// All synchronous device calls execute on a single detached reader. A hung
// driver cannot hang AppKit or spawn an unbounded pool of replacement threads.
#define SD_SMART_MAX_DRIVES 6
typedef struct { uint64_t id; SDSmartInfo info; } SDSmartDevice;
typedef struct {
    SDSmartDevice devices[SD_SMART_MAX_DRIVES];
    size_t count;
    int enumeration_failed, more;
} SDSmartBatch;
static pthread_mutex_t smart_lock = PTHREAD_MUTEX_INITIALIZER;
static SDSmartBatch smart_cache;
static int smart_in_flight, smart_timeout, smart_reopen;
static uint64_t smart_generation = 1, smart_started, smart_completed;

static int smart_is_current(uint64_t generation) {
    pthread_mutex_lock(&smart_lock);
    int result = generation == smart_generation &&
                 !sd_disk_smart_timed_out(clock_gettime_nsec_np(CLOCK_UPTIME_RAW), smart_started, 1);
    pthread_mutex_unlock(&smart_lock);
    return result;
}

static SDSmartInfo read_smart_service(io_service_t service) {
    SDSmartInfo result = {0};
    IOCFPlugInInterface **plugin = NULL;
    IONVMeSMARTInterface **iface = NULL;
    SInt32 score = 0;
    IOReturn status = IOCreatePlugInInterfaceForService(service, kIONVMeSMARTUserClientTypeID,
                                                         kIOCFPlugInInterfaceID, &plugin, &score);
    if (status == kIOReturnSuccess && plugin) {
        HRESULT hr = (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID),
                                                (LPVOID *)&iface);
        if (!hr && iface) {
            NVMeSMARTData data = {0};
            status = (*iface)->SMARTReadData(iface, &data);
            if (status == kIOReturnSuccess) {
                sd_disk_decode_smart((const uint8_t *)&data, sizeof(data), &result);
            }
        }
        if (iface) (*iface)->Release(iface);
    }
    if (plugin) IODestroyPlugInInterface(plugin);
    return result;
}

static CFMutableDictionaryRef smart_matching(void) {
    const void *key = CFSTR(kIOPropertyNVMeSMARTCapableKey), *value = kCFBooleanTrue;
    CFDictionaryRef property = CFDictionaryCreate(kCFAllocatorDefault, &key, &value, 1,
                                             &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (!property) return NULL;
    CFMutableDictionaryRef matching = CFDictionaryCreateMutable(kCFAllocatorDefault, 1,
                                             &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (matching) CFDictionarySetValue(matching, CFSTR(kIOPropertyMatchKey), property);
    CFRelease(property);
    return matching;
}

static int cmp_smart_device(const void *a, const void *b) {
    const SDSmartDevice *x = a, *y = b;
    return (x->id > y->id) - (x->id < y->id);
}

static uint64_t smart_sample(uint64_t generation) {
    SDSmartBatch batch = {0};
    io_iterator_t iter = 0;
    CFMutableDictionaryRef matching = smart_matching();
    if (!matching) batch.enumeration_failed = 1;
    else if (IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) != KERN_SUCCESS)
        batch.enumeration_failed = 1;
    if (iter) {
        io_service_t service;
        while (smart_is_current(generation) && (service = IOIteratorNext(iter))) {
            if (batch.count >= SD_SMART_MAX_DRIVES) {
                batch.more = 1;
                IOObjectRelease(service);
                break;
            }
            uint64_t id = 0;
            IORegistryEntryGetRegistryEntryID(service, &id);
            SDSmartDevice *device = &batch.devices[batch.count++];
            device->id = id;
            device->info = read_smart_service(service);
            IOObjectRelease(service);
        }
        IOObjectRelease(iter);
        qsort(batch.devices, batch.count, sizeof(batch.devices[0]), cmp_smart_device);
    }
    pthread_mutex_lock(&smart_lock);
    uint64_t completed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    int publish=generation == smart_generation;
    if (publish) {
        smart_timeout = sd_disk_smart_timed_out(completed, smart_started, 1);
        // Never publish a success that completed after the UI timeout.
        if (!smart_timeout) smart_cache = batch;
        smart_completed = completed;
    } else if (smart_timeout) {
        // A timeout invalidated this generation; delay the next attempt.
        // Deactivation clears smart_timeout, so an old hidden read cannot
        // delay a newly opened Disks section.
        smart_completed = completed;
    }
    uint64_t retry=smart_reopen ? smart_generation : 0;
    smart_in_flight=retry!=0;
    if (retry) {
        smart_reopen=0;
        smart_started=completed;
        smart_timeout=0;
        smart_completed=0;
    }
    pthread_mutex_unlock(&smart_lock);
    if (publish) sd_telemetry_ready(SD_DISKS_READY);
    return retry;
}

static void *smart_worker(void *arg) {
    uint64_t generation=(uint64_t)(uintptr_t)arg;
    while (generation) generation=smart_sample(generation);
    return NULL;
}

static int start_smart_worker(void) {
    pthread_attr_t attr;
    if (pthread_attr_init(&attr)) return 0;
    int ok = 0;
    if (!pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED)) {
        pthread_t thread;
        ok = pthread_create(&thread, &attr, smart_worker, (void *)(uintptr_t)smart_generation) == 0;
    }
    pthread_attr_destroy(&attr);
    return ok;
}

static void smart_snapshot(char *out, size_t cap, size_t *n, uint64_t now, int request) {
    pthread_mutex_lock(&smart_lock);
    if (request && smart_in_flight && !smart_started) {
        smart_reopen=1;
        smart_started=now;
    }
    if (smart_started && !smart_timeout && sd_disk_smart_timed_out(now, smart_started, smart_in_flight)) {
        smart_timeout = 1;
        ++smart_generation; // invalidate this query even if it eventually returns
        smart_cache = (SDSmartBatch){0};
    }
    if (request && sd_disk_smart_should_refresh(now, smart_completed, smart_in_flight)) {
        smart_in_flight = 1;
        smart_timeout = 0;
        smart_started = now;

        if (!start_smart_worker()) {
            smart_in_flight = 0;
            smart_completed = now;
            smart_cache = (SDSmartBatch){.enumeration_failed=1};
        }
    }
    int in_flight = smart_in_flight;
    int timed_out = smart_timeout;
    uint64_t completed = smart_completed;
    SDSmartBatch cache = smart_cache;
    pthread_mutex_unlock(&smart_lock);
    if (!append_row(out, cap, n, "info\tNVMe SMART\n")) return;
    if (timed_out) {
        append_row(out, cap, n, "info\t%s\n", in_flight ?
                   "SMART query timed out; waiting for device" : "SMART query timed out; retry later");
        return;
    }
    if (in_flight && !completed) {
        append_row(out, cap, n, "info\tReading SMART…\n");
        return;
    }
    if (cache.enumeration_failed) {
        append_row(out, cap, n, "info\tSMART enumeration unavailable\n");
        return;
    }
    if (!cache.count) {
        append_row(out, cap, n, "info\tNo supported NVMe SMART devices\n");
        return;
    }
    if (completed && now >= completed)
        append_row(out, cap, n, "info\tSampled %llu s ago\n",
                   (unsigned long long)((now - completed) / UINT64_C(1000000000)));
    for (size_t i = 0; i < cache.count; i++) {
        char drive[2048] = {0};
        size_t used = 0;
        format_smart_drive(&cache.devices[i].info, (unsigned)i + 1, drive, sizeof(drive), &used);
        // Keep each drive's rows together. Never show metrics beneath the
        // previous drive's heading if the next report cannot fit.
        if (!append_row(out, cap, n, "%s", drive)) {
            append_row(out, cap, n, "info\tAdditional NVMe drive reports omitted\n");
            return;
        }
    }
    if (cache.more) append_row(out, cap, n, "info\tAdditional NVMe drives omitted (limit %d)\n", SD_SMART_MAX_DRIVES);
}

void sd_disks_deactivate(void) {
    pthread_mutex_lock(&smart_lock);
    ++smart_generation; // discard an in-flight result after hiding/sleeping
    smart_cache = (SDSmartBatch){0};
    smart_completed = smart_started = 0;
    smart_reopen=0;
    smart_timeout = 0;
    // The existing reader may finish its synchronous call, but will not read
    // further devices or publish a stale result. No new reader starts until
    // the next visible snapshot, and never while one is already in flight.
    pthread_mutex_unlock(&smart_lock);
    disk_base[0]=0;
    sd_rate_clear(&g_disk_history);
}

static size_t read_io_stats(SDCounterPair counters[SD_RATE_COUNTER_LIMIT]) {
    size_t count=0;
    int complete=1;
    io_iterator_t iter=0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iter)!=KERN_SUCCESS) return 0;
    io_registry_entry_t entry;
    while ((entry=IOIteratorNext(iter))!=0) {
        CFTypeRef stats=IORegistryEntryCreateCFProperty(entry,CFSTR("Statistics"),kCFAllocatorDefault,0);
        if (stats && CFGetTypeID(stats)==CFDictionaryGetTypeID()) {
            CFTypeRef r=CFDictionaryGetValue((CFDictionaryRef)stats,CFSTR("Bytes (Read)"));
            CFTypeRef w=CFDictionaryGetValue((CFDictionaryRef)stats,CFSTR("Bytes (Write)"));
            int64_t rv=0,wv=0; uint64_t id=0;
            // Every matched storage driver must expose a complete byte pair.
            // Missing or malformed counters invalidate the whole sample.
            {
                if (r && w && CFGetTypeID(r)==CFNumberGetTypeID() && CFGetTypeID(w)==CFNumberGetTypeID() &&
                    CFNumberGetValue(r,kCFNumberSInt64Type,&rv) && CFNumberGetValue(w,kCFNumberSInt64Type,&wv) &&
                    rv>=0 && wv>=0 && count<SD_RATE_COUNTER_LIMIT &&
                    IORegistryEntryGetRegistryEntryID(entry,&id)==KERN_SUCCESS && id)
                    counters[count++]=(SDCounterPair){id,(uint64_t)rv,(uint64_t)wv};
                else complete=0;
            }
        } else complete=0;
        if (stats) CFRelease(stats);
        IOObjectRelease(entry);
    }
    IOObjectRelease(iter);
    return complete?count:0;
}

int32_t sd_disks_snapshot(uint8_t *out, size_t cap) {
    if (!out || cap == 0) return 0;
    struct statfs fs;
    double total_gb = 0.0, free_gb = 0.0, used_pct = 0.0;
    int capacity_valid = statfs("/", &fs) == 0 && fs.f_blocks > 0 && fs.f_bsize > 0 && fs.f_bavail <= fs.f_blocks;
    if (capacity_valid) {
        uint64_t total = (uint64_t)fs.f_blocks * (uint64_t)fs.f_bsize;
        uint64_t avail = (uint64_t)fs.f_bavail * (uint64_t)fs.f_bsize;
        total_gb = (double)total / (1024.0 * 1024.0 * 1024.0);
        free_gb = (double)avail / (1024.0 * 1024.0 * 1024.0);
        if (total > 0) used_pct = ((double)(total - avail) * 100.0) / (double)total;
    }
    SDCounterPair counters[SD_RATE_COUNTER_LIMIT];
    size_t count=read_io_stats(counters);
    uint64_t br=0,bw=0,now_ns=clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    double epoch=sd_history_epoch_now(),r_bps=0,w_bps=0;
    int counters_valid=sd_counter_totals(counters,count,&br,&bw);
    int rate_valid=sd_rate_observe(&g_disk_history,counters,counters_valid?count:0,now_ns,epoch,&r_bps,&w_bps);
    char r_rate[32]="—",w_rate[32]="—";
    if (rate_valid) { format_disk_rate(r_bps,r_rate,sizeof r_rate); format_disk_rate(w_bps,w_rate,sizeof w_rate); }
    char r_spark[SD_RATE_HISTORY_LEN*32+1],w_spark[SD_RATE_HISTORY_LEN*32+1];
    char r_times[SD_RATE_HISTORY_LEN*32+1],w_times[SD_RATE_HISTORY_LEN*32+1];
    sd_history_format(&g_disk_history.first,SD_RATE_HISTORY_LEN,3,r_spark,sizeof r_spark,r_times,sizeof r_times);
    sd_history_format(&g_disk_history.second,SD_RATE_HISTORY_LEN,3,w_spark,sizeof w_spark,w_times,sizeof w_times);

    double r_gb = (double)br / (1024.0 * 1024.0 * 1024.0);
    double w_gb = (double)bw / (1024.0 * 1024.0 * 1024.0);

    const char *bar_color = used_pct >= 90.0 ? "red" : (used_pct >= 80.0 ? "amber" : "bat");
    size_t n = 0;
    out[0] = '\0';
    size_t base_cap=cap<sizeof disk_base?cap:sizeof disk_base;
    char free_text[32]="—";
    if (capacity_valid) snprintf(free_text,sizeof free_text,"%.0f GB",free_gb);
    append_row((char *)out, base_cap, &n,
        "tiles\tFree\t%s\tinternaldrive\tRead\t%s\tarrow.down.circle\tWrite\t%s\tarrow.up.circle\n",
        free_text, r_rate, w_rate);
    if (capacity_valid) append_row((char *)out, base_cap, &n, "pillbar\tMacintosh HD\t%.0f / %.0f GB free\t%.0f\t%s\n",
        free_gb, total_gb, used_pct, bar_color);
    else append_row((char *)out, base_cap, &n, "kv\tMacintosh HD\tUnavailable\n");
    append_row((char *)out,base_cap,&n,"spark\tDisk Read (%s)\t%s\tgpu\tB/s\t%s\n",r_rate,r_spark,r_times);
    append_row((char *)out,base_cap,&n,"spark\tDisk Write (%s)\t%s\tcpu\tB/s\t%s\n",w_rate,w_spark,w_times);
    if (counters_valid) append_row((char *)out,base_cap,&n,"kv\tRead / Write (total)\t%.1f / %.1f GB\n",r_gb,w_gb);
    else append_row((char *)out,base_cap,&n,"kv\tRead / Write (total)\tUnavailable\n");
    double purgeable_gb = 0.0;
    if (read_purgeable_gb(&purgeable_gb)) append_row((char *)out, base_cap, &n, "kv\tPurgeable\t%.1f GB\n", purgeable_gb);
    struct statfs *mnts = NULL;
    int mcount = getmntinfo(&mnts, MNT_NOWAIT);
    for (int i = 0; i < mcount && n + 128 < base_cap; i++) {
        const char *mp = mnts[i].f_mntonname;
        if ((mnts[i].f_flags & MNT_DONTBROWSE) != 0) continue;
        if (strncmp(mp, "/Volumes/", 9) != 0 || strpbrk(mp, "\t\r\n")) continue;
        if (!is_external_or_removable(mp)) continue;
        const char *name = strrchr(mp, '/');
        name = name ? name + 1 : mp;
        if (!name[0]) continue;
        append_row((char *)out, base_cap, &n, "eject\t%s\t%s\n", mp, name);
    }
    strlcpy(disk_base,(char *)out,sizeof disk_base);
    smart_snapshot((char *)out, cap, &n, now_ns,1);
    return (int32_t)n;
}

int32_t sd_disks_latest(uint8_t *out, size_t cap) {
    if (!out || !cap || !disk_base[0]) return 0;
    size_t n=0;
    if (!append_row((char *)out,cap,&n,"%s",disk_base)) return 0;
    smart_snapshot((char *)out,cap,&n,clock_gettime_nsec_np(CLOCK_UPTIME_RAW),0);
    return (int32_t)n;
}

int32_t sd_disk_eject(const char *mount_path) {
    if (!mount_path || mount_path[0] == '\0' || strcmp(mount_path, "/") == 0) return -1;
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(kCFAllocatorDefault, (const UInt8 *)mount_path, (CFIndex)strlen(mount_path), true);
    if (!url) return -1;
    DASessionRef session = DASessionCreate(kCFAllocatorDefault);
    if (!session) { CFRelease(url); return -1; }
    DADiskRef disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url);
    int res = -1;
    if (disk) {
        DADiskUnmount(disk, kDADiskUnmountOptionDefault, NULL, NULL);
        DADiskEject(disk, kDADiskEjectOptionDefault, NULL, NULL);
        CFRelease(disk);
        res = 0;
    }
    CFRelease(session);
    CFRelease(url);
    return res;
}
