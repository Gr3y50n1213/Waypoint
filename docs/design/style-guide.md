# Style guide

**Superseded on 2026-11-02 by `UI-SPEC.md` (section 2 design system, section 7 platform rules), `AGENT-GUARDRAILS.md` (section 3, the look and the banned patterns) and the skill `material-3-expressive-flutter`. Where this file differs, those win.** The values below are kept in sync with the app (`app/lib/theme.dart`).

Honest, practical, warm: a field logbook, not a luxury app. No Flutter-drawn glass, gradients, glow, emoji-as-UI or oversized rounded cards. The only glass allowed is real, native iOS Liquid Glass in system navigation (tab bar, navigation bar, toolbars, sheets, menus), never on Android and never imitated.

## Color (light / dark)
| Token | Light | Dark |
|---|---|---|
| bg | #F6F3EC | #0B0D0B |
| surface | #FFFFFF | #141714 |
| surfaceAlt | #EEEADF | #1C201C |
| border | #D5CFC0 | #2C322C |
| ink | #1E2420 | #ECE8DF |
| inkMuted | #5A625B | #A7AEA6 |
| accent (trail orange) | #B83A08 | #F08A4B |
| accentOn | #FFFFFF | #1A0F08 |
| positive and support green | #2F6B4F | #6CC59A |
| tertiary (clay) | #A4532B | #E59A72 |
| warning | #8F5A06 | #E3B341 |
| danger | #B3261E | #F2877F |
| trail (route and data lines) | #D4247C | #D4247C |

The light accent and warning are slightly darker than the spec's first values (#C2410C, #A16207) so they pass AA; the visionary accepted the light theme on 2026-11-02. The dark theme was moved closer to black the same day.

**Where the accent goes:** only the primary action, active tab, record button and current selection. **Recorded data uses one fixed colour, `trail` #D4247C,** identical in light and dark: the route on every map, thumbnail and picture, and heart-rate, pace, power and elevation lines. Zone bars, calendar days and summary bars use the support green.

All text/background pairs must reach WCAG AA (4.5:1); `app/test/widget_test.dart` checks 19 pairs per theme. Color is never the only signal.

## Type
System fonts (SF on iOS, Roboto on Android). Tabular numerals for every stat. Base 16 sp, supports dynamic type. Record screen numerals very large (min 64 sp).

## Shape
Corner radius 8 (inputs, chips) and 12 (cards, sheets), 1 px solid borders, flat surfaces, 48 dp minimum tap targets (64 dp or more on the Record screen). Android may use Material 3 Expressive shape morphing in the places listed in `UI-SPEC.md` section 2.3.

## Navigation
Bottom tabs with text labels, in this order: Feed, Maps, Record (centre, emphasised), Log, You (PLAN.md 18.7). Native back gesture on each platform.

## Text wireframes
```
RECORD                         ACTIVITY DETAIL
+--------------------+         +--------------------+
| Run  [change]      |         | Morning run        |
| GPS: good          |         | 10.2 km  54:10  5:18/km
|                    |         | [ map with track ] |
|      0:00:00       |         | [ pace | HR | elev ]|
|      0.00 km       |         | Splits table       |
|                    |         | Data quality: good |
| [   START   ]      |         | Audience: Only me  |
| Audience: Only me  |         | [Share card] [Edit]|
+--------------------+         +--------------------+
Record | Feed | Maps | Log | You
```
Home (Feed) screen: chronological list of activity rows (name, sport, distance, time, small map), Cheer and Comment buttons labeled in words, empty state explaining how to find people.

Process rule: designed from user tasks, not from competitor screenshots. Visionary review of these three screens vs. competitors happens before Phase 1 UI is finalized.

## Icons and symbols (visionary decision)
- **No emojis anywhere** in the app, user-facing text, or notifications.
- **Buttons use SVG icons** from our own consistent icon set (simple outline style, 2 px stroke, 24 px grid), always paired with a text label (section 10: words over mystery icons). Icons are original or from a permissively licensed open set recorded in `docs/dependencies.md`; never traced from another app.
- Icons use `currentColor` so they follow the theme, and carry accessible labels for screen readers.
- **The icon set is Phosphor** (MIT licence, phosphor-icons/core 2.1.1; in the app through the phosphor_flutter package once vetted): regular weight, the filled weight for the active or chosen state (a selected tab, a given cheer). Decided 2026-11-03, replacing the mixed Material icons.
- **Social-style compact controls** (the action bar under a post: cheer, comment, share, save; the top-bar buttons: search, messages, alerts) may show an icon with a count instead of a word, as people expect from social apps. Each still has a screen-reader label and a tooltip. Every other button keeps its word.
- **Outside materials** (icons, illustrations, fonts, sounds) may be used when their licence allows it in a free, open-source app; each is recorded in `docs/dependencies.md` with its licence and source (visionary decision 2026-11-03).

