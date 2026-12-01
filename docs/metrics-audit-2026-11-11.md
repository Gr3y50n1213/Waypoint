# Metrics accuracy audit, 2026-11-11

Read-only review of every number Waypoint computes while recording and afterwards. Branch read:
`ui-overhaul` at 01d82b3. Nothing was built or run: every finding comes from reading the code, and
every worked example was done by hand. Where a size depends on real GPS behaviour I say so rather
than guess a number.

Classes: **BUG** = wrong number in a normal case. **RISK** = wrong in an edge case, or likely wrong
but needs a field test to size. **DOC** = docs and code disagree. **GAP** = no test covers it.
**OK** = checked and correct.

Counts: **6 BUG, 20 RISK, 7 DOC, 18 GAP**, plus an OK list.

---

## 1. Findings, ranked by how much a normal user would notice

### F01 BUG: "Best km" and "Best mile" can come from the short last split and compare time, not pace
- Code: `app/lib/analysis.dart:47-58` (`fastestSplit`), used at `app/lib/detail.dart:782-786` and
  shown at `detail.dart:811-818`. Doc: `docs/metrics.md:55`.
- A split counts as "full" when it is 900 m or more, for miles as well as km, and the winner is
  the smallest `timeS`, not the smallest time per metre.
- Example (km): splits `[1: 1000 m 300 s, 2: 1000 m 300 s, 3: 950 m 290 s]` returns split 3.
  The tile shows `pace(950, 290)` = 305.3 s/km = **5:05 /km**. Expected: split 1, **5:00 /km**.
- Example (miles): `splitsMi = [1: 1609.344 m 480 s, 2: 1609.344 m 470 s, 3: 1000 m 300 s]`
  returns split 3 (300 s is the least). Shown: 300 x 1.609344 = 482.8 s = **8:03 /mi**.
  Expected: split 2, **7:50 /mi**.
- How often: for km, whenever the run ends 0.90 to 0.99 km past a whole km (about 1 run in 10).
  For miles, whenever the remainder is 900 m or more (0.56 to 0.99 mi, about **4 runs in 10**), and
  then the partial almost always wins because it is shorter. Miles users will see this a lot.
- `metrics.md:55` contradicts itself: "900 m or more" counts as full, yet "a short final split is
  never the fastest".
- Fix: count only splits whose distance is within 1 m of the unit (1000 or 1609.344 m), and
  compare `timeS / distanceM`.
- Test: `app/test/ui_polish_test.dart:132-152` covers a 120 m last split only (GAP G1).

### F02 RISK (probably BUG; needs a field test): climb comes from raw GPS altitude with only a 3 m step filter
- Code: `core/src/stats.rs:115-135`, live copy `core/src/live.rs:473-487`; altitude source
  `app/android/.../RecordingService.kt:369` (`loc.altitude`, GPS provider). There is no barometer
  use anywhere (grep for pressure/barometer finds none), no smoothing, and no check of
  `verticalAccuracyMeters`.
- Phone GPS altitude wanders by several metres. A fixed 3 m hysteresis counts every swing of 3 m
  or more. Hand example: samples 100, 104, 100, 104, 100 m on a flat path give gain 8 m and loss
  8 m; the truth is 0. The test at `stats.rs:405-416` and the live test `live.rs:533-601` use at most
  1 m of wobble, so they cannot show this.
- It feeds: the Climb tile, "Biggest climb" record (`core/src/logbook.rs:206-218`), climb goals
  (`app/lib/progress.dart:379`), and calories (walking adds 1.8 ml/kg per metre climbed,
  `app/lib/calories.dart:94`: each 100 m of false climb adds 63 kcal for a 70 kg walker).
- Also: Android's `getAltitude()` is height above the WGS84 ellipsoid, not sea level, so the
  elevation chart and GPX/FIT exports are offset by the local geoid (tens of metres). Gain is not
  affected by the offset.
- Fix: smooth altitude before the threshold (for example the same fixed-lag smoother on a third
  axis, or a 20 to 30 s centred average), drop fixes with poor vertical accuracy, raise the
  threshold to about 5 m for GPS altitude, use the barometer where the phone has one, and convert
  to sea level (`AltitudeConverter`, Android 14+) for display and export.
