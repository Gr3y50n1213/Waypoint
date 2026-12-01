# Plan: three-state Activity sheet, profile sports, share sheet, roadmap (2026-11-11)

Status: **plan, waiting for the owner's approval.** No code changed. Following the UI process:
mock-ups of the three screens first, then ADR 0025, then the build, then device checks.

## 1. Three-state sheet on Activity Detail

**Today.** Activity Detail (`detail.dart`) has its own pull panel: one value `_pull`, 0 = default
(map takes 38% of the height, panel about 62%), 1 = pulled down (map nearly full screen). It cannot
go up. Maps (`maps_screen.dart`) uses Flutter's `DraggableScrollableSheet` with three snaps
(0.14, 0.32, 0.9), so the two sheets feel different and share no code.

**Plan.**
- A new wrapper `WpSnapSheet` in `app/lib/design/` (screens may not build their own): a list of
  snap positions, spring settle (`WpMotion.spatialDefault`), flings go to the next snap in the
  direction of the throw (a hard throw may skip one), tap on the grab bar steps through them,
  haptic tick on each snap, TalkBack custom actions ("Show more details", "Show more of the map"),
  honours reduce-motion.
- Activity Detail snaps: **Expanded** (panel top stops just under Back / Share / More, so those
  stay reachable and the map is covered), **Default** (exactly today's position), **Collapsed**
  (exactly today's pulled-down position). Opens at Default.
- Scrolling inside: at Expanded, pulling down on a tab that is scrolled to its top drags the sheet
  back to Default (the usual hand-off); at Default and Collapsed only the grab bar and name row drag,
  so the tab content keeps scrolling normally.
- The key-number chips on the map fade out as the panel rises (as they do on the way down now).
- Wide layouts (tablet, 600 dp and up) keep their side-by-side layout; the sheet is for narrow only.
- **Universal:** Activity Detail moves to the wrapper now. Maps moves onto the same wrapper in the
  same stage so both feel identical, after a screenshot parity check of its three sizes. Other
  candidates to confirm: Route page, Segment page, Event page. They get it only if you want it.
- Risk: the panel today keeps a steady height so dragging never re-lays it out (60 fps on the A13).
  Expanded needs a taller panel; I will keep the steady-height trick and add the extra bottom
  space only when the sheet settles, then re-run `frame_check.sh` on the A13 (target unchanged:
  no late frames on the detail page).
- Tests: snap targets and fling rules (unit), widget test for the three states and the scroll
  hand-off, large text and dark mode, A13 and S20 FE screenshots (not of maps).

## 2. Profile sports you choose

**How it works today (checked in `profile_screens.dart`).** Nothing is chosen at onboarding. The
row on your You header is worked out on the phone from your own log: the **three sports you have
done most, by number of activities** (`_sports`). It is not saved anywhere, not sent to the server,
and not shown on other people's view of your profile. That is why you see Walk, Run, Ride.

**Plan.**
- Edit profile gets a "Sports on your profile" row: **Automatic** (default, today's behaviour) or
  **Choose**. Choose opens a sheet listing every sport Waypoint knows (including Other sports),
  pick up to 6, drag to reorder. Fewer than 3 is fine. Shown in your order on the You header, in the
  same 3-column grid (wraps to a second row past 3).
- Saved as a setting on the phone only (same place as other preferences). It follows the standing
  security rule: nothing new goes to the server.
- Counts as a normal edit in the page's "Discard your changes?" check; Save stores it.
- Tests: automatic still picks the top three; chosen sports show in order; empty choice falls back
  to automatic; widget test for the picker.
- **Question for you:** do you want followers to see these later? That would put a new field in the
  profile (sealed for private profiles). I recommend leaving it private for now.

## 3. A real share sheet (files and pictures)

**Why sharing is poor today (checked in `MainActivity.kt`).** Files go out as one bare Android
"Share" with a generic type and no preview data, and Android's own chooser only lists apps that
accept that type. It has no Copy and no Save to Files for a .fit, and a .fit has no common type, so
few apps are offered. Pictures do better only because the image type is understood everywhere.

**Plan.** One Waypoint sheet for everything that leaves the app, shown before the Android chooser:
- **Share to an app** (the Android chooser, now with correct types: GPX, TCX, FIT, PNG; a
  preview title and picture; read permission only).
- **Save to Files** (the system "save as" picker, so any folder, SD card, Drive or USB; the app
  already does this for Export all).
- **Copy**: pictures copy as a picture; GPX and TCX copy as text or file; a FIT copies as a file
  the next app can paste. The sheet says plainly that the clipboard can be read by other apps, and
  the copy is marked sensitive so Android hides its preview.
- **Open in...** (hand the file to one chosen app, such as a Garmin or Strava viewer).
- **Save to Photos** for pictures (into a Waypoint album, no location data, as the picture has none).
- Used by: Activity export (GPX/TCX/FIT, from Share and More), route file, share picture, streak
  and profile pictures. A new `WpShareSheet` wrapper plus one native `deliver(file, type, name)`.
- Security: files still come from the app's private `exports` folder, read-only grants, names
  cleaned as now, temporary copies deleted on the next share; Save to Files writes only where you
  pick. Tests for types, names and cleanup; device check on the A13 and S20 FE (save, copy, share).

## 4. Accuracy (all recorded numbers and health calculations)

Nothing in this UI work touches calculations. Separately, I propose a **metrics audit** before the
final check:
1. An Opus reviewer reads every formula in the core against `docs/metrics.md`: distance and GPS
   smoothing, moving time and auto-pause, pace and speed, elevation gain, calories, heart-rate
   zones, training load, indoor distance from steps, laps.
2. It adds fixture tests with known answers (a measured 400 m track, a flat ride, a stationary
   phone that must not move, a heart-rate trace with known load) and lists every mismatch.
3. I fix mismatches in the core, test, and note changes in `metrics.md`.
4. Needs you: the outdoor accuracy test (four laps of lane 1, 1,600 m) and the watch comparison are
   still the real proof. The known issue (distance about 8% high on an old walk) was fixed with
   smoothing but is only closed by that test.

## 5. Roadmap

### Remaining in this phase (the polish pass), please confirm
1. Build 1 to 3 above (new, from this message).
2. Metrics audit (4 above).
3. Final check: dark mode and large-text screenshots on the A13, S20 FE and tablet (not Feed, Maps
   or activity maps), full test run, fixes.
4. Merge `ui-overhaul` into `main` and push (I ask first).
5. Finish stages 2 and 4 of the work order: server restore drill, backup health in the app, gear
   tracking, yearly recap, training plans.
6. Google Play privacy and delete-account web pages (a server rebuild: backup and your OK first).
7. Waiting on you, unchanged: Start-button morph, widgets, chat notification, Health Connect and
   treadmill tests on a device; the tablet sign-in; optional email (SMTP); the faster local
   chat model.

### Next phase, as the work order has it
- **Stage 5, more exercises:** more sports (rowing, skiing, climbing, paddling, HIIT, machines,
  team sports), then strength logging with an exercise library, sets, reps, rest timer, 1RM.
  (The sports picker in 2 above is built to take these as they arrive.)
- **Stage 6, Wear OS app:** wireframes in several directions first; needs the watch paired.
- Then stage 7 security round, stage 8 maps leftovers, stage 9 F-Droid and Google Play release,
  stage 10 hosting packages, stage 11 federation, stage 12 trust and safety
  (`plan-trust-and-safety.md`).

## 6. Order of work
1. Mock-ups of the three states, the sports picker and the share sheet (for your approval).
2. ADR 0025, then `WpSnapSheet` and Activity Detail; Maps onto it.
3. Share sheet (native and Dart), then every share site.
4. Profile sports.
5. Metrics audit in parallel (separate reviewer, read-only until it reports).
6. Tests, device checks, then the final check.
