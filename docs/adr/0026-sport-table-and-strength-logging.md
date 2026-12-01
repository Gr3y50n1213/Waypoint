# ADR 0026: one sport table, an extras section, and strength logging (2026-11-12)

Status: accepted (the owner put the project lead in charge of Stage 5 on 2026-11-12 and asked
for the choices best for the team, hosting clients and users). Plan: `docs/plan-stage5.md`.
Mock-ups: `docs/design/wireframes/stage5-screens.html`.

## Context
- Sports were an eight-value list (`Sport`) repeated as `match` blocks across the core, the
  bridge, the app (lists indexed by number) and the server (its own list in `segments.rs`).
  PLAN.md 7A asks for data-driven sport definitions.
- Activities are stored with postcard, which has no field names: an enum is stored as its
  position, a struct as its fields in order. On 2026-11-12 we found that rows saved before
  metadata fields were added opened with empty metadata (fixed in d684037 by reading every
  earlier layout). Any new stored data must not repeat that.
- Strength logging, an exercise library, pool swims and session plans are new.

## Decision
1. **One sport table** in `core/src/sports.rs`, used by the app (sent as JSON at start), the
   bridge and the server. Numbers 0 to 7 keep their meaning forever; new sports take 8 up. 39
   sports in nine groups, plus an own name for Other. Each sport carries how it records, its main
   number, auto-pause default, fastest believable speed, variants, Compendium 2024 MET values
   (cited by code in `metrics.md`), Training Load factor, and its FIT, Health Connect, GPX, TCX
   and Strava names.
2. **Extras section.** The stored activity becomes (activity, metadata, extras), where extras is
   a list of (tag, bytes). Readers skip unknown tags. Tags: 1 sport key, 2 variant, 3 own name,
   4 workout log (own version byte), 5 pool details. New metadata goes into a tag, never into
   `ActivityMeta`.
3. **A new sport is stored as `Other` plus its key** in tag 1, so an older app opens it as Other
   rather than failing. Once a device has a build with extras, no older build is installed on it.
4. **Strength** starts from Record (Strength, Start), runs as a recording (journal, notification,
   recovery), and is saved as an activity with its workout log in tag 4. Volume excludes
   warm-ups; estimated 1RM by Epley for 2 to 12 reps, labelled "Estimated"; records per
   exercise. Weights stored in kilograms at full precision.
5. **Routines, own exercises and session plans** sync as one sealed item of kind `strength`,
   merged item by item by last change. The server already accepts any lowercase kind word, so no
   server change.
6. **Exercise library:** our own, about 200 entries, CC0, built into the app, with our own muscle
   drawings and no photos. Reviewed by an independent agent before release.
7. **Server:** no change in this stage's first round. New sports cannot make public segments,
   routes or challenges until a later rebuild (backup and the owner's OK first).

## Alternatives considered
- **Adding variants to the `Sport` enum:** an older app would fail to open any activity with a
  new sport (postcard stores the position), so one new workout could hide a whole backup on an
  older phone. Rejected for decision 3.
- **Growing `ActivityMeta`:** the layout trap of 2026-11-12. Rejected for decision 2.
- **wger (967 exercises, mostly CC-BY-SA 4.0):** share-alike and attribution would pass to every
  hosting client; quality varies; some author fields are emails. Kept as a possible later import
  of CC0 entries only.
- **free-exercise-db (Unlicense, photos):** the origin of its photos and text is not stated;
  F-Droid flags assets of unclear origin. Rejected.
- **A Strength tab:** would change the approved five tabs. Rejected for decision 4.

## Consequences
- Every screen that listed sports now reads the table; adding a sport is a table row plus tests.
- Older builds must not be installed over newer ones on the test devices. A second phone still
  on an older build reads new activities fine (a new sport shows as Other, all metadata kept),
  but if it saves one again (an edit) it writes no extras: the sport becomes Other for good and
  the variant and own name are lost, also on the other phones after sync. So every phone on an
  account is updated together (found by the independent review, 2026-11-12).
- This version keeps what a newer one adds: an unknown extras tag, a sport key it does not know,
  and a journal entry it cannot read (skipped, not taken for damage).
- The server stays as it is until the owner approves a rebuild for public items with new sports.
- `docs/what-the-server-sees.md` gains the `strength` item kind.
