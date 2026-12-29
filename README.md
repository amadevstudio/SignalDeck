# SignalDeck 1.1.1

A lightweight, native macOS utility for Apple Silicon covering displays & XDR, per-app audio mixing, system telemetry, network/IPinfo, disk SMART health, TCP ports, AI agent limits, camera preview, shelf, and Dock previews.
Written in [Blood 0.0.23](https://github.com/anomalyco/blood) with native AppKit, CoreAudio, and DDC/CI adapters.
No kernel driver, root access, account, background launch agent, or telemetry.

## Requirements

- Apple Silicon Mac (arm64)
- macOS 15.0 or later (native Liquid Glass controls and adaptive Light/Dark icon on macOS 26+)

## Install (Prebuilt Release)

1. Download `SignalDeck-1.1.1-arm64.dmg` (or `.zip`) from the [Releases](https://github.com/amadevstudio/SignalDeck/releases) page.
2. Drag `SignalDeck.app` to `/Applications`.
3. Because v1.1.1 is ad-hoc signed (not Apple Developer ID notarized), clear the download quarantine attribute on first install:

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

- **Displays** - control built-in MacBook displays (`DisplayServices`, 0-100%) and external monitors (verified DDC/CI hardware channel, 1-100%, or transparent software dimming fallback down to 20% without changing backlight or gamma). After one quick retry, unavailable external DDC displays recover automatically with bounded backoff (15s, 30s, 60s, 120s). On capable displays XDR (Beta) requests extended dynamic range and adjusts the selected display transfer table. The helper restores the original table during ordinary stop, screen sleep or disconnect handling. Forced process termination may prevent restoration; physical brightness and compositor behavior require validation on real hardware. XDR does not guarantee a particular brightness increase.
- **Audio & App Mixer** - switch output devices with one click, adjust system volume when writable, and control per-app volumes using private in-memory CoreAudio process taps (up to 16 simultaneous process relays). Nested helpers and multi-process apps are grouped by application bundle and automatically reconciled when an app spawns a new audio process. Saved levels persist locally by bundle identifier; returning an app to 100% forgets it, and "Restore app volumes" clears all saved gains.
- **Network** shows local interface statistics. Choose **Check public IP via IPinfo** to look up the country and network operator of your public connection. Only this button contacts ipinfo.io, which sees your public IP. Route shows the system default interface. Public IP shows the egress address and, when available, the interface used for this request. A split tunnel or proxy can give different results for other destinations. A temporary failure triggers at most one retry. A new check clears the old result immediately. Results stay in memory for up to five minutes.
- **Ports** groups TCP listeners by enclosing app bundle or by process name and project for command-line tools. Expand System or Hidden to inspect those groups. For multiple processes, choose the PID and ports before confirming Stop.
- **Settings (Command-comma)** - keep the main window on top, toggle the main menu bar icon, hide from Dock, configure the telemetry refresh interval, manage modules and permissions, check for updates, and enable Launch at login via macOS `SMAppService`. Login starts in the menu bar. With autostart enabled, a cold launch in the first two minutes of a console session also starts there. Reopen SignalDeck to show the window. Displays and Audio can also be pinned independently in the menu bar from their own sections.

Login starts in the menu bar. Quick Toggles switches the macOS appearance (`Auto / Light / Dark`) via private `SkyLight` symbols (falling back to `System Events`, which may request Automation access) and controls mute on the default input if supported.
Enable Shelf to reveal a copy-only drop target by hovering over the tray icon or shaking a file during drag. Camera starts only with permission and a visible preview. AI Agents lists local Claude and Codex directories and supports named profiles with optional folder or app paths. No credentials or conversations are imported.

### Menu bar folders

Open **Folders…** from SignalDeck’s status menu. Enable **Hide originals left of │** for the menu bar folders you want to group. Hold Command and drag their original status items to the left of the divider. Keep other items on the right, including the folder buttons. Click the divider to collapse the section. If a new app lands among the grouped items, move it to the right before collapsing again. Disable hiding for all folders to remove the divider.

Right-click or Control-click a tile for the service’s commands. Option-right-click opens folder actions. Some apps populate their commands only while their native menu is open, so the originals or source menu can briefly appear. Changing or unavailable commands can require reopening the menu.

Accessibility is used for item identification and menu actions. With Screen Recording permission, SignalDeck samples verified status item rectangles. Tiles and the first four preview slots share the last available images in memory. Hidden items can show an older image until visible again. Without an image the app icon is used.

## Tests

Run `./test.sh --stress` for a 180-second AppKit dashboard test (1,800 deterministic updates, 360 tab selections on each surface) followed by three rounds of 100 simultaneous window and menu panel changes between Displays and Audio. The dashboard fixture disables dismissal on external clicks and focus changes. It measures the UI process with synthetic rows, excluding hardware workers and provider clients. Divide the change in CPU seconds by elapsed seconds for the fraction of a single core. Footprint, peak footprint and resident memory (RSS) are reported in MiB.

Run `./test.sh --live-quotas` to make real usage requests through installed clients for each visible profile. This opt-in diagnostic bypasses the cache and prints profile names, remaining percentages and reset times. A missing reset is shown as a dash.

`./test.sh` runs Blood unit and Fake-port integration tests, `blood check`, `blood lint`, job supervisor tests, audio/display protocol tests, and tap render tests. `--ui` additionally builds and runs the AppKit UI test suite and the fake-relay multi-app controller protocol test. To exercise a real CoreAudio tap after building, run `/usr/bin/python3 platform/macos/audio/live_mixer_test.py`.

## Architecture

- `app/main.blood` wires live macOS platform layers (`MacPlatform`), dispatches both views, and projects a shared snapshot. `app/controller_tests.blood` verifies end-to-end flows with stateful Fake layers.
- `core/device.blood` holds pure domain rules, `core/ports.blood` defines domain ports (`Clock`, `Runner`, `Preferences`, `MenuHost`), and `core/panel.blood` coordinates per-screen writes and audio commands.
- `modules/displays/` owns display-specific ports (`Dimmer`), XDR lifecycle, software dimming, and display snapshot projection; `modules/audio/` owns `GainStore`, CoreAudio watcher orchestration, multi-process gain reconciliation, and audio snapshot projection.
- `platform/macos/jobs.blood` isolates all macOS FFI adapters. `platform/macos/overlay/` splits native views (`panel_view.m`), preferences/gains (`preferences.m`), software dimming (`overlay.m`), and window/event lifecycle (`menu.m`). `platform/macos/assets/` generates the adaptive Light/Dark `AppIcon` (`Assets.car` + `AppIcon.icns`).
- [Display adapter](platform/macos/displays/README.md) and [audio adapter](platform/macos/audio/README.md) isolate system calls. Numeric device IDs and process IDs are session-local.

## License

MIT - see [LICENSE](LICENSE).


### Checking for SignalDeck releases

Settings → Check for Updates makes one HTTPS HEAD request to the project's GitHub Releases latest link. SignalDeck compares the published numeric tag with the installed app version. If a newer version is available, View Release opens the validated project release page in your browser. The check is manual and uses no account tokens, automatic downloads or background schedule.

### Background updates

Network and Disks signal completion to the main event loop. Settings → Refresh interval controls recurring measurements (0.5–60 seconds). SMART reads run at most once per 30 seconds during continuous visibility. Run `./test.sh --live-updates` on a Mac with a readable NVMe SMART device and process counters to exercise cold start, rapid reopen, two one-minute intervals and both AppKit surfaces.

AI Agents runs up to three quota queue operations concurrently while sharing one in-flight request per profile between panels. Claude profiles execute sequentially (one runtime at a time), Antigravity executes exclusively on the queue, and lighter reads such as Codex may overlap. Parsed quota windows are cached under `~/Library/Caches/SignalDeck/Usage` for five minutes. A failed refresh retries after 30 seconds while visible (five minutes for Claude) and marks previous values Cached. Reset windows expire individually. Values older than 24 hours are never displayed. No raw CLI output, login tokens or conversation history are saved by the cache. A profile identifies a local client configuration. After changing accounts inside a configuration use Refresh to replace its cached values.

See [Design language](docs/design.md) for shared layout, motion and accessibility rules, and the docs for [System metrics](docs/system-metrics.md), [Disk SMART](docs/disk-smart.md), and [Network traffic](docs/network-traffic.md).

### Claude Code status line

Claude profiles query the installed Claude Code client using its experimental SDK control request `get_usage` with `skip_behaviors: true`, without sending a user message, enabling tools/MCP, or creating a persistent session. The default macOS profile leaves `CLAUDE_CONFIG_DIR` unset; named profiles set it explicitly. No account credentials are read by SignalDeck. The optional status line is an additional source of quota updates, with the newest valid sample preferred. A partial status line updates its own limit without extending the other limit’s lifetime. Binary property lists preserve subsecond timestamps and older XML caches are still readable. Both panels and aliases of one Claude configuration share an in-flight request. After installing SignalDeck in /Applications, run the following to enable that optional source.

```sh
python3 scripts/claude-statusline.py ~/.claude ~/.claude-work
```

The installer wraps the existing command and preserves its standard input, output and exit status. Repeating the command is safe. Use the same command with `--remove` to unwrap it. If the helper is missing, the original renderer still receives the input. Use regular JSON settings files. The installer skips no validation errors and leaves unsupported settings unchanged.

The local filter forwards the original input and writes only parsed quota windows and their sample time. A macOS notification invalidates both panels. Claude Code can supply [rate_limits](https://code.claude.com/docs/en/statusline) after a response independently of the SDK probe. Samples older than five minutes are marked Cached. Windows expire at reset or after 24 hours. Profiles sharing one configuration directory use the same sample.

### Camera

Choose Automatic or a named camera above the preview. The selection applies to the window and tray, survives restarts and leaves the macOS default untouched. Disconnecting an explicitly chosen camera pauses the preview until it returns or another camera is chosen. Leaving the last visible preview releases the session. No microphone or recording output is configured.
