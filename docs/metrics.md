# Metrics and formulas (DRAFT)

All derived numbers are computed on-device and labeled as estimates where applicable. Formulas get filled in as each is implemented, with a source.

- Epley 1RM estimate: `1RM = w * (1 + reps / 30)` (estimate)
- Training Load (CTL/ATL/TSB): TBD, documented open formulas (TRIMP-style, exponentially weighted 42/7-day)
- Grade-adjusted pace: TBD, cite published model
- Normalized power: TBD (30 s rolling average, 4th-power mean)
- Calories / estimated power: TBD, always labeled "estimated"

## Implemented in waypoint-core (Phase 1 groundwork)
- **Distance:** measured along a smoothed path, not between raw fixes (core/src/track_filter.rs). Summing raw fixes adds the second-to-second GPS wobble as distance; on a budget phone at walking pace it added about 8% to a real walk, and far more with noisier fixes. Steps:
  1. A constant-velocity Kalman filter per axis (east and north, metres) treats each fix as the true position plus noise of 5 m (stored points carry no accuracy, so one value is used). Acceleration noise is 0.3 + 0.2 x speed^2 (m^2/s^3), so the filter follows a cyclist round a bend but ignores a walker's wobble.
  2. Each position is corrected with the next 10 fixes (fixed-lag Rauch-Tung-Striebel smoother). Looking both ways removes the overshoot a one-way filter adds at bends.
  3. Distance is the great-circle (haversine, Earth radius 6,371,008.8 m) distance between smoothed positions, counted only once the path has moved at least 8 m from the last counted point. At the end of a segment the remainder is counted.
  4. Segments break at a pause, resume, crash-resume or a gap over 30 s; distance is never joined across a break.
  Raw points are stored unchanged. Live recording runs the same steps about 10 seconds behind and shows a provisional estimate for those seconds, so the saved total equals the live total. Samples without positions use the device's cumulative distance.
  Measured on simulated phone noise (fixed seeds, core tests): a 2.4 km walk with 1.5 m jitter reads +0.9% (raw sum +126%); 2.5 m jitter +1.8% (raw +250%); a noisy ride -0.3% (raw +10%); clean tracks from 1.35 to 12 m/s within 1%; 10 minutes standing still with 2.5 m jitter adds 35 m.
- **Elapsed time:** last sample time minus first sample time. (Moving time and auto-pause: TBD.)
- **Elevation gain/loss:** a sample only counts when it differs from the last counted height by at least 3 m (noise filter). DEM correction: TBD, tolerance to be documented in accuracy-testing.md.
- **Data-quality flags:** GPS gap (samples more than 30 s apart), GPS jump (implied speed above a per-sport limit: run 12 m/s, walk/hike 4, ride 25), time-order problem (timestamps not increasing), too few points. Flags describe the data; they are not a cheating verdict.
- Stored sensor values (HR, cadence, power) are kept exactly as reported, never smoothed.

## Added in Phase 1
- **Moving time:** sum of sample intervals shorter than 30 s where both the raw step and the smoothed speed (displacement of the smoothed path over the last 10 s) are at least 0.5 m/s. The raw check keeps a truly still interval out; the smoothed check keeps GPS wobble alone out. Auto-pause uses the smoothed forward speed of every accepted fix. Where the app counts time (This week, goals, Your week, training load, calories), an activity counts its moving time, or its whole time when it was typed in or has no moving time at all (a gym session with heart rate only) (2026-11-11, audit F08).
- **Splits:** boundaries every 1000 m (or 1609.344 m for miles) found by linear interpolation of time between samples; a final shorter split is included if more than 1 m remains. Split times are moving time (pauses and stops left out), the same as the live splits, the voice cues and the average pace, so the splits add up to the moving time (changed 2026-11-11, metrics audit F07).
- **Best efforts / personal records:** fastest time to cover a target distance anywhere in the track (sliding window with interpolation) for 1 km, 5 km, 10 km, half marathon (21,097.5 m) and marathon (42,195 m). Activities with data-quality flags should not be used for records.
- **Distance source:** GPS positions when present, otherwise the device-reported cumulative distance (treadmill, trainer); the source is always to be labeled in the UI.
- **Period summaries:** count, distance, moving time and elevation gain grouped by UTC calendar month or year of the activity start.

