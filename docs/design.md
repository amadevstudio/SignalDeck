# SignalDeck design language

SignalDeck is a native macOS utility. A glance should answer three questions.
What is selected? What is the current value? What can I do here?

## Surfaces and navigation

- Use the system appearance, accent, semantic labels and menu material. Keep glass on the navigation rail. Never stack multiple glass layers under text.
- The tray has a continuous 13 pt corner, one physical pixel of separator color, and the window server shadow. No arrow. The main window uses a native sidebar. A pinned section opens directly without the rail.
- Status icons use left click to show their panel and right click (or Control-click) for the native Settings / Quit menu, temporarily attached to the clicked `NSStatusItem` so the system anchors it to that icon. The compact rail contains modules only; Settings remains accessible in the main window and via Command-comma.
- Both surfaces use the same row builders and selected values. Keep global preferences in Settings and controls for a device in its row.

## Layout

- Group related values on a neutral card with 12 pt corners and 10 pt insets. Keep symbol, title and actions in a fixed header.
- Use system type. Titles are 13 pt semibold. Quota values use 12 pt semibold tabular digits, secondary dates use 11 pt. Reserve space for 100% before truncating a label. Put reset time on a separate line.
- Preserve the system keyboard focus ring. Give icon actions and progress indicators accessible names. Match the reading order to the visual order.

## Feedback

- Prefer native control animations. Heading, content and rail selection use 120, 140 and 160 ms respectively. Respect Reduce Motion.
- Replace only the refresh affordance with a small spinner during work. Use an hourglass for Reduce Motion. Keep the last reading and scroll position stable. Show a short loading label on first use.
- Use a visible Cached label and neutral bars on a failed refresh. Never show an expired window as current. Color supplements text. Amber indicates below pace, red at most 10% remaining.
- Missing data is unknown. Never invent zero, success or a reset time.

Shared values live in `platform/macos/overlay/design.h`. Use the same values in the main window and tray.

## Live metrics dashboards

System, Network and Disks use the same compact, native cards on both surfaces. A card has one headline, readable current metrics, and related charts or compact ranked rows; avoid repeated panels or diagnostic paragraphs. CPU-core, memory and NVMe lifetime details are always visible, without Show/Hide details controls. Warnings, measurement coverage and unknown/unavailable states remain visible. Preserve all source fields; never invent metrics.

Charts show the exact producer sample on hover (percent, watts or bytes per second) with a guide and marker. When the producer supplies a complete timestamp series, the tooltip adds the observed local timestamp; unavailable timestamps are not inferred from the configured refresh interval. Paired charts in the same card update their hover markers together immediately, using the nearest recorded epoch (normalized X only for legacy samples without timestamps). No additional polling is required to hover.

The Network identity card always shows IPinfo results and the explicit lookup action; public-IP and operator values are selectable and first try to fit on the same row, then wrap in the value column. No automatic public lookup is introduced.