- Needs the owner: a flat loop and a route with a known climb (from a map) on two phones.

### F03 BUG: auto-pause for walks and hikes stops a slow climber and does not restart below 1.2 m/s
- Code: `core/src/recorder.rs:226-231` (walk, hike and run all use stop 0.8 m/s, resume 1.2 m/s,
  5 s hold); while auto-paused nothing is journaled (`core/src/live.rs:291-293`). Auto-pause is on
  by default for every sport (`app/lib/models.dart:661`).
- Example: a hike walks 60 s at 1.3 m/s, stops 30 s at a viewpoint (auto-paused), then climbs at
  1.0 m/s for 10 minutes. 1.0 is below 1.2, so it stays paused for the whole climb.
  Recorded: about 78 m and 1 minute. Expected: about 78 + 600 = 678 m and 11 minutes.
- Steep hiking at 0.6 to 1.1 m/s is normal, and a 5 s slowdown under 0.8 m/s starts the problem.
- Fix: walk and hike thresholds around stop 0.3 to 0.4 m/s and resume 0.6 m/s (or resume on
  smoothed displacement of 5 m in 10 s), and keep the fixes seen while auto-paused in a short
  buffer so the ones from when movement began are journaled on resume (also fixes F04).
- `docs/metrics.md:33` does not mention hike. GAP G3.

### F04 RISK: every auto-pause loses the metres walked before the resume triggers
- Code: resume sets `after_break` (`core/src/live.rs:282-286`), which starts a new segment
  (`core/src/recorder.rs:124-127`), and segments are never joined (`core/src/track_filter.rs:327`,
  `docs/metrics.md:16`).
- When you start moving again, the forward filter's speed must reach 1.2 m/s before recording
  resumes; the metres covered meanwhile, and the line from the last point before the stop to the
  first after, are not counted. Moving time loses those seconds too.
- Size per stop: a few metres (I cannot pin it down without running the filter). A city run with
  20 traffic-light stops could lose tens of metres to over 100 m.
- Fix: for auto-pause only (not manual pause), keep the segment joined when the jump from the last
  recorded point is plausible, and journal the buffered fixes from the moment speed began to rise.
  GAP G4.

### F05 RISK (likely BUG on noisy phones): normal walks get the "GPS jump" warning and lose records
- Code: `core/src/stats.rs:301-317` flags a jump when the raw distance between two consecutive fixes
  divided by their time beats 4 m/s (walk, hike), 12 (run) or 25 (ride). The live recorder only
  drops fixes over 3x those limits (`core/src/live.rs:238-256`), so the in-between fixes are saved.
- Example: walking at 1.35 m/s, one fix lands 3 m ahead of the true point because of normal
  jitter. The raw step is 1.35 + 3 = 4.35 m in 1 s, which is over 4 m/s, so the walk is flagged.
  The detail page then says "faster than is physically possible" (`app/lib/format.dart:394`), and
  records and personal bests are switched off (`core/src/summary.rs:175`,
  `app/lib/personal_bests.dart:140`).
- With the project's own noise model (1.5 m of per-fix jitter, `track_filter.rs:546-572`) a rough
  hand estimate puts about a third of all 1 s steps over 4 m/s, so every such walk would be
  flagged. A milder real phone may flag less often. Needs a real noisy walk.
- Fix: work the flag out from the smoothed speed (`Step.speed_ms`), or from displacement over at
  least 5 s. No test checks flags on a noisy but honest track (GAP G5).

### F06 RISK and DOC: distance across a GPS gap is dropped, but the app says it is a straight line
- Code: a gap over 30 s starts a new segment (`core/src/track_filter.rs:42`, `326-328`) and nothing is
  added across it; moving time skips it too. The app's text says "Distance across the gap is a
  straight line" (`app/lib/format.dart:393`). `docs/metrics.md:16` matches the code.
- Example: running at 3 m/s through a 60 s tunnel. The saved distance is about 180 m short of the
  true distance, and the help text says the opposite.
- Fix: for a gap that is not a pause, add the great-circle distance (and the time) when the implied
  speed is within the sport's limit; or correct the text. The tunnel fixture test
  (`core/tests/gpx_fixtures.rs:34-37`) checks only the flag (GAP G6).