## Recorder (waypoint-core::recorder)
- **Journal:** append-only file of framed records (length, payload, CRC-32). Recovery keeps all complete, valid records and drops a damaged tail; resuming cuts the tail first. Tested by truncating at every byte position and by corrupting a byte mid-file.
- **Auto-pause:** pauses when speed stays below the stop speed for 5 s (run and other 0.8 m/s, walk and hike 0.5 m/s, ride 1.5 m/s); resumes at 1.2 m/s (walk and hike 0.7 m/s, ride 2.0 m/s). The gap between stop and resume speeds prevents flicker. Walk and hike are lower so a steep, slow climb keeps recording (2026-11-11, audit F03). On resume, the last fix taken while standing still starts the new stretch, so the metres covered before the resume speed is reached are counted (audit F04).

## Routes (waypoint-core::route)
All of these are **estimates**, shown as such in the app.

- **Distance:** sum of great-circle distances between consecutive route points.
- **Climb (ascent and descent):** same fixed 3 m threshold filter as activities. Hand-drawn routes have no elevation, so their climb is "unknown", not zero, and they only appear under "Any elevation" when filtering.
- **Route from an activity:** only the longest unbroken stretch of GPS samples is used (a stray far-away fix or a pause jump never becomes part of the route), and points closer than 5 m to the previous kept point are dropped.
- **Difficulty:** effort = (distance in km + climb in metres / 100) x sport factor, where the factor is 1.0 on foot and 0.3 for cycling. Under 5 is Easy, under 12 is Moderate, 12 and over is Hard. So 100 m of climb counts as 1 km on foot.
- **Time estimate:** distance times a typical pace plus a climbing allowance. Run: 6:00 per km plus 3 s per metre climbed. Walk and hike: 12:00 per km plus 6 s per metre (Naismith-style). Ride: 2:00 per km plus 1.2 s per metre. These are rough guides for an average person and do not use the user's own pace yet.
- **Map filter bands:** length under 5, 5 to 10, 10 to 20 and over 20 km (or 3, 6 and 12 miles); climb flat under 50 m, rolling 50 to 200 m, hilly 200 m and over.

## Activity analysis (app/lib/analysis.dart)
Everything here is computed on the phone from the recorded data and is labelled an **estimate** where it depends on an assumption.

- **Heart-rate zones:** your three zones from Training load (below), never bands of the highest
  reading in that one activity. Time per zone comes from the core's heart-rate profile, the same
  minutes the activity's load counts; an older activity without one uses its chart samples (each
  sample counts for the interval since the one before; intervals over 10 s and missing readings
  are left out). Light time (under easy) is shown under the card and not counted. No zones under
  a minute of heart rate, or for an activity typed in by hand. The sentence under the card says
  where the maximum came from and whether the resting rate was used.
- **Fastest kilometre (or mile):** the full split (the whole unit, within 1 m) with the fastest pace. Needs at least two full splits; one split is not a contest. A short final split is never the fastest (2026-11-11, audit F01).
- **Same-route history:** another recorded GPS activity counts as the same route when it has the same sport, starts within 150 m of this one, ends within 150 m of this one, and its distance is within 15 percent of this one. Hand-entered activities never match. Newest first. The time difference is moving time.
- **Share card, hide start and finish:** removes the points within 200 m (along the track) of the start and of the end before drawing. If the track is shorter than 450 m nothing is drawn. This is a convenience, not a privacy guarantee: the shape and the picture's other details can still identify a place. Real privacy zones arrive with sharing.
- **List view track:** the Log and Feed receive at most 80 points of each track (evenly spaced, always including the first and last point), enough for a thumbnail and for same-route matching. The full track and the charts load only when an activity is opened.
- **Default activity names:** "Morning", "Afternoon", "Evening" or "Night" plus the sport, by the local start hour: 5 to 11, 12 to 16, 17 to 20, otherwise night. Names can be changed in Edit.

## Training load (app/lib/training_load.dart, core stats.rs hr_seconds)
Worked out on the phone from your own activities. Built to be conservative (an estimate never
flatters) and plain to read. A guide for looking after yourself, not medical advice. Why this
model: docs/adr/0016-training-load-model.md.

