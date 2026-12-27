# SignalDeck 1.0.1

A lightweight, native macOS brightness and per-app audio mixer utility for Apple Silicon.
Written in [Blood 0.0.23](https://github.com/anomalyco/blood) with native AppKit, CoreAudio, and DDC/CI adapters.
No kernel driver, root access, account, background launch agent, or telemetry.

## Requirements

- Apple Silicon Mac (arm64)
- macOS 15.0 or later (native Liquid Glass controls and adaptive Light/Dark icon on macOS 26+)

## Install (Prebuilt Release)

1. Download `SignalDeck-1.0.1-arm64.dmg` (or `.zip`) from the [Releases](https://github.com/amadevstudio/SignalDeck/releases) page.
2. Drag `SignalDeck.app` to `/Applications`.
3. Because v1.0.1 is ad-hoc signed (not Apple Developer ID notarized), clear the download quarantine attribute on first install:

```sh
xattr -dr com.apple.quarantine /Applications/SignalDeck.app
```

## Build from Source

Requires Xcode Command Line Tools (`xcrun clang`, `actool`, `codesign`). Blood 0.0.23 is downloaded and verified automatically by `setup-toolchain.sh`.

```sh
./build.sh        # release build -> build/SignalDeck.app
./test.sh --ui    # full Blood, C, Objective-C, UI, and mock mixer tests
./run.sh          # launch build/SignalDeck.app
```

Use `./build.sh --dev` to enable diagnostic logging to `~/Library/Logs/SignalDeck/dev.log`.
Use `./scripts/release.sh` to package `.dmg`, `.zip`, and `SHA256SUMS.txt` under `build/release/`.

Close the main window to keep only the menu bar controls. Use the gear icon in the menu bar panel or Command-comma to reopen Settings. Command-Q quits.

## Controls

- **Displays** - control built-in MacBook displays (`DisplayServices`, 0-100%) and external monitors (verified DDC/CI hardware channel, 1-100%, or transparent software dimming fallback down to 20% without changing backlight or gamma). After one quick retry, unavailable external DDC displays recover automatically with bounded backoff (15s, 30s, 60s, 120s). On capable displays XDR (Beta) requests extended dynamic range until stopped, disconnected or asleep. It does not change the gamma table or guarantee a particular brightness increase.
- **Audio & App Mixer** - switch output devices with one click, adjust system volume when writable, and control per-app volumes using private in-memory CoreAudio process taps (up to 16 simultaneous process relays). Nested helpers and multi-process apps are grouped by application bundle and automatically reconciled when an app spawns a new audio process. Saved levels persist locally by bundle identifier; returning an app to 100% forgets it, and "Restore app volumes" clears all saved gains.
- **Settings (Command-comma)** - choose System, Light, or Dark appearance, keep the main window on top, toggle the main menu bar icon, and enable Launch at login via macOS `SMAppService`. Displays and Audio can also be pinned independently in the menu bar from their own sections.

Login starts in the menu bar. System follows macOS by default. Choosing Light or Dark also changes macOS through System Events and may request Automation access. Quick Toggles controls mute on the default input if supported.
Enable Shelf to reveal a drop target by hovering over the tray icon or shaking a file during drag. Camera starts only with permission and a visible preview. AI Agents lists local Claude and Codex directories and supports named profiles with optional folder or app paths. No credentials or conversations are imported.

## Tests

Run `./test.sh --stress` for three rounds of 100 simultaneous window and menu panel tab changes. The test uses AppKit with fixed device rows and reports the process footprint, peak, RSS and cumulative CPU time.

`./test.sh` runs Blood unit and Fake-port integration tests, `blood check`, `blood lint`, job supervisor tests, audio/display protocol tests, and tap render tests. `--ui` additionally builds and runs the AppKit UI test suite and the fake-relay multi-app controller protocol test. To exercise a real CoreAudio tap after building, run `/usr/bin/python3 platform/macos/audio/live_mixer_test.py`.

## Architecture

- `app/main.blood` wires live macOS platform layers (`MacPlatform`), dispatches both views, and projects a shared snapshot. `app/controller_tests.blood` verifies end-to-end flows with stateful Fake layers.
- `core/device.blood` holds pure domain rules, `core/ports.blood` defines domain ports (`Clock`, `Runner`, `Preferences`, `MenuHost`), and `core/panel.blood` coordinates per-screen writes and audio commands.
- `modules/displays/` owns display-specific ports (`Dimmer`), XDR lifecycle, software dimming, and display snapshot projection; `modules/audio/` owns `GainStore`, CoreAudio watcher orchestration, multi-process gain reconciliation, and audio snapshot projection.
- `platform/macos/jobs.blood` isolates all macOS FFI adapters. `platform/macos/overlay/` splits native views (`panel_view.m`), preferences/gains (`preferences.m`), software dimming (`overlay.m`), and window/event lifecycle (`menu.m`). `platform/macos/assets/` generates the adaptive Light/Dark `AppIcon` (`Assets.car` + `AppIcon.icns`).
- [Display adapter](platform/macos/displays/README.md) and [audio adapter](platform/macos/audio/README.md) isolate system calls. Numeric device IDs and process IDs are session-local.

## License

MIT - see [LICENSE](LICENSE).
