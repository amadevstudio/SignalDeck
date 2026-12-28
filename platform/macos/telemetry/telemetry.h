#ifndef SD_TELEMETRY_H
#define SD_TELEMETRY_H

#include <stddef.h>
#include <stdint.h>
#include "metric_history.h"

#define SD_TEL_MAX_CORES 64
#define SD_TEL_MAX_APPS 8
#define SD_TEL_MAX_SAMPLE_GAP_NS UINT64_C(90000000000)

typedef struct {
    char name[64];
    int32_t pid;
    double cpu_pct;
    uint64_t ram_bytes;
    double energy_mj_s; // CPU task energy rate from the kernel counter, NOT whole-system power
    int cpu_valid;
    int energy_valid;
    int cpu_partial;
    int energy_partial;
} SDAppMetric;

typedef struct {
    int32_t pid;
    uint64_t start_ticks;
    uint64_t sampled_at_ns;
    uint64_t user_ticks;
    uint64_t system_ticks;
    uint64_t energy_nj;
    int has_energy;
} SDProcessSample;

typedef struct {
    double cpu_pct; // one logical CPU = 100%; may exceed 100
    double energy_mj_s;
    int cpu_valid;
    int energy_valid;
} SDProcessDelta;

typedef struct {
    uint32_t total_cores;
    uint32_t p_cores;
    uint32_t e_cores;
    int has_cpu_sample;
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
    int has_power_sample;
    int has_adapter_sample;

    SDAppMetric top_cpu[SD_TEL_MAX_APPS];
    size_t top_cpu_count;
    SDAppMetric top_ram[SD_TEL_MAX_APPS];
    size_t top_ram_count;
    SDAppMetric top_energy[SD_TEL_MAX_APPS];
    size_t top_energy_count;
    size_t app_cpu_samples;
    size_t app_energy_samples;
    double app_energy_mj_s_total;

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
// Mach tick counters use the host's timebase; energy is already in nanojoules.
void sd_tel_process_delta(const SDProcessSample *prev, const SDProcessSample *cur,
                          uint32_t numer, uint32_t denom, SDProcessDelta *out);
// Exact outer bundle path (never group solely by names). Returns 0 and clears
// out when a path isn't a bundle executable or the buffer cannot fit it.
int sd_tel_app_key(const char *path, char *out, size_t cap);
int sd_tel_should_collect_apps(unsigned tick, uint64_t now_ns, uint64_t last_sample_ns);
void sd_tel_sort_by_cpu(SDAppMetric *apps, size_t count);
void sd_tel_sort_by_ram(SDAppMetric *apps, size_t count);
void sd_tel_sort_by_energy(SDAppMetric *apps, size_t count);
void sd_tel_compute_cluster_avgs(SDTelemetrySnapshot *snap);
int sd_tel_format_snapshot(const SDTelemetrySnapshot *snap, char *out, size_t cap);

// In-process macOS collector (zero subprocesses, no root required)
void sd_tel_collect(SDTelemetrySnapshot *snap);
int32_t sd_telemetry_snapshot(uint8_t *out, size_t cap);
void sd_telemetry_deactivate(void);

#endif
