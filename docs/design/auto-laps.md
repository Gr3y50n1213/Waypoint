# Auto laps: what real apps do, and what Waypoint does

Written 2026-11-02 from the visionary's request: "intelligent auto lap tracking; not every run, walk or ride has laps; look into it, don't guess."

## What the established apps do (sources checked 2026-11-02)
- **Garmin watches have two modes**, both optional and off for some activities: *Auto Lap by distance* (a lap every set distance such as 1 mi or 5 km, the interval is adjustable) and *Auto Lap by position* (a lap each time you pass a chosen point, which suits loops and a track because the laps stay the same length even when the route line wobbles). Sources: [Garmin manual, Marking Laps by Distance](https://www8.garmin.com/manuals/webhelp/fenix5plus/EN-US/GUID-5E34E41D-D8CB-496E-839D-BC1F0CBFCC48.html); [DC Rainmaker, Auto Lap by position](https://dcrainmaker.com/2011/08/look-at-garmin-auto-lap-by-position-for.html).
- **Apple Watch** lets you switch on *splits* for outdoor running at a chosen distance, with an alert. Users report it was switched on by default in an update and that it confused people when they did not want it. Sources: [macReports](https://macreports.com/how-to-set-up-workout-splits-with-notifications-on-apple-watch/), [Apple Community](https://discussions.apple.com/thread/254787453).
- **Not found:** I could not find a reliable description of how Strava or Nike Run Club handle auto laps, and I found no maker that detects interval sessions fully automatically. I am not claiming anything about them.

## What follows from that
1. **Distance laps and splits are the same thing.** Waypoint already computes a time for every kilometre (the Splits tab), so "auto lap by distance" adds nothing new. We do not show a second, identical table.
2. **Position laps are the part that needs detecting.** On a track or a loop course the splits per kilometre are awkward (a 400 m lap does not divide a kilometre) and what a person wants is one time per lap. Garmin makes the user choose a point. Waypoint can find it.
3. **Forcing laps on everyone is a known annoyance** (the Apple Watch complaints). So laps appear only when the track clearly shows loops, and never for a one-way run, an out-and-back or a walk to the shops.
4. **Sports without GPS** (strength, yoga, swim, treadmill) have no loops to find. Pool laps will come from a watch (PLAN.md 7B).

## Rule (built in `core/src/auto_lap.rs`)
- Applies to GPS activities in run, ride, walk and hike.
- The start point is the first position. A **lap is a return to within 25 m of the start after being more than 60 m away**.
- It is a lap course only when there are **at least 2 completed loops**, each **at least 150 m**, and **at least 2 of them within 15% of the median loop length**. This is what makes a track (400 m), a park circuit or a block loop count, and what stops a run that happens to pass home twice at different lengths.
- Laps run from the start to the last return; what is left after that is shown as a final partial lap if it is over 50 m.
- It runs on the saved track (so it is identical on the phone, an imported file and the tablet) and never changes the recorded points. Manual laps you pressed during recording are still kept in the journal.
- Honest limits: a loop course that does not start where the first lap ends (a figure of eight, a different start on lap 1) is not detected; interval sessions (fast and slow repeats) are not detected yet; GPS error of more than 25 m at the start can miss a return. These are the next things to test with real tracks.

## Later
- Interval detection (alternating fast and slow stretches) needs real interval recordings to test; build it together with the interval workout builder (PLAN.md 7).
- A user setting "Auto laps: Smart, Distance, Off" if people ask; today Smart is the only mode and it is quiet when nothing is obvious.