### F07 BUG: the same kilometre has three different times
- Saved splits include paused time (`core/src/stats.rs:143-185`, documented at `docs/metrics.md:26`).
  The live splits (`app/lib/live_trail.dart:84-99`), the voice cue "Last kilometre, ..."
  (`app/android/.../VoiceCues.kt:82-111`, `153-170`) and live lap times use moving time. Average pace
  everywhere uses moving time (`app/lib/detail.dart:391`, `log_rows.dart:48`).
- Example: km 3 takes 5:00 of running plus a 40 s auto-pause at a crossing. The voice says "Last
  kilometre, 5 minutes", the saved split says 5:40, "Best km" and the splits chart use 5:40, and
  the average pace leaves the 40 s out. Splits then average slower than the average pace.
- Fix (owner's choice): saved splits from moving time (sum the moving intervals inside each split,
  with the same interpolation), or show both and label them. Then make live, voice and saved agree.
  GAP G7.

### F08 BUG: activities without distance count 0 minutes in "This week" and time goals, and get no calories
- Code: `app/lib/progress.dart:45` `activeSeconds` = manual ? elapsed : moving. Used by the week card
  (`app/lib/week_summary.dart:46`) and time goals (`progress.dart:378`). But "Your week"
  (`app/lib/your_week.dart:158`, `164`) and training load (`app/lib/training_load.dart:206`) fall back to
  elapsed when moving is 0. Calories return null when moving is 0 (`app/lib/calories.dart:66`), even
  with heart rate.
- Core moving time is 0 when there is no distance: no-position steps without `dist_m` give speed 0
  (`core/src/track_filter.rs:330-346`, `core/src/stats.rs:100-112`). This is the normal case for a
  Health Connect strength workout (samples at heart-rate times with no distance,
  `app/android/.../HealthSamples.kt:68-72`; imported with `manual = false`) and for an indoor ride
  with only heart rate or power.
- Example: a 45 minute gym session from Health Connect with heart rate 120 bpm. Week card +0 min,
  time goal +0, Your week +45 min, training load uses 45 min, no Calories tile.
- Fix: one shared rule in Dart (`manual || movingS <= 0 ? elapsedS : movingS`), and in the core a
  track with no distance source should give moving time = elapsed minus pauses and gaps.
  GAP G8.

### F09 RISK: one heart-rate spike sets the maximum for every zone for a year
- Code: `app/lib/training_load.dart:143-166` takes the highest single `maxHr` of any activity in
  the last 365 days (120 to 230 accepted); `maxHr` is the raw highest sample (`core/src/summary.rs:215`).
  Straps accept up to 250 (`core/src/ble.rs:6-7`).
- Example: true max 190, age 40 (Tanaka 180), one glitch reading of 225. Zones by maximum become
  easy from 144, moderate 180, hard 203 (instead of 122, 152, 171). A tempo run at 160 bpm counts
  as easy (x1) instead of moderate (x2); easy runs at 130 count as light (0). Load and zone times
  drop sharply.
- Fix: use a sustained peak (highest 30 s or 60 s rolling average), or require the peak in two
  activities. GAP G9.

### F10 BUG (small): footpod cadence is stored 1 to 2 steps a minute high
- Code: `app/android/.../RecordingService.kt:392`: `((it + 1) / 2).roundToInt()` on a `Double`.
  170.0 gives 85.5, rounded up to 86, shown as **172 spm** (expected 170). 171.0 gives 86, shown 172
  (+1). Average bias about +1.5 spm. The step-counter path (`:394`, integer maths) is +0.5 on
  average.
- Fix: `(spm / 2.0).roundToInt()`, or better keep half-steps (store steps a minute, or tenths). No
  Kotlin test (GAP G10). Assumes the footpod sends steps a minute, as the code does.

### F11 BUG (small): cycling calorie bands are cut at the wrong speeds
- Code: `app/lib/calories.dart:97-108`. The MET values (4.0, 6.8, 8.0, 10.0, 12.0, 15.8) are the
  Compendium's mph bands (<10, 10-11.9, 12-13.9, 14-15.9, 16-19, >20 mph), but the cut points are
  16, 19, 22, 25, 30 km/h instead of 16.1, 19.3, 22.5, 25.7, 32.2 km/h.
