# Maps

How offline maps work in Waypoint today, how to make a region file, and what is not done yet.
Design intent is in `PLAN.md` section 2 and 18.1.

## What exists
- **Format:** Protomaps PMTiles (one file, vector tiles of OpenStreetMap data, Protomaps basemap schema v4). The app reads the file directly from the phone; it never contacts a tile server and never sends a location anywhere.
- **Rendering:** `flutter_map` with `vector_map_tiles` and the Protomaps themes. The **Standard** style follows the phone's light or dark setting.
- **Where files live:** the app's private folder `files/maps/`. A map file is added from the Maps tab ("Add map file", system file picker). The app checks the PMTiles signature before keeping a file and reads the covered area, zoom range and size from the file's own header.
- **On activities:** the detail screen draws the route on the installed map that covers most of it (at least half). Parts outside the map are not drawn and the screen says so. If no map covers the route it falls back to a plain route shape and says why.
- **Attribution:** every map has a small, quiet ⓘ button (beside Layers and Locate on the phone Maps tab, in a bottom corner elsewhere) that shows the full credits for what is shown: OpenStreetMap contributors always, and the Terrain or Satellite sources when one is shown. OpenStreetMap's attribution guidelines allow this on small screens. The full list is also in You, Settings, About Waypoint. The extractor copies the source file's metadata, which carries the attribution.

## Making a region file (developer tool)
`tools/mapextract` cuts a bounding box out of a PMTiles archive (a remote Protomaps daily build or any PMTiles URL) without downloading the whole planet:

```
cargo run -p mapextract -- <source url> <out.pmtiles> <min_lon> <min_lat> <max_lon> <max_lat> <max_zoom>
cargo run -p mapextract -- https://build.protomaps.com/20261101.pmtiles swiss.pmtiles 7.93 46.95 8.10 47.12 15
```
Tiles are copied unchanged (still compressed), in the order the format requires. A 13 by 19 km alpine region to zoom 15 is about 8 MB (593 tiles). Sizes grow quickly with area and zoom, and dense cities are larger. Volunteer hosts will use the same tool to publish regions; downloading regions inside the app arrives with servers (Phase 2 onward).

Check the build date first: Protomaps publishes daily builds, so use a recent dated URL.

## Known limits and open items
- **Automatic downloads (2026-11-04, no account needed since 2026-11-07, ADR 0013).** With a server that has a map source, the app fetches the map squares it needs by itself, signed in or not, and checks them for newer map data every week (sections below). Regions can still be added from a file.
- **Terrain and Satellite** exist for the whole world and work offline (stage 5, below).
- **Map colours.** Our theme is derived from the stock Protomaps light and dark styles (names now draw; no network addresses). Colours are still the stock ones: the dark style is low-contrast for small trails, and a palette matching the app (style guide) is planned for the polish pass. Labels are checked by eye at a few zooms only.
- **`vector_map_tiles` is a beta release (9.0.0-beta.9)** because it is the line that works with the current `flutter_map`. Re-check for a stable release before launch.
- **Performance** was checked by eye on the Tab S11+ and Galaxy A13 only (debug builds). No frame-rate measurements yet.
- **Offline routing and search** are not built (PLAN.md 2 and 18.2).
- Licences of map data: OpenStreetMap data is ODbL; the Protomaps basemap schema and builds are open. Keep the attribution wherever a map is shown, including future share cards.

## Maps tab and routes (implemented 2026-11-02)
Designed from the lessons in `design/lessons.md` (a study of how existing apps lay out route finding, written in words; nothing copied).

- **Layout (phone):** the map fills the tab. A sport picker and a search field float at the top, filter chips (Length, Elevation, Surface, Difficulty) sit under them, map layers and "show my location" buttons float on the right, and a draggable bottom sheet lists routes. After the map is moved, a "Find routes in this area" button appears; it limits the list to routes that touch the visible area.
- **Layout (tablet, 840 dp wide or more):** the route list is a side panel next to the map instead of a bottom sheet.
- **Routes:** from the user's own activities ("Save as route" on the activity screen), drawn on the map, or imported from a GPX file (tracks and routes). Cards show a preview shape, name, source, an Easy/Moderate/Hard badge, distance, climb and a time estimate. Selecting a card zooms the map to it and highlights it; "Route details" opens a page with the numbers, the map, how the estimates are made, GPX sharing and delete. Formulas are in `metrics.md`.
- **Drawing:** tap the map to add points; straight lines between them (no snapping to roads yet); live point count and distance; undo, clear, cancel, save with a name (validated inside the dialog).
- **Layers sheet:** Standard (light or dark follows the phone), Terrain and Satellite listed as not built with the reason, a switch to show routes on the map, and the installed offline maps (choose, remove with confirmation, add).
- **Without an offline map:** the tab explains maps and still lists routes with shape previews; drawing needs a map.
- **Surface chip:** opens an explanation. Surface filtering needs routing data that does not exist yet; the app says so instead of pretending.
- **Community routes:** not built. The list says routes shared by others (without names) arrive with servers.

