# ADR 0032: Automatic private start areas, one synced list with privacy zones

Status: accepted (2026-11-25, third version, with its re-read's changes below; the owner left
the details to the project lead), for open question 51 ("whatever's best that meets
our goals and works out for the long term"; the project lead decides the details). Version 1 (a
keyed grid) was rejected by review: fixed cell edges near most homes leak them, and the grid can
be learned. Version 2 (anchored areas) was reviewed as the right idea with changes needed; this
version makes them. Replaces ADR 0031's per-activity moves, which never shipped.

## Problem

Hiding each activity's start and end with its own circle lets someone who collects many
activities from one home fit the home (ADR 0031, review #1). Fixed partitions leak at their edges
(version 1). Anchored areas fix both, but only if one place keeps one area on every phone, the
reuse edge cannot be read, and the offset is large enough for one shared loop alone (a loop's two
exit points fit its circle's centre).

## Decision

### One list
1. **Places** is one sealed list holding the person's **privacy zones** and their **automatic
   areas**: id, centre (already moved), radius parameters, the hide distance it was made under,
   when it was made, and for an area a secret reuse radius. It is kept sealed in the phone's
   encrypted database and backed up end to end encrypted as one backup item of a new kind,
   `places`, re-sent with every backup run that sends an activity (so its changes do not stand
   out). It follows the health backup choice (it is location data): the server adds `places` to
   its health kinds, refuses it and empties stored copies when the choice is no. With backup off,
   each phone keeps its own list, and the privacy page says plainly that two phones then give one
   place two circles.
2. **Merge** by id with tombstones (a removed zone or area stays removed on every phone); ties by
   (time made, id); a time more than a day ahead of the receiving phone's clock is clamped to it,
   never dropped, so phones never silently disagree. Per account on a shared phone, as the follow
   list (`sync_begin`): one account's places never go into another's backup. A phone used before
   its first sign-in brings its places into that account.
3. **One transaction.** Looking up, making and saving an area happen in one `BEGIN IMMEDIATE`
   transaction in the core, so two writers (the app, Health Connect, a sync merge) never make two
   areas for one place. The list is read and written whole; it stays small (about 100 bytes an
   area).

### Areas
4. **Made where the route is surest.** When an activity's start or end is not inside the reuse
   disc of any place (for a zone: anywhere inside the zone), an area is made at that point, the
   route's end first (for a loop from home the fix is warm there, unlike a cold start that may lock
   50 to 150 m down the street; fix accuracy is not stored, so the rule is simply end first).
5. **Sizes**, with floors in metres because GPS noise and house sizes do not scale with the hide
   distance `R`:
   - centre moved evenly over a disc of radius `a = max(0.25 R, 50 m)` (system random source);
   - reuse radius `ρ = a + max(0.45 R, 80 m)`, then moved by a secret random amount within
     `± 0.1 R`, kept with the area, so the reuse edge cannot be read from the rule;
   - circle radius `k = ρmax + 0.7 R` (`ρmax` the largest the secret could make it).
   At the default 200 m: centre moved up to 50 m, reuse 120 to 160 m, circle 300 m; the route
   reappears at least 140 m (0.7 R) from any end that reuses the area, and a start may wander at
   least 70 m from where the area was made before a second area is made.
6. **Reuse**: an end within an area's reuse radius uses that area; when several fit, the one
   already pinned for this activity, else the earliest made.
6a. **Outer rings** (added while building, 2026-11-26): the attack simulation failed without
   them. Starts after a late GPS lock fall 100 to 200 m from home in every direction; each made
   its own area centred near it, and the mean of those centres found the home (at 200 m, 29
   percent of homes within 20 m against the allowed 18). Now an end past every reuse radius but
   within two rings of a place, each ring `max(0.45 R, 80 m)` wide, uses that place with its
   circle grown by one ring for each, on the same centre (a wider circle on one centre shows
   nothing new, as in point 8). Zones have the same rings outside their edge while the hide
   distance is on. Only ends further out make a new area. Live share hides every place's widest
   circle. With the rings the simulation passes at every hide distance and count.
6b. **Where routes leave the circle** (independent review M4, measured 2026-11-26): a share's
   circle size shows its ring, and starts in outer rings lie on the far side of the place from
   the centre. The simulation was given an observer who sees where each route leaves its circle
   (a straight line from the start) and guesses the place that way from the centre at the
   offset's mean length. Over 40 shares it gains little (at most 1.35 times the bound, checked
   in the test). Over 400 shares from one place it narrows the place well: at 200 m, within
   20 m for about half the homes (bound 18 percent); at 100 m, within 10 m for a quarter. The
   rings are not the cause: showing every share at its widest circle did no better (and worse at
   400 and 800 m, since every share's exit then counts), while making each circle up to twice as
   wide. Any circle not centred on the place has this limit; routes radiate from where they
   start. So the rings stay as they are, and the limit is said plainly (below, the threat model
   and the privacy page): many hundreds of shares from one exact place narrow it to tens of
   metres. A larger hide distance scales the remaining uncertainty with it.
7. **Pinned per activity.** Each activity end keeps the id of the place it was first shared with
   (a pin), in the synced places list itself, so every phone of the account uses the same place
   for it; a pin holds while the real end is still inside that place with the margin. A merge that
   brings in an earlier area then never gives an already-shared activity a second circle.
   An area made while the list has not yet been pulled since the app started is **provisional**:
   it is never pinned, and after the pull it is dropped if an existing place covers the end.
   Posts and public items always pull first (point 12). Health Connect writes and file exports may
   run on a provisional area when offline: a known exception, stated in the threat model.
   (A pin is an id, not geometry: circles are worked out at every use.)
8. **The hide distance changes**: a place's circle is `k = ρmax(R made) + 0.7 * max(R made, R
   now)`, around the same centre (a larger circle on the same centre shows nothing new). Raising
   the hide distance does not widen the offset of places already made; the privacy page says so.
   "Off" (0) makes no areas and hides only the zones, as today; saying so where the setting is.
9. **Removed when unused.** An area that no pin in the merged list uses any more (on any of the
   account's phones) is removed with a tombstone: no lasting record of a place someone once
   started from. A later start there makes a new area; anyone who kept old routes from it then
   sees two circles, which the delete confirmation says. Zones stay until the person removes them.

### Zones and every use
10. **Zones** are places too. An end anywhere inside a zone is hidden by the zone's circle grown by
    the hide distance, on the zone's own centre (built 2026-11-25, 0ceb271): the same for every
    route, with the margin right up to the edge; passing through mid-route keeps the zone's size.
    A zone placed where an area already is (its pin inside the area's reuse radius) takes that
    area's centre, so old and new shares of the place agree. Since an area made at a wide hide
    distance can be centred far from the place, the zone is widened if need be until the pin is
    within a quarter of its radius, as for a new zone's own centre, and the app says so (reviews
    H1 and second-review M5, 2026-11-26); only past the largest zone is it made on its own.
    Removing a zone keeps its centre as an area, so a later start there does not make a fresh one.
    A split, a merge or a recording joined with an imported copy keeps the original's ends on the
    places they used (second-review M4).
11. **One centre everywhere**: the app uses `k`; public routes and segments the same centre with
    the larger of `k` and their public minimum; files and Health Connect the same centre with
    `1.25 k`. Map pictures carry the ids of the places they were drawn with. Live share hides
    every point inside any existing place's circle (its own trim of the first 200 m goes): arriving
    home is hidden; arriving somewhere new is shown live, which the live share screen says.
12. **Fail closed** at every use: the real end must lie inside its circle with the margin, or
    nothing is shown or shared; non-finite or out-of-range input, a list that cannot be read, a
    failed merge before sharing (the list is pulled, the area made and the list sent before a
    post goes out), all share nothing. A post waiting offline is cut when it is sent, after the
    pull, never when it was written. The places item is sent with every backup run that sends an
    activity even when unchanged (sync_pending needs that rule).
13. **Never logged or sent elsewhere**: places never reach logs, diagnostics or error text. The
    data export includes them, labelled.
14. ADR 0031's keyed offsets and its offset key go.

## What an observer learns

- From one loop from home: its circle's centre, from its two exit points; the home is within `a`
  of it (50 m at the default, the smallest privacy zone's guarantee) plus where in the reuse disc
  the person tends to start.
- From many activities from the same home: they share one place on every phone and the reuse
  edge is secret, so the circles add nothing; but where the routes leave the circle points back
  toward the home (point 6b). Tens of shares narrow it little; hundreds narrow it to tens of
  metres.
- A known start elsewhere (a parkrun) says nothing about any other place.
- With health backup off on two phones: each place may have two circles; their overlap narrows
  the home to roughly half the disc. Said on the privacy page.
- A home that happens to sit on an area's reuse edge: the secret reuse radius blurs the edge into
  a band about 40 m wide, so such a home is narrowed about two times. The attack simulation
  includes this case.
- A server that keeps serving one phone an older places list (never showing it the newer one)
  can make that phone create a second area for a place; signed counters do not stop this for a
  phone that never saw the newer version (threat model).

## Consequences

- Server: a new blob kind `places`, in the health kinds (a server change, with the next rebuild).
  The server must be rebuilt before any app with the places list is installed (review M7): an
  older server does not know the kind, so its signature check refuses the upload; the app then
  counts the list as not sent and, with health backup on, shares nothing until the rebuild.
- App: the zones page lists automatic areas as "made for you", each with Forget (a new screen
  part: mock-up first, UI process). Zones then sync across the account's phones.
- Older app versions still on a second phone keep publishing ADR 0031-era recomputable gaps:
  release notes, and a minimum app version for posting.
- Imports of a long history make many areas: the core buckets them for lookup.
- Tests: containment with the margin by haversine (latitudes to 89.99, longitude 180); merge with
  tombstones, ties and future times; per-account separation; two writers, one area; pinned ids
  survive a merge; hide-distance changes and Off; zone edge; bad lists refused; removal when
  unused; nothing in logs, diagnostics or exports beyond the labelled list; an attack simulation
  with realistic starts (late lock 0 to 150 m, fixes up to 50 m off, ends within 5 m), 40 and 400
  activities, R 100 to 800, the observer using circle fits, which area each end used and how
  often: pass if P(error < x) <= (x / a)^2 + 0.02 for x = 0.05 R and 0.1 R.
- A short re-read of this version by the reviewer before it is built, and a review of the build.

## Known follow-ups (second review of the build, 2026-11-26)

All high and medium findings of both reviews are fixed with tests. Left, by choice or for later:

- **A places copy that never opens blocks sharing.** A places item on the server that this phone
  cannot open or merge (damaged, refused, or past the caps) is set aside and held, so nothing is
  shared until it comes down (fail closed). Built 2026-11-28 (mock-up places-replace.html,
  approved): Privacy zones shows "Sharing is paused" with "Use this phone's list"; after a
  confirmation the phone reads only the server version's number and counter, sends its own list
  over it (signed, higher counter), and the other phones merge it with their own, so no readable
  zone is lost. Shares held back meanwhile say where to fix it. Only a phone that holds a places
  list and has synced one before may replace the copy (review of 210441f): a phone that never
  had the account's list says to replace it on a phone that has.
  Left (review of b661d54, LOW): a phone that joined while health backup was off and synced
  first after it came back on counts as having had the list; and if no phone that had the list
  is left, sharing stays paused with no way out in the app. A "start a new list" path for that
  case is new UI and needs a mock-up first.
- **Map pictures in posts for Anyone and open clubs** are drawn with the app's circles and so
  never matched the public ones, so they were left out. Built 2026-11-28: when the map look is
  chosen, a second pair is drawn with the public circles and stamped with them; a post anyone
  can read sends only that pair, and only while its stamp matches (otherwise it goes without,
  as before). A post shared publicly before that pair is drawn still goes without. Choosing the
  map look now makes the public-size areas for the item (backed up at the next sync, never used
  in what is sent before that). The stamp is a fingerprint the core makes of the exact circles,
  the places and the route's ends, so a zone moved at the same size or a trimmed route never
  matches an older picture (review of a380b70; before, only the sizes were stamped).
- **Segment pins** (`segment:<name>`) are never removed, so their areas stay: by design while
  segments cannot be deleted (a segment is public and stays, so its area is still in use).
- **Moving the old zones** now takes the old copy out of the sealed settings in one exclusive
  transaction (2026-11-28), so a setting the app saves at that moment is kept.
- **A trimmed forgotten area** (past 100,000 removals) could come back from a long-unsynced phone;
  pins are never trimmed, so past 400,000 every merge is refused. Neither is a realistic size.
- **The ring** a share used is visible from its circle's size; measured (point 6b) to add little
  beyond where routes leave any circle.
