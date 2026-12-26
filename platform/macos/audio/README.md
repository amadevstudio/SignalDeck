# macOS audio adapter

Native CoreAudio helper, no driver, root, network, or audio recording in the production adapter. `build.sh [output_dir]` builds `sd-audio`; default `.build/`. `test.sh` tests input validation and pure gain calculations without device mutations. `test.sh --live` additionally checks device and client enumeration (read-only, needs access to the macOS session).

Protocol (tab-separated UTF-8, no headers):

- `list`: `id`, `name`, `volumePercent` (0..100 or -1), `canSet` (0/1), `default` (0/1).
- `set <id> <0..100>`: set an output's volume using virtual main, master, or all writable per-channel controls; preserves relative channel levels in fallback. Does not toggle mute. External HDMI/digital outputs often do not support volume.
- `select <id>`: change default output, not the separate default system alert destination. No device selection at startup.
- `apps`: `pid`, `name`, `volumePercent` (currently -1), `activeOutput` (0/1). This is only HAL process enumeration, not per-app gain control. Nested helpers are grouped by their outer application bundle.

IDs are transient CoreAudio object IDs: refresh before applying controls, do not persist them. Nonzero exit means failure (2 = bad arguments; 124 = timeout). The process terminates at 5 seconds even if CoreAudio stalls. If a timeout occurred during a write, refresh the current state; do not assume the write was rolled back. Tab/newline characters in display names are sanitized. CoreAudio and AppKit only, minimum macOS 14.2.

No capture permissions needed for output volume or enumeration. A sandbox that cannot reach the user's CoreAudio session will receive an error instead of invented devices.

## Process relays

`apps <owner-pid>` adds a fifth status column. Each row represents an
application, addressed by the lowest participating PID. A standalone tool
uses its own PID. A WebKit media XPC outside the app bundle is resolved
against the running application list. Names must match exactly including
the media suffix. App icons use the same resolver.

`app-set <owner-pid> <member-pid> <0..100>` enumerates current members again
and fans out to the process controller. `mixer-set` is the lower-level
per-process command. Both the controller and tap helper reject SignalDeck
and its executables. Per-PID locks and process start times guard against
duplicate relays and PID reuse in a live worker.

`mixer-gain` and `mixer-status` take owner and target PIDs. A gain of 100
means native output, 0..99 is an acknowledged relay gain, and -1 indicates
pending or unavailable. `mixer-stop <owner-pid>` releases all relays.
The controller uses a private, same-user Unix socket and up to 16 workers.
A worker stops on process exit, route change, parent loss, callback failure
or command EOF. Input and output must use compatible interleaved stereo
Float32. See `hal.h` for the shared layout policy.

The relay uses Apple's [Core Audio taps](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps).
It activates only on intentional attenuation. The real-time callback
uses atomic gain targets and a 10 ms full-scale ramp without file writes.
`test-tap.sh` exercises sample processing. `mixer_test.py` uses fake workers.
`live_mixer_test.py` uses a real silent player and the signed local build.
