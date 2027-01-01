# SignalDeck guide

[Overview](../README.md) · [Development](development.md)

Close the main window to keep only the menu bar controls. Press Command-comma to reopen Settings. Command-Q quits.

## Displays

Control built-in MacBook displays (`DisplayServices`, 0–100%) and external monitors (verified DDC/CI hardware channel, 1–100%, or transparent software dimming fallback down to 20% without changing backlight or gamma). After one quick retry, unavailable external DDC displays recover automatically with bounded backoff (15s, 30s, 60s, 120s). On capable displays XDR (Beta) requests extended dynamic range and adjusts the selected display transfer table. The helper restores the original table during ordinary stop, screen sleep or disconnect handling. A forced quit may prevent restoration. Check physical brightness on the actual display. XDR does not guarantee a particular brightness increase.

## Audio & App Mixer

Switch output devices with one click, adjust system volume when writable, and control per-app volumes using private in-memory CoreAudio process taps (up to 16 simultaneous process relays). Nested helpers and multi-process apps are grouped by application bundle and automatically reconciled when an app spawns a new audio process. Saved levels persist locally by bundle identifier. Returning an app to 100% forgets it, and "Restore app volumes" clears all saved gains.

## Network

Network shows local interface statistics. Choose **Check public IP via IPinfo** to look up the country and network operator of your public connection. Only this button contacts ipinfo.io, which sees your public IP. Route shows the system default interface. Public IP shows the egress address and, when available, the interface used for this request. A split tunnel or proxy can give different results for other destinations. A temporary failure triggers at most one retry. A new check clears the old result immediately. Results stay in memory for up to five minutes.

## Ports

Ports groups TCP listeners by enclosing app bundle or by process name and project for command-line tools. Expand System or Hidden to inspect those groups. For multiple processes, choose the PID and ports before confirming Stop.

## Settings (Command-comma)

Keep the main window on top, toggle the main menu bar icon, hide from Dock, configure the telemetry refresh interval, manage modules and permissions, check for updates, and enable Launch at login via macOS `SMAppService`. Login starts in the menu bar. With autostart enabled, a cold launch in the first two minutes of a console session also starts there. Reopen SignalDeck to show the window. Use the pin in a section header to give that section its own menu bar button.

## Quick Toggles and Shelf

Quick Toggles switches the macOS appearance (`Auto / Light / Dark`) via private `SkyLight` symbols (falling back to `System Events`, which may request Automation access) and controls mute on the default input if supported.
Enable Shelf to reveal a copy-only drop target by hovering over the tray icon or shaking a file during drag.

## Camera

Choose Automatic or a named camera above the preview. The selection applies to the window and tray, survives restarts and leaves the macOS default untouched. If the chosen camera is disconnected or cannot start, the preview uses the macOS default or any other available camera and switches back when the chosen one returns. Leaving the last visible preview releases the session. No microphone or recording output is configured.

## Folders

Open **Folders…** from SignalDeck’s status menu. Choose **+ Menu Bar Folder** or **+ Dock Folder** and give the folder a name.

### Dock folders

Click the folder in the Dock and use **+** to add apps or files. Click a tile to open it. Dots identify running apps.

### Menu bar folders

Choose **App icons** for the usual application artwork or **Live icons** for the symbols shown in the menu bar. On supported macOS 27 systems, enable **Hide originals** to hide the original status items of grouped apps. Hiding uses the private MenuBarClientCore framework and may stop working after a macOS update. Disable hiding or quit SignalDeck to restore the originals.

Right-click or Control-click a tile for the service’s commands. Option-right-click opens folder actions. SignalDeck keeps menus in memory per running process. If a service exposes its commands only while its menu is open, its original menu may flash on first use after either app restarts. Choosing a command can briefly reopen the source menu if the service discarded it. Cached labels can become stale. SignalDeck checks the process and command path before sending a selection.

Accessibility is used for item identification and menu actions. With Screen Recording permission, SignalDeck samples verified status item rectangles. Tiles and the first four preview slots share the last available images in memory. Hidden items can show an older image until visible again. Without an image the app icon is used.

While **Hide originals** is on, macOS keeps only apps that live in `/Applications` in the menu bar. An app from another place, such as `~/Applications`, disappears too, and **Folders** names it. Move it to `/Applications`, or turn on **Native mode**, which switches off only the chosen icons.

## Checking for SignalDeck releases

Settings → Check for Updates makes one HTTPS HEAD request to the project's GitHub Releases latest link. SignalDeck compares the published numeric tag with the installed app version. If a newer version is available, View Release opens the validated project release page in your browser. The check is manual and uses no account tokens, automatic downloads or background schedule.

## AI Agents

Add a named profile for a local Claude or Codex configuration to track its limits independently. SignalDeck does not import conversations or credentials.

AI Agents runs up to three quota queue operations concurrently while sharing one in-flight request per profile between panels. Claude profiles execute sequentially (one runtime at a time), Antigravity executes exclusively on the queue, and lighter reads such as Codex may overlap. Parsed quota windows are cached under `~/Library/Caches/SignalDeck/Usage` for five minutes. A failed refresh retries after 30 seconds while visible (five minutes for Claude) and marks previous values Cached. Reset windows expire individually. Values older than 24 hours are never displayed. No raw CLI output, login tokens or conversation history are saved by the cache. A profile identifies a local client configuration. After changing accounts inside a configuration use Refresh to replace its cached values.

### Claude Code status line

Claude profiles query the installed Claude Code client using its experimental SDK control request `get_usage` with `skip_behaviors: true`, without sending a user message, enabling tools/MCP, or creating a persistent session. The default macOS profile leaves `CLAUDE_CONFIG_DIR` unset. Named profiles set it explicitly. No account credentials are read by SignalDeck. The optional status line is an additional source of quota updates, with the newest valid sample preferred. A partial status line updates its own limit without extending the other limit’s lifetime. Binary property lists preserve subsecond timestamps and older XML caches are still readable. Both panels and aliases of one Claude configuration share an in-flight request. After installing SignalDeck in /Applications, run the following to enable that optional source.

```sh
python3 scripts/claude-statusline.py ~/.claude ~/.claude-work
```

The installer wraps the existing command and preserves its standard input, output and exit status. Repeating the command is safe. Use the same command with `--remove` to unwrap it. If the helper is missing, the original renderer still receives the input. Use regular JSON settings files. The installer reports validation errors and leaves unsupported settings unchanged.

The local filter forwards the original input and writes only parsed quota windows and their sample time. A macOS notification invalidates both panels. Claude Code can supply [rate_limits](https://code.claude.com/docs/en/statusline) after a response independently of the SDK probe. Samples older than five minutes are marked Cached. Windows expire at reset or after 24 hours. Profiles sharing one configuration directory use the same sample.