- Example: 70 kg, 1 hour at 25.0 km/h: code 12 MET = 840 kcal; Compendium 10 MET = **700 kcal**
  (+20 %). At 31 km/h: code 15.8 MET = 1106 kcal; Compendium 12 MET = **840 kcal** (+32 %).
- The test `app/test/calories_cadence_test.dart:137-147` asserts 25 km/h is 12 MET, so it fixes the
  error in place. Fix the thresholds and the test.

### F12 RISK: laps you press are not on the saved activity
- Code: Lap is journaled (`core/src/live.rs:399-403`), but `Recovered::lap_times_ms`
  (`core/src/recorder.rs:142-151`) is used only by a test. Saved laps come only from loop detection
  (`core/src/summary.rs:236-245`, `core/src/auto_lap.rs`). Live lap times live in memory
  (`app/lib/live_trail.dart`) and are lost after a restart. FIT and TCX exports write one lap.
- Example: an interval session with 8 Lap presses on an out-and-back road shows no laps once saved.
- Fix: build saved laps from `lap_times_ms` (interpolated on the cumulative distance). GAP G11.

### F13 RISK: automatic laps end up to 25 m early and lap 1 is short
- Code: `core/src/auto_lap.rs:62-71` ends a lap at the first point within 25 m of the start, without
  interpolation.
- Example: 400 m track at 4 m/s. Lap 1 runs from the start to the first point back inside 25 m,
  so it can be up to about 25 m (6 %) and 6 s short; later laps are about right because they start
  at the same early point.
- Fix: end each lap at the closest approach to the start (interpolated), or at the crossing of a
  line through the start. GAP G12.

### F14 RISK: poor fixes are trusted as if they were good
- Code: fixes are accepted up to 50 m reported accuracy (`core/src/live.rs:14`), and the smoother
  treats every fix as 5 m (`core/src/track_filter.rs:29`); accuracy is not stored on the point.
  There is no outlier test inside the filter, so a 20 to 30 m multipath fix at running speed (below
  the 36 m/s rejection) pulls the path sideways and adds distance.
- `docs/accuracy-testing.md:38` lists "ignore fixes worse than about 20 m" as a fix to try; it was
  not done.
- Fix: store accuracy per point and use it as the measurement noise, gate at 20 to 25 m, and reject
  fixes whose innovation is more than about 4 sigma.

### F15 RISK: indoor distance from steps uses one step length at every speed
- Code: `app/android/.../IndoorStride.kt:25-28` (run 0.95 m, walk and hike 0.72 m), speed = steps a
  second x step length (`RecordingService.kt:206-208`).
- Example: a runner at 5:00 /km and 175 spm really steps 1.14 m; the app reads 0.95 m, about 17 %
  short, until the person corrects one run (`IndoorStride.learn`).
- Also `StepCadence.kt:138` returns 0 after 4 s without a step event; phones that deliver the step
  counter late would read 0, which auto-pauses an indoor run.
- Fix: a step length that grows with cadence, learned from outdoor GPS runs; a longer still
  timeout (8 to 10 s). Needs the owner: an indoor run with the A13 and the tablet.

### F16 RISK: bike wheel size is fixed at 2.105 m
- Code: `app/android/.../SensorHub.kt:75`, `ffi/src/sensors_api.rs:11`. No setting yet.
- Example: a 29 x 2.3 in mountain bike wheel is about 2.30 m: speed and distance read about 8.5 %
  low. Fix: a setting, or learn it from GPS on outdoor rides.

### F17 RISK: imported activities mix two distances, and average heart rate counts zeros
- Code: an imported activity shows its source's distance (`core/src/summary.rs:259-266`) while
  splits, records and charts use the GPS track, so the splits do not add up to the total.
  Average heart rate is a plain mean of all point values (`summary.rs:186`, `288-294`): imported
  zeros (`core/src/gpx.rs:86`, `tcx.rs:101`, `fit.rs:87` keep 0) pull it down, and with uneven
  sampling ("smart recording") it is not a time average.
