# Plan: VR workouts (Beat Saber and similar)

Asked for by the visionary on 2026-11-26: record workouts played in VR games, with health readings
as accurate as they can honestly be. Their gear: a Meta Quest 2 and a Fitbit Charge 6. Status:
**approved 2026-11-26 and built the same day** (mock-up kept privately).
One change from the plan: Waypoint does not record where a heart-rate sensor is worn, so the
wrist note shows on every VR workout with heart rate, worded "Heart rate from a wrist tracker...".

## 1. What the research found (2026-11-26)

- **Charge 6 live heart rate.** Turning on "HR on equipment" makes the Charge 6 send heart rate over
  the standard Bluetooth heart-rate service (0x180D), which Waypoint already reads (SensorHub.kt).
  The tracker shows a Share prompt that must be accepted, or the link connects and then sends
  nothing. Some apps (Wahoo) report a connection with no readings. It is already paired on the A13
  as a heart-rate source, but readings have not been checked during an actual VR session.
  Sources: Google's Charge 6 help page (support.google.com/fitbit/answer/14236705), Fitbit forums.
- **What the Quest 2 shares.** Meta Move sends calories and minutes (not heart rate) to Health
  Connect through the Meta Quest phone app. A March 2025 forum thread says this stopped working
  on Android 14; I found no fix. Move's calories come from headset motion, and a 2024 lab study
  (JMIR Serious Games, Supernatural) found headset estimates differed significantly from measured
  values.
- **Measured energy cost.** In lab studies (indirect calorimetry) Beat Saber came out at moderate
  intensity, about 5.7 to 6.3 kcal a minute. That is close to brisk walking and matches the 2024
  Compendium's 5.0 METs (code 22280). Supernatural Flow and Boxing measured 7.6 to 8.2 METs
  (Compendium 02280). The Compendium's video-game table has: 22200 upper body, light to moderate,
  3.0; 22240 total body, moderate, 4.0; 22280 total body, moderate to vigorous, 5.0; 22320
  vigorous exergames and dancing, 7.5; 22360 VR fitness, vigorous, 9.8.
- **Wrist heart rate when arms swing.** Studies agree wrist optical sensors lose accuracy with
  intense arm and wrist movement, and Fitbit wrist devices were among the weaker ones tested. An
  upper-arm or chest strap does much better.

## 2. What "as accurate as possible" means here

- **Calories come from the kind of game, not the heart-rate formula.** Waypoint's rule
  (calories.dart) is that Keytel's heart-rate formula is only for steady leg-driven aerobic sport.
  Arm-dominant work raises heart rate more for the same energy, so the formula overstates. VR
  games are arm-heavy and stop-start. So VR uses the measured Compendium value for the kind of game,
  times body weight and time. This is the same rule lifting and climbing already follow.
- **Heart rate is still recorded and used** for average, max, zones and Training Load. It is
  labelled by where it came from. When it comes from a wrist sensor, a short note says readings
  can lag during fast arm swings and a chest strap or arm band is more accurate.
- **The number is never presented as measured.** The line under calories says
  "Estimated from the kind of game (Compendium 22280)". No other app can do better without a lab;
  the Quest's own figure is a guess from headset motion.

## 3. What gets built

1. **Core (sports.rs):** a new sport, "VR workout" (key `vr`, Gym group, indoor, time-based, no
   distance, `hr_calories: false`), with four kinds as variants, each with its MET:
   - Rhythm game (Beat Saber style), 5.0, Compendium 22280. This is the default.
   - Boxing or fitness app (Supernatural, FitXR style), 8.3, Compendium 02280.
   - Dance or full-body game, 7.5, Compendium 22320.
   - Light game (casual standing play), 4.0, Compendium 22240.
   Health Connect type OTHER_WORKOUT (Health Connect has no VR type); a FIT sport is picked after
   checking the FIT profile. metrics.md gets the sources.
2. **App:** VR workout appears in the sport picker; Record > Indoors works unchanged with the
   Charge 6. New UI: a "Kind of game" choice when saving and in Edit (see the mock-up), and the
   wrist note on the activity page. There is no variant chooser in the app yet. This is the first,
   built from our wrappers.
3. **Tests:** calorie figures per kind (known answers), Keytel not used even with a strap, the
   wrist note shown only for wrist sources, Health Connect and FIT mapping, the picker and the
   choice.

## 4. Not in this plan (and why)

- **Reading the game itself** (songs, scores). Neither Beat Saber nor the Quest offers that data
  to phone apps.
- **Importing the Quest's Move sessions.** This only works if they really reach Health Connect on
  this phone. To check: link Meta Quest to Health Connect and play once. If sessions show up, the
  existing import and the "one workout, one entry" join already handle them. They count as a
  second source; Waypoint's own heart rate and estimate stay.
- **Fitbit's own exercise record** via Health Connect: not verified that Fitbit writes workouts
  there (open since stage 3).

## 5. How you would use it

Before putting the headset on: on the Charge 6, swipe down, tap HR on equipment; in Waypoint,
Record > Indoors > VR workout; accept Share on the tracker; press Start. Keep the phone within
Bluetooth range, a few metres. Afterwards: Stop, pick the kind of game, Save.

## 6. Risks

- The Charge 6 link may drop mid-session (Bluetooth range, or the tracker ending HR sharing). The
  existing dropout handling fills nothing it does not know and shows the gap.
- Kinds of game are coarse. A Beat Saber Expert+ session is harder than Normal. If the user's heart
  rate is far above what the kind suggests, Waypoint does not silently change the number. A later
  step could suggest a harder kind; that is for the user to decide.
