# Accuracy testing protocol

Phase 1 acceptance gate (PLAN.md section 7A). Automated tests in `core/` prove the maths on synthetic tracks. They do NOT prove real-world GPS accuracy; that needs the field protocol below with real devices.

## Automated (done, runs in CI)
- Synthetic run/ride tracks: distance within 1% of the known value; gap, jump and time-order detection; round trips through GPX, TCX and FIT keep every sample.
- FIT output is read back by an independent decoder (`fitparser`), which checks structure and CRC.

## Field protocol (to do, needs real devices and outdoor time)
For each launch sport that has GPS (run, ride, walk, hike; open-water swim later):
1. Choose a route with open sky, at least 5 km (run/walk) or 20 km (ride), and one section with tree cover or buildings.
2. Carry the reference device (GPS watch or bike computer, set to 1 s recording) and the phone running Waypoint together, phone in the same place each time (armband or pocket, written down).
3. Record the same route at least 3 times per sport, on different days, plus one long (60+ min) run with the screen locked and the app backgrounded, and one forced app kill and resume.
4. Export both recordings as FIT/GPX and compare with the project tooling: total distance, elevation gain, moving time, and sample rate.
5. Record phone model, OS version, battery saver state and weather.

## Pass criteria
- Open-sky distance within +/-2% of the reference.
- Elevation gain within a tolerance to be set once DEM correction exists; document the measured values.
- HR and power values identical to what the sensor reported (no smoothing in stored data).
- Kill-and-resume loses no more than a few seconds of data.
- Exported files open in at least two other tools.

## Results
Table of devices, routes, deltas and verdicts goes here after testing. Empty until real testing is done.

## Result log

### 2026-11-02, Galaxy A13 4G, walk (real GPS, visionary's test) FAILED the accuracy target
- **Correction (same day, from the visionary):** the A13 figure was in kilometres, not miles. Converted, Waypoint said about **1.57 miles** and the Fitbit Charge 6 said **1.45 miles**, so Waypoint was about **8% higher**, not 2 times. Still outside the +/-2% target, so the cause below still applies, just smaller.
- First report (wrong unit): Waypoint more than 3 (it was kilometres); Fitbit about 1.5 miles.
- The Fitbit is not ground truth either (the Charge 6 can use the phone's GPS or its own estimate), so the real distance is unknown. A measured route is needed (see the protocol above). Either way, a 2 times gap means Waypoint is too high or the Fitbit is far too low, and the first is more likely.
- Likely cause, found by reading `core/src/live.rs` (not yet proven with the real track):
  1. Distance is the sum of the straight-line distance between every consecutive accepted fix. Fixes are accepted if their reported accuracy is 50 m or better (`MAX_ACCURACY_M`), which is very loose.
  2. At walking speed the position wobbles by several metres between one-second fixes. Summing that wobble adds distance that was not walked, and the effect is largest for slow movement.
  3. Standing still adds distance too, because the wobble continues and auto-pause only catches speeds below its threshold.
  4. The A13 is a budget phone, so its GPS is likely noisier than a flagship.
- Fixes to try and test (later, in this order): ignore fixes worse than about 20 m; ignore movement smaller than the fix's own accuracy; integrate the GPS Doppler speed over time when its accuracy is good instead of summing position changes; smooth the saved track and recompute distance on the smoothed track (the raw points stay unchanged); auto-pause earlier. Each one needs a simulated noisy-walk test showing the distance comes back to within 2%, plus a real measured-route walk on at least two phones.
- To prove the cause: export that walk as GPX from the app (Activity, More, Export GPX) and compute its distance with and without filtering.

### 2026-11-02, fix built and tested in simulation (not yet on a real walk)
- Distance now comes from a smoothed path (docs/metrics.md, Distance). The same steps run live and on the saved activity.
- A simulated budget-phone walk shows the effect: raw summing gives +126% with 1.5 m of jitter (the A13 walk was about +8% against the Fitbit, so its real jitter is milder than this test). With the filter: +0.9%. Heavier jitter (2.5 m): +1.8%. Extreme jitter (4 m): +2.3%.
- Live recorder test: a noisy simulated walk reads within 2% live, and the saved activity matches the live number. Two minutes standing still with GPS wobble now auto-pauses (before, the wobble looked like walking).
- Clean tracks, including imported files, change by under 1%.
- **Still to do before calling it fixed:** walk a measured route (a track, or a route measured on a map) with the A13 and a second phone, and compare. The simulation is only as good as its noise model.
