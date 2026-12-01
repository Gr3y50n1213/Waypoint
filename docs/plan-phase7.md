# Waypoint plan, phase 7 (2026-11-04)

Next we make Waypoint work anywhere, not just near the project PC, then rebuild the screens the
visionary flagged until they are production ready. Six stages, each tested on every device before
the next starts. This extends PLAN.md (sections 4.5, 6.2, 7B, 8.4 and 18); it replaces nothing.

## Answers to the visionary's questions

**What changes if sign-ups close?** Nothing for existing accounts: everyone signed in stays signed
in and keeps everything. Only new accounts are affected. The server already supports three modes
(`WAYPOINT_REGISTRATION`):

| Mode | Who can make an account | Good for |
| --- | --- | --- |
| open (now) | Anyone who finds the address | Public servers with spam protection |
| invite | Anyone with an invite code you hand out | Friends and family, testing |
| closed | No one new | A private server that is full |

Recommendation: **invite**. The server side exists; the app needs an "Invite code" field on Create
account and a "Make an invite" button for the server owner (stage 3).

**Privacy zones: user-set zones or 200 m from start and finish?** Both, layered. This is what the
best apps do and it covers more cases than either alone:

1. **Hide the start and end of every shared activity**, on by default: 200 m, adjustable to off, 200,
   400 or 800 m (catches the places you never thought to mark).
