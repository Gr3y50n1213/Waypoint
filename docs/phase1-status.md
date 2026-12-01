# Phase 1 status (private tracker), updated 2026-11-02

Plain-English summary (PLAN.md section 12, rule 9). Phase 1 is NOT finished; the recorder, storage
and screens work on real phones, but several required pieces are still missing (list below).

## What works, and how it was verified
- **Recording on Android (verified on the A13, S20 FE and Tab S11+):** a foreground service writes every GPS fix to a crash-safe journal. It keeps recording with the screen off, survives the app process being killed (Android restarts it and it resumes from the journal), and rejects impossible GPS jumps. Verified with simulated GPS fed through the phones' test-location feature; see `device-testing.md`.
- **Pause, auto-pause, laps, resume after a crash:** tested in core unit tests (54) and on devices. A crash or pause gap is never counted as distance.
- **Saving and Log:** finished recordings are saved into an encrypted local database; the key is wrapped by the Android Keystore. The Log lists activities, with a detail screen: stats, route shape, elevation, heart rate, pace/speed charts that move a shared cursor, km splits, best efforts, plain-language data warnings, units switch.
- **Files:** GPX, TCX and FIT read and write (FIT checked by an independent decoder); import through the system file picker and export through the share sheet are built but not yet tested on a phone.
- **Layouts:** phone portrait (bottom bar, portrait only) and tablet (side rail, portrait and landscape, capped content width, two-pane Log). Tab order Feed, Maps, Record, Log, You. Verified on the Tab S11+; iPad not built.
- **Tests:** Rust 68, Flutter 49, all passing; clippy and the Dart analyzer clean.

## Bugs found on real phones and fixed this session
1. A real GPS fix from 1,400 km away was recorded and produced a 7,633 km distance. The live recorder now rejects impossible-speed fixes.
2. After finishing, the Log could show a stale list (the service reported "not recording" before the save landed). The service now reports a saving state and the Log reloads when opened.
3. Tablet Record screen stretched across the full width; content width is now capped.
4. A crash gap was counted in the saved activity's distance (live and saved totals disagreed). Segment breaks are now part of the data model, GPX and TCX.

## What does NOT exist yet (still needed for Phase 1)
- Map: offline Standard maps work (see `maps.md`); still missing are in-app region downloads, Terrain and Satellite styles (PLAN.md 18.1, Phase 1b), a custom map palette, and offline routing and search.
- Bluetooth heart-rate strap.
- Manual activity entry, editing and trimming, merge and split, interval workouts, gear, goals.
- Strength, yoga and swim recording (those sports are import-only for now).
- Outdoor accuracy testing and 60+ minute recordings on real routes (`accuracy-testing.md`).
- iOS (needs cloud macOS builds and an Apple Developer account).
- Polish pass and the new visionary items in PLAN.md section 18 (routes, messages, profile and QR, more exercises, health sync).

## Known risks
- Samsung and other makers can kill background apps over long sessions; only a few minutes were tested. Needs hours-long field tests and a battery-optimisation prompt in the app.
- The Keystore-wrapped database key means uninstalling or clearing data loses the log; there is no backup until accounts and sync exist (the app says so on the You tab).
- Young post-quantum crates are not used yet; only the mature encryption is (ADR 0002). External audit still required before launch.

## Update: second Phase 1 push (2026-11-02)
Built and tested since the list above:
- **Manual entry** (all sports; swim, strength and yoga use it as their main action). Hand-entered activities are labelled "Entered by hand", show only what was typed, and never count toward records.
- **Editing:** name, notes and sport; trim (with preview and a "cannot be undone" confirmation); split; merge (same sport, GPS only). Core, FFI and widget tests cover each.
- **Log views:** Activities, Summary (weekly, monthly, yearly totals, bar chart, sport filter, month calendar) and Records (per-sport bests from clean GPS activities only). Summary checked on the A13.
- **Bluetooth heart-rate strap:** the data parser is in the core with tests (8-bit and 16-bit values, contact flag, RR intervals, malformed input, random bytes). The Android scan/connect code and the Record screen card are built and the app compiles and runs with them. **NOT verified with a real strap**: no strap was available, so the connection path is untested hardware-wise.
- **Maps:** a test region around the simulated spot (up to zoom 14, 18.6 MB) installed on the test devices.
- **Tests:** Rust core 93 plus integration, FFI 13; Flutter 125. Analyzer and clippy clean.

Still NOT done, so Phase 1 is not complete: outdoor accuracy tests and 60+ minute recordings; a real BLE strap test; iOS; interval workouts, gear and goals; Terrain and Satellite styles; in-app map downloads; routing and elevation data; community routes. The A13 still holds an old 7,633 km test activity from the early GPS-jump bug (fixed since; it can be deleted in the app).

## Update: recording options and background reliability (2026-11-02, later)
- Sport Options now work, saved per sport: Auto-pause on or off; Countdown (off, 3, 5 or 10 s, with Cancel); Sound cues (spoken every km or mile: distance, time, and that km or mile's time, using the phone's offline text-to-speech). Data fields, route to follow and interval workouts still say Soon.
- Record warns when Android may stop Waypoint in the background (battery optimisation) and opens the system prompt to allow it. This is the main known risk for 60+ minute recordings on Samsung phones.
- Fixed: on tablets, Record lost its state (the Saved message) when the side rail hid during recording; live moving time showed 0 for the first seconds.
- Still to do for Phase 1: a 60+ minute recording with the screen locked on two phones, a measured-route accuracy walk, a real heart-rate strap test.
