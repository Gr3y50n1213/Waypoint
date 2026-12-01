# Maps: never cut off, richer, with terrain and satellite (plan, 2026-11-02)

Requested by the visionary: the map must not stop at the edge of what is downloaded unless the phone is offline, and even offline it must not look bland or empty; terrain and satellite views are wanted, without licence or copyright problems.

## Today
- Offline Standard map only: one Protomaps PMTiles file per region (a test region, zoom 0 to 15, 38.7 MB). Outside that file the map is empty. Terrain and Satellite are listed as "not built yet".
- Renderer: flutter_map with vector_map_tiles (PLAN.md 2 names MapLibre; see "Renderer" below).

## 1. Never empty (decided approach, not built)
1. **Bundle a world overview** (zoom 0 to about 7, a few tens of MB) cut from the same Protomaps build, so far zoom always shows countries, water, big roads and place names, even offline and outside every downloaded region. Same licence as the regional file (OpenStreetMap, ODbL; attribution already shown).
2. **Past the downloaded region, while online**, fetch tiles from an online source (section 2) and keep what you looked at in a small cache so it is there next time. Offer "Download this area" when you pan somewhere without a region.
3. **Offline and outside a region**: show the overview, say so in one sentence ("Zoomed in detail is not downloaded for this area") and offer the download.
4. **Richer look**: raise the style detail (more road classes, parks, buildings, labels at lower zoom). The data already contains it; the current style hides most of it. Done together with the dark and light palettes.

## 2. Where online tiles come from (decision needed from the visionary)
| Option | Licence and cost | Verdict |
|---|---|---|
| openstreetmap.org tile servers | Their policy forbids use by apps at scale (PLAN.md 2) | No |
| Protomaps hosted API | Free for non-commercial use, needs a key; Waypoint is free and open but a project-wide key could be read as commercial, so ask support@protomaps.com | Possible for testing |
| Project-hosted PMTiles (planet file, about 120 GB, served as static files with range requests) from cheap object storage or any server's `tiles` module | ODbL data, we pay storage and bandwidth; Protomaps itself recommends copying builds to your own storage ([docs](https://docs.protomaps.com/basemaps/downloads)) | **Recommended**: matches PLAN.md section 2 and 6.2, and every Waypoint server can also serve tiles |
| Another free provider | Not researched; check terms before considering | Open |
Until a tile host exists, the overview (step 1) removes the empty-map problem for the zoomed-out view and downloaded regions cover where you actually go.

## 3. Terrain view
- **Data:** open elevation tiles. Mapterhorn publishes open terrain as PMTiles ([Protomaps blog](https://protomaps.com/blog/mapterhorn-terrain/)); its licence text is on its attribution page and **must be read before use** (not verified). Other open elevation sources to confirm: Copernicus DEM GLO-30, SRTM, and the US 3DEP. I did not verify their licence terms in this pass.
- **Look:** hillshade and contour lines drawn on the phone from the elevation tiles (no copyrighted map style).
- **Renderer:** flutter_map and vector_map_tiles cannot draw hillshade from elevation tiles. Needs either a custom painter, or the move to MapLibre named in PLAN.md 2. This is an architecture decision, so it gets an ADR before work starts.
- Also gives real elevation for routes and corrected elevation gain (PLAN.md 7A).

## 4. Satellite view: the licence facts
- **No free, high-resolution, worldwide, redistributable imagery exists.** What I found:
  - **USGS NAIP**: US public domain, about 0.6 m, contiguous United States only ([USGS catalogue](https://data.usgs.gov/datacatalog/data/USGS:9edd9f6b-f825-47f8-8d40-50fc99995c52)). It is the best free source. It is large, so offline regions would be big; online use through USGS's service is possible.
  - **Sentinel-2 cloudless (EOX)**: the **2016** layer is CC BY 4.0 (commercial use allowed with attribution). **2018 onward is non-commercial** and needs a paid EOX licence for commercial use ([EOX](https://eox.at/2025/03/sentinel-2-cloudless-2024/)). Low resolution (10 m) and old, but worldwide.
- **Plan:** United States satellite from NAIP; elsewhere the 2016 Sentinel-2 layer with a clear "low resolution" note; no scraping or use of any provider whose terms forbid it (Google, Apple, Bing, Mapbox imagery are all excluded). Satellite is online-first with optional small offline regions.
- Open: confirm NAIP service terms for sustained app traffic and decide whether to cut our own NAIP regions into PMTiles (needs storage).

## What I need from the visionary
1. Decide the online tile host (section 2). Recommended: project-hosted.
2. OK to download the world overview and a larger region (for example a whole state) with the project's `mapextract` tool; it reads only the parts it needs from the public build. (An earlier request to download a binary was declined by the permission system and I did not work around it.)
3. OK to write the ADR for the renderer (custom terrain drawing versus MapLibre).
