#include "disks.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/param.h>
#include <sys/mount.h>
#include <sys/attr.h>
#include <unistd.h>
#include <time.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <DiskArbitration/DiskArbitration.h>

static uint64_t g_prev_br = 0, g_prev_bw = 0, g_prev_disk_ns = 0;

static void format_disk_rate(double bps, char *out, size_t cap) {
    if (bps < 1024.0) snprintf(out, cap, "%.0f B/s", bps < 0 ? 0 : bps);
    else if (bps < 1024.0 * 1024.0) snprintf(out, cap, "%.1f KB/s", bps / 1024.0);
    else snprintf(out, cap, "%.1f MB/s", bps / (1024.0 * 1024.0));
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

SDSmartInfo sd_disk_parse_smart(const char *raw) {
    SDSmartInfo info = {0, 0, 0, 0, 0};
    if (!raw) return info;
    const char *p = raw;
    while (*p) {
        char line[128];
        size_t i = 0;
        while (*p && *p != '\n' && i + 1 < sizeof(line)) line[i++] = *p++;
        if (*p == '\n') p++;
        line[i] = '\0';
        char *eq = strchr(line, '=');
        if (!eq) continue;
        *eq = '\0';
        long long val = strtoll(eq + 1, NULL, 10);
        if (strcmp(line, "percentage_used") == 0) {
            info.available = 1;
            int h = 100 - (int)val;
            info.health_pct = h < 0 ? 0 : (h > 100 ? 100 : h);
        } else if (strcmp(line, "temp_c") == 0) {
            info.temp_c = (int)val;
        } else if (strcmp(line, "power_on_hours") == 0) {
            info.power_on_hours = val;
        } else if (strcmp(line, "tb_written") == 0) {
            info.tb_written = val;
        }
    }
    return info;
}

static void read_io_stats(uint64_t *bytes_read, uint64_t *bytes_written) {
    *bytes_read = 0;
    *bytes_written = 0;
    io_iterator_t iter = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iter) != KERN_SUCCESS) return;
    io_registry_entry_t entry;
    while ((entry = IOIteratorNext(iter)) != 0) {
        CFTypeRef stats = IORegistryEntryCreateCFProperty(entry, CFSTR("Statistics"), kCFAllocatorDefault, 0);
        if (stats && CFGetTypeID(stats) == CFDictionaryGetTypeID()) {
            CFNumberRef r = CFDictionaryGetValue((CFDictionaryRef)stats, CFSTR("Bytes (Read)"));
            CFNumberRef w = CFDictionaryGetValue((CFDictionaryRef)stats, CFSTR("Bytes (Write)"));
            int64_t rv = 0, wv = 0;
            if (r && CFNumberGetValue(r, kCFNumberSInt64Type, &rv) && rv > 0) *bytes_read += (uint64_t)rv;
            if (w && CFNumberGetValue(w, kCFNumberSInt64Type, &wv) && wv > 0) *bytes_written += (uint64_t)wv;
        }
        if (stats) CFRelease(stats);
        IOObjectRelease(entry);
    }
    IOObjectRelease(iter);
}

int32_t sd_disks_snapshot(uint8_t *out, size_t cap) {
    if (!out || cap == 0) return 0;
    struct statfs fs;
    double total_gb = 0.0, free_gb = 0.0, used_pct = 0.0;
    if (statfs("/", &fs) == 0) {
        uint64_t total = (uint64_t)fs.f_blocks * (uint64_t)fs.f_bsize;
        uint64_t avail = (uint64_t)fs.f_bavail * (uint64_t)fs.f_bsize;
        total_gb = (double)total / (1024.0 * 1024.0 * 1024.0);
        free_gb = (double)avail / (1024.0 * 1024.0 * 1024.0);
        if (total > 0) used_pct = ((double)(total - avail) * 100.0) / (double)total;
    }
    uint64_t br = 0, bw = 0;
    read_io_stats(&br, &bw);
    uint64_t now_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    double r_bps = 0.0, w_bps = 0.0;
    if (g_prev_disk_ns > 0 && now_ns > g_prev_disk_ns && br >= g_prev_br && bw >= g_prev_bw) {
        double dt = (double)(now_ns - g_prev_disk_ns) / 1e9;
        if (dt > 0.05) {
            r_bps = (double)(br - g_prev_br) / dt;
            w_bps = (double)(bw - g_prev_bw) / dt;
        }
    }
    g_prev_br = br;
    g_prev_bw = bw;
    g_prev_disk_ns = now_ns;
    char r_rate[32], w_rate[32];
    format_disk_rate(r_bps, r_rate, sizeof(r_rate));
    format_disk_rate(w_bps, w_rate, sizeof(w_rate));

    double r_gb = (double)br / (1024.0 * 1024.0 * 1024.0);
    double w_gb = (double)bw / (1024.0 * 1024.0 * 1024.0);

    const char *bar_color = used_pct >= 90.0 ? "red" : (used_pct >= 80.0 ? "amber" : "bat");
    int n = snprintf((char *)out, cap,
        "tiles\tFree\t%.0f GB\tinternaldrive\tRead\t%s\tarrow.down.circle\tWrite\t%s\tarrow.up.circle\n"
        "pillbar\tMacintosh HD\t%.0f / %.0f GB free\t%.0f\t%s\n"
        "kv\tRead / Write (total)\t%.1f / %.1f GB\n",
        free_gb, r_rate, w_rate,
        free_gb, total_gb, used_pct, bar_color,
        r_gb, w_gb);
    if (n > 0 && (size_t)n < cap) {
        struct statfs *mnts = NULL;
        int mcount = getmntinfo(&mnts, MNT_NOWAIT);
        for (int i = 0; i < mcount && (size_t)n + 128 < cap; i++) {
            const char *mp = mnts[i].f_mntonname;
            if ((mnts[i].f_flags & MNT_DONTBROWSE) != 0) continue;
            if (strncmp(mp, "/Volumes/", 9) != 0) continue;
            if (!is_external_or_removable(mp)) continue;
            const char *name = strrchr(mp, '/');
            name = name ? name + 1 : mp;
            if (!name[0]) continue;
            int w = snprintf((char *)out + n, cap - (size_t)n, "eject\t%s\t%s\n", mp, name);
            if (w > 0) n += w;
        }
    }
    return n > 0 ? (int32_t)n : 0;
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
