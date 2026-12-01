# Waypoint

A free, open-source fitness tracker and community that keeps your data yours. Record runs,
rides, walks, swims, gym sessions and more. Everything private is encrypted on the phone before
it leaves it; the server stores locked data that it cannot read. Anyone can run the server.

<p>
<img src="fastlane/metadata/android/en-US/images/phoneScreenshots/1.png" width="24%" alt="Waypoint screenshot 1">
<img src="fastlane/metadata/android/en-US/images/phoneScreenshots/2.png" width="24%" alt="Waypoint screenshot 2">
<img src="fastlane/metadata/android/en-US/images/phoneScreenshots/3.png" width="24%" alt="Waypoint screenshot 3">
<img src="fastlane/metadata/android/en-US/images/phoneScreenshots/4.png" width="24%" alt="Waypoint screenshot 4">
</p>

## Status

- **Android app** (phones and tablets, Android 8 or newer): in testing before the first release.
  It is not in any app store yet.
- **Server** (Rust, runs in Docker): in testing.
- **iPhone and iPad:** not built. The brief for building it is `docs/apple/APPLE-AGENT-PROMPT.md`.
- **No independent security audit has been done yet.** Read `SECURITY.md` before you trust it
  with anything that matters to you.

## What it does

- GPS recording with auto-pause, laps, intervals and spoken cues; Bluetooth heart-rate, power,
  cadence and speed sensors; indoor and strength workouts.
- A log with maps, splits, zones, best efforts, personal records, training load and streaks, all
  worked out on the phone.
- Import FIT, GPX and TCX files, a Strava export or Health Connect; export everything.
- Offline maps and routes that follow paths, worked out on the phone.
- Following, posts, cheers, comments, clubs, events, segments, challenges, end-to-end encrypted
  messages and live location sharing while you record.
- Privacy zones that hide where routes start and end.
- No ads, no analytics, no paid tier. No account needed to record.

## What the server can see

Private activities, routes, health data, followers-only posts and messages are encrypted on the
phone. Public posts are public, and a server always sees some facts about requests (who, when,
how much). The full list is in `docs/what-the-server-sees.md`; the threats considered, and the
limits that remain, are in `docs/threat-model.md`.

## Build it or host it

- Build the app and the server: `BUILDING.md`.
- Run your own server: `docs/host-guide.md`.

## How the repository is laid out

| Folder | What is in it |
|---|---|
| `core/` | Rust: cryptography, file formats, statistics, sync, privacy rules |
| `ffi/` | Rust: the one bridge between the app and the core |
| `app/` | The Flutter app, with its Android code in `app/android/` |
| `server/` | The Rust server |
| `deploy/` | Docker files and settings for hosting |
| `docs/` | Designs, decisions (`docs/adr/`), protocol notes |
| `tools/` | Developer tools |

The product plan is `PLAN.md`, the screen specification `UI-SPEC.md`, and the rules every
change follows `AGENT-GUARDRAILS.md`. Much of this project was written with AI coding agents
working under those rules.

## Licence

Waypoint (app, core, bridge and server) is free software under the GNU Affero General Public
License, version 3 only (`LICENSE`). Bundled fonts, icons, models and libraries keep their own
licences: see `NOTICE`.
