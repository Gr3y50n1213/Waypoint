# ADR 0010: Smart routes and the routing engine

Status: **accepted 2026-11-06**: the visionary left the choice to the project lead ("whatever works best for this project, fits our goals and rules, and what people would want"). Open questions 12, 16 and 17 point here.

## What it is for
- **Snap to paths:** when you draw a route, it follows real roads, paths and trails instead of straight lines between your taps.
- **Suggested routes:** "a 10 km loop from here", or from A to B, shaped for the sport (a run avoids busy roads; a ride prefers smooth surfaces).
- **The Surface filter** on Maps (paved, gravel, trail), which needs to know what each path is made of.
- **Real climb for drawn routes**, from elevation data, so difficulty is not "unknown".

## The privacy question
A routing engine has to know where you want to go. Asking a server means the server learns your start and end points, often your home. Asking the phone itself means nothing leaves it.

## Options
| | On the phone: **BRouter** | On your server: **Valhalla** (or GraphHopper) |
|---|---|---|
| Privacy | Nothing leaves the phone | Your own server sees each request (start, end, sport); we would keep no log and never link it to your account |
| Works offline | Yes, once the area is downloaded | No |
| Quality for running, riding, hiking | Very good (made for bikes and hiking; walking profiles exist) | Very good, all sports, smoother loops |
| Data on the phone | About 50 to 250 MB per 5 by 5 degree square, downloaded like maps | None |
| Server cost | Only serving the public data files (no personal data) | Needs much more memory and disk; rebuilt from OpenStreetMap regularly |
| Licence | GPL-3.0, which fits Waypoint's AGPL-3.0 | MIT (Valhalla), Apache-2.0 (GraphHopper) |
| Effort | Android: bundle the BRouter library, a channel to it, download and update its data | Server: run and update the engine, an API, a rebuild |

**Elevation** is needed either way: open elevation data (Copernicus or SRTM), packaged per area like the Terrain the server already draws.

## Recommendation
**BRouter on the phone**: it keeps Waypoint's promise that where you go stays with you, and works without signal on the trail. The server only hands out the public routing data files, the same way it hands out maps. Start with snap-to-paths when drawing (the most used), then suggested loops, then the Surface filter.

## Questions for the visionary
1. **Where should routing run?** On the phone (recommended); or on your server for easier setup and smoother suggested loops.
2. **What first?** Snap to paths while drawing (recommended); or suggested loops ("10 km from here").
3. **Routing data:** downloaded with the maps for the places you go (recommended, about 100 MB more per area); or only when you ask.

## Decided (2026-11-06)
BRouter on the phone, as recommended: it is the only choice that keeps where you plan to go on your phone (the privacy promise in PLAN.md and the guardrails), works with no signal, and is what people who plan runs and rides want (paths that follow real ways, by sport). First snap-to-paths while drawing, then suggested loops, then the Surface filter. Routing data is fetched with the maps for the places you go. Built after live share.

## Built (2026-11-06)
- **Snap to paths while drawing:** BRouter's routing core (MIT, v1.7.10, copied unchanged into `app/android/brouter`) runs on the phone. Drawing has a Follow paths switch (on by default): each tap is joined to the last along paths for the sport (the hiking profile for runs, walks and hikes, stricter about rough mountain paths for runs and walks; the trekking profile for rides). Without the area's data, or if no way is found, the leg is a straight line and the screen says why. Undo takes a whole leg away.
- **Path data:** the server's `GET /v1/routing/{square}.rd5` fetches BRouter's public file once and keeps it (refreshed after a week); the map downloader fetches the files for the places you go with the maps, on the same Wi-Fi rule. Needs the server rebuild to go live.
- **Suggested loops:** Suggest a loop in drawing picks a length for the sport and asks BRouter's round-trip mode for a loop from the first point (or the middle of the map); Try another turns the way it heads out, a quarter turn each time.
- **Real climb for drawn routes:** the path data carries heights, so a route drawn entirely along paths is saved with them and gets a real climb and difficulty; one with any straight leg keeps "unknown" rather than a climb that leaves part out.
- **Not yet:** the Surface filter.
