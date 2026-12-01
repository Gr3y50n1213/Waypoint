# Polish pass plan (2026-11-09)

Status: **planning only, nothing built.** Per the UI process, no screen changes until the visionary
approves. Source: the visionary's notes and screenshots of 2026-11-09 (S20 FE), plus a read-only
review of the whole app in four parts (Feed and social, Recording, Log and Progress, You,
Settings and Maps). Findings marked (checked) were confirmed in the code by the project lead;
the rest come from the review and are confirmed again when fixed.

Good news from the field: recording with the Fitbit Charge 6 on a real route was steady.

## 1. What was asked for, and the plan

### 1.1 Top bars get out of the way
Now: Feed and Log keep their title and switcher fixed above the list. Pages opened over a tab
(Training load and about 40 others, `WpPage`) shrink the title but keep a bar pinned, so the
Training load chart is cut under it (screenshot).
Plan, one rule everywhere through the wrappers:
- Scrolling down slides the whole top (title, icons, switcher) away; any scroll up brings it back;
  it snaps fully open or closed, never half. The status-bar strip stays solid.
- Tapping the current tab again scrolls to the top.
- Stays fixed on purpose: Record and recording, Maps (controls over the map), a chat (header and
  message box), and a form while the keyboard is open.
- Reduce motion: the bar appears and disappears without sliding.
- Built once: `WpPage` (pages over a tab) and a new tab-page wrapper for Feed, Log and You.

### 1.2 Floating bottom bar
Now: the app's frame stops above the bar, and the page colour fills the gap around the pill: the
white (or dark) band that cuts rows off (screenshot: Diagnostics cut in half).
Plan: content runs behind the floating pill (Scaffold extendBody), each list gets bottom room so
its last row scrolls clear of the bar, and the pill gets one soft shadow and a hairline edge so it
reads as floating (UI-SPEC allows one subtle shadow on floating elements). It stays visible while
scrolling, as in Strava.

### 1.3 More contrast, more premium, no overhaul
Now: in light mode a card is almost the page colour (contrast 1.06 to 1), with no edge, so
everything reads flat; dark mode is a little better (1.12). Grey text 6.0 (light) and 7.2 (dark).
New (measured): grey text 7.6 and 8.6, main text 18.6 and 15.1, a fine edge on every card.
Plan (touches, not a redesign):
- Light: a soft tinted grey page with white cards and a hairline edge; slightly darker grey text.
- Dark: a deeper near-black page, cards a step up, hairline edges, slightly brighter grey text.
- One shadow only, on floating things (bottom bar, Record button, sheets).
- Placeholder skeletons instead of lone spinners while loading (UI-SPEC section 6).
- Smooth shared transitions where something grows into a page (the week ring, an activity's map).
- Every pair re-checked in the palette test (all 8 accents, light and dark).

### 1.4 Training load in words anyone understands
Now: two unlabelled lines (Fitness and Recent) with no scale, no touch, and three bare numbers;
the chart's gap does not even match the verdict (the verdict compares against at least 20, the
lines do not).
Plan (the maths in ADR 0016 stays; only the presentation changes, with an ADR to record it):
- Top: the word and one sentence in hours, e.g. "Steady. About 4 h of effort this week; your
  usual week is 3 h 30."
- Main chart "Your weeks": 12 weekly bars in easy hours (axis 2 h, 4 h, 6 h), a shaded band
  labelled "Your usual range", bars above or below it marked "More" or "Less" in words. Tap a week
  to see it: workouts, hours, how it compares, the word.
- The five-step scale stays, with "You are here: +21 %".
- Plain names: Fitness becomes "Your usual week", Recent "Last 7 days", Change "vs usual"; points
  explained once ("1 point is one easy minute").
- For Strava Fitness & Freshness people: a closed "Fitness and fatigue lines" section with axis
  numbers, line names at their ends, and drag to read a day.
- Heart rate and zones move to "How it is worked out" at the bottom.
- Each activity page shows its own load ("Load 64, about 1 easy hour").
- The Progress card gets six small weekly bars with the usual band instead of the bare lines.

### 1.5 Settings move off the profile
Now: the You tab is the profile plus every setting (Account, Notifications, Units, Your body,
Appearance, Glove mode, Haptics, Privacy, Backup, Sensors, Offline maps, Delete, About,
Diagnostics).
Plan:
- You (profile): a gear button top right, the profile header, streak, This week, goals (always,
  even before the first activity), recent activities with See all, Your stats. Signed out: a
  "Sign in or create an account" button in the header.
- Settings page, grouped: Account (account, notifications); Preferences (units, appearance, week
  starts on, your body, glove mode, haptics); Privacy (privacy center); Connections (sensors and
  apps); Data (backup, offline maps, export all, then Delete data on this phone, red and set
  apart); Help (about, report a problem); Sign out at the foot.
- Streak goal and week start move out of Appearance (they are not looks).

