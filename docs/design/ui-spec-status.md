# UI spec status (Phase 1)

**Official documents:** `UI-SPEC.md`, `AGENT-GUARDRAILS.md` and the skill `material-3-expressive-flutter` are the official design rules as of 2026-11-02. `PLAN.md` was edited to match. This file tracks how far the current prototype is from them.

Traceability from the UI specification (v1, sections 2 to 11) to what exists in the app today. "Done" means built and covered by a test or checked on a device. "Partial" says what is missing. "Not yet" is not built. Items that need a server, accounts or hardware we do not have are marked with the phase or reason.

Checked on: Galaxy A13 4G (phone, dark), Galaxy Tab S11+ (tablet, light). No iPhone, so the iOS behaviours are not built or tested.

## 2. Design system

| Item | Status | Notes |
|---|---|---|
| Colour tokens (2.1) | Done | `app/lib/theme.dart`. Values from the spec. Two light-theme values were darkened to pass AA: accent #B83A08 (spec #C2410C) and warning #8F5A06 (spec #A16207). All 19 text and background pairs are asserted at 4.5:1 or better in `test/widget_test.dart`, light and dark. |
| Optional "Match system colours" | Not yet | Waypoint palette only. |
| Sport colours are a secondary cue | Done, changed 2026-11-05 | One accent for every sport (the visionary chose one accent with primary, secondary and tertiary colours); icon plus text label tell sports apart (`SportBadge`). Parts of a whole (the profile split) use accent, moss green, clay, then muted ink, by size. |
| Typography (2.2) | Partial | System font, tabular numerals on every number, hero 56 and large 28 stat sizes. The full named scale is not all defined as tokens. Text scaling to 200 percent is tested on 8 screens. |
| Spacing, shape, depth (2.3) | Done | `Sp` tokens on the 4-point grid, radius 8 and 12, 1 px borders, no shadows. |
| Touch targets | Done | Buttons 48 dp or more, Record controls 68 dp, 96 to 104 dp in glove mode. |
| Icons (2.4) | Partial | Material outline icons, always with text labels. The licence entry for them is not yet in `dependencies.md`. |
| Motion and haptics (2.5) | Not yet | No haptics. Default Material transitions only. |
| Components (2.6) | Partial | Built: buttons, segmented control, tabs, chips, cards, activity card, stat tile and row, charts with shared scrubbing, splits table, pills (including the audience pill "Only you"), banners, dialogs, empty state, skeleton loaders. Not built: club, challenge and segment cards, sparkline, toast variants, native pickers per OS. |
| Gallery (`/dev/gallery`) | Done | You > Design gallery, debug builds only, with 100, 150 and 200 percent text. Dark and light follow the phone setting. |
| Cupertino widgets on iOS | Not yet | No iOS build. |

## 3. Normally paid features, built free

| Feature | Status |
|---|---|
| Analysis (zones, best efforts) | Partial: heart-rate zones as bands of the highest rate seen (an estimate, labelled), best efforts, fastest kilometre. No power or pace zones, no power curve, no grade-adjusted pace. |
| Same-route history | Partial: other efforts on the route (start and end within 150 m, same sport, distance within 15 percent) with the time difference. No chart overlay. |
| Route planning | Partial: tap-to-draw, save, import and export GPX. No snapping, no round trips, no turn cues. |
| Share studio | Partial: image card (square or story, light or dark, hide start and finish, per-stat toggles). No photo or video, no link. |
| Goals, Training Load, Effort score, Plans, Recap, Gear, Live Share, Heatmap, Segments | Not yet |

## 4. Navigation

Done: five tabs in the spec order, text labels always, Record emphasised in the accent colour, rail on tablets. Feed has the Following, Clubs and Challenges switcher. Maps and Log use their own switchers rather than the exact spec sub-structure (Maps: no Segments, Heatmap tabs).

## 5. Screens

