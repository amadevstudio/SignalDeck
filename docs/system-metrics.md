# System app rankings and follow-ups

The System section shows the leading readable app/process groups by current CPU
activity, CPU task energy rate, and resident memory. CPU is measured over the
interval between samples (one logical CPU = 100%; a multithreaded app can exceed
100%). Bars for CPU cap at 100%, while the text preserves the actual percentage.

CPU task energy uses macOS's `proc_pid_rusage(RUSAGE_INFO_V6)` native
`ri_energy_nj` cumulative counter, differenced over the actual sampling
interval and displayed in **watts** (1 mJ/s = 1 mW), the same unit as the whole
Mac's power. Apple XNU's
[Recount documentation](https://github.com/apple-oss-distributions/xnu/blob/main/doc/observability/recount.md)
describes the ARM64 CPU task energy counter in nanojoules at thread
context-switch granularity. This is measured CPU task energy, not Activity
Monitor's proprietary Energy Impact score, not total application/battery energy
(in particular GPU/display/network energy isn't included), and not system input
power. Energy bars show each readable group's share of the measured task CPU
energy rate across the sample, not the share of the whole computer's power.

Process identity includes PID and native start time; Mach CPU ticks are converted
using `mach_timebase_info`. New processes, reused PIDs, counters that go
backwards, unavailable energy, and gaps over 90 seconds never become activity
spikes. The first interval warms up; the older-kernel fallback reports CPU/RAM
without energy. A valid unchanged nonzero cumulative energy counter means no
energy change, while unsupported zero counters remain unavailable. Read
permissions, process exits, and hardware capability limit coverage; no extra
permissions, root or subprocesses are requested. Exact outer app bundle path
and UID group embedded helpers; other readable processes remain separate.
The `~` prefix marks a group with some readable members missing a valid
interval. The top resident-memory total for a group is the sum of its measured
process RSS values, which can include shared pages.

Collection is gated by the existing System module visibility/pinning and
sample interval; process rankings normally use the existing every-third-sample cadence; after
15 seconds have elapsed, the next System sample refreshes the ranks even for a
slower configured interval (up to 60 seconds).
No command line arguments, app data, network requests or persisted process
history are collected.

## Whole-system power

Power is the draw of the whole Mac in watts, read from `AppleSmartBattery`. The
controller's `SystemLoad` is used first. Without it, the draw is the battery
discharge, or the adapter input less what charges the battery. `SystemPowerIn`
alone is only the adapter input and is 0 on battery. An unmeasurable draw is
shown as a dash. Charging is a separate row: the watts going into the battery
(voltage times current). The adapter delivers about the sum of both; its own row
shows the rated power. macOS refreshes these figures roughly once a minute. Watts
are the current rate, watt-hours would be the energy used over a period, which
SignalDeck does not accumulate.

## Related monitoring modules and follow-up

- Per-app network rates: implemented in [Network traffic](network-traffic.md).
- Read-only NVMe SMART: implemented in [Disk SMART](disk-smart.md).

### Deferred

- Per-app output routing (including AirPlay): defer until requested. Preserve
  existing default-output selection and per-app volume behavior.
