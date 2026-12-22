# DERMINAL motion and surface spec (1.3.0)

The goal is an app that feels fast and connected. Motion explains where something came from or that a press was heard. It never makes typing, reading or switching wait.

## Surfaces

- Three layers. `ink` is the terminal. `deck` is the chrome around it. Menus and dialogs are raised: a 1 px `rule` border and a soft shadow.
- The terminal is an inset card with a 6 px gutter and the theme's radius. Split panes are two cards, and the drag grip is the gap between them.
- Compact Pro and High Contrast keep zero gutter and hairlines.
- The signal line is a 2 px line in the `signal` color on the active tab, the focused pane and the selected row. It turns `caution` when that session needs approval.
- Colors and radius come from `ThemeSpec`. All seven presets must keep working, with every tab style and either sidebar side.

## Rules

1. Never animate: anything started from the keyboard, the command palette, full screen, terminal text, wheel scrolling, or jumps between search results.
2. Animate only transform and opacity. Never animate a size that makes the terminal lay out again.
3. A terminal changes size at most once per action, after the motion ends. Each resize rewraps text and is sent to the host.
4. An interrupted motion turns around from where it is. Exits retrace the entry.
5. Reduced motion keeps fades and drops movement. The setting is `Follow system`, `Full` or `Reduced`. It is stored per device, not in the shared theme.
6. Motion must not delay input. A control works as soon as it is visible.
7. Frame budget: 4.2 ms at 239 Hz (the main PC), 8.3 ms at 120 Hz, 16.6 ms at 60 Hz.

## Tokens (`lib/motion.dart`)

| Token | Motion | Time | Curve |
|---|---|---|---|
| press | scale to .97 | 120 ms | out |
| tooltip | from .97 + fade | 125 ms | out |
| menu | from .95 + fade, growing from its button or the pointer | 160 ms | out |
| dialog | from .96 + fade, centered | 220 ms in, 160 ms out | out |
| panel, split, key deck | slide from its edge | 240 ms | drawer |
| tab indicator | slide | 250 ms | in-out |
| snackbar | slide + fade | 300 ms | ease |
| phone page, bottom sheet | slide | 320 ms | drawer |
| sheet release | spring, .5 s, bounce .2 | — | spring |
| state cross-fade | fade | 120 ms small, 200 ms whole view | ease |

Curves: out `Cubic(.23, 1, .32, 1)`, in-out `Cubic(.77, 0, .175, 1)`, drawer `Cubic(.32, .72, 0, 1)`. Dialogs opened from the keyboard use `AnimationStyle.noAnimation`.

## Groundwork (before any motion)

- `MaterialApp` listens only to theme state, not the whole `AppState`.
- One stable key per terminal pane, so layout changes move panes instead of rebuilding them.
- Hold the terminal's size during a motion and resize once at the end. One panel toggle causes exactly one `resize` message.
- Lists that can grow are lazy: sessions, discovered, audit, keyboard settings. Text measurements are cached.
- One shared "working" pulse at about 12 updates a second replaces a spinner per session. It stops when nothing is working or the window is hidden.
- Dragging a split, the font slider or a pinch commits at the end.

## Desktop

- Title bar: press feedback and a 100 ms hover fade. The pairing button fades in and pulses once.
- Sidebar: slides from its side. On the left, the terminal translates with it, then rewraps once.
- Selected row: the signal line slides on click.
- Tabs: the line glides on click and jumps on Ctrl+Tab. A new tab fades in from 8 px. Neighbors slide when a tab closes.
- Split: the new pane slides in from its edge. Dragging moves only a guide line; the panes resize on release.
- Details panel: slides over the terminal, then the terminal resizes once.
- Status bar text cross-fades. Empty, connecting and stopped views cross-fade.
- Command palette: instant, with the highlighted row moving instantly.

## Terminal pane

- The status pill cross-fades, and approval pulses once.
- The search bar and input notice slide 8 px and fade in over the terminal without resizing it. They sit in the half without the cursor and move only after it settles. Search opened by shortcut is instant.
- The trimmed-output strip and exit summary stay until the session changes. They take their own space instead of hiding output.
- The signal line fades in when this device takes control.
- The right-click menu grows from the pointer. Middle-mouse scrolling shows an on-screen marker with a 100 ms fade.

## Phone

- The list and the terminal are real pages. `app.selected` stays the source of truth, and predictive back works.
- List rows stagger by 30 ms on the first load only. Filters cross-fade.
- The selection bar slides from the bottom. The approval bar does too, but slides from the top when the cursor is near the bottom, so it never covers Claude's choices.
- Compose is a draggable sheet that settles with the spring.
- The key deck slides, then the terminal resizes once. Keys change color only. Layers cross-fade. An armed key has an outline; a locked key has a solid line.
- The read-only banner and landscape editing fade.
- Pairing, scanner and unlock cross-fade. Success scales the logo from .95.

## Shared

- Every dialog uses the dialog token.
- The Settings tab line slides, and its content cross-fades.
- New rows in Discovered, Devices and Audit fade in. Existing rows never move.
- Changing theme fades out a snapshot of the old frame over 200 ms. `themeAnimationDuration` stays zero. Live edits in the theme editor are instant.

## Done when

- One panel toggle sends exactly one terminal resize (automated test).
- Keyboard actions finish in one frame (automated test).
- Reduced motion shows no movement (automated test).
- A profile build on the PC shows no frame over 4.2 ms while panels move and output streams.
- The phone shows no frame over budget at its own refresh rate.