| Screen | Status | Missing |
|---|---|---|
| 5.1 Account and first launch | Not yet (Phase 2) | |
| 5.2 Feed | Partial | Shows your own recent activity and this week's totals. Following, Clubs, Challenges say honestly they need accounts. No cheer, comment, search, notifications. |
| 5.3 Activity detail | Partial | Done: Overview (hero stats, map, synchronised charts, how hard it was), Analysis, Splits, Compare, Edit (details only; cut, split, join and indoor distance as separate screens, ADR 0017), Share card, export, save as route, delete, data-quality banners. Missing: Segments tab, photos, gear, comments, hide-fields, weather. |
| 5.4 Record, pre-record | Partial | Done: sport tiles, readiness card (location, strap, offline map, battery), big Start, add by hand. Missing: GPS signal text, audio cues, auto-pause setting, countdown, route to follow, intervals, live share. |
| 5.4 Record, live | Partial | Done: hero time and distance, secondary stats, Pause, Lap, Finish with confirmation, keep screen on, glove mode, foreground notification, crash recovery. Missing: configurable fields, swipeable Map, Laps and Charts pages, GPS-lost and sensor banners, lock-screen controls. |
| 5.4 Finish and save | Not yet | Saves straight away with a suggested name by time of day ("Morning run"). Everything else is edited afterwards. |
| 5.4 Strength and Yoga logger | Not yet | Hand entry only (duration, notes). No exercises, sets, reps or rest timer. |
| 5.5 Maps | Partial | Done: Explore with offline Standard map, search, filters, route builder basics, route detail. Missing: Segments, Heatmap, in-app downloads, routing. |
| 5.6 Log | Partial | Done: activity cards, Summary (week, month, year, bar chart, calendar), Records. Missing: filters and search, Training, Goals, Recap, comparison with the previous period. |
| 5.7 You | Partial | Local profile card with totals, units, appearance, glove mode, Privacy center, Backup health, Devices, Offline maps, About. No followers, clubs, gear, passkeys. |
| 5.8 to 5.11 | Not yet (Phases 3 to 5) except the share card | |
| 5.12 Settings | Partial | Privacy center and Backup health are informational (no server to configure). One Metric or Imperial switch rather than separate distance, elevation, pace and weight units. No accessibility page; the app follows the system settings. |

## 6. States and edge cases

| Item | Status |
|---|---|
| Loading skeletons | Done for Log and detail. Other screens use a spinner. |
| Empty states (one sentence, one action) | Done |
| Errors in plain words | Done, shown with the failing screen. A "Details" fold is not built. |
| Permission denied | Done for location. Bluetooth explained in the strap card. |
| Large text (200 percent) | Done, tested on Record (idle and live), Feed, Log, detail, You, gallery, share card, light and dark. Found and fixed 4 real overflows this way. |
| Small screens, tablets | Done on a 360 dp phone size in tests and on two real phones and one tablet. |
| RTL, foldables | Not tested |
| Very long names, 100k-point tracks, 12-hour activities | Long names tested; the large tracks and long durations are not yet. |

## 8. Accessibility

Done: contrast tests, text labels on every control, chart text summaries, no information by colour alone, 200 percent text.
Not done: a TalkBack walkthrough, keyboard and switch control checks, a data-table alternative for charts.

## 10. Build order and review

Not done: low-fidelity wireframes in `docs/design/wireframes/`, visionary approval of each step, screenshots on an iPhone and at 200 percent text attached to the phase report. Device screenshots from this session are in `docs/design/reviews/phase1/`.

## Spec and plan differences (resolved 2026-11-02, see `docs/open-questions.md`)

- The spec uses 12 px card radius; PLAN.md section 10 asks for no "oversized rounded-everything cards". 12 px is moderate and was used. Flag if you want it smaller.
- The spec lists "Record" first in some flows but the tab order is Feed, Maps, Record, Log, You, which matches PLAN.md section 18.7 and was built.
