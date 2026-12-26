# SignalDeck display adapter (macOS)

A native CLI boundary only; the user-facing module and state belong in Blood.
No daemon, root helper, driver, runtime download, shell injection, or global installation.

```sh
./build.sh                 # local sd-displays binary
./test.sh                  # protocol, parser, timeout, invalid arguments, read-only smoke
./sd-displays list         # no real brightness changes
./sd-displays set ID 50    # explicit user request only
```

`build.sh /path/to/sd-displays` optionally chooses another output location.
Do not use the generated binaries as source-controlled artifacts.

## Contract

- `list`: tab-separated UTF-8 records: `display-id\tname\tbrightnessPercent\tcanSet`.
  Brightness is an integer 0–100; `-1\t0` means unconfirmed/unavailable.
  Names have control characters removed. Connected inactive/asleep displays
  remain listed. Zero records is possible without a WindowServer session.
- `set <id> <0..100>`: current CoreGraphics numeric display ID, integer level.
  Exit 0 = success, nonzero = explicit failure (2 = invalid syntax, 124 = timeout).
  After timeout or a DDC write without matching readback, refresh; do not blindly
  retry. Never persist numeric IDs across sessions or hotplug events.
- All hardware-facing calls run in disposable workers. Enumeration ≤1 s,
  individual read ≤1.4 s, list ≤4 s overall, change ≤2.4 s (plus process-start
  overhead). The supervisor captures child output in private temporary files,
  never blocks waiting for a killed child, and does not lose other list records
  when a brightness read fails. Per-hardware DDC locks prevent our own workers
  from issuing concurrent requests to the same monitor. A driver blocked in
  uninterruptible kernel I/O may retain its lock until it actually exits.
- Call this CLI asynchronously from UI; do not refresh it in a tight loop.
  This isolates application/UI blocking; it cannot guarantee the OS-level
  display driver or firmware never wedges. Other display tools are not
  automatically coordinated.

## Explicit XDR and software-mode discovery

- `list-native` has the same 4-column contract as `list` but never opens an
  external DDC bus. At startup, wake and screen changes the app follows enumeration with
  independent `_probe ID` jobs for active screens without native brightness.
  When a unique cached AppleCLCD2 identity is available, the adapter scopes
  IOAV enumeration to that port and still verifies the live EDID. A failed
  brightness read schedules bounded retries without replaying writes.
- `_drag ID PERCENT` is internal. It verifies the target and current VCP range,
  then sends the same absolute Set VCP twice, 60 ms apart. Success means
  transport only. The Blood scheduler performs the final read. Standalone
  `set` retains synchronous confirmation.
- `xdr-list`: read-only 4-column TSV: display ID, potential EDR headroom,
  current EDR headroom, eligible (1 only for visible built-in EDR >1.05).
- `xdr-run <id> <1..25> <parent-pid>`: experimental opt-in foreground
  process. Only direct caller allowed; parent death/reparenting, SIGTERM,
  AC disconnect, low-power mode, serious thermal state, sleep, lock or
  display topology change, or 10-minute maximum causes exit and overlay
  removal. Writes `ready` to stdout after nonzero live EDR headroom and
  successful boosted frame submission. Parent must terminate exact child
  and implement a short startup timeout. No gamma table changes, no
  persistent state, no system brightness changes, no root privileges.
- Uses public CAMetalLayer EDR content and compositor multiply filter, a
  static tiny RGBA16Float texture with a ≤1.25 gain, clamped to 90% of
  current extra headroom. It requests EDR hardware output but is not a
  validated luminance meter; image quality and actual brightness gain
  remain unverified. Higher power/heat may reduce headroom; no bypass of
  macOS limits. Does not globally alter display preset or SDR brightness.
- GUI-session read-only smoke: ZQE-CBA and Display each report potential
  and current headroom 1.000, neither eligible. The internal panel is
  absent from NSScreen (inactive). No XDR boost was launched or tested
  on the actual user's screens.

Reference: [Apple EDR headroom](https://developer.apple.com/documentation/metal/determining-support-for-edr-values),
[Apple Metal tone mapping](https://developer.apple.com/documentation/metal/performing-your-own-tone-mapping),
and [xdr-boost (MIT) technique description](https://github.com/levelsio/xdr-boost).
Implemented independently; no upstream code copied.

## Drivers and limitations

1. CoreGraphics and AppKit enumerate displays and obtain localized names.
2. Runtime-resolved private DisplayServices brightness SPI for Apple displays.
3. Apple Silicon: IOAVService I2C via a uniquely identified external
   DCPAVServiceProxy, using EDID manufacturer/product/serial match (never
   registry enumeration order). DDC/CI luminance feature 0x10 only,
   validated checksums/maximum/current values, scale 0–100 to the
   reported 16-bit range; write followed by matching readback.
4. Unknown/duplicate EDID, DDC errors, unconfirmed read, unavailable SPI,
   sleeping display or process timeout: real monitor is listed but controls
   disabled. No fake gamma dimming, device power commands, or EDID mutation.

The private Apple APIs can change and not all ports, docks, panels or cable
combinations expose DDC/CI. A command supporting write-only DDC without
verified readable brightness is intentionally omitted: guessing a maximum or
target can change the wrong value/device. On Intel, DDC fallback is not
implemented. Existing brightness utilities might contend for the same bus.

## Hardware check

After reconnection, ZQE-CBA and Display both reported a VCP maximum of 100.
A single Set VCP was acknowledged but ignored by ZQE-CBA. Two equal writes
passed 50 → 49 → 50 and 50 → 51 → 50. Display passed 70 → 71 → 70.
The main window drag and keyboard test read back 77 → 75 → 77 on ZQE-CBA
with Display unchanged at 82. The internal panel was inactive.

## References

The implementation is original code based on standard DDC/CI packet fields,
with Apple-specific ABI facts cross-checked against:

- [VESA DDC/CI 1.1 specification, §4.3](https://glenwing.github.io/docs/VESA-DDCCI-1.1.pdf#page=19)
- [m1ddc, MIT, Apple I2C checksum/read address observations](https://github.com/waydabber/m1ddc/blob/main/sources/i2c.m)
- [IOAVService EDID API](https://notes.alinpanaitiu.com/Decoding-monitor-EDID-on-macOS/)
- [DisplayServices function signatures](https://github.com/nriley/brightness/blob/master/brightness.c)
