# ADR 0013: Maps without accounts, kept in blocks, refreshed monthly

- Status: accepted
- Date: 2026-11-07

## Context
The visionary wants maps to need no setup: no files to import; the phone picks what it needs from its
own GPS and the places you usually go, keeps a sensible amount, updates it and caches by your common
places. Where people go stays on the phone; the server only hands out maps and should keep no record
of where anyone looks.

Automatic downloads (docs/maps.md) already picked squares from the phone's location and activities,
but only for signed-in phones (a fresh phone showed no map at all), every request carried the
account, squares were never refreshed, and the server kept every square and every tile it had ever
handed out, which on a small server shows where its few users go.

The visionary approved updates and maps for signed-out phones, and left the server cache to the
project lead.

## Decision
1. **No account for maps.** `GET /v1/maps/{square}`, `/v1/tiles/...` and `/v1/routing/...` need no
   sign-in and ignore one. The app never sends its account with them to a server whose manifest says
   `maps_open: true`; an older server is asked as before (signed in, with the account). A fresh phone
   gets maps by itself on Wi-Fi.
2. **Whole blocks, not asked-for squares.** When a square is asked for, the server cuts it first and
   then the rest of its block of 5 by 5 squares (about 500 km across, the same blocks as the path
   data), so what is kept is whole blocks. Over the storage limit (`WAYPOINT_MAP_STORAGE_GB`, 20 by
   default) blocks are no longer filled; squares a phone asks for still are.
3. **Close tiles in memory only.** Tiles out to zoom 6 (the world view, about 600 km across) are kept
   on disk; closer ones are held in memory (64 MB, oldest first) and never written down. Standard tiles
   inside a kept square are read from the square. Tiles an older server wrote to disk closer than
   zoom 6 are removed by the upkeep.
4. **Monthly refresh.** Each square has a version, the date of the build it was cut from (`.build`
   note beside it; older squares use the day the file was written). Every six hours the upkeep puts
   squares 30 days or more behind the newest build in line to be cut again. A phone checks each kept
   square once a week (`X-Map-Have: YYYYMMDD`, the day it got its copy): `304` when the server has
   nothing newer, otherwise the newer file, which replaces the old one. Path data is checked monthly.
5. **Limits that cannot lock people out.** Map requests have their own per-address allowance
   (`WAYPOINT_TILES_PER_MINUTE`, 3000), apart from everything else (`WAYPOINT_REQUESTS_PER_MINUTE`,
   600), and whole files are limited to 60 an hour per address (`WAYPOINT_MAP_FILES_PER_HOUR`). The
   phone saves pictures four at a time and waits as long as the server asks when told to slow down.
   (Found on 2026-11-07: a newly signed-in phone saving Terrain and Satellite used the whole shared
   allowance of a home connection in seconds, and search, sign-in and the feed on the other phones
   there were refused for the rest of that minute.)

## Alternatives considered
- **Keep only the squares asked for** (as before): fastest, least disk, but the folder is a list of
  where the server's users go.
- **Cut nothing ahead and keep nothing**: every request cuts a square again (about two minutes) and
  asks the map provider each time; too slow and unkind to the provider.
- **Pre-cut a whole country**: says nothing about anyone, but tens of GB and a day of cutting for a
  server with a handful of users. Blocks give most of the benefit at a fraction of the cost.
- **Keep sending the account with map requests**: simple, but ties every map request to a person for
  no gain; maps are not personal.

## Consequences
- A fresh install shows the world map online and downloads the squares for where the phone is, with
  no sign-in.
- The server learns which blocks have been asked for (roughly which 500 km area), not who asked or
  which square; Cloudflare, which carries the requests, still sees the addresses requested.
- Anyone with the app can use the server's bandwidth for maps; the per-address limits bound it.
- The upkeep re-reads about one block a month per block kept from the Protomaps build, a few hundred
  MB to a couple of GB each.
- Not done: removing blocks nobody has asked for in a long time (it would need a record of when each
  block was last used).