2. **Privacy zones you place** (home, work, a friend's house): a pin on the map and a radius of 200 m
   to 1 km. Any part of a shared route inside a zone is removed, not only the ends, so a run that
   passes your house mid-route is covered too.
3. **The circle is not centred on the pin.** It is shifted by a random amount (kept on the phone), so
   repeated activities cannot be used to find the true centre by drawing lines.

Both are applied on the phone before anything is locked or sent (PLAN.md 4.5). Zones are stored in
the encrypted backup, never on the server in the clear.

**The tablet on cellular.** Fine: the tablet's Wi-Fi blocks the domain, cellular does not. Once the
server is always-on (stage 1) every device uses the domain build and no USB cable is needed.

## Order of work

1. Always-on server in Docker: everything else is tested on it, away from the PC.
2. Redesign: the screens flagged as not production ready (Record, activity page, charts, Log, tablet).
3. Safety: report and block, privacy zones, invite codes, event meeting pin.
4. Notifications when closed, widgets, lock-screen recording.
5. Maps: offline everywhere, smart storage, terrain and satellite worldwide, smoother loading.
6. Full test pass on every device, written report, then a release candidate.

Stage 2 comes before features because it touches the same screens later stages build on.

## Stage 1: always-on server in Docker (done 2026-11-04)

Goal: the server runs in Docker on any operating system (Windows, macOS, Linux; Intel or ARM),
starts by itself after a restart, and every phone reaches it over the domain from anywhere.

- [x] Multi-architecture image (amd64 and arm64), small, non-root, with a health check (PLAN.md 6.2)
- [x] One `docker compose up -d` that brings up the server and the Cloudflare tunnel together; data in a named volume
- [x] Restart on boot (`restart: unless-stopped`) on Docker Desktop (Windows, macOS) and Linux
- [x] Move the live data (accounts, maps, tiles) from this PC into the container without losing anything
- [x] `waypoint-server doctor`: checks the domain, tunnel, disk and clock, in plain words
- [x] Daily encrypted backup of the server's data to a folder you choose
- [x] All devices on the domain build; the USB-only builds retired
- Done: the live server runs in Docker in WSL on the PC (data in a volume, daily backups to a folder outside the repository); the startup shortcut keeps WSL running; after a restart the tunnel, Docker and the server come back by themselves; doctor passes; tablet (cellular) and A13 work over the domain.
- Accept: unplug this PC's USB cables; every device signs in, syncs and shares over the domain on cellular; a reboot of the host brings the server back with no action.

## Stage 2: redesign to production quality (built 2026-11-05; photo and video posts built 2026-11-05, server update waiting for the visionary's approval)

Chosen designs (2026-11-04, docs/design/wireframes/redesign-chosen.html): Record A, Recording A with C as its map page, Activity C with a panel you pull down for a near-full map, Charts A with linked touch and a detail view per chart, Log A polished, tablet B.

- Built (2026-11-04 to 05): Record, Recording (numbers and live map pages, hold to finish), Activity page (chips on the map, pull-down panel), linked charts with an analysis per chart and heart rate by zone, Log (week cards, sport chips, search), Progress in place of Summary (this week against your usual week, goals, twelve weeks, active days, streaks; docs/design/wireframes/progress-design.html), small dismissible data warnings, tablet Feed side column and Clubs in two columns. Checked on the A13 (simulated GPS) and the tablet; 712 app tests pass. Not checked: an iPhone build (no Mac).
- Changes from the original list, by the user's choice: the activity page keeps a panel, but you pull it down instead of tapping a full-screen button; Route on the Record screen waits for route following (Options is there instead).

Goal: every screen named below looks deliberate on a phone and on the tablet, with numbers aligned.

**Record (before you start)**, like Strava:
- [x] No map behind it. A clean screen: your pinned sports as large choices at the top (pin up to 4; long-press to pin or unpin), one big round Start button, then GPS status, heart-rate strap and settings as small round buttons
- [x] No sheet that looks like it can be dragged
- [x] "Other sports" and "Add manually" as quiet links below

**Recording**:
- [x] Two pages you swipe between: the numbers (large, aligned, sunlight-readable) and the map
- [x] The map page zooms and pans freely; a "follow me" button re-centres on you; it never fights your finger
- [x] Pause, Lap and Finish stay where your thumb is

**Activity page** (the screenshots):
- [x] Replaced by the user's choice (option C): a panel you pull down for a near-full map, no full-screen button
- [x] Stats in a grid where every label is one line, every number has the same size and baseline, units smaller and aligned
- [x] Tabs never cut off ("Overview" and "Compare" were cropped)
- [x] A data warning becomes a small, dismissible note, not a large banner

**Charts**:
- [x] Soft gradient fill under the line, smoothed line, rounded ends
- [x] Axis labels and units; average shown as a dashed line with its value
- [x] Heart rate coloured by zone; pace with faster up
- [x] Touch and drag shows a value bubble and the same moment on the map
- [x] Animate in once, calmly (never bouncy on data)

**Log**:
- [x] Phone: a calm list, one line of key numbers per activity, grouped by week with week totals
- [x] Tablet: list on the left, the selected activity on the right, nothing duplicated or crammed

**Tablet layout everywhere**:
- [x] Content width limits, two columns where they help (Feed, Clubs, Log), no wide empty strips
- [x] Navigation rail styled to match (2026-11-05: same labels as the bottom bar, runs the full height)

**Everywhere**:
- [x] Every number uses tabular figures and aligns with its neighbours (2026-11-05: the theme already did text; buttons, chips, tabs, bar labels, snackbars and chart labels now do too)
- [x] The Feed's colourful stat icons decided: one accent (the visionary, 2026-11-05). Sport badges use the accent; parts of a whole use accent, moss green, then a new clay colour
- [x] Edge to edge on Android (the visionary, 2026-11-05): no grey strip behind the status bar, no black strip behind the gesture bar; icons follow the theme

**Photos and video in posts** (asked and approved 2026-11-05; wireframe docs/design/wireframes/photos-video.html; built 2026-11-05):
- [x] New post from the Feed (+), next to Search: words, up to 5 photos or videos, at most one video of up to 1 minute (a longer clip asks which minute), audience
- [x] Photos and video on an activity, when saving or later from its page
- [x] Feed cards (Strava-like order): media full card width in one frame per post (first item's shape, kept between 4:5 and 16:9); videos play silently when on screen, one at a time
- [x] Full screen: swipe, pinch to zoom, swipe down to close; video controls
- [x] On the phone: re-encode (JPEG at most 2048 px; video 720p), strip location and camera data, seal with the post's key (existing envelope sealing, no new cryptography), send in the background, retry by itself
- [x] Server: store sealed media (tested; the live server still needs rebuilding) with a size limit and a per-account quota, serve it only to people who may see the post, delete it with the post
- [x] Route and map: with map (Standard, Terrain, Satellite), route only or no route; map or photo first; a live preview; the map sent as a picture drawn on the phone
- Accept: a test proves the server never receives media with location data or unsealed bytes for a private post; the Feed keeps its frame sizes on a phone and the tablet.

- Accept: side-by-side screenshots (phone and tablet, light and dark, large text) reviewed by the visionary before merging.

## Stage 3: safety (built 2026-11-05; goes live with the server rebuild)

- [x] (built 2026-11-05: from the Feed, the post page, comments, messages, profiles, clubs and events; the reporter chooses whether to show a locked item) Report a post, comment, message, club or person: a reason, sent with the item so the server owner can see what was reported (the reporter's phone reveals it; nothing else is readable)
- [x] (built 2026-11-05; a blocked one-to-one chat now refuses messages both ways) Block from a profile, a post, a comment or a message: they disappear from everything both ways; a Blocked people list in You to undo it
- [x] An owner's view on the server for reports (reviewed with plain actions: hide, suspend) (built 2026-11-05: a page on this computer only, port 8788 with a secret link from `waypoint-server admin url`; also suspended accounts and invite codes)
- [x] Privacy zones and start/finish hiding as described above, with a map to place zones (built 2026-11-05, with pin dropping; applied to posts, map pictures and share pictures)
- [x] Invite codes for sign-up (built 2026-11-05: Create account asks for one when the server joins by invitation; codes are made on the review page)
- [x] Event meeting point as a pin on a map (with the place name typed or chosen), shown on the event page (built 2026-11-05, with directions in the phone's maps app)
- Accept: a blocked person cannot see, cheer, comment, message or find you; a test proves no shared route point lies inside a zone.

## Stage 4: notifications, widgets, lock screen

- [~] Notifications when the app is closed: the server sends an empty wake-up, the phone fetches and shows the words (PLAN.md 8.4). Firebase for most phones; UnifiedPush (no Google) as an option. **Built 2026-11-05:** a background check every 15 minutes (WorkManager) for everyone, and instant wake-ups through UnifiedPush when the phone has a push app (ntfy). Message words never appear; locked screens say only "Something new". **Waiting:** Firebase needs the owner's Google account and a small relay
- [x] Notification settings per kind (cheers, comments, follows, clubs, events, messages): You, Notifications
- [x] Android home-screen widgets (built 2026-11-05, plain Android widgets drawing a summary the app saves; Glance was not needed): This week, Goal progress, Last activity, Quick start, Streak (PLAN.md 7B.1), refreshed after every save and sync, correct in light, dark and large text
- [x] Recording on the lock screen (built 2026-11-05: live clock, distance, Pause and Lap, or Resume and Finish; Live Update request on Android 16): Android's live recording notification (time, distance, pause and lap buttons), using Live Updates on Android 16
- [ ] iPhone: Live Activities and widgets, built when an iOS build route exists (see questions)
- Accept: with the app swiped away, a cheer arrives within a minute; widgets update within a minute of a save; the lock screen shows a recording's time and distance live.

## Stage 5: maps

- [x] Offline for every layer: Standard, Terrain and Satellite (checked in airplane mode on the A13, 2026-11-05)
- [x] Automatic downloads (Wi-Fi or cellular, your choice): your home area and usual places kept; while you record, the area around you is saved even when you have signal
- [x] Smart storage: an area unused for 30 days is removed; your home area never is; a storage limit you set (default 2 GB); a Storage screen showing what is kept and why
- [x] Travel: a marathon city is kept while you are there and for 30 days, then removed; still viewable online any time
- [~] Terrain and Satellite outside the US (built and tested; live after the next server rebuild): an openly licensed worldwide source for each, served through your server (research spike first; see questions)
- [x] Smoother loading on every device: tiles fade in, lower-zoom tiles stay until sharper ones arrive, no blank grey squares, a map background colour that matches the style
- [x] Map credit: a small, quiet ⓘ in the corner that shows the full credit when tapped (allowed by OpenStreetMap's attribution guidelines for small screens)
- [x] Record screen backdrop removed (stage 2), which also ends the wrong-area problem seen in testing
- Accept: airplane mode after a run shows that area in all three layers; storage stays under the limit over a simulated month of travel.

## Stage 6: test pass

- [ ] Every flow on the S20 FE, A13 and tablet over the domain: sign-up with invite, sync, record (with the Fitbit if it shares heart rate), share, clubs, two-person flows, segments, notifications, widgets, maps offline
- [ ] Animations, button states, long presses and haptics checked on each device; reduce motion respected
- [ ] Written test report with screenshots (simulated locations only)
- [ ] Release candidate build
- Accept: no known bug left open without a written reason.

## Questions for the visionary

1. **Where should the server run all the time?** This PC (must stay on and awake), another computer at home, a small rented server (about 4 to 6 US dollars a month), or a Raspberry Pi. Docker makes any of these work; the choice is about uptime and cost.
2. **Notifications:** may we set up a free Firebase project under your Google account? Without it, notifications when the app is closed only work through UnifiedPush (an extra app on the phone).
3. **Worldwide satellite:** the free, openly licensed worldwide imagery is 10 m sharp (roads visible, single trails not). Sharper worldwide imagery is not free to redistribute. Is 10 m outside the US acceptable?
4. **iPhone:** an iPhone build (widgets, Live Activities) needs a Mac or a paid cloud build service. Do it in this phase, or after Android is finished?
5. **Feed stat colours:** answered 2026-11-05: one accent, with primary, secondary and tertiary colours for consistency.
6. **A13 PIN**, if you want it used for testing.
7. **Test data** on the server (accounts taba and pairb, Ridge Club, Dawn Runners, the "Afternoon walk" segment): keep or remove?