## Map theme and privacy
- The stock Protomaps theme names sprite and glyph servers on the internet and uses label expressions the renderer cannot evaluate. `lib/map_theme.dart` builds our own theme from the same style definition with no network addresses, simple name labels (so place and street names now appear) and no icon images.
- **Checked on the phones** after using maps (2026-11-02): the app owned no network sockets on the tablet, and on the A13 only a loopback (127.0.0.1) listener from the debug build's Flutter tools, with no remote address. A release build does not have that listener. A proper capture of all traffic during a map session is still to do before launch.
- Fix worth remembering: `flutter_map` checks a default camera against the camera constraint before the fit-to-bounds is applied, and its built-in default (Kyiv) is outside any downloaded area; the map options therefore set an initial centre and zoom inside the region.

## Test region (2026-11-02)
A region file around the simulated test spot: zoom up to 14, 5,419 tiles, 18.6 MB, cut from the Protomaps daily build 20261101 with `tools/mapextract`. The tool now retries failed tile fetches (up to 6 times with backoff) and deletes partial output on failure. A zoom-15 version is being cut separately (about 21k tiles); it is not installed unless it completes.

## Automatic map downloads (2026-11-04)
Maps are no longer a chore: the app asks your server for the places you go.
- **Squares:** the world is cut into one-degree squares named by their south-west corner; `n48e002` is 48 N, 2 E. Each is a PMTiles file to zoom 14, a few to a few tens of MB.
- **Server** (`server/src/maps.rs`, `GET /v1/maps/{square}`; signed-in only until 2026-11-07, no account since, ADR 0013): a square it has is sent at once. One it does not have is cut in the background, one at a time, from the map source and kept; the phone is told `202 preparing` and asks again. A failed square waits ten minutes before another try (`503`). With no map source set the answer is `404` and the app stops asking. The phone never contacts the map provider; the provider only sees the server.
- **Map source** (`WAYPOINT_MAP_SOURCE`): `auto` finds the newest public Protomaps build (`build.protomaps.com/YYYYMMDD.pmtiles`, today or up to a week back), or give a PMTiles URL or a file path. Unset keeps map downloads off. `WAYPOINT_MAP_MAX_ZOOM` (8 to 16, default 14). Tiles are copied unchanged with the source's metadata, which carries the OpenStreetMap attribution. Cut squares live in `data/maps` and are not part of the database backup (they can be cut again).
- **App** (`lib/map_downloader.dart`): after sign-in, at start, after each saved activity and when a tab opens, it looks at where the phone is (last known location, if allowed) and where the last 30 activities started, skips places already on a map, and fetches up to three squares per run, newest first, up to 24 automatic squares in all (`auto_<square>.pmtiles` in the maps folder). Two switches in You > Offline maps: **Download maps automatically** and **Only on Wi-Fi** (both on). The status line says what is happening. A file that is not a PMTiles file is thrown away; a lost connection leaves nothing half-made.
- **Where the phone is:** a last-known position older than 15 minutes (or none, on a fresh phone) is replaced by a fresh fix (up to 20 s, network provider first). Opening the Maps tab also asks. When nothing can be fetched the page says why: location off, nowhere known yet, waiting for Wi-Fi, or the server offers no maps.
- **Speed:** the server reads 16 tiles at a time; a zoom-12 square takes about 20 s, a zoom-14 square of a town and its surroundings about 2 minutes (checked 2026-11-04: an 8.9 MB square reached the S20 FE about 2 minutes after the Maps tab opened).
- **Not done:** the map view does not yet ask for a square when you pan somewhere with none.