## Phones, tablets and iPad (visionary decision, see ADR 0004)
- Phones (under 600 dp shortest side): portrait only, bottom tab bar.
- Tablets and iPads (600 dp or more): portrait and landscape, side rail with text labels from 720 dp wide, two-pane screens where useful (Log list plus detail, Feed plus detail).
- Same palette, type and words everywhere. Touch targets stay at least 48 dp on tablets; do not shrink controls because there is room.
- Every screen is reviewed at 360x800, 800x1280 and 1280x800 before it is considered done.

## Health-style fitness numbers (visionary decision 2026-11-03)
Fitness screens take a health-app look, close in spirit to Google's health app but our own:
- **Each metric has an icon**, shown in a round tonal chip in the one accent colour (a faint accent tint behind an accent icon). Changed 2026-11-05 by the visionary from a hue per metric to one accent for consistency; the icon and the label or unit tell metrics apart. Streaks and best efforts use the accent too. Heart-rate zones in charts keep their five zone colours, because there the colour is the data.
- **Progress is a ring** (weekly distance toward a goal), with the number and "of 50 km" inside.
- **Metric tiles** on detail screens: a 2-column grid of tonal tiles, chip, small label, big tabular number, unit.
- **Heart rate** has its own card: line chart, average and maximum, and time in zones as a five-part bar.
- The trail colour stays the route and data-line colour; metric hues do not replace it.

## General layout rules (apply everywhere)
- **Spacing:** an 8-point grid (4 for tight pairs such as a label under a number). Card padding 12 to 16.
- **Corner radii:** cards and sheets 20, tiles 14, chips and pills fully round. One radius per kind of element.
- **Type scale:** screen title 21 to 28, card title 14 to 18 bold, key numbers 14 to 19 with tabular figures, labels 8.5 to 10 in the muted colour. Never more than three sizes in one card.
- **Touch targets:** at least 48 dp (Android) and 44 pt (iOS), even when the visible icon is smaller; 64 on Record.
- **Contrast:** text at least 4.5:1, large numbers and icons at least 3:1, in both themes.
- **Alignment:** one left edge per card; numbers line up on their baseline; avatars and chips are vertically centred with their text.
- **Hierarchy:** one primary action per screen; secondary actions are outlined or text; destructive ones are red and set apart.

## Typeface and numbers (visionary decision 2026-11-03)
- **Google Sans Flex** (SIL Open Font Licence 1.1, github.com/googlefonts/googlesans-flex) on Android and iPhone, replacing the system fonts. One variable file (weight, width, optical size, roundness). Bundled in the app, never fetched at run time.
- **Every number uses equal-width (tabular) figures**, so times, paces and counts never shift sideways as they change. Big numbers use a little roundness (ROND 40).

## Motion, button states and haptics (visionary decision 2026-11-03)
- **Springs, not timers.** Android: Material 3 Expressive springs. Spatial (moves, may overshoot a little): fast damping 0.6 / stiffness 800, default 0.8 / 380, slow 0.8 / 200. Effects (colour, fade): damping 1.0, never overshoot. iPhone: SwiftUI-style .snappy for taps, .bouncy for celebrations, .smooth for sheets. Every animation is interruptible.
- **Calm where it counts:** the Record screen and charts never bounce; live numbers never jitter.
- **Every tappable thing answers:** it presses in (scale about 0.95; icons 0.88) and springs back. Android buttons morph from round to 12-point corners while pressed and show a 10% state layer; iPhone native controls dim or their glass flexes. Cheers pop with a bouncy spring.
- **Button states:** rest, pressed, focused (2-point accent ring), disabled (38% content plus a reason nearby), working (label becomes a spinner, size kept).
- **Haptics, Android** (View.performHapticFeedback through a small platform channel): CONFIRM for cheer, follow, save; SEGMENT_TICK for tabs and choices; TOGGLE_ON / TOGGLE_OFF for switches; LONG_PRESS for menus; REJECT for errors; GESTURE_THRESHOLD_ACTIVATE for pull-to-refresh.
- **Haptics, iPhone:** impact light for cheer and send, medium for follow; selection for tabs and choices; notification success for save and personal bests, error for failures. Native switches, menus and pickers play their own.
- **Settings respected:** Reduce Motion turns springs into short fades. Haptics follow the phone setting plus an in-app Haptics switch, on by default. Nothing vibrates during a recording except the cues the person chose.

## Platform chrome on the social screens
- **Android:** back is an arrow icon button; menus are Material menus; sheets are Material bottom sheets; segmented choices are pill button groups; radio dots mark a single choice.
- **iPhone:** back is a glass chevron with the previous title; the top-bar buttons, map buttons, message bar, tab bar, sheets and context menus are native Liquid Glass; segmented choices are the native segmented control; context-menu icons sit on the trailing side; a single choice is marked with a checkmark, not a radio dot.
