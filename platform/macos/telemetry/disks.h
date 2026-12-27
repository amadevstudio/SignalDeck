#ifndef SD_DISKS_H
#define SD_DISKS_H

#include <stddef.h>
#include <stdint.h>

typedef struct {
    int available;
    int health_pct;
    int temp_c;
    int64_t power_on_hours;
    int64_t tb_written;
} SDSmartInfo;

SDSmartInfo sd_disk_parse_smart(const char *raw);
int32_t sd_disks_snapshot(uint8_t *out, size_t cap);
int32_t sd_disk_eject(const char *mount_path);

#endif
