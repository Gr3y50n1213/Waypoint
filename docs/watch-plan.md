# Watch apps plan: Wear OS first, watchOS later (2026-11-02, planning only, nothing built)

Refines PLAN.md section 7B.2. The visionary asked for Wear OS planning, with watchOS considered for when the iOS build and a Mac exist.

## Goal and the one rule that does not change
- Record workouts on the wrist and send them to the phone. **The watch never holds account keys and never talks to a Waypoint server.** The phone imports, analyses, encrypts and syncs (PLAN.md 7B.2). A lost watch cannot expose an account.

## What the research confirmed (checked 2026-11-02)
- **Workout recording on Wear OS uses Health Services `ExerciseClient`** (not custom sensor polling). With GPS enabled in the exercise configuration it uses GNSS to improve distance, speed and pace and needs the fine location permission. Source: [Android Developers, Record an exercise with ExerciseClient](https://developer.android.com/health-and-fitness/health-services/active-data).
- **Permissions changed with the OS version:** `BODY_SENSORS` up to Wear OS 5.1; apps targeting Wear OS 6 (API 36) use the newer `android.permissions.health` ones; background body-sensor access is a separate permission. Source: [Health Services permissions](https://developer.android.com/health-and-fitness/health-services/permissions).
- **Sending data phone to watch and back:** `ChannelClient` is the right tool for files (reliable, no 100 KB limit, you manage the flow); `MessageClient` is small best-effort messages; `DataClient` syncs small items and assets. Source: [Wear OS data layer client types](https://developer.android.com/training/wearables/data/client-types).
- **Packaging:** a Wear OS APK is separate from the phone APK, uploaded in the same Play Console listing; a standalone app declares `com.google.android.wearable.standalone`; the listing must mention Wear OS and show a watch screenshot. Source: [Wear OS packaging](https://developer.android.com/training/wearables/packaging).
- **Samsung Galaxy Watch:** current models run Wear OS 6 (Watch8); Health Services is the supported route for third-party apps; Samsung's separate Health Sensor SDK needs the physical watch and is not needed for workouts ([Samsung](https://developer.samsung.com/health/sensor/guide/introduction.html)). A Watch9 on Wear OS 7 appears in one source and is unverified.
- **watchOS side:** the workout stack is `HKWorkoutSession` plus `HKLiveWorkoutBuilder` (and a route builder for GPS). Apple's docs: [HKLiveWorkoutBuilder](https://developer.apple.com/documentation/healthkit/hkliveworkoutbuilder.md).

## Not verified (must be checked on the real devices or the official pages before relying on them)
1. GPS accuracy and battery life of the Galaxy Watch under `ExerciseClient` (no independent test found).
2. Whether the Rust core builds and runs on the watch's CPU architecture (see "Reuse of the core").
3. Exact `ChannelClient` size and behaviour limits.
4. Compose for Wear OS component set and tiles and complications APIs for the current Wear OS version (the search returned nothing).
5. watchOS: `WatchConnectivity` file transfer rules, route builder authorisation, independent-app requirements for watchOS 26.

## Architecture
```
 Watch (Kotlin, Compose for Wear OS)                    Phone (Flutter app + Rust core)
  ExerciseClient: HR, GPS, calories, pause  --fixes-->  same LiveRecorder code as the phone
  local journal file (crash safe)                        ChannelClient file -> import -> analyse
  tiles, complications                    <--summary---  snapshot of totals for glanceable surfaces
```
- **Reuse of the core (decision to test, not assume):** run the existing Rust `LiveRecorder` on the watch through JNI, feeding it the location fixes from `ExerciseClient`. Benefits: the same GPS smoothing, auto-pause, laps and crash-safe journal as the phone, so a watch run and a phone run of the same route agree, and the file the watch sends is already the format the phone imports. Risk: watch CPU architecture and battery cost. **Spike W0 decides this** by comparing three numbers on one measured route: our core's distance, Health Services' own distance, and the true length.
- **File format:** the existing versioned journal (`.wpj`) is sent as is; the phone imports it with the code that already recovers journals. FIT export for other apps stays a phone feature.
- **Standalone:** the watch records with the phone left at home; it declares itself standalone but cannot sync without a paired phone.

## Delivery order (smallest useful first)
| Step | What | Why this order |
|---|---|---|
| W0 | **Spike, no UI:** run `ExerciseClient` with GPS on the Galaxy Watch, compare distances, test the core on the watch ABI, test a `ChannelClient` file transfer | Removes the unknowns above before any product work |
| W1 | **Heart rate to the phone:** watch streams live heart rate to the phone recording, plus pause, lap and finish from the wrist | Highest value for least work; the phone keeps recording, so the risk is low |
| W2 | **Standalone recording** for run, ride, walk, hike with data pages, haptics, auto-pause, crash-safe save and sync to the phone | The main feature |
| W3 | **Tiles and complications** with this week's totals and goal progress (numbers only, no tracks) | Glanceable, small |
| W4 | Strength and yoga logging with a rest timer; route following with direction cues; Live Share start and stop | Needs the phone features first (routes, Live Share) |
| W5 | Pool swim laps and strokes where the watch provides them | Closes the pool-swim gap in PLAN.md 7A |

## Design
- Same palette and wording as the phone (UI-SPEC section 2): large readable numerals, high contrast, glove-friendly buttons, one primary action per screen. Native components of Wear OS; no copied layouts from other watch apps.
- On the watch the screen is the constraint: three data fields per page at most, swipe between pages, a long-press to lock the screen during a workout.
- Support the latest two Wear OS major versions (the minimum is decided with the owner's watch, see questions).

## Privacy and security
- The watch holds only recordings that have not yet reached the phone, in the app's private storage. Phone-side import rules are unchanged. Snapshots for tiles hold numbers only and respect privacy zones.
- Optional later, only after its own threat-model review: direct upload from cellular watches. Not planned.

## Testing
- Real Galaxy Watch for every step; the emulator cannot judge GPS, battery or heart rate.
- Measured-route walks with phone and watch together (the same protocol as `docs/accuracy-testing.md`), screen locked, 60 minutes, and a forced app kill and resume.
- Automated: the phone-side import of a watch journal (unit and end-to-end tests with sample files), and the data pages and states as screen tests.

## watchOS later (when the Mac and iPhone exist)
| Need | Apple side |
|---|---|
| Record | `HKWorkoutSession` and `HKLiveWorkoutBuilder`; route data through the workout route builder; SwiftUI |
| Same recorder as the phone | The Rust core as a static library in the watch app (Apple allows it; build and size to be tested) |
| Phone link | `WatchConnectivity` file transfer to the iPhone app, which imports the same journal |
| Glance | WidgetKit complications (to verify against the current watchOS) |
| Build and test | Cloud Mac build or a Mac, an Apple Developer account, and a real Apple Watch; the simulator cannot judge GPS or battery |
Most of the Wear OS design carries over unchanged: same journal, same import, same screens in a different toolkit.

## Answers received (2026-11-02)
- **Watch:** Galaxy Watch5, 41 mm, LTE. Not paired to any device and its location is unknown right now. Its software moved to Wear OS 4 with One UI 5 Watch ([Android Authority](https://www.androidauthority.com/samsung-galaxy-watch-5-one-ui-5-watch-update-3359789)); whether it later received Wear OS 5 is not confirmed, so the watch's own Settings, About watch page is the source of truth. This means W0 cannot start until the watch is found, charged and paired.
- **Apple Watch:** none yet; watchOS waits for the iOS build.
- **Play Console:** the visionary agrees to one account covering phone and watch.
- **Pairing phone:** the Galaxy S20 FE (the visionary pairs it). Tests that do not need the tablet run on the S20 FE.
- **Heart rate:** automatic from a connected watch (see health-sync-plan.md, decisions).
- **Fitbit Charge 6 / Google Health:** reference device and a possible import test source; unverified whether it writes to Health Connect.
- **Not answered yet:** Wi-Fi debugging on the watch, and the W1 versus W2 priority. They stay in the list below.
- **How health apps and watch recording fit together:** see `docs/health-sync-plan.md`.

## Questions for the visionary (also in `docs/open-questions.md`)
1. Which Galaxy Watch model (and size, LTE or Wi-Fi only) and which Wear OS version does it show under Settings, About watch? This sets the minimum OS and which permissions apply.
2. Which phone is that watch paired to? The shared test phones must not be disturbed (pairing installs the Galaxy Wearable app and changes settings). Is there a phone I can use freely, or should I only ever touch the watch app?
3. Will you turn on Developer options and Wi-Fi debugging on the watch so I can install builds, and keep the watch near the computer when testing?
4. Do you have an Apple Watch for later, and which model?
5. Priority: is "watch sends heart rate to the phone recording" (W1) good as the first useful result, or do you want standalone recording (W2) first?
6. Is the Fitbit Charge 6 only for comparing numbers? It does not run Wear OS apps, so it stays a reference device.
7. Are you happy with a Play Console developer account being needed for the watch app too (one account covers phone and watch)?
