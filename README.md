<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/icon-dark.png">
    <img src="docs/images/icon-light.png" width="96" alt="SignalDeck app icon">
  </picture>
</p>

<h1 align="center">SignalDeck</h1>

<p align="center">
  <strong>Control your displays, mix app audio and track AI limits from the Mac menu bar.</strong>
</p>

<p align="center">
  <a href="https://github.com/amadevstudio/SignalDeck/releases/latest"><strong>Download for Apple Silicon</strong></a> &nbsp; · &nbsp;
  <a href="#folders-for-the-menu-bar-and-dock">Folders</a> &nbsp; · &nbsp;
  <a href="#install">Install</a> &nbsp; · &nbsp;
  <a href="docs/guide.md">User guide</a> &nbsp; · &nbsp;
  <a href="docs/development.md">Build from source</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/audio-dark.png">
    <img src="docs/images/audio-light.png" width="376" alt="SignalDeck menu bar icon → Audio mixer with separate Chrome and Telegram levels and two output devices">
  </picture> &ensp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/limits-dark.png">
    <img src="docs/images/limits-light.png" width="376" alt="SignalDeck menu bar icon → AI Agents. Remaining Claude, Codex and Antigravity quotas and reset times">
  </picture>
</p>

<p align="center"><sub>macOS 15+ &nbsp; · &nbsp; Apple Silicon &nbsp; · &nbsp; MIT &nbsp; · &nbsp; Illustrated launch paths with sample data</sub></p>

Click the round SignalDeck icon in the menu bar, then choose a section on the left. Pin a section to open it directly next time.

## Folders for the menu bar and Dock

<p align="center">
  <img src="docs/images/menu-bar-ai.png" width="480" alt="AI menu bar grid → folder with two Claude instances, Hex, ChatGPT, ChatGPT Dot and Antigravity">
</p>

**Live icons** · Click the AI grid in the menu bar to see each app’s status icon. Each running instance gets its own tile, as shown by Claude A and Claude B in this illustration. Right-click a tile for the app’s commands or Option-right-click for folder actions.


<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/folder-dark.png">
    <img src="docs/images/folder-light.png" width="376" alt="Studio menu bar grid → folder with Notes, Freeform, Photos and Music">
  </picture> &ensp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/dock-dark.png">
    <img src="docs/images/dock-light.png" width="376" alt="Developer Dock icon → folder with Xcode, Terminal, Docker and Console">
  </picture>
</p>

**App icons** · Prefer the artwork you see in Finder? Choose **App icons**, then click the **Studio** grid in the menu bar.

**Dock** · Put your development tools in one slot. Click **Developer** in the Dock to launch an app or switch to one that’s already running. A dot marks each running app.

> **Source preview** · [Build from source](docs/development.md#build-from-source) to try folders before the next release. The 1.1.1 download doesn’t include them. [Permissions and limitations](docs/guide.md#folders)

## App volume and AI limits

**Audio** · Turn down a browser while keeping a call loud. Switch between speakers and headphones, or set a volume for each app. SignalDeck remembers the mix across launches. Return an app to 100% to forget its saved level.

**AI Agents** · See how much of each session or weekly allowance remains and when it resets. Track Claude Code, Codex and Antigravity in one panel, with separate rows for work and personal profiles. Cached readings are labeled while fresh data is unavailable.

## Display controls and system health

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/displays-dark.png">
    <img src="docs/images/displays-light.png" width="376" alt="SignalDeck menu bar icon → Displays. Built-in brightness, hardware brightness and software dimming on four displays">
  </picture> &ensp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/system-dark.png">
    <img src="docs/images/system-light.png" width="376" alt="SignalDeck menu bar icon → System. CPU history, performance and efficiency cores, memory pressure and swap">
  </picture>
</p>

**Displays** · Adjust each screen independently in 1% steps. Use DDC/CI to change a supported monitor’s backlight or choose software dimming. XDR boost is in beta on compatible displays.

**System** · Check CPU history, memory pressure and power use. See which apps are using the most CPU or memory. [How measurements work](docs/system-metrics.md)

## More in the menu bar

| Panel | What you can do |
| :--- | :--- |
| [Network](docs/network-traffic.md) | Compare app traffic and interface speeds. Look up your public IP, country and operator on demand. |
| [Disks](docs/disk-smart.md) | Check free space, read and write activity, and SSD health where supported. Eject external drives. |
| [Ports](docs/guide.md#ports) | Find the app listening on a TCP port and confirm the exact process before stopping it. |
| Shelf | Shake a file while dragging to reveal a temporary shelf. Collect files, then drag copies out together. |
| [Camera](docs/guide.md#camera) | Choose a camera and check your framing. Capture stops when the last preview closes. |
| Dock Preview | Hover over a Dock icon to preview its windows. |
| Quick Toggles | Switch between Auto, Light and Dark or mute a supported microphone. |

## Install

### SignalDeck 1.1.1

1. Download `SignalDeck-1.1.1-arm64.dmg` or the ZIP from [GitHub Releases](https://github.com/amadevstudio/SignalDeck/releases/tag/v1.1.1).
2. Verify the download against the release checksums and drag **SignalDeck.app** to **Applications**.
3. Because v1.1.1 is ad-hoc signed and not notarized by Apple, macOS may block the first launch. Only for a verified copy you trust, remove the download quarantine flag.

```sh
xattr -dr com.apple.quarantine /Applications/SignalDeck.app
```

Open SignalDeck and pin the panels you use most. Close the window to keep the menu bar controls. Press **⌘ ,** for Settings or **⌘ Q** to quit. Enable **Launch at login** to start in the menu bar.

## Privacy and permissions

SignalDeck runs without root access, a kernel driver or a SignalDeck account. It collects no analytics. Native Liquid Glass controls are available on macOS 26 and later.

- **AI usage** comes from installed provider clients. The local quota cache stores parsed readings and timestamps. [Provider details](docs/guide.md#ai-agents)
- **Public IP** contacts IPinfo only when you request a lookup. IPinfo sees the address used for that request.
- **Updates** are manual. Choose **Settings → Check for Updates** to check GitHub Releases.
- **Permissions** depend on the features you enable. For example, Dock previews use Accessibility and Screen Recording.

---

Built with [Blood 0.0.23](https://github.com/anomalyco/blood), AppKit and Core Audio. &nbsp; [Architecture and tests](docs/development.md) · [Design](docs/design.md) · [MIT license](LICENSE)