- Example: GPX heart rate 0, 150, 150, 150 at 1 s: average shown 112.5, expected 150.
- Fix: drop readings under 25 bpm on import (as `ble.rs` does live), and weight the mean by time.

### F18 RISK: activity "records" use running distances for every sport
- Code: `core/src/summary.rs:175-185` calls `stats::personal_records` (1 km to marathon) for any
  sport; the Records page uses 10/20/40/100 km for rides (`core/src/logbook.rs:152-157`).
- Example: a 45 km ride gets "Personal best: Marathon" on the Feed
  (`app/lib/personal_bests.dart`), while Records shows its 40 km time.
- Fix: choose the distances by sport in the summary too.

### F19 RISK (not reached by the UI today): logbook totals use today's UTC offset for every activity
- Code: `core/src/logbook.rs:35-37` with `app/lib/backend.dart:999`. After a clock change, a run at
  23:30 last winter moves to the next day (and maybe the next week or month). Weeks are ISO Monday
  weeks, while the rest of the app follows the region's week start (`app/lib/weeks.dart`).
  `stats::summarize` (`core/src/stats.rs:249-270`) groups by UTC. Neither is called from `app/lib`
  (only the fake backend), so nothing shows wrong today.
- Fix: before wiring them up, pass each activity's own offset (store it at record time) or do the
  grouping in Dart like the rest of the app.

### F20 RISK (small): split and best-effort times are pulled late by the 8 m dead zone
- Code: distance is counted in 8 m chunks (`core/src/track_filter.rs:203-216`), and split boundaries
  are interpolated inside the 1 s step where the chunk lands (`core/src/stats.rs:163-173`).
- Effect: each boundary is late by up to 8 m / speed. Middle splits cancel out; the first split is
  too long and the last too short by up to about 6 s at walking pace (about 3 s on average), up to
  about 2.7 s at 3 m/s. Hand derivation only.
- Fix: use the smoothed cumulative path length at each sample for splits (the dead zone only
  matters for standing still), or carry the uncounted remainder.

### F21 RISK: auto-pause can resume on its own after a gap in fixes
- Code: `core/src/live.rs:260-263`: when the speed filter restarts (a fix more than 30 s after the
  last, or a repeated time, `track_filter.rs:326`), `live_speed_ms` is None and is read as infinite
  speed, which ends an auto-pause and records a point while standing still.
- Fix: while auto-paused, treat an unknown speed as "still paused".

### F22 RISK: exports
- `core/src/fit.rs:246-249`: the session's total_timer_time is written as elapsed time, so tools that
  read timer time show pauses as moving. There is no lap message.
- Exported altitude is ellipsoid height (see F02).
- Per-record FIT distance is written only for device distance; other tools recompute GPS distance
  their own way, so their totals will differ from Waypoint's smoothed one (expected, worth a note
  in the export help).

### F23 RISK: calorie details
- `app/lib/calories.dart:70`: Keytel's heart-rate formula is used whenever the average is 90 or
  more, however little of the workout had heart rate (a strap that worked for 2 of 60 minutes
  sets the rate for all 60). Training load requires half the time (`training_load.dart:197-209`);
  calories should use the same rule.
- `calories.dart:31-35`: age is year minus birth year, up to a year off. Small.

### F24 RISK (small): live "Total time" and saved "Elapsed" differ
- Live is wall clock since Start (`core/src/live.rs:416`); saved is first to last recorded fix
  (`core/src/stats.rs:58-63`). With a 20 s wait for the first fix the live screen says 30:20, the
  saved activity 30:00. Explainable; worth one sentence in the docs.

### F25 RISK (small): repeated or backwards timestamps split the track
- `core/src/track_filter.rs:326` starts a new segment unless time strictly increases, so imported
  files with repeated timestamps lose the small step across each break. They are also flagged
  "time order". Low impact.

### F26 RISK: interval distances in miles use 1609 m
- `app/lib/interval_plan.dart:49`. 0.02 % short. Trivial; listed for completeness.

---

## 2. Docs that disagree with the code (DOC)

