# SignalDeck 0.4.0

A local macOS brightness and audio utility for Apple Silicon. Blood 0.0.23
owns device state. Both native AppKit views use the same commands and snapshots.
No driver, root, account, launch agent or telemetry.

```sh
./build.sh
./test.sh --ui
./run.sh
```

The ad-hoc signed app is in `build/SignalDeck.app`. Quit an older running
version before launching the new one. Close the window to keep the menu bar
controls. Use the gear in the popover to reopen Settings. Command-Q quits.

## Controls

- Displays — select Hardware or Software under each name. Hardware uses
  DisplayServices or a verified DDC/CI channel. After one quick retry, an unavailable
  monitor is checked automatically after 15, 30, 60 and then every 120 seconds.
  Recovery only reads brightness. A stalled DisplayPort channel may remain unavailable. Software darkens a transparent overlay down to 20% without changing
  the backlight. Arrows adjust by one percentage point.
  Refresh displays with the circular arrow. Enable +15% XDR for up to ten minutes
  on an eligible built-in screen with external power. Sleep, lock and
  unsuitable thermal or power conditions end the boost.
- Settings (Command-comma) — choose System, Light or Dark appearance,
  optionally keep the main window on top, and enable Launch at login (using
  macOS `SMAppService`). Preferences are saved locally.
  Pin Displays and Audio independently in the menu bar from their own sections
  for single-section panels. The main icon keeps both tabs. The window, menu bar
  panel and native sliders use the system Liquid Glass material on macOS 26 and later.
- Audio — choose any available output with one click and adjust its volume when writable. Playing
  apps appear by application bundle. Nested helpers share an app row.
  WebKit audio helpers are matched to a running app by an unambiguous
  media-process name. Localized or ambiguous names may remain separate.
- Moving an app below 100% can request System Audio Recording permission.
  The mixer processes samples in memory. A private CoreAudio relay per
  participating process ramps gain without restarting. Returning to 100%,
  restoring all, switching output, quitting or losing a target releases the
  relay. SignalDeck remembers requested levels by app bundle identifier in
  local preferences. A running, supported app can start at native volume until
  the next scan (every 3 seconds plus scan and relay startup time). Returning
  to 100% forgets that app. Restore app volumes clears all saved levels,
  including paused apps. Unidentified processes only have session controls.
  System output levels stay under macOS control. Up to 16 simultaneous process relays.
- Stereo output only, with no input channels, matching sample rate and
  interleaved Float32. Built-in, HDMI and DisplayPort are eligible for
  format checks. Some digital outputs have no system volume.

## Tests

`./test.sh` covers Blood, protocol, job isolation, timeouts, gain and CLI
validation. `--ui` also opens a temporary window and popover and runs a fake
relay test in a graphical login session. To exercise a real tap explicitly
after building, run `/usr/bin/python3 platform/macos/audio/live_mixer_test.py`.
It plays silence in its own afplay process, checks relay identity, restoration
and player restart. It does not evaluate audible quality or switch outputs.

## Implementation

- `app/main.blood` wires live macOS platform layers (`MacPlatform`), dispatches both views, and projects a shared snapshot. `app/controller_tests.blood` verifies end-to-end flows with stateful Fake layers.
- `core/device.blood` holds pure domain rules, `core/ports.blood` defines domain ports (`Clock`, `Runner`, `Preferences`, `MenuHost`), and `core/panel.blood` coordinates per-screen writes and audio commands.
- `modules/displays/` owns display-specific ports (`Dimmer`), XDR lifecycle, software dimming, and display snapshot projection; `modules/audio/` owns `GainStore`, CoreAudio watcher orchestration, multi-process gain reconciliation, and audio snapshot projection.
- `platform/macos/jobs.blood` isolates all macOS FFI adapters. `platform/macos/overlay/` splits native views (`panel_view.m`), preferences/gains (`preferences.m`), software dimming (`overlay.m`), and window/event lifecycle (`menu.m`).
  [Display adapter](platform/macos/displays/README.md) and
  [audio adapter](platform/macos/audio/README.md) isolate system calls.
  Numeric device IDs and process IDs are session-local. No saved mixer
  gains are silently applied to future processes.