## No edge online; Terrain and Satellite (2026-11-04)
The visionary's rule: online the map shows the whole world with no cut-off; offline it shows the squares downloaded for where you are and where you usually go.
- **Server** (`server/src/tiles.rs`, `GET /v1/tiles/{layer}/{z}/{x}/{y}`; no account since 2026-11-07): `standard` is a vector tile of the whole world read from the same source as the squares (`WAYPOINT_MAP_SOURCE`, zoom 0 to 15); `topo` and `satellite` are the US Geological Survey's topographic map and aerial imagery (`WAYPOINT_TILE_SOURCE=usgs`, public domain, United States only, zoom up to 16). Every tile is kept in `data/tiles` once fetched. Phones never contact USGS or Protomaps.
- **App** (`lib/world_tiles.dart`): one map source per map: a tile comes from a map file on the phone when one covers it (works with no signal), otherwise from the server. The camera is not held inside the downloaded area while online, and the Maps tab shows the world even before any square is downloaded. Terrain and Satellite are chosen in the Maps layer sheet (remembered) and drawn as pictures over the standard map, with "USGS The National Map" credited beside OpenStreetMap. Signed out, an older server's map is the files on the phone only; a current server gives the world map to anyone (ADR 0013).
- **Not done:** Terrain and Satellite are online only (no offline download of pictures yet) and cover the United States only; other countries need another openly licensed source.

## Stage 5: Terrain and Satellite everywhere, offline, and storage (2026-11-05)

**Worldwide sources (server, `server/src/tiles.rs`, `server/src/terrain.rs`).** The layers keep their names (`topo`, `satellite`). A tile whose middle is inside a rough outline of the United States (lower 48 with the Canada and Mexico borders traced, Alaska, Hawaii, Puerto Rico; zoom 5 and closer) comes from USGS as before; if USGS has nothing there (the outline is rough), the world source fills in.
- **Satellite elsewhere:** EOxCloudless 2016 (Sentinel-2 cloudless, 10 m), CC BY 4.0, fetched by the server from `tiles.maps.eox.at` (layer `s2cloudless_3857`) and kept in `data/tiles/satellite-world`. Later years (2018 on) are CC BY-NC-SA and are not used. Credit: "EOxCloudless 2016 by EOX IT Services GmbH (Contains modified Copernicus Sentinel data 2016)".
- **Terrain elsewhere:** the server draws it. It fetches the open Terrain Tiles on AWS (Terrarium PNG, zoom 0 to 15; zoom 16 enlarges a quarter of zoom 15), keeps them in `data/tiles/elevation`, and draws a transparent picture: hill shading lit from the north-west (dark on shadowed slopes, light on sunlit ones, clear on flat ground and the sea) and brown contour lines (100 m at zoom 11, 50 m at 12, 20 m at 13 and 14, 10 m closer; every fifth line stronger). Where lines would crowd closer than about 5 pixels only the stronger ones are drawn, and on cliffs none, as printed maps do. The data is smoothed (3 by 3) first because the global elevation is coarse. The app lays it over the standard map, so roads and names show through. Kept in `data/tiles/topo-world`.
- **Credits for the elevation** (Tilezen joerd attribution list): 3DEP, SRTM and GMTED2010 courtesy of the U.S. Geological Survey; ETOPO1 (NOAA); EU-DEM (Copernicus); ArcticDEM; Geoscience Australia; Austria DGM; Canada Open Government Licence; INEGI Mexico; LINZ New Zealand; Kartverket; UK Environment Agency. All shown in the app (ⓘ and About).
- **Switch:** on whenever `WAYPOINT_TILE_SOURCE` is set; `WAYPOINT_WORLD_TILES=off` turns the world sources off. Phones still never contact any map provider.
- Checked with real tiles (`cargo test -p waypoint-server --test maps real_ -- --ignored`): the Bernese Alps at zoom 13 and 15 for Terrain and Satellite.