- D1 `app/lib/format.dart:393` says distance across a GPS gap is a straight line; the code drops it (F06).
- D2 `docs/metrics.md:9` says calories are "TBD"; they are implemented (`app/lib/calories.dart`:
  Keytel 2005, ACSM run and walk equations, Compendium METs) and not documented in metrics.md.
- D3 `docs/metrics.md:55` "Fastest kilometre" contradicts itself (F01).
- D4 `docs/metrics.md` has nothing on indoor distance (`core/src/indoor.rs`: odometer catch-up,
  10 s gap rule, treadmill climb), step length learning, the 2.105 m wheel, cadence stored as
  strides, average power counting zeros, or auto laps.
- D5 `docs/metrics.md:33` gives auto-pause for "run/walk/other" and ride; hike also uses 0.8/1.2.
- D6 `docs/metrics.md:29` describes UTC period summaries; the app groups weeks and days in local
  time in Dart, and the core logbook uses the current offset (F19).
- D7 `docs/metrics.md:8` lists normalised power and grade-adjusted pace as TBD; neither exists
  (fine, but the Power tile is average power only, and nothing says so).

---

## 3. Behaviours with no test (GAP)

| # | Behaviour | Where the test would go |
|---|---|---|
| G1 | fastest split with a 900-999 m final split, and with mile splits | `app/test/ui_polish_test.dart` |
| G2 | climb on a flat route with realistic GPS altitude noise; a known climb with noise | `core/src/stats.rs` tests |
| G3 | auto-pause at hiking speeds 0.6-1.1 m/s | `core/src/live.rs` tests |
| G4 | distance lost per auto-pause stop on a clean straight line | `core/src/live.rs` tests |
| G5 | quality flags on a noisy but honest walk | `core/src/track_filter.rs` tests |
| G6 | distance across a 60 s GPS gap | `core/tests/gpx_fixtures.rs` |
| G7 | a split with a pause inside it: saved vs live vs voice | core stats + `app/test` + `VoiceCuesTest.kt` |
| G8 | week card, time goals and calories for an activity with no distance | `app/test/progress_logic_test.dart`, `calories_cadence_test.dart` |
| G9 | max heart rate with one spike | `app/test/training_load_test.dart` |
| G10 | footpod and step-counter cadence conversion | new Kotlin unit test |
| G11 | pressed laps on the saved activity | `core/src/summary.rs` tests |
| G12 | auto-lap lengths on a 400 m track | `core/src/auto_lap.rs` tests |
| G13 | repeated and backwards timestamps in the filter | `core/src/track_filter.rs` tests |
| G14 | FIT session timer time | `core/src/fit.rs` tests |
| G15 | step-based indoor speed; wheel size | `ffi/tests/sensors.rs`, Kotlin |
| G16 | Keytel with little heart-rate coverage | `calories_cadence_test.dart` |
| G17 | logbook day and week across a clock change | `core/src/logbook.rs` tests |
| G18 | records chosen by sport in the summary | `core/src/summary.rs` tests |

---

## 4. Checked and correct (OK)

- Haversine with mean Earth radius 6,371,008.8 m (`core/src/stats.rs:16-22`).
- Average pace and speed = distance / moving time everywhere (not an average of paces).
- `clock()` rounds the total seconds first, so pace never shows "5:60" (`app/lib/format.dart:326-352`).
- Units: 1609.344 m per mile, 3.280839895 ft per m (`format.dart:320-321`), 3.6 km/h per m/s,
  2.2046226218 lb per kg (`body_sheet.dart:9`). `live_fields.dart:132` uses 3.28084 (fine).
- Split boundaries interpolate time, so a full split is exactly 1000 m or 1609.344 m; last split
  only when over 1 m (`stats.rs:146-185`). Best efforts interpolate the start (`stats.rs:189-216`).
- Moving time rule matches `metrics.md:25`.
- Keytel 2005 coefficients for men and women, kJ to kcal (`calories.dart:72-76`).
- ACSM running (0.2, 0.9, 3.5) and walking (0.1, 1.8, 3.5) at 5 kcal per litre (`calories.dart:90-95`).
- Climb work for cycling: (mass + 10 kg) x g x height / 0.24 (`calories.dart:110`).
- Tanaka 208 - 0.7 x age; Karvonen reserve; zone edges 40/70/85 % of reserve and 64/80/90 % of
  maximum; band middles (`training_load.dart:74-116`, `143-166`).
