# ADR 0023: Recording clock, notification card and voice cues

Date: 2026-11-10. Status: accepted (polish pass, docs/plan-polish-pass.md 1.7, 1.8 and section 3,
Recording; decisions of 2026-11-09: the clock stops when paused; the notification is "whatever is
best for users, accessible and looks nice", so the system-coloured card).

## Decision
- **The big clock is moving time.** It stops while paused or auto-paused, as Strava users expect.
  The total time (pauses included) is a tile ("Total time", the new default in place of Moving
  time) and is on the save screen. The notification and the Live Update count moving time too.
- **The notification** (Android 13 to 15) is a card in the system's own notification colours
  (TextAppearance.Compat.Notification), so it reads in light and dark and follows text size; the
  accent is only on the small icon and the buttons. It shows the sport and state, the time large,
  then Distance, Avg pace (Avg speed on a ride) and Heart rate (Lap without a sensor), a line for a
  live share or a route ("2.1 mi to go"), and icon buttons: Pause and Lap, or Resume and Finish.
  Paused, it says "Stopped. Paused for 0:42." Collapsed it is one line, "Run, 24:13, 2.41 mi".
  The lock screen shows a public version with time and distance only, so who a live share goes
  to stays hidden until unlocked. A button press redraws the full card at once (the service used
  to post a blank one first, so the numbers vanished for up to 5 s). On Android 16 it stays a
  standard notification asking to be a Live Update, with interval progress as a bar.
- **Restarts on Android 14 and newer:** if Android refuses to let the service run in the
  foreground when it restarts it by itself, the service stops cleanly; the journal is kept and the
  app offers to carry on with the recording.
- **One voice** (Speaker.kt) for cues and the interval coach, in one queue, so they never talk
  over each other. Music ducks under each cue (transient audio focus, may duck) and comes back;
  nothing is said during a call. The voice is the best installed offline voice for the phone's
  English (else US English): its own country first, then quality, then latency.
- **What is said** (Settings, Recording, Voice cues): every half, one or two km or miles, or every
  5 or 10 minutes; Distance and time, Last split, Average pace (speed on rides), Heart rate;
  also Started and finished, Paused and resumed (and auto-pause), Laps, Off route and back, and
  a 10-second countdown before a timed interval ends. Slower, Normal or Faster, a sample in the
  phone's own voice, and the voice's name. Wording is natural: "Mile 3 in 27 minutes 40. Last
  mile, 9 minutes 5. Average pace, 9 13 a mile. Heart rate 148." Splits are taken about every
  second and the moment a distance was passed is worked out between two readings, so they are
  not seconds late. Each sport still turns cues on or off in its options.
- **Record before you start:** the GPS tile says Location off, Not allowed, Searching or
  "Ready, 5 m", from a light GPS listener that runs only while Record is open (30 s after the last
  ask, and never in the background). Only the fix's accuracy and age reach the app, never a place.
- **During a recording:** a strap that is reconnecting, or connected but silent, shows "Heart rate
  lost" instead of its last number. Rides start with speed fields. Pace shows a dash for the first
  50 m of a recording or lap. The auto-pause sentence is gone (the state pill says Auto-paused),
  so the numbers no longer jump at every stop. Off route is worked out at every reading, not only
  on the map page. Swiping the app away clears the "Live" line, since the app stops sending.

## Consequences
- No new permission, no network use; speech is the phone's own engine, offline.
- Kotlin unit test: VoiceCuesTest (wording, splits between readings, time cues, rides).
