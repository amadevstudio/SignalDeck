# Network process / app rates

Network shows separate **non-tunnel interface counters** and **process / app traffic**.
Interface totals use Darwin NET_RT_IFLIST2 64-bit counters and retain the existing selection (ignore loopback, utun, ipsec, ppp).
Process rates are reported by macOS nettop for currently visible TCP/UDP sources,
including loopback. VPN and proxy helpers may report the same payload at a different
layer; the two rankings and interface totals are not additive. No app-to-VPN
interface attribution or perfect lifetime/session traffic is claimed. Short-lived
or reset sources may disappear between samples; these intervals are skipped.
Rates are binary multiples of bytes per second (KB/s = 1024 B/s).

The native adapter launches only the built-in absolute path, from a detached
worker, using fixed arguments `/usr/bin/nettop -P -n -L 1 -J bytes_in,bytes_out`
via posix_spawn. No shell, DNS, endpoint queries, packet inspection, root,
network-filter permissions, or persistent logs. It discards stderr and uses only
CSV PID and byte counts (never connection details or command-line arguments).
The process label may contain commas; the numeric suffix and two rightmost
columns are validated. One CSV schema/header, bounded to 1024 rows / 256 KiB,
with malformed rows excluded, duplicate readable PIDs rejected, and two
consecutive samples required. Process metadata is read using libproc;
only PID + native start timestamp + UID verified at both samples contribute.
A current process that started after capture began is not attributed an old row.
Where both samples reliably identify the same outer app bundle path and UID,
helpers are grouped; otherwise individual process/PID rows stay separate.
Unknown, re-used, reset, new, exited, or ambiguous process identities do not
fabricate traffic. App paths remain transient internal keys; only sanitized names,
rates, sample age, and matched process counts reach the UI.

The first worker takes two snapshots separated by 500 ms. Later samples use
the configured interval. Completion wakes the event loop and publishes the
ranking without taking another sample or altering interface baselines.
Actual sample midpoint timestamps determine elapsed rate (50 ms to 90 s;
60 s configured interval supported). One completed pair provides a measurement. No valid intervals means
warming/unavailable, not a fictional zero ranking. Bars are relative to the
largest measured download/upload rate in each ranking; the number is B/s.
Failure invalidates history, and stale measurements (>90 s) are not shown.
Each child has a 2-second capture deadline, nonblocking pipe, hard kill only
of that owned PID, and off-UI-thread reap. No background timer or recurring
hidden sampling. Hiding/disabling the Network panel or sleep (including a
batched sleep/wake event) cancels/invalidate generations and clears cached rows,
and reopening warms a fresh sample. Normal deactivation is nonblocking;
only app exit waits up to 2 seconds for cleanup. If a kernel-stalled child
cannot immediately exit, the single worker stays blocked on reap without
spinning or starting additional children.

Pure parser, delta, bounds and app-key tests in native stage2; lifecycle
test via fake NetworkProvider in Blood. Real per-process rates depend on
macOS's nettop visibility and permissions, not every flow is observable.
