# Health devices and health apps: how data gets into Waypoint (plan, 2026-11-02, nothing built)

Asked by the visionary: when a watch or health app is connected, does heart rate flow into a run started in Waypoint, or does the workout start on the watch and sync later? Which is better? Cover Samsung Health, Google (Health Connect, Fitbit), Apple Health and as many others as possible.

## The short answer
**Neither is better; they solve different situations, so support both with one rule: exactly one device is the GPS recorder for a workout, and any other device only adds sensors.** That avoids two competing recordings of the same run.

| Situation | Who records | What comes from the watch | When it arrives |
|---|---|---|---|
| **A. Start in Waypoint, wear a watch** (phone in the pocket) | The phone | Live heart rate (and pause, lap from the wrist) | Live, every second |
| **B. Start on the watch, phone at home** | The watch (our watch app, or the watch's own workout app) | Everything: GPS, heart rate | After the run, when the watch reaches the phone (our app: right away over Bluetooth; Samsung Health or Google Health: when they sync) |
| **C. Any other device or app** (Garmin, Fitbit, Zepp, files) | That device | Finished workout | Later, by import |

## What the research says about the live part (A)
- **Samsung Health and Health Connect are not live.** Samsung's own developer blog says continuous heart rate from a Galaxy Watch is not sent to the phone's Samsung Health immediately (manual measurements sync at once). So heart rate through Samsung Health or Health Connect **cannot drive a live display during a run**. Source: [Samsung, Accessing Samsung Health data through Health Connect](https://developer.samsung.com/health/blog/en/accessing-samsung-health-data-through-health-connect).
- **So live heart rate needs one of:** (1) our own watch app streaming over the phone-watch link (planned step W1 in `docs/watch-plan.md`), or (2) a Bluetooth heart-rate strap (already built, still untested with a real strap). I found nothing showing a Galaxy Watch broadcasting standard Bluetooth heart rate to other apps, so I will not promise that.
- **How it will feel:** once the watch app exists, starting a run on the phone shows a "Galaxy Watch connected" chip like the strap chip does, and the heart rate appears. Without our watch app, the Heart rate field says "No heart rate source" and the run records without it. The workout can still pick up heart rate afterwards from Health Connect (section below), with the delay.

## What the research says about the import part (B and C)
- **Health Connect is the universal inbox on Android.** Samsung Health writes exercise sessions and exercise heart rate to it (Samsung maps them to `ExerciseSessionRecord` and `HeartRateRecord`). Google Health, Fitbit and many other apps do too. One Health Connect integration therefore covers many brands. Same blog as above.
- **GPS routes are the weak spot:** Health Connect supports routes, but Samsung's mapping table does not list them and I found no confirmation that Samsung writes them. **Must be tested on the Watch5** before we promise "outdoor workouts from Samsung Health arrive with their map".
- **Rules that shape the design** ([Health Connect exercise routes](https://developer.android.com/health-and-fitness/guides/health-connect/develop/exercise-routes)):
  - Reading another app's route needs the user's consent each time, and background reads return a consent-needed result. So route import is an in-app action ("Import from Health Connect"), not silent.
  - Apps may only see the last 30 days from other apps unless the separate history permission is granted ([Android Authority](https://androidauthority.com/health-connect-historical-background-reads-3443726)); availability depends on the phone's Health Connect version.
  - Background reading needs its own permission; the first version does not use it.
- **Apple Health** works the same way in principle (HealthKit), on iOS only; planned with the iOS build.
- **Direct vendor APIs and files** (Garmin, Polar, Suunto, COROS, Wahoo and the rest) follow PLAN.md 8.5; Health Connect first, files always.

## Rules for every import path
1. **One workout, one entry.** A workout that arrives twice (our watch app and Health Connect) must not be counted twice. Rule: same sport and at least 80% overlap in time means duplicate; keep the richer one (the one with a GPS route and our smoothing) and say so in plain words. Imported records carry their source so the user can see where a number came from.
2. **Label the source.** Every imported workout shows where it came from (the existing "distance from GPS / device" line extends to "from Samsung Health").
3. **Our own numbers stay ours.** Heart rate and power are stored exactly as received, never smoothed (PLAN.md 7A). Distance from an import is shown as imported; we do not silently recalculate another device's distance. (Smoothing applies to raw GPS points we record or import as points.)
4. **Outbound is optional and tagged.** Finished Waypoint workouts can be written back to Health Connect so Samsung Health and Google show them, with a stable record id so they are never imported back as a second copy.
5. **Privacy:** reading health data stays on the phone, then it is encrypted like anything else. Nothing is sent to a server in plaintext.

## Order of work
1. Health Connect import (workouts, heart rate, distance, route where it exists) with the duplicate rule and a "Connected apps" screen showing status per source. Needs the real Watch5 or Samsung Health data to test.
2. Watch app step W1 (live heart rate) and W2 (watch records) from `docs/watch-plan.md`.
3. Write back to Health Connect.
4. Apple Health and Apple Watch with the iOS build.
5. Direct vendor APIs where approved, then the long tail (PLAN.md 8.5), each on a public Connector status page.

## Decisions (visionary, 2026-11-02)
1. **Watch heart rate is automatic.** When a watch with our watch app is connected, a run started in Waypoint uses its heart rate with no setup. If no watch is connected, nothing pops up: the Heart rate field says "No heart rate source" and the Record screen's strap chip offers a quiet "Connect a watch or strap" link. No prompts while recording.
2. **Writing workouts to Health Connect is an option, off by default.** Pros and cons below; the setting explains them in two sentences.
3. **Test data:** the Galaxy Watch5 has no Samsung Health workouts. The visionary has a Fitbit (now under the Google Health name) and can connect it. Whether the Fitbit or Google Health app writes workouts to Health Connect on this phone is **not verified**; the first import test will find out. The Fitbit Charge 6 also stays the reference device for distance comparisons.
4. **Test phone:** the Galaxy Watch5 will be paired to the Galaxy S20 FE by the visionary; watch and health-sync tests that do not need the tablet run on the S20 FE (which is PIN-locked: the visionary unlocks it, I never bypass it).

## Writing Waypoint workouts to Health Connect: pros and cons
| | |
|---|---|
| **Pros** | Your Waypoint workouts show up in Samsung Health and Google Health, count toward their daily and weekly goals and rings, and sit next to your other health data. A second copy of your history outside the app |
| **Cons** | **Privacy:** Health Connect is not encrypted by Waypoint. Anything written there can be read by every app you have allowed to read health data, outside our end-to-end encryption and "private by default" rule. Routes are the most sensitive part. **Double counting:** if the watch already recorded the same run in Samsung Health, writing ours adds a second workout and doubled calories there. **Permission prompts** and one more setting to understand. Deleting in Waypoint does not delete the copy there unless we also delete it |
| **Decision** | Off by default. When on, the user picks what is written (summary only, plus heart rate, plus route) and the route stays off unless chosen. Each written workout carries a stable id so it is never imported back as a duplicate |
