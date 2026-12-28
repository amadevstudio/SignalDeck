# System app rankings and follow-ups

The System section shows the leading readable app/process groups by current CPU
activity, CPU task energy rate, and resident memory. CPU is measured over the
interval between samples (one logical CPU = 100%; a multithreaded app can exceed
100%). Bars for CPU cap at 100%, while the text preserves the actual percentage.

CPU task energy uses macOS's `proc_pid_rusage(RUSAGE_INFO_V6)` native
`ri_energy_nj` cumulative counter, differenced over the actual sampling
interval and displayed as **mJ/s**. Apple XNU's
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

## Follow-up roadmap (not implemented)

- Per-app network rate: investigate bounded read-only `nettop -P -n -L 1 -J bytes_in,bytes_out`
  or a suitable native source, use time-delta counters with stable process
  identity, and define VPN accounting without silently double-counting tunnels.
  Keep interface totals independent and disclose permissions/attribution limits.
- Full SSD SMART: isolate optional, read-only native NVMe SMART using the SDK
  NVMeSMARTLibExternal API where available; expose verified temperature,
  health/percentage used and cumulative host bytes read/written, with explicit unsupported
  states. Keep external controllers and sleep/wake/error cases separate, no root
  or destructive commands.
- Per-app output routing (including AirPlay): defer until requested. Preserve
  existing default-output selection and per-app volume behavior.
