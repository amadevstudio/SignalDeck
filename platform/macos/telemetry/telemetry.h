#ifndef SD_TELEMETRY_H
#define SD_TELEMETRY_H

#include <stddef.h>
#include <stdint.h>

#define SD_TEL_MAX_CORES 64
#define SD_TEL_MAX_APPS 8
#define SD_TEL_HISTORY_LEN 60

typedef struct {
    char name[64];
    int32_t pid;
    double cpu_pct;
    uint64_t ram_bytes;
    uint64_t energy_ns;
} SDAppMetric;

typedef struct {
    double values[SD_TEL_HISTORY_LEN];
    size_t head;
    size_t count;
} SDMetricRing;

typedef struct {
    uint32_t total_cores;
    uint32_t p_cores;
    uint32_t e_cores;
    double core_load[SD_TEL_MAX_CORES];
    double cpu_total_pct;
    double p_avg_pct;
    double e_avg_pct;

    int has_gpu;
    double gpu_pct;

    uint64_t ram_total;
    uint64_t ram_used;
    uint64_t ram_compressed;
    uint64_t swap_used;
    uint64_t swap_total;
    int32_t memory_pressure; // 1=normal, 2=warn, 4=critical

    int has_cpu_temp;
    double cpu_temp_c;
    int has_gpu_temp;
    double gpu_temp_c;

    int has_battery;
    int is_charging;
    double battery_pct;
    double battery_health_pct;
    int32_t battery_cycles;
    int32_t design_capacity;
    int32_t full_charge_capacity;
    double battery_temp_c;
    double battery_watts;
    double adapter_watts;
    double system_watts;

    SDAppMetric top_cpu[SD_TEL_MAX_APPS];
    size_t top_cpu_count;
    SDAppMetric top_ram[SD_TEL_MAX_APPS];
    size_t top_ram_count;
    SDAppMetric top_energy[SD_TEL_MAX_APPS];
    size_t top_energy_count;

    SDMetricRing cpu_history;
    SDMetricRing power_history;
    SDMetricRing battery_history;
} SDTelemetrySnapshot;

// Pure testable helpers
double sd_tel_cpu_delta(uint64_t prev_user, uint64_t prev_sys, uint64_t prev_idle, uint64_t prev_nice,
                        uint64_t cur_user, uint64_t cur_sys, uint64_t cur_idle, uint64_t cur_nice);
double sd_tel_battery_health(int32_t full_charge, int32_t design_capacity);
double sd_tel_power_watts(int32_t voltage_mv, int32_t amperage_ma);
void sd_tel_ring_push(SDMetricRing *ring, double value);
void sd_tel_ring_format(const SDMetricRing *ring, char *out, size_t cap);
void sd_tel_sort_by_cpu(SDAppMetric *apps, size_t count);
void sd_tel_sort_by_ram(SDAppMetric *apps, size_t count);
void sd_tel_sort_by_energy(SDAppMetric *apps, size_t count);
void sd_tel_compute_cluster_avgs(SDTelemetrySnapshot *snap);
int sd_tel_format_snapshot(const SDTelemetrySnapshot *snap, char *out, size_t cap);

// In-process macOS collector (zero subprocesses, no root required)
void sd_tel_collect(SDTelemetrySnapshot *snap);
int32_t sd_telemetry_snapshot(uint8_t *out, size_t cap);

#endif
