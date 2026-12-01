# ADR 0024: Start morphs into Pause in one Record dock

- Status: accepted
- Date: 2026-11-11

## Context
The visionary asked for Start to turn into Pause instead of a whole new screen: "It should go
from the cookie shape, and when you press Start, morph into the square", with the bar it sits in
(Options and Sensor) moving down to the bottom and its buttons becoming Pause, Lap and Map, as
one fluid animation. Until now the ready screen and the recording screen were separate views that
faded through (UI-SPEC 2.5), each with its own tray, so the tray was thrown away and redrawn at
every start and finish. ADR 0014 already says the Record button morphs between a circle and a
rounded square (rule 7) and that live numbers never bounce (rule 2); UI-SPEC 2.3 lists the Record
control as one of the few places where shape morphing is used.

## Decision
- **One dock** (`app/lib/record_dock.dart`, `RecordDock`) holds the controls before and during a
  recording. Record builds it once under the content, so it survives the change from ready to
  recording; only the content above it (the sport and the ready check, or the numbers, map and
  laps pages) fades through. On a wide window it sits under the left pane in both states; on a
  tabletop fold it sits below the crease while recording. The countdown, the Save screen and an
  unfinished recording still take the whole screen and fade through, as before.
- **What morphs.** One value, t, goes from 0 (ready) to 1 (recording):
  - the scalloped Start (9 lobes, depth 0.065) becomes the rounded-square Pause (side 115, corners
    30; 1.25 times in glove mode). Both outlines are sampled at the same 96 angles and every point
    moves along its own ray, so the outline never folds over itself. The press that relaxes the
    scallops (depth to 0) is folded into the same outline, depth times (1 - t). Paused, the square
    still rounds into a circle (rule 7). The size goes from Start's (136, 120 on a narrow phone,
    160 or 136 in glove mode) to Pause's. The colour stays the primary colour. "Start" fades out
    in the first half and the pause icon fades in over the second.
  - the tray glides from floating (10 dp side gaps, 10 dp above the floating tab bar, all corners
    rounded) to docked on the bottom edge (full width, top corners only), while the tab bar slides
    down out of the way. The tray holds the bottom inset it had while floating until it lands, so
    it does not jump when the tab bar goes.
  - Options and Sensor (outlined tiles) cross-fade, with a slight grow, into Lap and Map (filled
    tiles; Laps or Data on the other pages, Finish on wide windows). Add manually folds away; the
    page dots and the hold-to-finish line unfold above the buttons.
  - Stopping or saving runs it backwards. After the Save screen the dock comes back as Pause and
    morphs into Start.
- **Motion values.** t follows `WpMotion.morph`, a critically damped spring (damping 1, stiffness
  200), about 0.6 s, with no overshoot, so nothing near the numbers bounces (rule 2). It keeps its
  speed if it turns round half way. The tab bar slides on the same spring. The tiles cross-fade on
  `effectsSlow`; the paused circle keeps `spatialDefault`. The numbers themselves never move.
- **Starting is not slowed down.** The morph begins when the phone reports that recording has
  started, not on the tap, so a refused location permission never morphs, and the recording never
  waits for the animation. Opening Record during a recording shows Pause at once, without the
  morph.
- **Accessibility.** With reduce motion on, every change is instant (t jumps; the tab bar and
  tiles change at once). The main button is one control for screen readers whose label changes:
  "Start run" (or "Allow location and start run", or "Add swim") becomes "Pause" or "Resume".
  Controls stay at least 64 dp; glove mode keeps both buttons larger.

## Alternatives considered
- **A shared element between two screens (a Hero-like flight).** Rejected: the bar and its
  buttons would still be rebuilt, the flight cannot easily carry the press state or the tray's
  glide, and two copies of the button would exist for a moment (two Start or Pause labels for a
  screen reader).
- **Morphing on the tap.** Rejected: a refused permission or a failed start would morph and then
  have to undo itself; the change should follow what the phone is really doing.
- **The expressive spatial spring.** Rejected for this one: its overshoot would make the bar and
  the button bounce right next to the live numbers (rule 2).

## Consequences
- `RecordIdle` and `RecordLive` no longer draw controls; they take a pane (`IdlePane`,
  `LivePane`). The phone's page index is shared through `LivePager`, so the dock's side button
  names the next page.
- `WpTray` takes a bottom radius between floating and docked; `cookieToRoundedSquare` in
  `wp_shapes.dart` draws the in-between outlines.
- Tests: `test/record_dock_test.dart` (the same dock survives start and stop, sizes part way,
  Lap and Map at the end, the way back, reduce motion in one frame, the tablet's left pane, glove
  sizes).
