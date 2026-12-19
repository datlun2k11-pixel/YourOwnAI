# docs/UI.md — Design system & settings UI conventions

This is the authoritative reference for the app's look. Every new screen
MUST follow it; if a needed component is missing, extend
`ios/App/Sources/DesignSystem.swift` rather than ad-hoc styling.

## Tokens (`DS`)

| Token | Value | Use |
|---|---|---|
| `DS.cardRadius` | 20 | settings cards, popover cards |
| `DS.rowMinHeight` | 56 | settings rows |
| `DS.hPadding` | 16 | horizontal padding inside cards & sections |
| `DS.iconColumn` | 28 | fixed leading SF Symbol column in rows |
| `DS.dividerInset` | 44 | divider leading inset (aligns with label) |
| `DS.sectionSpacing` | 24 | vertical gap between sections |
| `DS.cardSurface` | #1C1C1E (dark) / elevated white (light) | card backgrounds |
| `DS.pageBackground` | systemGroupedBackground | screen backgrounds |

Colors are dynamic (light/dark). Never hardcode hex outside `DS`.

## Components

### `SettingsSection(title:footer:content:)`
Small gray header (13pt, secondary) OUTSIDE the card → rounded card
(`DS.cardRadius`) → optional footer (13pt secondary). Compose rows manually;
insert `SettingsDivider()` between rows, omit on the last row.

### `SettingsRow(icon:title:value:kind:)`
- Icon 22pt in a fixed 28pt column (secondary unless overridden).
- Label 17pt primary; value right-aligned secondary; rows grow for Dynamic
  Type (no truncation — labels/values wrap).
- Kinds: `.push { dest }` (chevron.right), `.menu(AnyView)`
  (chevron.up.chevron.down), `.toggle(Binding)` (switch, selection haptic),
  `.action { }` (tinted), `.destructive { }` (red), `.info` (plain).
- Press state: subtle highlight + one light haptic (`PressStyle`).
- VoiceOver: rows combine children and expose "title, value".

### Motion & haptics
- All custom animations go through `Motion.spring/ease` — returns nil when
  Reduce Motion (in-app setting or system).
- Haptics go through `Haptics.impact/.selection/.notify` — respects the
  in-app toggle + intensity (light/medium/strong).

## Settings container
- Full-height sheet from the chat; chat scales to 0.94 + rounded corners
  behind it (iOS 16.4+ via `presentationBackground(.clear)` +
  `settingsSheetChrome()`; earlier versions get an opaque sheet).
- Custom header: centered "Settings" (semibold 17) + circular 36pt close
  button (xmark, thin material, light haptic, labeled "Close"). No
  Done/Back text buttons on the root; pushed screens use the standard
  back chevron + inline title.
- `presentationDragIndicator(.hidden)`, swipe-down to dismiss works.

### Sidebar motion (Motion.SidebarRow)
Constants live ONLY in `Motion.SidebarRow` (duration 0.5s, stagger 35ms,
cap 10 rows, start offset 0.6× drawer width, easeOutBack
`timingCurve(0.34, 1.56, 0.64, 1)`). Rows animate offset + opacity only
(never layout); opacity has its own faster curve (settles ~40% in, no
overshoot). Reset happens without animation on close; the drawer itself
slides out with the standard spring. Reduce Motion or the "Sidebar
animation" toggle off → plain 0.2s fade, no stagger. Hit testing is
disabled for the first ~0.6s of an open. Curve is unit-tested
(SidebarMotionTests).

## Previews
Root + pushed screens have `#Preview` blocks (light/dark, XL Dynamic Type).
Simulator screenshots are not available on this machine — device
verification notes live in PROGRESS.md.
