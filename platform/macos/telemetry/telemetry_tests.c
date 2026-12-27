#include "telemetry.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    // 1. CPU delta calculation
    double pct = sd_tel_cpu_delta(100, 50, 100, 0, 150, 75, 125, 0);
    assert(fabs(pct - 75.0) < 0.001);
    assert(sd_tel_cpu_delta(10, 10, 10, 0, 10, 10, 10, 0) == 0.0);

    // 2. Battery health & power
    double health = sd_tel_battery_health(7264, 8694);
    assert(health > 83.0 && health < 84.0);
    assert(sd_tel_battery_health(5000, 0) == 0.0);
    assert(fabs(sd_tel_power_watts(12000, -1500) - 18.0) < 0.001);

    // 3. Ring buffer wrapping and CSV formatting
    SDMetricRing ring = {0};
    sd_tel_ring_push(&ring, 10.0);
    sd_tel_ring_push(&ring, 25.5);
    sd_tel_ring_push(&ring, 50.0);
    char csv[128];
    sd_tel_ring_format(&ring, csv, sizeof(csv));
    assert(strcmp(csv, "10.0,25.5,50.0") == 0);

    // 4. Cluster averages (E-cores + P-cores)
    SDTelemetrySnapshot snap = {0};
    snap.total_cores = 4;
    snap.e_cores = 2;
    snap.p_cores = 2;
    snap.core_load[0] = 20.0;
    snap.core_load[1] = 40.0;
    snap.core_load[2] = 60.0;
    snap.core_load[3] = 80.0;
    sd_tel_compute_cluster_avgs(&snap);
    assert(fabs(snap.e_avg_pct - 30.0) < 0.001);
    assert(fabs(snap.p_avg_pct - 70.0) < 0.001);
    assert(fabs(snap.cpu_total_pct - 50.0) < 0.001);

    // 5. Top apps sorting
    SDAppMetric apps[3] = {
        {"a", 1, 10.0, 100, 500},
        {"b", 2, 80.0, 300, 100},
        {"c", 3, 40.0, 200, 900},
    };
    sd_tel_sort_by_cpu(apps, 3);
    assert(strcmp(apps[0].name, "b") == 0);
    sd_tel_sort_by_ram(apps, 3);
    assert(strcmp(apps[0].name, "b") == 0);
    sd_tel_sort_by_energy(apps, 3);
    assert(strcmp(apps[0].name, "c") == 0);

    // 6. Snapshot formatting
    snap.ram_total = 16ULL * 1024 * 1024 * 1024;
    snap.ram_used = 8ULL * 1024 * 1024 * 1024;
    snap.has_battery = 1;
    snap.battery_pct = 82.0;
    snap.battery_health_pct = 83.5;
    snap.battery_cycles = 692;
    snap.cpu_history = ring;
    char out[2048];
    int len = sd_tel_format_snapshot(&snap, out, sizeof(out));
    assert(len > 0);
    assert(strstr(out, "tiles\tCPU\t") != NULL);
    assert(strstr(out, "pillbar\tCPU\t") != NULL);
    assert(strstr(out, "kvbadge\tMemory\t") != NULL);
    assert(strstr(out, "pillbar\tBattery") != NULL);
    assert(strstr(out, "spark\tCPU History\t10.0,25.5,50.0") != NULL);

    printf("telemetry_tests: ok\n");
    return 0;
}