- **Heart-rate profile (core):** for each activity, the seconds spent in each 5 bpm band from 60 to
  220 bpm (32 bands; readings of 220 to 250 bpm count in the top band). Each reading counts for
  the time since the one before; gaps over 10 s, the jump across a pause, and readings under 60 or
  over 250 bpm are left out. Each band is placed in a zone by its middle (152.5 bpm for 150 to
  155), so a reading is at most 2.5 bpm from where it counts.
- **Maximum heart rate:** yours, if set in You > Your body (120 to 230 bpm). Otherwise the higher of
  the age estimate, 208 - 0.7 x age (Tanaka, Monahan and Seals, 2001), and the highest heart rate
  held for 30 seconds in the last 365 days (the best average over any 30 s stretch with readings
  covering at least 20 s; activities typed in by hand and values outside 120 to 230 bpm are left
  out); a held peak shows the heart can reach it, while a single reading can be a strap glitch
  (2026-11-11, audit F09). With neither, 190 bpm.
- **Resting heart rate (optional):** set in You > Your body (30 to 110 bpm, at least 40 bpm under
  the maximum; otherwise refused there, and ignored if the maximum later changes so the gap is
  under 40).
- **Three zones (Seiler's three-zone model, placed with ACSM intensity bands):** with a resting
  rate, from the heart-rate reserve (maximum - resting; Karvonen): easy from 40 % of the reserve,
  moderate from 70 %, hard from 85 %. Without one, from the maximum alone: easy from 64 %,
  moderate from 80 %, hard from 90 % (the usual equivalents). Each boundary is rest + reserve x
  share (or maximum x share), rounded to the nearest bpm; a reading at or above it is in the
  higher zone. Under easy is light activity: shown, never counted. The true thresholds (VT1, VT2)
  differ between people; these are the standard approximations, and a lab or field test is the
  only way to place them exactly.
- **A workout's load, with heart rate (Lucia's TRIMP, 2003):** easy minutes x 1 + moderate x 2 +
  hard x 3. Used when heart rate covers at least 2 minutes and half of the moving time; the
  uncovered part (a strap that dropped out) counts at the same rate: load x moving time / time
  with heart rate.
- **Without heart rate, with your rating (session RPE; Foster, 2001):** "How hard was it?" on the
  Save and Edit screens, 1 (very easy) to 10 (maximal), the Borg CR-10 scale. Load = moving
  minutes x rating x 0.3, so a 10 weighs like the hard zone (3 a minute) and a 3 (moderate) a
  little under easy. Shown as "from how hard you said".
- **Without either (estimate):** moving minutes (the whole time for one typed in by hand) times a
  low weight for the sport: run and swim 1.0 (easy), ride 0.9, hike 0.8, strength and other 0.7,
  walk 0.5, yoga 0.3. For a sport with distance, times its pace against your usual: its average
  moving speed / the median of your activities of that sport in the last 180 days (each over
  500 m and 5 minutes; at least 5 of them), kept between 0.75 and 1.5. Pace never changes a load
  from heart rate or a rating. Shown as "estimated from time and pace".
- **Fitness and Recent (fatigue in the research):** exponentially weighted averages of each
  calendar day's total load, fitness over 42 days and recent over 7: each day,
  x = x + (load - x) x (1 - e^(-1/days)). Both are in load points per day: fitness 40 means your
  usual day over about six weeks was worth 40 easy minutes. On screen the second is called
  "Recent", not "Fatigue": it is how much you did lately, not how tired you feel, and the word
  fatigue made people read it as a tiredness score. They start at most 400 days back. On the day
  of the first activity both start at your typical day, the average daily load of your first 28
  days (or of the days so far), not at zero: from zero the six-week average takes months to
  fill, so a month of perfectly steady training would read as a big jump.
- **Fitness as time:** the page turns fitness into easy time a week (fitness x 7 minutes),
  rounded to the half hour, or to 5 minutes under an hour: fitness 13 is "about 1.5 easy hours a
  week".
