# ADR 0031: Keyed offsets for the hidden start and end of a shared route

Status: superseded by ADR 0032 (2026-11-26) before it shipped: the keyed offsets, the offset key and its sealed note are removed (ADR 0032, point 14). Kept for the record. It fixed review findings C1 and C1b (`docs/reviews/2026-11-25/findings.md`); ADR 0032 keeps them fixed (no circle is placed from anything an outsider knows).

## Problem

Every route Waypoint shows or shares leaves out a circle around its start and its end. The
circle's centre is moved from the real point by a distance and direction that stay the same for
that activity, so sharing it twice shows the same gap. Today that distance and direction come
from a plain hash of something other people can know:

- the app (`app/lib/privacy_zones.dart`): `start:<startMs>` for an activity, a public route's id,
  a segment's name. Posts carry `start_ms`.
- the core, for files and Health Connect (`core/src/shared_track.rs`): the activity id, which
  Health Connect records carry as `waypoint:<id>`.

Anyone who knows the value can recompute the move. The first point that is shown lies about one
radius from the moved centre, so the real start lies on a thin ring around a known point; for a
loop from home, the start ring and the end ring cross in at most two points. A follower can do
this for every followers post, anyone for a public post, route or segment, and any app with
Health Connect access for a recording written there.

Privacy zones are not affected: their centres are moved at random once, when saved, and only the
moved centre is kept.

## Decision

1. The move comes from a **keyed** derivation in the Rust core (rule: crypto lives only in the
   core): HKDF-SHA256 with the key below, info `waypoint/share-offsets/v1|<item>|<start or end>`,
   8 bytes out: the first four give the distance (0 to a quarter of the radius), the last four the
   bearing. Nothing new is invented: HKDF is already used in the core.
2. **The key**, never sent anywhere, kept as a sealed note in the phone's encrypted database:
   - while an account's master key is open: derived from it with HKDF (info
     `waypoint/share-offsets-key/v1`), the same on all the account's phones, and written to the
     note, so the same key is used while the master is closed (at start-up before it is
     restored, after a failed restore, after signing out). Second review, #2.
   - a phone that never had an account open: a random 32-byte key made once. Files and Health
     Connect work without an account.
   - read, made and replaced in one exclusive transaction (two threads cannot make two; #6).
3. **The items** stay as they are (the activity's start time in the app, its id in the core),
   with the hide distance added (`<item>|r=<metres>`), so the same moves at another radius do not
   line up (#5). One activity keeps one gap per place it is shown; the core's larger circle (1.5
   times) still covers the app's. The app keeps the moves per account for the run.
5. **Map pictures** carry a stamp of what they were drawn with (the zones' ids and sizes and the
   hide distance, never where the zones are) and are sent only while it matches (#3). The Route
   and map page draws and saves nothing until the zones and the moves are both known (#4).
4. The app asks the core for the two moves of an item through the bridge (`share_offsets`),
   before it draws or sends a route; `offsetCircle` takes them instead of a seeded `Random`.
   Without a key (the database cannot be opened), nothing is shared: fail closed.

## Consequences

- Routes shared before this change keep their old, recomputable gaps: a person who wants them
  safe deletes and shares them again (map pictures drawn before it are left out of every share
  until drawn again). The release notes and the privacy page say so.
- **The limit that stays (second review, #1, for the owner to decide):** each activity's gap is
  moved independently, so a follower who collects many activities that start at the same place
  (20 to 40 loops from home, ends at the default 200 m, no privacy zone there) can fit the
  start from where each route reappears; the keyed move makes that slower, not impossible. A
  privacy zone does not have this weakness (its centre is fixed and was moved once at random).
  Options: tie the move to a coarse place cell instead of the activity, so repeated starts share
  one gap (cell edges need care); or notice repeated starts on the phone and suggest a privacy
  zone there (needs a mock-up first). Until then the privacy page should say: for the place you
  start from most, add a privacy zone. `docs/open-questions.md`.
- A post (item: start time) and a file or Health Connect copy (item: activity id) of the same
  activity have independent gaps; someone holding both has two rings. A phone that exported
  before its first sign-in has a key that changes once at that sign-in. Both stated in the
  threat model.
- Signing in on another account changes the key (another person, other routes).
- Signing in on another account changes the key (another person, other routes).
- Tests: the same item and key give the same moves; another key gives other moves; the moves do
  not depend only on the item (a test that recomputes them without the key fails); the app shares
  nothing when the core cannot give a move; the operator test and the Health Connect write use the
  keyed circles.
- Second review done 2026-11-25 (no flaw in the derivation; findings #2 to #6 and #11 fixed as
  above, #1 is the limit above, #7 to #10 noted in docs/reviews/2026-11-25/findings.md).