- Lucia TRIMP weights 1/2/3 and the coverage scaling; EWMA with 1 - e^(-1/42) and 1 - e^(-1/7);
  seeding from the first 28 days (`training_load.dart:201-226`, `418-457`).
- Calendar days counted on dates, so clock-change days count as one day (`format.dart:465-469`);
  week starts built with date arithmetic (`weeks.dart:14-15`).
- Heart rate from straps: 25-250 bpm and skin contact only (`ble.rs:20-23`); FTMS heart rate 0 dropped.
- BLE scaling: FTMS speed 0.01 km/h, distance u24 m, incline 0.1 %, elevation 0.1 m; RSC speed
  1/256 m/s, stride 1/100 m, distance 1/10 m; CSC 1/1024 s with counter wrap; power in watts
  (`core/src/sensors.rs`).
- Treadmill climb = belt distance x grade / sqrt(1 + grade^2) (`indoor.rs:142-145`).
- Heart-rate profile bands (`stats.rs:76-98`) match `metrics.md`.

Not reviewed: `core/src/same.rs` (joining copies of the same workout), `core/src/edit.rs` (trim
and edits), route time estimates (`core/src/route.rs`), Health Connect writing.

---

## 5. Known-answer fixture tests for the follow-up job

Each expected value is worked out by hand from the input; none comes from running the code.

