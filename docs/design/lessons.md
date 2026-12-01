# Design lessons (written in words, per PLAN.md section 10)

Lessons taken from studying how existing fitness apps lay out their map and route-finding screen.
We design our own answer from these; we do not copy any app's screens, art, icons, colours or text.

## Maps tab (studied 2026-11-02, at the visionary's request)
What works, as plain lessons:
1. **The map is the screen.** It fills the whole tab; everything else floats over it or slides up from the bottom. People look at where they are first.
2. **Choose the sport first, at the top.** A small sport picker next to a search field. Everything below (suggestions, filters) follows the chosen sport.
3. **Filters as a row of short chips** under the search field: length, elevation, surface, difficulty. Each opens a small chooser. Active filters look different.
4. **"Search here" after you move the map.** Moving the map does not silently reload; a button appears so the person decides.
5. **A bottom sheet of route cards** with a preview of the route shape, a name, the distance, the climb, the time estimate and an easy/medium/hard badge. It can be pulled up for the full list and pushed down to see more map.
6. **A few floating controls on the right:** map layers, find my location. One main action near the bottom: create a route.
7. **Routes are previewed on the map** (highlighted line) when a card is selected.
8. Labels (street names) are visible at useful zoom levels, and dark mode stays readable.

What we do differently, on purpose (PLAN.md section 1 and 10):
- **Nothing is locked or sold.** No trial banners, no padlocks. Every feature is free.
- **Our own look:** flat paper-and-ink surfaces, real borders, our trail orange and moss green, text labels with simple icons, no emoji, no decorative blur.
- **Plain wording:** "Routes near here", "Your routes", "Find routes in this area", "Draw a route".
- **Honest data:** until community routes exist, cards come from the person's own activities and saved or imported routes. Empty states say what to do next. Difficulty is a documented formula, shown as an estimate.
- **Privacy:** the map and the route list work offline from files on the phone. "Find routes in this area" searches the phone's own routes (and, later, published community routes without author identity).
- **Consistency across the app:** the same chips, sheet and card styles are reused on the Log, route detail and profile screens.

## Record screen and sport picker (lesson from a screen the visionary shared, 2026-11-02)

Studied in words only. The screenshots were shared for study and are not stored in the repo (AGENT-GUARDRAILS section 7).

What works for the user:
1. **One tap to begin.** Each of the few most common sports is its own card with its own Start button. Nothing to pick first, then press.
2. **The common few are always there.** The screen shows only three, so it is quick to scan, and a clearly separate button leads to the rest.
3. **The full list is a sheet, not a new page.** It has search at the top, a short row of recent sports and a grouped list, so a rare sport is found in a few seconds.
4. **Each sport has its own settings behind the card**, so the main screen stays simple.

What we do differently, on purpose:
- Our own look: tonal surfaces, a map of where you are underneath, small ready chips for GPS, strap, map and battery, our palette and our own icons.
- Our own words: "Other sports", "Add manually", "Options".
- Choosing a sport in the sheet puts it first on Record and closes the sheet. It never starts a recording, so a stray tap cannot begin one.
- Groups are named in our own plain words (on foot, on wheels, in water, strength and mobility). Sports we have not built yet say "Soon". Nothing is shown that does not exist.
- Recording data shows in our single trail colour, never the button colour.