### 1.6 "Delete data on this phone" misbehaves
Seen: the title wraps to two lines and the row sits glued under Your data, not marked as
dangerous. In the code:
- It can say "Everything is backed up" while a backup is still uploading (a backup already
  running makes "back up first" return at once). Deleting then loses what had not gone up.
  (checked)
- Pressing Delete closes the sheet at once; sign-out can wait up to 30 s while You redraws as
  signed out; then the app vanishes, which looks like a crash.
- If the wipe fails it is swallowed: signed out, data still there, nothing said.
- If sign-in expires midway the sheet switches to "you have no account ... gone for good".
Plan: its own red row, last in Settings; the sheet stays open with real steps (Backing up,
Signing out, Clearing); it waits for the real end of the backup (with Skip after a while); errors
are shown; afterwards the app opens on a welcome screen: "This phone is cleared. Sign in to bring
your activities back."

### 1.7 A recording notification worth looking at
Now (Android 13 screenshot): "Waypoint" twice, Pause and Lap in white on pale mint (hard to read),
a "- /mi" placeholder, text-only buttons; after Pause or Lap the numbers vanish for up to 5 s; on
Android 16 the pace, lap and live-share line are missing.
Plan:
- Android 13 to 15: a proper card in the system's own colours (readable in light and dark),
  sport icon and name with the state (Recording, Paused, Auto-paused), the time large, then three
  labelled numbers (Distance, Avg pace or speed for rides, Heart rate when a sensor is on, else
  Lap). Buttons with icons: Pause and Lap; Resume and Finish when paused. Collapsed: one line,
  "Run, 24:13, 2.41 mi". Refreshes the moment a button is pressed.
- Android 16 (tablet): a Live Update with the clock in the status-bar chip, and a progress bar
  when following a route or doing intervals.
- Lock screen: time and distance only; live-share names stay private.
- The clock stops when paused (see section 3, Recording).

### 1.8 Better voice cues
Now: one sentence per km or mile ("3 kilometres. Time, 16 minutes 30 seconds. Last kilometre
..."), default voice fixed to US English, no audio focus (music is not lowered although the code
comment says it is: checked), splits up to 5 s off, two speech engines that can talk over each
other, silent on start, pause, laps and off-route.
Plan:
- Music ducks under each cue and comes back; no cues during a call.
- The best voice on the phone: the highest-quality offline voice for the phone's language. A
  "Hear a sample" button and a voice speed choice. If the phone only has a robotic voice, the
  settings say how to get a better one (free Google voices). Shipping our own voice is possible
  later but is a large download; not in this pass.
- Natural wording, read properly: "Mile 3 in 27 minutes 40. Last mile 9 minutes 5. Average pace
  9 13 a mile." Times and units are marked so the engine reads them as times and units.
- New cues (each can be turned off): started, paused and resumed, auto-pause, lap, off route and
  back on route, 10 s before an interval ends.
- Choices: every half, 1 or 2 units, or every 5 or 10 minutes; what to include (time, pace, heart
  rate).
- One speech queue for everything; splits taken from the recording itself, not a 5 s tick.

### 1.9 This week opens into "Your week"
Now: the Feed's This week card cannot be tapped.
Plan: tapping it opens Your week, the ring growing into place: distance against your usual
week, time, climb and count; a bar per day (tap a day for its activities); by sport; against last
week; streak and weekly goal; this week's activities; arrows to step back through weeks. The same
page opens from Progress and the This week widget.

### 1.10 Zoom and crop for profile and cover photos
Now: the phone cuts the middle of the picture to shape with no say.
Plan: after picking, a crop screen: pinch to zoom, drag to place, rotate. Guides show exactly what
is kept: a circle for the profile picture; for the cover the real 3 to 1 band with where the
profile picture overlaps it. Use photo or Cancel; Change photo can re-crop. Built in the app (no
new package); the phone still re-encodes the result, so no camera or location data leaves it.

## 2. Fix first: privacy and data loss
1. Privacy zones are not loaded at start (checked). Until the Privacy center, a route page or a
   post loads them, a share picture, live share and "Share with everyone" on a route use no zones
   and the default 200 m ends, so a home could show. Load at start and wait for them before any
   share.
2. "Make a segment" publishes the route's whole line, zones and ends included. Trim it and let
   the person pick the stretch.
3. Delete data: false "backed up" (1.6, checked).
4. Deleting an activity does not remove its shared post, so followers keep seeing it; the dialog
   says only "removed from this device" (checked: no post removal in the delete path).
5. Swiping the app away mid-run loses laps, the trail and the route being followed; live share
   stops sending but the notification still says it is sharing.
6. Possible crash when Android restarts a recording service by itself on Android 14+ (device
   check).

## 3. Bugs found, by area
### Recording
- The big Time keeps running while paused (checked: it is time since start). Strava users expect
  it to stop; show moving time live, elapsed on the save screen.
- No GPS state: "Ready" whenever permission is granted; nothing if Location is off; a run with no
  fixes ends "There was nothing to save".
