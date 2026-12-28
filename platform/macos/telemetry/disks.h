#ifndef SD_DISKS_H
#define SD_DISKS_H

#include <stddef.h>
#include <stdint.h>

#define SD_SMART_LOG_BYTES 512
#define SD_SMART_REFRESH_NS UINT64_C(30000000000)
#define SD_SMART_TIMEOUT_NS UINT64_C(5000000000)

typedef struct { uint64_t lo, hi; } SDUInt128;

typedef struct {
    int available;
    int temp_known;
    double temp_c;
    uint8_t critical_warning, percentage_used, available_spare, spare_threshold;
    SDUInt128 data_units_read, data_units_written;
    SDUInt128 power_on_hours, power_cycles, unsafe_shutdowns, media_errors;
    SDUInt128 error_log_entries, controller_busy_minutes;
} SDSmartInfo;

// Decoder: raw little-endian 512-byte SMART / Health log page, independent of IO.
int sd_disk_decode_smart(const uint8_t *raw, size_t len, SDSmartInfo *out);
// Exact 128-bit decimal formatting; false clears output on small buffers.
int sd_disk_u128_decimal(SDUInt128 v, char *out, size_t cap);
// Decimal host TB, rounded to 3 places. Zero data units are unreported.
int sd_disk_units_tb(SDUInt128 units, char *out, size_t cap);
// Pure formatting and scheduling decisions (used by the live adapter).
int32_t sd_disk_format_smart_drive(const SDSmartInfo *info, unsigned drive, uint8_t *out, size_t cap);
int sd_disk_smart_should_refresh(uint64_t now_ns, uint64_t last_completed_ns, int in_flight);
int sd_disk_smart_timed_out(uint64_t now_ns, uint64_t started_ns, int in_flight);

int32_t sd_disks_latest(uint8_t *out, size_t cap);
int32_t sd_disks_snapshot(uint8_t *out, size_t cap);
void sd_disks_deactivate(void);
int32_t sd_disk_eject(const char *mount_path);

#endif