**Offline storage on the phone (`lib/map_store.dart`, `lib/stored_tiles.dart`).**
- **Areas:** every offline map belongs to an area, one map square (`n48e002`). An area holds its automatic standard map and every Terrain and Satellite picture whose middle lies in it (pictures farther out than zoom 8 are shared by the world and always kept). The list is `maps/areas.json`: when each area was last used, how much it takes, the home area, and which places have had their pictures saved.
- **Pictures on the map** come from the phone first (no signal needed), otherwise from the server and kept. Offline, a missing picture borrows the nearest farther-out one on the phone (up to 6 zooms out), cut to its part and enlarged, so the map never shows a hole. After a network failure the app does not ask the server again for 20 seconds, so an offline map answers at once.
- **Automatic downloads** (the same switches as before: on, and only on Wi-Fi by default): besides the standard map squares, the app saves Terrain and Satellite around (most wanted first) where you are recording, where the phone is (also a city you travel to), and the places at least two of your recent activities start. Around each place: zoom 6 to 11 within 25 km, 12 within 20 km, 13 within 12 km, 14 within 8 km, 15 within 5 km, 16 within 3 km, about 500 pictures a layer (about 25 MB for both). A place is saved once per 30 days, two places per run, six pictures at a time. While recording, a new place about every 2 km, even with signal.
- **Home area:** the square most of your recent activities start in (at least two), or the one you choose (Offline maps, tap an area, "Make this my home area"). It is never removed by the app.
- **Removal:** an area unused for 30 days is removed (looking at it on the map, recording in it or downloading for it counts as use). Over the storage limit (500 MB, 1, 2 (default), 5 or 10 GB), the areas used longest ago go first, never home. Map files you added yourself are never removed by the app and are not counted in the limit. Tidying runs at start and before each download run.
- **Storage screen** (You, Offline maps): the switches and status; how much is used of the limit with a bar; the limit; every area with its size, what it holds and why it is kept ("Home area, always kept" or "Used 3 days ago, kept until Dec 5, 2026"); tap or hold an area to make it home or remove it; map files you added.
- **Smoother loading:** the ground under the map is the style's land colour (light, dark, or dark olive under Satellite) instead of flutter_map's grey, so loading never shows grey squares; pictures fade in (220 ms) and the farther-out ones stay until sharper ones arrive (flutter_map keeps loaded parents); the standard map already substitutes lower-zoom tiles while loading.
- **Checked on the Galaxy A13 (2026-11-05, simulated GPS):** with the Maps tab open the phone saved 1,084 pictures (26 MB) for the simulated place by itself; then in airplane mode, after restarting the app, Satellite and Terrain both showed that area sharply. The ⓘ opens the credits. Not yet checked on the live server: the worldwide sources (the server needs a rebuild).

## Maps without accounts, blocks and updates (2026-11-07, ADR 0013)
The visionary's rule: no setup, maps install themselves from where the phone is and where you go, and the server keeps no record of where anyone looks.
- **No account.** Maps, tiles and path data are given to any copy of the app; the app sends no account with them when the server's manifest says `maps_open`. A fresh, signed-out phone shows the world map online and downloads its squares on Wi-Fi.
- **Blocks.** Asking for a square makes the server cut the rest of its 5 by 5 degree block too, after anything a phone is waiting for, so `data/maps` holds whole blocks (about 500 km across), not the squares people asked for. Stops at `WAYPOINT_MAP_STORAGE_GB` (20).
- **Tiles.** Zoom 6 and farther out are kept on disk; closer tiles are held in memory only (64 MB) and never written down. Standard tiles inside a kept square are read from it. The upkeep removes close tiles an older server wrote to disk.
- **Updates.** Each square's version is the date of the build it came from (`n48e002.build` beside it). Every six hours the server puts squares 30 days behind the newest public build in line to be cut again. The phone checks each kept square once a week with `X-Map-Have` (the day it got its copy, `YYYYMMDD`): `304` when nothing is newer, otherwise the new file replaces the old one. Path data (`.rd5`) is checked once a month the same way. The checks are noted in `maps/update_checks.json` on the phone.
- **Limits.** Map requests have their own allowance per address (`WAYPOINT_TILES_PER_MINUTE`, 3000 a minute), so a phone saving Terrain and Satellite can never lock out searches, sign-ins or the feed on the same connection; whole files are limited to `WAYPOINT_MAP_FILES_PER_HOUR` (60). The phone saves pictures four at a time and, told to slow down (`429`), waits as long as the server asks.
- **What the server learns.** Which blocks have been asked for, not who asked or which square. Cloudflare, which carries the requests, still sees the addresses requested.
- **Not done:** removing blocks nobody has asked for in a long time.