| # | Name | Input | Expected | How derived |
|---|---|---|---|---|
| T1 | `fastest_split_ignores_partial_last_km` | splits 1000 m 300 s, 1000 m 300 s, 950 m 290 s | split 1 (5:00 /km) | 290/0.95 = 305.3 s/km is slower than 300 |
| T2 | `fastest_split_miles` | 1609.344 m 480 s, 1609.344 m 470 s, 1000 m 300 s | split 2, "7:50 /mi" | 300 s x 1.609344 = 482.8 s/mi > 470 |
| T3 | `haversine_one_degree` | (0,0) to (1,0) and (0,0) to (0,1) | 111,195.08 m both | 6,371,008.8 x pi / 180 |
| T4 | `clean_line_km_splits_exact` | due north at 3.0 m/s, 1 fix/s, 2010 s, no noise | 6 full splits of 333.3 s (+-0.5 s, first one too), then a 30 m split | 1000 / 3 = 333.33 s; 6030 m total |
| T5 | `split_with_pause_inside` | as T4, but 60 s standing still at 1500 m with Pause/Resume journaled | km 2: 393.3 s elapsed, 333.3 s moving (owner picks which is shown) | 333.3 + 60 |
| T6 | `gps_gap_bridged` | as T4, fixes missing from 600 s to 660 s | 6030 m +-1 % if gaps are bridged (today about 5850 m) | 3 m/s x 2010 s; gap is 180 m |
| T7 | `auto_pause_loses_no_distance` | LiveRecorder Run, straight line 3 m/s, ten 30 s stops | distance = 3 m/s x moving seconds, +-1 % | constant speed |
| T8 | `hike_slow_climb_after_stop` | LiveRecorder Hike: 60 s at 1.3 m/s, 30 s still, 600 s at 1.0 m/s | about 678 m, moving about 660 s | 78 + 600 m; 60 + 600 s |
| T9 | `noisy_walk_not_flagged` | `sim::loop_path(1.35, 1800)` with `Noise(1, 3.0, 60.0, 1.5)` | `quality_flags` empty | an honest walk |
| T10 | `flat_route_noisy_altitude` | flat track, altitude 100 m + fixed-seed Gaussian noise sigma 3 m at 1 Hz, 3600 s | gain under 10 m | truth 0 m |
| T11 | `known_climb_noisy_altitude` | altitude rising 0 to 100 m over 1000 s, plus sigma 3 m noise | gain 100 +-5 m, loss under 5 m | truth 100 / 0 |
| T12 | `acsm_run` | run 10 km, 50 min, climb 100 m, 70 kg, no HR | 792.75 kcal | (0.2x10000 + 0.9x100 + 3.5x50) x 70 x 5 / 1000 |
| T13 | `acsm_walk` | walk 5 km, 60 min, climb 50 m, 80 kg | 320 kcal | (500 + 90 + 210) x 80 x 5 / 1000 |
| T14 | `ride_met_bands` | 70 kg, 1 h at 25.0, 31.0 and 33.0 km/h, flat | 700, 840, 1106 kcal | 10, 12, 15.8 MET x 70 |
| T15 | `keytel_low_coverage` | 60 min run, HR on 2 min only at 150 | not heart-rate based (same 50 % rule as load) | rule choice |
| T16 | `zones_by_max_and_reserve` | max 190; max 190 with rest 50 | 122/152/171; 106/148/169 | 190x0.64 = 121.6; 50 + 140x0.4 = 106 |
| T17 | `trimp_three_zones` | 10 min easy, 20 moderate, 5 hard, moving 35 min | 65 | 10 + 40 + 15 |
| T18 | `trimp_strap_dropout` | 30 min easy with HR in a 60 min workout | 60 | 30 x 60/30 |
| T19 | `ewma_one_day` | seed 0, one day of load 100 | fitness 2.353, recent 13.31 | 100(1-e^(-1/42)), 100(1-e^(-1/7)) |
| T20 | `max_hr_spike` | age 40, one activity max 225 from a single sample, others peak 182 | 182 (or 180 from age) | a single sample is not a peak |
| T21 | `footpod_cadence` | 170.0 and 171.0 spm | stored 85 and 85 or 86; shown 170, 170 or 172 | half of steps |
| T22 | `step_indoor_speed` | 180 spm for 600 s, step 0.95 m | 1710 m | 3 steps/s x 0.95 x 600 |
| T23 | `wheel_speed` | one wheel turn per 1024 ticks, 2.105 m | 2.105 m/s = 7.578 km/h | circumference per second |
| T24 | `treadmill_climb` | 300 m at 10 % | 29.85 m | 300 x 0.1 / sqrt(1.01) (exists) |
| T25 | `pace_and_units` | 1000 m in 359.6 s; 1609.344 m in 479.5 s; 304.8 m | "06:00 /km", "08:00 /mi", 1000 ft | rounding then formatting |
| T26 | `best_effort_skips_pause` | 3 m/s for 2 km, 120 s stop, 3 m/s for 2 km | best 1 km = 333.3 s | the fastest 1 km does not cross the stop |
| T27 | `auto_lap_track` | ten 400 m laps of an oval at 4 m/s, clean | each lap 400 +-2 m, 100 +-0.5 s, lap 1 included | geometry |
| T28 | `duplicate_timestamps` | T4 with every 100th fix repeated (same time, same place) | 6030 m, same as T4 | no new distance |
| T29 | `avg_hr_ignores_zero` | GPX HR 0, 150, 150, 150 at 1 s | 150 | zero is no reading |
| T30 | `active_time_without_distance` | HR-only 45 min import | week card and time goal +45 min; calories from Keytel | elapsed fallback |
| T31 | `pressed_laps_saved` | journal with Lap at 300 s and 600 s on T4 | laps 900 m, 900 m, rest | 3 m/s x 300 s |
| T32 | `logbook_dst_day` | Europe/London, run at 23:30 on 15 Jan, viewed in July | day 15 Jan | per-activity offset |

---

## 6. What needs the owner

1. Outdoor tests (`docs/accuracy-testing.md` field protocol), now with numbers to compare:
   - A flat loop and a route with a known climb, on the A13 and the S20 FE: climb (F02).
   - A slow uphill hike with a stop: does the recording carry on (F03)?
   - A city run with many stops against a watch: distance lost per stop (F04).
   - A noisy walk: does it get the "GPS jump" warning (F05)?
   - A footpod run: cadence against the footpod's own app (F10).
   - An indoor run on steps on the A13 and the tablet: distance and any false auto-pauses (F15).
2. Decisions:
   - Splits: elapsed or moving time (F07)?
   - Bridge GPS gaps with a straight line, or keep dropping them and change the text (F06)?
   - Auto-pause speeds for walk and hike (F03).
   - Whether to add a wheel-size setting now (F16).
