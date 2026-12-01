# Plan: Stage 5, more exercises (2026-11-12)

Status: **approved to build.** The owner put the project lead in charge of Stage 5 (2026-11-12:
"I'll let you pick for what is best for us and clients and users of the app, you are in charge of
phase 5"). The decisions below are the project lead's, with the reasons. Mock-ups:
`docs/design/wireframes/stage5-screens.html`. Design record: ADR 0026.

Stage 5 in `docs/work-order.md`: (1) sport definitions beyond the launch seven; (2) strength
logging with an exercise library, sets, reps, weight, rest timer, estimated 1RM; swim and yoga
flows. PLAN.md 7A and 18.3 ask for a **data-driven sport definition**, so new sports are added as
data, not as code in every screen.

## 1. Decisions

| # | Question | Decision | Why |
|---|---|---|---|
| 1 | Exercise library | **Write our own**: about 200 exercises, released as CC0 (public domain), with our own muscle drawings and no photos | Hosting clients (stage 10) and F-Droid (stage 9) get a library with no strings: no attribution screens, no share-alike rule passed on to them, no assets of unclear origin. One consistent voice and plain words, which wger's user-written entries do not have. No personal data inside (some wger author fields are email addresses). Small, so it ships in the app and works offline. wger stays possible later as an optional import of its CC0 entries only. |
| 2 | Sports | **39 sports in nine groups** (table in section 3), plus **Other with your own name** ("Other: Fencing") | Covers what people actually record, keeps the picker short enough to scan, and nobody is left without a way to name their sport. More can be added later as data. |
| 3 | Wheelchair | **Yes, in the first batch**, with its own speed limits and calories | A fitness app for everyone should not make wheelchair users log "Other". It costs one table row. |
| 4 | Where strength starts | **From Record**: pick Strength, Start opens the workout; routines are listed before you start | Every workout starts in the same place. No new tab, so the five tabs stay as approved. |
| 5 | Storage format | **Keep the old sport numbers and add an "extras" section** to the stored activity (section 4) | New sports and workout logs must never make older activities, older backups or an older phone fail to open (the risk found on 2026-11-12, fixed in d684037). |
| 6 | Sync of routines and your own exercises | **One sealed item of a new kind, `strength`**, holding all routines and custom exercises | The server learns only that the item exists and its size; one item instead of one per routine shows less. No server change is needed (the server accepts any lowercase kind word). |
| 7 | Server | **No server rebuild in the first round.** New sports cannot make public segments, public routes or club challenges until the server learns them in a later rebuild (backup and the owner's OK first) | Keeps the live server untouched while the phone side is built and tested; the app says plainly why the option is missing. |

## 2. How sports work today (checked 2026-11-12)

- Core (`core/src/model.rs`): `enum Sport { Run, Ride, Walk, Hike, Swim, Strength, Yoga, Other }`.
  Activities are stored with postcard, which writes **the sport's position in that list**, not its
  name. File names, FIT codes (`fit.rs`), GPX/TCX names and the Strava import each have a `match`.
- Bridge (`ffi/src/api.rs`): sports cross as numbers 0 to 7 (`sport_code`, `sport_from_code`).
- App: `sportKeys` and `sportLabels` in `models.dart` are lists indexed by those numbers, used in
  12 files. Settings are saved by number (recent sports, each sport's Options, data fields).
- Server (depends on the core crate): sees a sport only on public segments, public routes and
  challenges. `segments.rs` keeps its own list and a fastest believable speed per sport.
- Calories, Health Connect write-back, share cards, Progress and Training Load each pick by sport.
- No strength logging: a Strength activity is a timer with heart rate.

## 3. The sport table

One table in the core (`core/src/sports.rs`), shared by the phone (sent to the app as JSON at
start) and the server (same crate). Every place that has its own `match` today reads the table.

**Each sport has:** number (stable forever), key, name, group, Phosphor icon, how it records
(GPS, indoor, or either with the Indoors switch), main number (pace per km/mi, pace per 500 m,
pace per 100 m/yd, speed, or time), whether distance and climb count, whether descent is shown
instead of climb, auto-pause default, fastest believable speed (data-quality flag and segments),
variants, MET value or speed-to-MET steps from the **2024 Compendium of Physical Activities**
(each cited by its Compendium code in `metrics.md`; calories always labelled estimates), Training
Load factor for workouts without heart rate, FIT sport and sub-sport, Health Connect exercise
type, GPX type word, TCX sport, Strava type names (for imports), Health Connect types that map to
it (for imports), search words.

**Numbers 0 to 7 never change** (old activities and settings use them). New sports take 8 up.

| No. | Key | Name | Group | Records | Main number | Notes |
|---|---|---|---|---|---|---|
| 0 | run | Run | On foot | GPS or indoor | pace | variants: road, trail, treadmill (indoor) |
| 1 | ride | Ride | Wheels | GPS or indoor | speed | variants: road, gravel, mountain, e-bike, indoor; e-bike rides never post segment efforts |
| 2 | walk | Walk | On foot | GPS or indoor | pace | |
| 3 | hike | Hike | On foot | GPS | pace | |
| 4 | swim | Swim | Water | pool (no GPS) or open water (GPS) | pace per 100 m/yd | section 7 |
| 5 | strength | Strength | Gym and machines | indoor | time | workout logger, section 5 |
| 6 | yoga | Yoga and mobility | Mind and body | indoor | time | session plan, section 8 |
| 7 | other | Other | Other | either | time | optional name of your own |
| 8 | wheelchair | Wheelchair | Wheels | GPS or indoor | speed | |
| 9 | inline_skate | Inline skate | Wheels | GPS | speed | |
| 10 | rowing | Rowing | Water | GPS | pace per 500 m | the rowers' own unit |
| 11 | kayak | Kayak | Water | GPS | speed | |
| 12 | canoe | Canoe | Water | GPS | speed | |
| 13 | sup | Stand-up paddle | Water | GPS | speed | search: SUP, paddleboard |
| 14 | surf | Surf | Water | GPS | time | distance shown, not main |
| 15 | ski_alpine | Downhill ski | Snow and ice | GPS | speed | descent instead of climb; auto-pause off |
| 16 | ski_xc | Cross-country ski | Snow and ice | GPS | speed | search: XC, nordic |
| 17 | snowboard | Snowboard | Snow and ice | GPS | speed | as downhill ski |
| 18 | snowshoe | Snowshoe | Snow and ice | GPS | pace | |
| 19 | ice_skate | Ice skate | Snow and ice | GPS or indoor | speed | |
| 20 | hiit | HIIT | Gym and machines | indoor | time | interval plan available |
| 21 | indoor_rower | Indoor rower | Gym and machines | indoor | pace per 500 m | distance from an FTMS rower when paired |
| 22 | elliptical | Elliptical | Gym and machines | indoor | time | distance from an FTMS cross trainer when paired |
| 23 | stair_stepper | Stair stepper | Gym and machines | indoor | time | |
| 24 | circuit | Circuit training | Gym and machines | indoor | time | interval plan available |
| 25 | pilates | Pilates | Mind and body | indoor | time | session plan |
| 26 | stretching | Stretching | Mind and body | indoor | time | session plan |
| 27 | dance | Dance | Mind and body | either | time | |
| 28 | climbing | Rock climbing | Climbing | either | time | |
| 29 | bouldering | Bouldering | Climbing | indoor | time | |
| 30 | soccer | Soccer | Team and racket | either | time | search: football |
| 31 | basketball | Basketball | Team and racket | either | time | |
| 32 | tennis | Tennis | Team and racket | either | time | |
| 33 | pickleball | Pickleball | Team and racket | either | time | |
| 34 | badminton | Badminton | Team and racket | indoor | time | |
| 35 | volleyball | Volleyball | Team and racket | either | time | |
| 36 | golf | Golf | Team and racket | GPS | time | distance walked shown |
| 37 | martial_arts | Martial arts | Team and racket | indoor | time | |
| 38 | boxing | Boxing | Team and racket | indoor | time | |

Fastest believable speeds, auto-pause defaults and MET values are set in WP1 from the Compendium
and checked by a test that every sport has every field. Sport-specific extras (ski runs and lifts,
stroke rate, golf holes, waves) come in later rounds, one sport at a time.

### 3a. Honest numbers, sport by sport (owner, 2026-11-12: "as honest and accurate as possible")

Rules that apply to every sport:
1. **A number is shown only if it was measured or comes from a published formula**, and it says
   which ("From your heart rate", "From the time and your weight", "Estimated"). Nothing is
   invented to fill a screen.
2. **Distance only where it can be measured.** GPS distance for sports that cover ground; machine
   distance (Bluetooth FTMS) for indoor machines; on a court (tennis, pickleball, badminton,
   volleyball, basketball) GPS cannot measure honestly at that scale, so no distance is shown,
   only time, heart rate and calories. Sports without movement over ground (strength, yoga,
   climbing) never show distance.
3. **Location only where it measures something.** Sports without a distance (courts, gyms,
   climbing, dance) record without GPS at all: no battery spent, and no map of your local court
   or crag.
4. **Calories:** the Keytel heart-rate formula only for steady aerobic sports, where it was
   validated. For lifting, yoga, Pilates, stretching, climbing, bouldering, swimming, surfing,
   downhill skiing, snowboarding and wheelchair sports, heart rate rises for other reasons (holding
   weight, cold water, fear, a smaller working muscle mass) and the formula overstates, so these
   use the Compendium value even with a strap. Other without heart rate shows no calories: there
   is no honest figure for an activity we know nothing about.
5. **Compendium values with their codes** (2024 Adult and Wheelchair Compendiums), by speed where
   the Compendium gives speed bands. Listed in `metrics.md` with each code.
6. **Moving time means moving.** Downhill skiing and snowboarding: chairlift and gondola rides are
   detected (a steady climb of 40 m or more at lift speed) and kept out of distance, moving time,
   speed and calories, as the Compendium's "active time only" values require; they are shown
   separately ("6 lifts, 1,830 m up"). Runs and descent come from the rest.
7. **Glitch limits per sport:** a GPS jump is flagged above a speed no person in that sport
   reaches (downhill skiing 45 m/s, rowing 8 m/s, snowshoeing 4 m/s, and so on).
8. **Records stay honest:** personal bests by distance only for sports with trustworthy GPS
   distance; nothing entered by hand counts; e-bike rides never post segment efforts.
9. **Training Load without heart rate:** low on purpose, as now. New sports use the Compendium
   MET divided by 8 (capped at 1), so a walk-level sport never flatters.
10. **Strength:** volume and reps are exactly what you logged; 1RM is an estimate and says so.

| Sport | Calorie basis (Compendium code: MET) | Heart-rate calories | Distance |
|---|---|---|---|
| Wheelchair | by speed: under 3.4 km/h 2.9 (90635), to 5 km/h 3.8 (90156), to 7 km/h 4.3 (90157), to 10 km/h 5.9 (90159), faster 7.9 (90160) | no (not validated for wheelchair users) | GPS, or none indoors |
| Inline skate | by speed: under 12 km/h 7.0 (15590), to 16 7.5 (15591), to 19.4 9.8 (15592), to 22.8 12.3 (15593), faster 15.5 (15594) | yes | GPS |
| Rowing | under 6.4 km/h 3.5 (18070), to 9.6 5.8 (18050), faster 12.0 (18080) | yes | GPS |
| Kayak | under 6.4 km/h 3.5 (18070), to 9.6 5.0 (18100), faster 12.5 (18060) | yes | GPS |
| Canoe | under 6.4 km/h 2.8 (18040), to 9.6 5.8 (18050), faster 12.5 (18060) | yes | GPS |
| Stand-up paddle | 6.5 (18224) | yes | GPS |
| Surf | 3.0 (18220, includes waiting for waves) | no | GPS, not the main number |
| Downhill ski, Snowboard | 6.3 (19160), active time only | no | GPS, lifts left out |
| Cross-country ski | by speed: under 6.4 km/h 6.8 (19080), to 8 8.5 (19090), to 12.7 11.3 (19100), to 19.2 14.0 (19110), faster 16.0 (19112) | yes | GPS |
| Snowshoe | 5.3 (19190) | yes | GPS |
| Ice skate | under 14.5 km/h 5.5 (19020), faster 9.0 (19040); indoors 7.0 (19030) | yes | GPS, or none indoors |
| HIIT | 7.0 (02210) | yes | none |
| Indoor rower | by machine power: under 100 W 5.0 (02071), to 150 7.5 (02072), to 200 11.0 (02073), more 14.0 (02074); no power: 7.3 (02070) | yes | from the machine only |
| Elliptical | 5.0 (02048) | yes | from the machine only |
| Stair stepper | 9.3 (02065) | yes | none (floors from the machine) |
| Circuit training | 5.0 (02035) | yes | none |
| Strength | 3.5 (02054, multiple exercises, 8 to 15 reps, rests included) | no | none |
| Yoga and mobility | 2.3 (02175) | no | none |
| Pilates | 2.8 (02105) | no | none |
| Stretching | 2.3 (02101) | no | none |
| Dance | 5.0 (03010) | yes | none |
| Rock climbing | 5.8 (15537); rests on the wall and belaying are not separated, said under the number | no | none |
| Bouldering | 8.8 (15534); same note | no | none |
| Soccer | 7.0 (15610) | yes | GPS (a field is large enough) |
| Basketball | 7.5 (15055) | yes | none (court) |
| Tennis | 6.8 (15675) | yes | none (court) |
| Pickleball | 4.1, measured in players (Smith and others 2018, IJREP); no Compendium entry | yes | none (court) |
| Badminton | 5.5 (15030) | yes | none (court) |
| Volleyball | 4.0 (15710) | yes | none (court) |
| Golf | walking 4.3 (15265); with a cart 3.5 (15290) | yes | GPS (distance walked) |
| Martial arts | 5.3 (15425, practice) | yes | none |
| Boxing | 5.8 (15110, bag work) | yes | none |
| Swim | freestyle by pace: slower than 41 m/min 5.8 (18292), to 55 8.0 (18290), to 78 10.5 (18280), faster 14.5 (18294); breaststroke 5.3 or 10.3, backstroke 4.8 or 9.5, butterfly 13.8 (18265, 18260, 18255, 18250, 18270) | no (heart rate in water reads low) | pool from laps; open water GPS with a note |
| Other | heart rate only | yes | GPS if outdoors |

Existing sports keep their current formulas (ACSM for run, walk and hike; Compendium speed bands
for rides). Two old values are corrected to the 2024 Compendium: strength 5.0 to 3.5 (02054) and
yoga 2.5 to 2.3 (02175); `metrics.md` records the change and the date.

### 3b. Sport icons (owner, 2026-11-12: gear icons for all; then "they need to represent the sport"; then chose Material solid pictograms)

Every sport has its own solid pictogram from Google's Material Symbols (rounded, filled; Apache
License 2.0; weight 400 regular, 700 bold for a chosen or starred sport): for example running
shoe, cyclist, swimmer, rowing, kayaking, surfing, downhill skiing, snowboarding, snowshoeing,
sprint (HIIT), the balls, golf, martial arts, boxing glove. Cross-country ski and stair stepper are
built from Material's figures (the Nordic walker on skis, the walker on stairs). Canoe, stand-up
paddle, indoor rower, elliptical, Pilates, dance, rock climbing, bouldering, pickleball and
badminton have no Material icon and are drawn in its construction (solid round head, thick
rounded limbs). Fonts WaypointSport and WaypointSportBold, built by `tools/sport_icons.py`;
notice in `app/assets/fonts/MATERIAL-SYMBOLS-LICENSE.txt` and in the app's licences. Run and Ride
show their gear (a shoe, a bike) and switch to figures with the Settings choice.

**Where people pick a sport** (mock-up 1): Record keeps three recent sports plus "More". The sheet
has a search field (names and search words), starred sports first, then the groups. A long press
stars a sport. The same sheet serves manual entry, Edit activity, the Log filter (which can also
filter by group) and the profile sports picker. On the tablet it opens as a side sheet.

## 4. Storage and compatibility (the careful part)

1. **Sport field.** The stored `sport` stays the old eight-value list. A new sport is stored as
   `Other` plus its key in the extras. An older app reads it as Other instead of failing; the new
   app reads the key. The bridge sends numbers as now (8 and up for new sports).
2. **Extras.** The stored activity gains a third part after the metadata: a list of
   (tag number, bytes) pairs. Tags in this stage: 1 sport key, 2 variant, 3 own name for Other,
   4 workout log (section 5), 5 pool details (section 7). A reader skips tags it does not know.
   From now on, new metadata goes into a tag, never into `ActivityMeta`, so the problem fixed in
   d684037 cannot come back.
3. **Reading order:** activity, metadata, extras; then every earlier layout (d684037); then the
   first version (activity alone). Tests write every layout ever used and read it back, and write
   the new layout and read it with the old reader to prove it still opens (as Other).
4. **Sync check** (`is_valid_plain`) uses the same reader, so a newer phone's items are accepted.
5. **No going back:** once a build with extras is installed, no older build is installed on that
   device again (an older app editing a new activity would drop its extras). Written into
   `docs/device-testing.md`.
6. **Workout log** inside tag 4 starts with its own version byte.
7. **Routines and own exercises:** one sealed sync item of kind `strength` (decision 6), merged
   item by item by last change, so two phones editing different routines both keep their edits.

## 5. Strength logging

**Flow** (mock-ups 2 to 4):
1. Record, Strength, Start. The **Strength start** screen lists routines (Start on each) and
   "Start an empty workout". Back returns to Record without starting anything.
2. The **workout logger** runs as a recording: crash-safe journal, notification, phone can sleep,
   recovery card after a crash ("Workout in progress").
3. **Add exercise** opens the library sheet: search, muscle and equipment chips, recent first,
   pick several. "Make your own" at the end of the list.
4. Each exercise is a card with set rows: weight and reps, or reps only, or time, by the
   exercise's kind. Last time's numbers show faintly; ticking accepts them. A tick starts rest.
5. **Rest timer**: bar at the bottom, and a countdown in the notification and on the lock screen.
   +15 s and Skip. At the end: a vibration and, if voice cues are on, "Rest over. Bench press, set
   3." Default length by exercise (2:00 big lifts, 1:30 others, 1:00 bodyweight), changed per
   exercise and remembered.
6. Set kinds: normal, warm-up (not counted in volume or records), drop set, to failure.
7. Reorder by dragging an exercise card by its name; swipe a set to delete with Undo.
8. **Finish** asks before leaving unticked sets out. The Save screen is the usual one (name, notes,
   photos, who sees it) with the workout's numbers and records on top, and "Save as routine" or
   "Update routine".

**Numbers** (all in `metrics.md`):
- Volume: weight times reps over ticked, non-warm-up sets. Bodyweight exercises count reps.
- Estimated 1RM (Epley): weight times (1 + reps / 30), only for 2 to 12 reps; a single is the
  weight itself; always labelled "Estimated".
- Records per exercise: heaviest weight, best estimated 1RM, most reps at each weight, best set
  volume, best session volume. Warm-ups never count. Sets
  added later to a past workout count like any other.
- Weights are stored in kilograms with full precision; pounds are shown by conversion, so 135 lb
  stays 135 lb. Steps follow the plate setting (2.5 kg or 5 lb, changeable).
- Calories: strength MET (Compendium) over the workout time, labelled an estimate. Training Load
  from heart rate when paired, else from time and the sport's factor (as now).

**Where it shows:**
- Activity detail for strength: exercise list with sets instead of a map; Charts shows heart rate
  and volume per exercise; share picture shows the top exercises, total volume and time.
- Log, Records: a Strength section with each exercise's records; tap opens the **exercise page**
  (best estimated 1RM over time, records, history, how-to).
- Feed posts carry a short summary (exercises, sets, volume) inside the sealed post; older apps
  show a plain Strength card.
- Health Connect: the session is written with exercise segments and repetitions where Health
  Connect has a matching type.
- FIT export writes set messages (with the FIT exercise category where one matches). Reading sets
  from a Garmin FIT file comes in a later round.

**Tablet:** the logger fills the left pane; the right pane shows the chosen exercise's page.

## 6. The exercise library

- About 200 exercises in `core/data/exercises.json`, built into the app. Each has a stable id
  (`barbell_bench_press`), name, other names, kind (weight and reps, reps, time, weight and time,
  distance), main and other muscles, equipment, one side at a time or not, 2 to 4 short how-to
  lines, and optional Health Connect segment type and FIT category.
- Muscles (18): chest, upper back, lats, lower back, front shoulders, side shoulders, rear
  shoulders, biceps, triceps, forearms, abs, obliques, glutes, quads, hamstrings, inner thighs,
  outer hips, calves.
- Equipment (14): barbell, dumbbell, kettlebell, machine, cable, bodyweight, band, Smith machine,
  EZ bar, trap bar, bench, pull-up bar, medicine ball, other.
- Rough split: chest 18, back 22, shoulders 18, arms 20, legs 41, core 22, full body and Olympic
  lifts 10, conditioning 12, bodyweight 15, mobility and stretches 25.
- Plain, common names; no brand or trademarked names. How-to lines describe the movement, not
  medical advice.
- Muscle drawing: one front and one back figure, drawn by us as Flutter paths (no new package),
  each region filled for main muscles and tinted for others; both themes.
- Written by the project lead, then checked by an independent reviewer (a separate agent) for
  wrong muscles, duplicates and unclear wording. Licence and source recorded in
  `docs/dependencies.md` (CC0, our own work).
- **Your own exercises:** name, kind, muscles and equipment; stored in the `strength` item.

## 7. Swim

- **Pool** (no GPS; phones cannot count laps): quick entry from Record (Swim, Pool) or Log, Add:
  pool length (25 m, 50 m, 25 yd, other), laps or distance (each fills the other), time, main
  stroke; pace per 100 m or 100 yd. Stored as Swim, variant pool, with tag 5.
- **Open water:** GPS as now, with a data-quality note that open-water GPS is less exact.
- A watch swim keeps coming in through Health Connect with its own laps.

## 8. Yoga, Pilates, Stretching, HIIT, Circuit

A timer with an optional **session plan**: named blocks with times ("Sun salutation 5:00, Hip
openers 8:00"), built on the interval planner the app already has for runs. Voice cue at each
block change if voice cues are on. Heart rate when paired. Plans are saved in the `strength` item.

## 9. Health Connect, files and imports

- Health Connect write-back: each sport's exercise type; strength with segments.
- Health Connect import: sessions of the new types become the matching sport instead of Other.
- Strava import (zip): its type names map to the new sports (for example AlpineSki, NordicSki,
  Kayaking, StandUpPaddling, Wheelchair, WeightTraining, Pickleball).
- FIT export: the sport and sub-sport from the table; GPX: the key as type; TCX: Running, Biking
  or Other (all TCX allows).

## 10. Privacy and security (standing rule)

- Nothing new reaches the server readable. Workout logs, routines, own exercises and plans are
  sealed on the phone like activities. The server sees one more sealed item of kind `strength`
  (recorded in `docs/what-the-server-sees.md`).
- Public items (segments, routes, challenges) only ever carry the sport key, as now.
- Names typed by people (own exercises, routines, Other's own name) pass through the same text
  cleaning as other names (`safe_text.dart`). None of them is shown to anyone else in this stage;
  if routines become shareable later, they get a row in the trust and safety table first.
- The exercise library is data in the app: no network, no tracking.
- Security audit checklist run before the release build at the end of the stage.

## 11. Accessibility and feel

- Set rows read as "Set 2, 65 kilograms, 6 reps, done". Ticks and steppers are 48 dp, larger in
  glove mode. At large text, set rows stack weight above reps.
- Numbers use the tabular font and never bounce. The one expressive touch: ticks morph from square
  to round when done (spatial spring; instant with reduce motion).
- Haptic tick on each done set and at the end of rest.
- iOS later follows the same structure with native controls (no iPhone build yet).

## 12. Work packages (branch `stage5` from `main`)

Each package: tests and analyzer green, committed on its own; device check where marked.

| WP | What | Checks |
|---|---|---|
| 1 | Core: sport table, extras section, reader for all layouts, bridge numbers, FIT/GPX/TCX/Health Connect/Strava mappings, glitch limits, lift detection for downhill skiing and snowboarding (section 3a); `metrics.md` | round-trip tests per sport, every old layout, old reader on new bytes, lift detection on built tracks; independent review of the storage change |
| 1b | Sport icons: Material Symbols set plus ours in its style (section 3b), regular and bold, widgets included | icon test: every sport has a distinct icon in both weights |
| 2 | App: everything that used `sportKeys` reads the table; sports sheet with search and stars; Other's own name; variants; Log filter by group; calories and Training Load by the table's rules (section 3a); distance hidden where it cannot be measured | widget tests, calorie tests per sport; tablet and A13 check |
| 3 | Strength core: workout log, journal events, volume, 1RM, records, routines and the `strength` sync item with merging | unit tests for every formula and the merge |
| 4 | Workout logger UI: start screen, logger, add-exercise sheet, rest timer bar and notification countdown, voice cue, finish and Save | widget tests; A13 frame check; release build on all three devices |
| 5 | Exercise library: 200 entries, muscle drawings, own exercises | content review by a separate agent; data tests (unique ids, valid muscles) |
| 6 | Exercise page, Records section, strength detail page, share picture, Feed summary | widget and golden tests |
| 7 | Health Connect segments, FIT set messages, imports mapped | tests; Health Connect check on a device |
| 7b | Gym machines over Bluetooth FTMS: rowing machine (distance, stroke rate, power), cross trainer (distance), stair climber (floors); distance for those sports comes only from the machine | parser tests against the FTMS layouts |
| 8 | Pool swim entry; session plans for yoga and friends | widget tests |
| 9 | Final: dark and large-text screenshots (not Feed, Maps or activity maps), full test run, security checklist, release build on all three devices, docs | report |
| 10 | Later, with a backup and the owner's OK: server learns the new sports for segments, routes and challenges | server tests, rebuild |

## 13. Risks

- **Storage change**: the biggest risk; covered by section 4, the layout tests and an independent
  review before any device gets it.
- **Rest timer on a locked phone**: depends on the recording service staying alive; it already
  survives long runs, and the countdown uses the notification's own clock so it keeps time even
  if the app is paused.
- **Library quality**: 200 entries is careful writing; the reviewer pass catches mistakes.
- **Picker size**: 39 sports could feel long; search, stars and groups keep it short, and the
  recent three stay on Record.

## 14. Not in this stage

Watch logging (stage 6), sharing routines with others, ski run and lift detection, golf holes,
reading sets from FIT files, exercise videos or photos, coach-made programmes.

## 15. Status (2026-11-13)

Built on branch `stage5`, each package with its tests:

| WP | State |
|---|---|
| 1, 1b, 2 | Done: sport table, extras, honesty rules, icons (Material Symbols), sports sheet |
| 3 | Done: strength core (sets, volume, estimated 1RM, records), crash-safe in the journal |
| 4 | Done and checked on the Tab A7 Lite and the A13: start page, logger, add-exercise sheet, number pad, rest timer with the card's countdown and an alarm vibration, finish and Save with records, routines |
| 5 | Done: 207 own exercises (CC0), reviewed by a separate agent |
| Sync | Done: routines, own exercises and session plans are sealed "strength" items, backed up and synced item by item |
| 6 | Done: exercise page with our own muscle drawing, Records, Strength; share picture; Feed summary |
| 7 | Done: Health Connect for all 39 sports (generated map), strength segments, FIT set messages, imports by the table |
| 7b | Done: rowing machine, cross trainer and stair climber (FTMS) parsed and subscribed; not yet tried with a real machine (none here) |
| 8 | Done: pool swim entry (tag 5), session plans for yoga and friends |
| 9 | Security checklist re-run (2 log fixes); full tests, release build and device check at the end of the stage |
| 10 | Done 2026-11-13 (owner OK, backup first): the server takes every sport in the table for segments, public routes and challenges, where the sport makes sense |

Leftovers, done 2026-11-13 on `stage5`: the add-exercise sheet lists the exercises done most
recently first (a Recent group, or Done before while searching); a stair climber's own climb and
floors count from the start of the recording (core indoor.rs; Floors and Climb on Record; the
climb shows on the activity page); strength sets in a FIT file (Garmin and others) come in with
the activity, named by the FIT exercise category ("Squat"), since a watch names the category,
not the exact exercise (core fit.rs `parse_with_workout`; also from a Strava archive, and they
fill an entry that has none).

