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

    // Total draw. On battery the adapter input is a real 0, never the consumption.
    double watts = -1;
    SDPowerReading unplugged = {.has_load=1, .load_mw=9031, .has_input=1, .input_mw=0, .has_battery_flow=1, .battery_mv=11289, .battery_ma=-800};
    assert(sd_tel_total_power(&unplugged, &watts) && fabs(watts - 9.031) < 0.001);
    unplugged.has_load = 0; // Older firmware: battery discharge is the whole draw.
    assert(sd_tel_total_power(&unplugged, &watts) && fabs(watts - 9.0312) < 0.001);
    // Plugged in: the adapter feeds the Mac and charges the battery; only the first part is consumption.
    SDPowerReading charging = {.external=1, .has_input=1, .input_mw=50000, .has_battery_flow=1, .battery_mv=12000, .battery_ma=2500};
    assert(sd_tel_total_power(&charging, &watts) && fabs(watts - 20.0) < 0.001);
    charging.battery_ma = -500; // Weak adapter: the battery helps.
    assert(sd_tel_total_power(&charging, &watts) && fabs(watts - 56.0) < 0.001);
    charging.has_load = 1; charging.load_mw = 21000;
    assert(sd_tel_total_power(&charging, &watts) && fabs(watts - 21.0) < 0.001);
    // Nothing measurable stays unknown instead of a fake 0 W.
    SDPowerReading unknown = {.has_load=1, .load_mw=0, .has_input=1, .input_mw=0};
    watts = -1;
    assert(!sd_tel_total_power(&unknown, &watts) && watts == -1);
    char charge[64];
    #define CHARGING(...) sd_tel_format_charging(&(SDChargeState){__VA_ARGS__}, charge, sizeof charge)
    assert(strcmp(CHARGING(.on_adapter=1, .has_flow=1, .battery_watts=92.84), "92.8 W") == 0);
    assert(strcmp(CHARGING(.on_adapter=1, .has_flow=1), "Not charging") == 0);
    // A weak adapter: the battery covers the rest, so it must not read as charging.
    assert(strcmp(CHARGING(.on_adapter=1, .has_flow=1, .battery_watts=-6), "Battery adds 6.0 W") == 0);
    assert(strcmp(CHARGING(.on_adapter=1), "—") == 0);
    assert(strcmp(CHARGING(.has_flow=1, .battery_watts=-9), "Not plugged in") == 0);
    char label[24];
    assert(strcmp(sd_tel_format_watts(332.0, label, sizeof label), "0.33 W") == 0);
    assert(strcmp(sd_tel_format_watts(1500.0, label, sizeof label), "1.50 W") == 0);
    assert(strcmp(sd_tel_format_watts(3.0, label, sizeof label), "<0.01 W") == 0);

    // 3. Ring buffer wrapping and CSV formatting
    SDMetricRing ring = {0};
    assert(sd_history_push(&ring, 10.0,1700000000.125));
    assert(sd_history_push(&ring, 25.5,1700000002.250));
    assert(sd_history_push(&ring, 50.0,1700000004.500));
    char csv[128];
    sd_tel_ring_format(&ring, csv, sizeof(csv));
    assert(strcmp(csv, "10.0,25.5,50.0") == 0);

    SDMetricRing wrapped={0};
    for(size_t i=0;i<65;i++) assert(sd_history_push(&wrapped,(double)i,1700000000.+i));
    assert(wrapped.count==60);
    char vals[SD_HISTORY_VALUES_CAP],times[SD_HISTORY_TIMES_CAP];
    assert(sd_history_format(&wrapped,3,1,vals,sizeof vals,times,sizeof times));
    assert(!strcmp(vals,"62.0,63.0,64.0"));
    assert(!strcmp(times,"1700000062.000,1700000063.000,1700000064.000"));
    assert(!sd_history_format(&wrapped,3,1,vals,5,times,sizeof times)&&!vals[0]&&!times[0]);
    assert(!sd_history_push(&wrapped,NAN,1700000065.));
    assert(!sd_history_push(&wrapped,1.,NAN));
    assert(sd_history_push(&wrapped,0.,1700000000.));
    assert(wrapped.count==1 && wrapped.values[0]==0.);
    SDMetricRing live={0};
    sd_tel_ring_push(&live,0.0);
    assert(live.count==1 && fabs(live.epochs[0]-(double)time(NULL))<2.);

    // 4. Cluster averages (E-cores + P-cores)
    SDTelemetrySnapshot snap = {0};
    snap.total_cores = 4;
    snap.has_cpu_sample = 1;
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
        {.name="a", .pid=1, .cpu_pct=10.0, .ram_bytes=100, .energy_mj_s=500, .cpu_valid=1, .energy_valid=1},
        {.name="b", .pid=2, .cpu_pct=80.0, .ram_bytes=300, .energy_mj_s=100, .cpu_valid=1, .energy_valid=1},
        {.name="c", .pid=3, .cpu_pct=40.0, .ram_bytes=200, .energy_mj_s=900, .cpu_valid=1, .energy_valid=1},
    };
    sd_tel_sort_by_cpu(apps, 3);
    assert(strcmp(apps[0].name, "b") == 0);
    sd_tel_sort_by_ram(apps, 3);
    assert(strcmp(apps[0].name, "b") == 0);
    sd_tel_sort_by_energy(apps, 3);
    assert(strcmp(apps[0].name, "c") == 0);

    // 6. Real task samples use Mach ticks, not nanoseconds (Apple Silicon).
    SDProcessSample prev = {.pid=42, .start_ticks=11, .sampled_at_ns=1000000000,
        .user_ticks=100, .system_ticks=20, .energy_nj=100, .has_energy=1};
    SDProcessSample cur = prev;
    cur.sampled_at_ns += UINT64_C(300000000);
    cur.user_ticks += 7200000;
    cur.energy_nj += UINT64_C(450000000);
    SDProcessDelta delta;
    sd_tel_process_delta(&prev, &cur, 125, 3, &delta);
    assert(delta.cpu_valid && fabs(delta.cpu_pct - 100.0) < .001);
    assert(delta.energy_valid && fabs(delta.energy_mj_s - 1500.0) < .001);
    cur.user_ticks += 7200000;
    sd_tel_process_delta(&prev, &cur, 125, 3, &delta);
    assert(delta.cpu_valid && fabs(delta.cpu_pct - 200.0) < .001);
    cur.pid++;
    sd_tel_process_delta(&prev, &cur, 125, 3, &delta);
    assert(!delta.cpu_valid && !delta.energy_valid);
    cur.pid = prev.pid;
    cur.start_ticks++;
    sd_tel_process_delta(&prev, &cur, 125, 3, &delta);
    assert(!delta.cpu_valid && !delta.energy_valid);
    cur.start_ticks = prev.start_ticks;
    cur.energy_nj = 0;
    cur.has_energy = 0;
    sd_tel_process_delta(&prev, &cur, 125, 3, &delta);
    assert(delta.cpu_valid && !delta.energy_valid);
    cur.energy_nj = prev.energy_nj;
    cur.has_energy = 1;
    cur.user_ticks = prev.user_ticks - 1;
    sd_tel_process_delta(&prev, &cur, 125, 3, &delta);
    assert(!delta.cpu_valid && delta.energy_valid && delta.energy_mj_s == 0.0);
    // Slow configured polling remains valid rather than warming forever.
    cur.sampled_at_ns = prev.sampled_at_ns + UINT64_C(60000000000);
    cur.user_ticks = prev.user_ticks + UINT64_C(1440000000);
    sd_tel_process_delta(&prev, &cur, 125, 3, &delta);
    assert(delta.cpu_valid && fabs(delta.cpu_pct - 100.0) < .001);
    assert(delta.energy_valid);
    assert(sd_tel_should_collect_apps(0, prev.sampled_at_ns, 0));
    // Collect the first real delta on tick 1 so rankings warm up in one interval.
    assert(sd_tel_should_collect_apps(1, prev.sampled_at_ns + UINT64_C(2000000000), prev.sampled_at_ns));
    assert(sd_tel_should_collect_apps(2, cur.sampled_at_ns, prev.sampled_at_ns));
    assert(!sd_tel_should_collect_apps(2, prev.sampled_at_ns + UINT64_C(5000000000), prev.sampled_at_ns));
    assert(sd_tel_should_collect_apps(3, prev.sampled_at_ns + UINT64_C(5000000000), prev.sampled_at_ns));
    cur.sampled_at_ns += SD_TEL_MAX_SAMPLE_GAP_NS;
    sd_tel_process_delta(&prev, &cur, 125, 3, &delta);
    assert(!delta.cpu_valid && !delta.energy_valid);
    sd_tel_process_delta(NULL, &cur, 125, 3, &delta);
    assert(!delta.cpu_valid && !delta.energy_valid);
    char key[128];
    assert(sd_tel_app_key("/Applications/Browser.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper", key, sizeof(key)));
    assert(strcmp(key, "/Applications/Browser.app") == 0);
    assert(sd_tel_app_key("/Other/Browser.app/Contents/MacOS/Browser", key, sizeof(key)));
    assert(strcmp(key, "/Other/Browser.app") == 0);
    assert(!sd_tel_app_key("/usr/bin/python3", key, sizeof(key)) && key[0] == 0);
    assert(!sd_tel_app_key("/Applications/Browser.app/Contents/MacOS/Browser", key, 5) && key[0] == 0);

    // 7. Snapshot formatting
    snap.ram_total = 16ULL * 1024 * 1024 * 1024;
    snap.ram_used = 8ULL * 1024 * 1024 * 1024;
    snap.has_battery = 1;
    snap.battery_pct = 82.0;
    snap.battery_health_pct = 83.5;
    snap.battery_cycles = 692;
    snap.cpu_history = ring;
    snap.has_power_sample = 1;
    snap.system_watts = 34.3;
    snap.charge = (SDChargeState){.on_adapter=1, .has_flow=1, .battery_watts=92.8, .adapter_watts=140};
    snap.top_cpu[0] = (SDAppMetric){.name="Compiler", .pid=1234, .cpu_pct=150, .cpu_valid=1};
    snap.top_cpu_count = 1;
    snap.app_cpu_samples = 1;
    snap.top_energy[0] = (SDAppMetric){.name="Compiler", .pid=1234, .energy_mj_s=1500, .energy_valid=1, .energy_partial=1};
    snap.top_energy_count = 1;
    snap.app_energy_samples = 1;
    snap.app_energy_mj_s_total = 3000;
    snap.top_ram[0] = (SDAppMetric){.name="Compiler", .pid=1234, .ram_bytes=256ULL * 1024 * 1024};
    snap.top_ram_count = 1;
    char out[8192];
    int len = sd_tel_format_snapshot(&snap, out, sizeof(out));
    assert(len > 0);
    assert(strstr(out, "tiles\tCPU\t") != NULL);
    assert(strstr(out, "pillbar\tCPU\t") != NULL);
    assert(strstr(out, "kvbadge\tMemory\t") != NULL);
    assert(strstr(out, "pillbar\tBattery") != NULL);
    // What the Mac uses and what goes into the battery are two separate figures.
    assert(strstr(out, "kv\tPower\t34.3 W\nkv\tCharging\t92.8 W\nkv\tAdapter\t140 W\n") != NULL);
    assert(strstr(out, "spark\tCPU History\t10.0,25.5,50.0\tcpu\t%\t1700000000.125,1700000002.250,1700000004.500\n") != NULL);

    assert(strstr(out, "info\tTop CPU (1 core = 100%)\n") != NULL);
    assert(strstr(out, "pillbar\tCompiler\t150.0%\t100.0\tcpu\t1234\n") != NULL);
    // Same unit as the total above, so an app can be compared with the whole Mac.
    assert(strstr(out, "info\tTop CPU power (W)\n") != NULL);
    assert(strstr(out, "pillbar\tCompiler\t~1.50 W\t50.0\tgpu\t1234\n") != NULL);
    assert(strstr(out, "mJ") == NULL);
    assert(strstr(out, "info\tTop resident memory (sum of RSS)\n") != NULL);
    assert(strstr(out, "kv\tCompiler\t256 MB\t1234\n") != NULL);
    snap.top_cpu_count = snap.top_energy_count = snap.top_ram_count = 0;
    snap.app_cpu_samples = snap.app_energy_samples = 0;
    sd_tel_format_snapshot(&snap, out, sizeof(out));
    assert(strstr(out, "CPU power unavailable or warming up") != NULL);
    char tiny[30];
    size_t tiny_len = (size_t)sd_tel_format_snapshot(&snap, tiny, sizeof(tiny));
    assert(tiny_len == strlen(tiny));
    assert(tiny_len == 0 || tiny[tiny_len - 1] == '\n');

    printf("telemetry_tests: ok\n");
    return 0;
}