- Heart rate freezes on its last value when the strap drops; no "sensor lost" notice.
- Rides default to pace; cyclists expect speed (fields, notification, map card).
- Pace shows silly values in the first metres of a run or lap.
- The auto-pause sentence pushes the big numbers down at every stop.
- Live numbers are smaller than the 64 sp the style guide asks; glove mode does not enlarge them;
  glove-mode controls overflow on 360 dp phones.
- An "Activity saved" message can appear when nothing was saved.
- The countdown is silent (no haptic or sound); off route shows only on the Map page.
- Imperial users see "1.61 km left" in intervals.
- Notification permission is never checked on its own.

### Feed and social
- Tapping a face or name never opens the person's profile (cards, comments, cheers, club
  members, chat header) (checked).
- Someone else's profile always says "No activities shared yet" (checked).
- The Feed shows only the newest 30 posts; older ones cannot be reached (checked).
- The Feed goes stale after a post's page: a deleted post stays, new cheers do not show.
- A post that cannot be sent offers only Retry, forever (checked); a second post made while one
  uploads may wait forever.
- Unblocking does not bring a person back until restart (checked); blocking points to the wrong
  place to unblock.
- Only club notifications can be tapped; cheers, comments and follows go nowhere; no Follow back.
- Club shares duplicate, show twice in your own Feed and drop photos and words.
- Edit event does nothing when the event was opened from Feed > Clubs or the tablet side column.
- Empty and error messages contradict ("Could not load" with "No clubs yet"); errors have no Try
  again; a chat stops checking for messages after an error.
- People show as raw usernames with initials; no display name or photo on cards.
- No Share or menu button on cards (long-press only); no mute.
- Locked posts show a Run icon and "Entered by hand".
- Reply to a reply names the wrong person.
- Bio limit not enforced while typing; leaving Edit profile drops edits without asking.
- "1 followers"; follower counts cannot be tapped.

### Log, Progress, activity pages
- Calendar letters are fixed Monday-first but US phones start the week on Sunday: every date sits
  under the wrong letter (checked).
- Log rows and share pictures pair elapsed time with a pace from moving time (checked).
- Splits are always per km, also for miles users ("Best km") (checked).
- Progress counts distance only: strength or yoga shows "0.0 km" and empty bars.
- Health Connect activities with no distance show "0.00 km", "Climb 0 m".
- Chart distance ticks are misplaced on long climbs.
- Week headers have no year; the calendar steps a month at a time (years of Strava imports).
- Active-days goals count two walks on one day as two.
- Pace hidden for typed-in activities; typed-in duration, distance and date cannot be edited;
  Edit drops unsaved changes on Back.
- Manual entry has no "how hard was it", no seconds, and allows tomorrow.
- Goals use "pace" to mean schedule ("On pace", "Pace today: 23.3 km").
- Large logs build every row at once (may stutter with thousands of imports).

### Tablet (new Galaxy Tab A7 Lite, 2026-11-09)
- Record on a wide window: the right half is empty when location is off (no map, no message),
  and the bottom tray covers part of the sport row.
- Signed out, the tablet side column logs "feed side clubs: Sign in to share." as an error at
  every start: it asks for clubs without an account.

### You, settings, maps
- The Notifications page can say "All on" while Android blocks notifications.
- Route drawing: a tap while "Finding the way" adds points out of order (zig-zag, wrong
  distance); Cancel and Clear throw a drawn route away without asking.
- Locate me uses only the last known position.
- The route page shows no map outside downloaded areas; no Follow this route from there.
- Privacy center text is out of date (Live share "planned"); "hidden (0 m)" when hiding is off;
  zones in metres for miles users.
- Offline maps: import errors shown in the green success banner; areas named by raw coordinates.
- Appearance shows developer text ("Button text 4.8 : 1 ... Both pass") and a dead sample switch.
- No first-launch welcome; "Sign in" and "Log in" mixed; no Export all (the delete sheet tells
  people to export one by one).

## 4. Order of work
1. Privacy and data-loss fixes (section 2), with tests.
2. Look and chrome: floating bottom bar, top bars that hide, contrast and premium touches.
3. You and Settings split; Delete data rebuilt.
4. Training load redesign (ADR); Your week page.
5. Photo crop.
6. Recording: clock, GPS state, heart-rate loss, ride speed, notification, voice cues.
7. Feed, Log and Maps bug batch (section 3).
8. Full test run, screenshots on the A13, S20 FE and tablet (light and dark, large text), then one
   release build when the PC is free, installed on all three.

Heavy jobs (full tests, the build) wait for a quiet PC, one at a time.

## 5. Decisions (the visionary, 2026-11-09)
- Mock-ups first: the changed screens go on a mock-up page for approval before any code
  (a private mock-up page, published 2026-11-09).
- Recording clock: stops when paused (moving time live; total time on the save screen).
- Notification: "whatever is best for users, accessible and looks nice": the system-coloured card
  (readable in light and dark, follows text size and contrast settings), accent on icons and buttons.
- Bottom bar: always visible; only the top bar hides.
