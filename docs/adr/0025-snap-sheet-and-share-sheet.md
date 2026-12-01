# ADR 0025: one snap sheet and one share sheet (2026-11-11)

Status: accepted (owner approved the plan in `docs/plan-detail-sheet-sports-share.md` on
2026-11-11 and left the details to the project lead).

## Context
- Activity Detail had its own two-state pull panel (default and pulled down); Maps used
  Flutter's DraggableScrollableSheet with three sizes. They felt different and shared no code.
  The owner asked for a third state on Activity Detail (pulled up over the map) and for the same
  behaviour everywhere a sheet sits over a map.
- Sharing a file went out as one bare Android share with a generic file type: no Copy, no Save
  to Files, few apps offered for a FIT file.

## Decision
1. **`WpSnapSheet`** (`app/lib/design/wp_snap_sheet.dart`) is the only way to build a sheet that
   sits over a map. Snaps are top offsets; a slow release goes to the nearest snap, a fling
   (600 dp/s or more) to the next in the throw direction, a hard throw (3500 dp/s or more) may skip
   one. A tap on the grab bar steps in the direction it last moved and turns round at the ends.
   Spring `WpMotion.spatialDefault`; reduce-motion jumps; a select haptic per snap change;
   TalkBack custom actions "Show more details" and "Show more of the map". The panel keeps a
   steady height while it moves (no layout per frame); space below the screen is taken from the
   content only when the sheet settles. At the top snap a list scrolled to its top hands a
   downward drag to the sheet (Android clamping physics).
2. **Activity Detail:** Expanded (just under Back, Share and More), Default (map at 38 percent,
   unchanged), Collapsed (unchanged). Two-pane windows (840 dp and wider) and screens too short
   for Expanded keep two snaps.
3. **Maps:** the list sheet moves onto the wrapper with the same three sizes (0.14, 0.32, 0.9 of
   the part above the bottom bar). Difference: one drag no longer turns from moving the sheet into
   scrolling the list; lift and drag again.
4. **Not given the sheet:** Route, Route and map, Segment and Event pages. None has a map on top
   with details below, so a sheet would make them worse.
5. **`WpShareSheet`** (`app/lib/design/wp_share_sheet.dart`) comes before the Android chooser for
   everything the app hands out (activity GPX, TCX and FIT; route GPX; share, streak and profile
   pictures): Share to an app, Save to Files, Copy, Open in, and Save to Photos for pictures.
   Native side `ShareDelivery.kt` and `ShareFiles.kt`: files only from the private `exports`
   folder, bare names of four kinds only (gpx, tcx, fit, png), read-only grants, copies marked
   sensitive on Android 13 and later, Save writes only where the person picks, Save to Photos
   into Pictures/Waypoint without any permission (Android 10 and later; older phones use Save to
   Files). A FIT goes to Share and Open as a plain file type, because few apps list the FIT type;
   Save and Copy use the exact type. The sheet warns that other apps can read what is copied.

## Consequences
- Every future map-and-details screen uses the wrapper and gets the same feel.
- The A13 frame check (a script kept with the test devices) must show no new late frames on
  Activity Detail and Maps.
- Kotlin share code has no unit tests (no Kotlin test setup); it is checked on the A13 and
  S20 FE: save a FIT to Files, copy a GPX into a chat, copy a picture, Save to Photos.