- **What you are used to:** your fitness, or 20 a day if that is higher (about 2.5 easy hours a
  week, close to the 150 minutes a week health guidelines advise). A jump to an amount of
  exercise this small is never a warning.
- **Change:** (recent / used to - 1) x 100, at the end of the day (today's training included). Plus
  means more than usual: +21 % is 21 % more. In the research's terms it is (acute to chronic
  ratio - 1) x 100: +30 % is a ratio of 1.3, the top of the range linked to fewer injuries (0.8 to
  1.3; Gabbett 2016, Williams and others 2017), though the exact safe range is disputed. The
  sentence under the word says it in words: "Recently you did 21% more than usual", or "2.4 times
  your usual" from +100 %. (Until 2026-11-08 this was "form", the same figure with the sign the
  other way round: minus meant more. Read as a score, minus looked bad and plus good, the reverse
  of what it meant.)
- **The words:** over 20 % less than usual "Rested", 5 to 20 % less "Fresh", from 5 % less to 10 %
  more "Steady", 10 to 30 % more "Building", over 30 % more "Big jump". The page shows them as a
  scale, less to more, with the current one marked. Big jump replaced "Very tired": the words
  describe how much you did against your usual, never how you feel, which the app cannot know.
  Its advice says "easier days help" and nothing stronger.
- **Light:** shown instead of a word when both fitness and recent are under 20 a day; the change
  is a dash (a share of a small amount says nothing) and the scale is not shown.
- **Still settling:** shown instead of a word, with a dash for the change, until 28 days have
  passed since the first activity.
- **Change past +200 %:** written ">+200%"; the word (big jump) already says it. The least it can
  be is -100 % (nothing lately).
- **What to aim for (on the page):** fitness of 20 or more, raised a little at a time; Steady or
  Building most weeks (up to 30 % more than usual), Fresh before a race; a few Big jump days in a
  hard week are fine, weeks of them are not.
- **Each workout's source:** "from heart rate", "from how hard you said (n of 10)", "estimated from
  time and pace" (your usual pace was known) or "estimated from time and sport".
- **How much rests on measurement:** the Training load page says how many of the workouts in the
  last 42 days had heart rate; when under half did, the card and the page say the numbers are
  mostly estimated and a rough guide.

### Sources
- Seiler, S. and Kjerland, G. O. (2006), three intensity zones anchored at the two ventilatory
  thresholds.
- American College of Sports Medicine, Guidelines for Exercise Testing and Prescription:
  moderate 40 to 59 % of heart-rate reserve, vigorous 60 to 89 %.
- Karvonen, M. J. and others (1957), heart-rate reserve.
- Tanaka, H., Monahan, K. D. and Seals, D. R. (2001), maximum heart rate = 208 - 0.7 x age.
- Lucia, A. and others (2003), the three-zone TRIMP; Wallace, L. K. and others (2014) found it
  among the most reliable heart-rate load measures.
- Foster, C. and others (2001), session RPE; it correlates with heart-rate load (r about 0.6 to
  0.9 across studies).
- Banister, E. W. (1975 onwards), fitness and fatigue as two averages; Williams, S. and others
  (2017), exponentially weighted averages for the acute to chronic ratio.

## Sports (core/src/sports.rs, core/src/counted.rs; ADR 0026, 2026-11-12)

One table holds every sport's honesty rules; the full list with each Compendium code is in
`docs/plan-stage5.md` section 3a, and the same values are in `sports.rs` (`calorie_source`).

- **Distance counted only where it can be measured** (`counted::distance_m`): GPS or a device
  for sports that cover ground; nothing for court sports (basketball, tennis, pickleball,
  badminton, volleyball), where GPS error is as large as the court, and nothing for sports that
  do not cover ground (strength, yoga, climbing and the rest). Totals in the Log, Progress and
  records use the same rule.
