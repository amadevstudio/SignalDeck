# Development

[SignalDeck](../README.md) · [Design language](design.md) · [User guide](guide.md)

Run these commands from the repository root.

## Build from Source

Requires Xcode Command Line Tools (`xcrun clang`, `actool`, `codesign`). Blood 0.0.23 is downloaded and verified automatically by `setup-toolchain.sh`.

```sh
./build.sh        # release build -> build/SignalDeck.app
./test.sh --ui    # full Blood, C, Objective-C, UI, and mock mixer tests
./run.sh          # launch build/SignalDeck.app
```

Use `./build.sh --dev` to enable diagnostic logging to `~/Library/Logs/SignalDeck/dev.log`.
Use `./scripts/release.sh` to package `.dmg`, `.zip`, and `SHA256SUMS.txt` under `build/release/`.

## Tests

Run `./test.sh --stress` for a 180-second AppKit dashboard test (1,800 deterministic updates, 360 tab selections on each surface) followed by three rounds of 100 simultaneous window and menu panel changes between Displays and Audio. The dashboard fixture disables dismissal on external clicks and focus changes. It measures the UI process with synthetic rows, excluding hardware workers and provider clients. Divide the change in CPU seconds by elapsed seconds for the fraction of a single core. Footprint, peak footprint and resident memory (RSS) are reported in MiB.

Run `./test.sh --live-quotas` to make real usage requests through installed clients for each visible profile. This opt-in diagnostic bypasses the cache and prints profile names, remaining percentages and reset times. A missing reset is shown as a dash.

`./test.sh` runs Blood unit and Fake-port integration tests, `blood check`, `blood lint`, job supervisor tests, audio/display protocol tests, and tap render tests. `--ui` additionally builds and runs the AppKit UI test suite and the fake-relay multi-app controller protocol test. To exercise a real CoreAudio tap after building, run `/usr/bin/python3 platform/macos/audio/live_mixer_test.py`.

## Architecture

- `app/main.blood` wires live macOS platform layers (`MacPlatform`), dispatches both views, and projects a shared snapshot. `app/controller_tests.blood` verifies end-to-end flows with stateful Fake layers.
- `core/device.blood` holds pure domain rules, `core/ports.blood` defines domain ports (`Clock`, `Runner`, `Preferences`, `MenuHost`), and `core/panel.blood` coordinates per-screen writes and audio commands.
- `modules/displays/` owns display-specific ports (`Dimmer`), XDR lifecycle, software dimming, and display snapshot projection; `modules/audio/` owns `GainStore`, CoreAudio watcher orchestration, multi-process gain reconciliation, and audio snapshot projection.
- `platform/macos/jobs.blood` isolates all macOS FFI adapters. `platform/macos/overlay/` splits native views (`panel_view.m`), preferences/gains (`preferences.m`), software dimming (`overlay.m`), and window/event lifecycle (`menu.m`). `platform/macos/assets/` generates the adaptive Light/Dark `AppIcon` (`Assets.car` + `AppIcon.icns`).
- Folders: `folders.m` is the stored model. The rules have no macOS calls and their own tests: `folder_rules.m` (layout, drop targets), `folder_dock_drag.m` and `folder_cmd_drag.m` (drags), `folder_live_icons.m` (when to capture icons and when originals may be hidden), `folder_process_ledger.m` (each launch and exit counted once). They reach macOS through small ports (`SD…Host` for results, `SD…Reader` and `SDIconSource` for input). `folder_running_apps.m` and `folder_drag_tap.m` wrap `NSWorkspace` and the mouse tap. `SDFoldersCoordinator` owns the folders and connects the parts, with one category file per surface: status items, icon updates, Dock helpers, popup, tile actions, manager. A new rule goes into a rule file with a test, not into the coordinator.
- [Display adapter](../platform/macos/displays/README.md) and [audio adapter](../platform/macos/audio/README.md) isolate system calls. Numeric device IDs and process IDs are session-local.

## Measurement updates

Network and Disks signal completion to the main event loop. Settings → Refresh interval controls recurring measurements (0.5–60 seconds). SMART reads run at most once per 30 seconds during continuous visibility. Run `./test.sh --live-updates` on a Mac with a readable NVMe SMART device and process counters to exercise cold start, rapid reopen, two one-minute intervals and both AppKit surfaces.

See [Design language](design.md) for shared layout, motion and accessibility rules, and the docs for [System metrics](system-metrics.md), [Disk SMART](disk-smart.md), and [Network traffic](network-traffic.md).