- **Lifts** (downhill skiing, snowboarding; `counted::lift_ranges`): heights are averaged over
  30 s either side; a lift is a rise of at least 40 m lasting at least 60 s, climbing at least
  0.3 m/s on average and moving no faster than 9 m/s over the ground (skinning or walking up
  is about 0.1 to 0.2 m/s and stays in). Short flat or noisy stretches (under 20 s and 3 m
  below the highest point so far) do not end a lift. Lifts are left out of distance, moving time
  and speed; totals add up the stretches between lifts one by one, so a lift's time or ground
  never joins a run. Metres up on lifts and down on runs use the usual climb rule on the samples
  (smoothing would round off every lift's ends). A run is a stretch that drops at least 30 m.
  Without heights, nothing is left out and the summary says lifts could not be told apart.
  Splits per kilometre are not given for downhill sports.
- **GPS jump limits** per sport (`jump_ms`): the launch sports keep theirs (run 12 m/s, walk
  and hike 4, ride 25, others 30) except swimming, now 4 m/s (2.4 m/s is the world record); new
  sports from 4 m/s (snowshoe, golf on foot) to 45 m/s (downhill skiing).
- **Records:** best efforts only in sports with trustworthy GPS distance (run, ride, walk, hike,
  swim); the biggest-climb record only in sports where climbing is the person's own effort.
- **Imports:** FIT sport and sub-sport numbers, Strava types and GPX words map through the
  table (`sports::from_fit`, `sports::from_word`). Strava "Workout" now imports as Other (it was
  Strength) and "CrossFit" as Circuit training; "Pilates" as Pilates (was Yoga).

- **VR workouts** (sport 39, `vr`, 2026-11-26; docs/plan-vr-fitness.md): calories are the
  2024 Compendium value for the kind of game times weight and time (1 MET = 1 kcal per kg per
  hour): rhythm game (Beat Saber style) 5.0 (22280; lab studies measured Beat Saber at about 5.7
  to 6.3 kcal a minute), boxing or fitness app (Supernatural, FitXR style) 8.3 (02280), dance or
  full-body game 7.5 (22320), light game 4.0 (22240). No kind chosen yet counts as rhythm game.
  The heart-rate formula (Keytel) is never used: arm-heavy play raises heart rate more for the
  same energy, so it overstates. Heart rate still gives zones and Training Load, and the activity
  page says that wrist readings can lag or jump during fast arm swings. FIT sport 10 (training),
  sub-sport 58 (virtual activity); Health Connect has no VR type, so it is written as Other
  workout.

## Strength, pool swims and session plans (Stage 5, 2026-11-13; core workout.rs, model.rs)

- **Sets** count every ticked set, warm-ups included (they were done); **volume** is weight
  times reps over ticked sets that are not warm-ups. Bodyweight sets add reps, not volume.
- **Estimated 1RM** (Epley): weight × (1 + reps ÷ 30) for 2 to 12 reps; a single is the weight
  itself; none outside 1 to 12 reps or without a weight. Always labelled an estimate, with the
  set it came from.
- **Records per exercise:** heaviest weight, best estimated 1RM, most reps (and the weight they
  were at), best session volume, longest hold. Warm-ups never count; none on a first session;
  most reps only for bodyweight work.
- **Weights** are stored in kilograms at full precision and shown in pounds by conversion, so a
  typed 135 lb shows as 135 lb again. Steps: 2.5 kg or 5 lb.
- **Rest** defaults by exercise (the library's rest_s); the rest-over signal is an alarm-type
  vibration, so it comes through with the phone on silent.
- **Pool swim:** distance is lengths × the pool's length, never typed separately; pace per 100 m,
  or per 100 yd for a pool measured in yards. Pools of 10 to 100 m only.
- **Session plans:** each block is a timed step for the recording's coach, counted on the
  recording's own (unpaused) clock.
- **Health Connect:** a strength set becomes a segment ending when it was ticked, lasting its own
  time or about 4 s a rep (at least 20 s), never overlapping the set before. **FIT:** the same
  sets as `set` messages with the FIT exercise category where one fits.

- **Imported sets (FIT):** active `set` messages become sets in the order done, one exercise per
  run of the same FIT category, named by the category; rest sets give the rest time. Weights over
  600 kg and reps over 1000 are not believed; a set with no reps counts its time. At most 5000
  sets and 200 exercises are read from one file.
- **Stair climber:** climb and floors are the machine's own counts from the start of the
  recording; after a pause, a reset of the machine, or a jump of more than 10 m or 3 floors in a
  second, counting carries on from where it was, never going down.
