# Phase E2: smaller backups (compress before locking; a rename sends no track)

Status: part 1 built (reading) 2026-11-15 after an independent review; part 2 redesigned below
and waiting for a second review. Storage-format changes are reviewed first and must not break
older apps (plan-to-launch.md, phase E).

## What is wrong today
- Every activity is one backup item (`sync.rs`, kind `activity`): the whole stored activity
  (track, details, extras) is padded, locked and uploaded. Renaming it, changing its notes,
  sport or effort changes the item's fingerprint, so the whole track goes up again. A long ride
  is hundreds of KB to a few MB for a one-word change.
- Items are locked as they are. Tracks are very compressible (repeated field layouts, slowly
  changing numbers): roughly half the size or less with deflate.

## Part 1: compress before locking (as built; see the review below)
A "compressed" mark (eleven 0xFF bytes and `WPZ1`) at the start of the body, inside the sealed,
authenticated bytes; raw deflate (flate2, pinned, pure Rust); inflating streamed and capped at
32 MiB; the plain bytes kept when compression does not shrink them; fingerprints over the plain
bytes; the 16 KiB / 256 KiB padding steps unchanged. No new format byte, no server change.

## Part 2, first draft (superseded by the redesign below)
- New kind `activity_info`, same id as its activity. It holds what the edit page changes without
  touching samples: name, notes, sport, sport variant, own sport name, effort, workout sets, and
  when it was edited. postcard, with an extras section like the activity's (ADR 0026), so it can
  grow without breaking.
- On this phone: kept in its own table. Every read of an activity (`get_with_meta`,
  `load_all_with_meta`, list, export, medals, stats) applies the info over the stored activity,
  so nothing else in the app changes. `plain_of(Activity)` stays the raw activity, so its
  fingerprint does not move when only details change.
- Editing details writes only the info item. An edit that changes samples (crop, trim, a typed-in
  activity's time or distance) rewrites the activity as today, with the current details folded in,
  and keeps the info item.
- Deleting an activity deletes its info item too (both get the signed deletion of D2).
- Sync: `activity_info` is one more kind in the same loop, with the same rules (counters, signed
  headers, tombstones). Two phones changing details at once: the usual newest-wins for that small
  item; the track is never involved.
- The server already accepts any short lowercase kind; no server change.

## Older apps (two steps)
1. **This build reads both** (v2 blobs and `activity_info`) but keeps writing v1 and whole
   activities.
2. **A later build writes them**, once every phone on the account has the reader. Until then an
   older app on another phone would not be able to open v2 items, and would not see detail edits
   kept only in `activity_info`.

Before launch only the owner's and test phones exist and are updated together, so step 2 can
follow in the next build; after launch the switch to writing waits for a minimum app version.

## Tests
- v1 and v2 round trips; v2 of the same plain gives the same fingerprint; a v2 item that inflates
  past the cap fails to open; a tampered format byte fails to open.
- Rename: only the `activity_info` item changes; the activity's fingerprint stays put; another
  phone that downloads both shows the new name; an old activity without info reads as before.
- Delete removes both; a crop rewrites the activity and keeps the details.

## What the server sees afterwards
Smaller locked items, and one more small locked item per edited activity (it learns that the
details of an activity were edited, and when, as it already learns from re-uploads today).

## Review, 2026-11-15 (independent, Fable) and what changed
The first version of this design had real mistakes, all confirmed in the code:
- **Format byte 2 is taken** (it marks signed headers; the phone and the server read it). Part 1
  no longer uses a new byte: the "compressed" mark is the first bytes *inside* the sealed body
  (eleven 0xFF bytes and `WPZ1`), so it is authenticated and needs no server change. An older
  phone cannot read such an item as anything (postcard reads 0xFF.. as an overlong length; it is
  not JSON) and refuses it: no crash, no overwrite, its own copy kept.
- **The format byte is not inside the seal** (the first draft said it was). It does not need to
  be any more: the mark above is.
- **One server item per id:** `activity_info` cannot share its activity's id (the server's
  table is keyed by id only; it would fail with 409 for ever, or swap the track for the info).
- **The server must know the kind** before phones send signed `activity_info` items (it checks
  signed headers by kind), so a server rebuild comes first.
- **Precedence and cascades:** applying the info over the activity always could hide edits made
  by an app that folds details into the activity, and deletes, splits and merges must cover both.
- **Padding:** the reviewer suggested Padmé for backups to save space. Not taken: Padmé rounds
  much more finely than the 16 KiB steps (about 256-byte steps at 5 KB, 32 KiB at 1 MB), which
  would tell the server activity sizes, and so roughly their length, more precisely. Backups keep
  the coarse steps; compression still saves on everything over one step.

### Part 1 as built (reading now, writing in the next build)
`sync.rs`: `body_of` compresses when `WRITE_COMPRESSED` is on and it saves space; `plain_of`
inflates after opening, streaming, refusing anything past 32 MiB. Fingerprints stay over the
plain bytes. Tests: round trip and size, the cap, and that an older reader refuses the body.
Next build: `WRITE_COMPRESSED = true`, after every phone has this one.

### Part 2, redesigned (not built; second review first)
1. **Its own id:** the first 32 hex characters of SHA-256 of `waypoint/activity-info/v1/` and
   the activity id; the item carries the activity id inside. A local table keeps the pair.
2. **A real kind:** `Kind::ActivityInfo` (`activity_info`) in the core; the server is rebuilt
   with it (backup first) before any phone writes one.
3. **Who wins:** the info carries `edited_ms`; every time details are folded into the activity
   (edit, set distance, trim, split, merge, an import joining a copy) the activity gets a new
   extras tag `details_ms` (ADR 0026 allows new tags; older readers keep unknown ones). A reader
   applies the info only when its `edited_ms` is at least the activity's `details_ms`.
4. **When info is written:** only for an activity already synced and unchanged since; otherwise
   details are folded into the activity as today (so a new recording stays one item).
5. **Cascades inside the store:** deleting an activity, or removing it on sync, removes the info
   row but keeps its sync record, so the next sync sends a signed deletion for it too. Split and
   merge fold details into the new activities.
6. **An edit beats a deletion,** as today: when the info changed here, the activity counts as
   changed here too.
7. **Checked on the way in:** strict decode and a 64 KiB cap for `activity_info`.
8. **Once:** when writing starts, the phone re-reads the listing (`sync_reread_v3`) so items an
   older build skipped are fetched.
9. `what-the-server-sees.md`: the kinds list gains `activity_info` (and `social`), and that an
   info item and its activity can be linked by upload timing.

### Second review, 2026-11-15: part 1 cleared; part 2 to be built with these changes
- **Stamps only go up on the phone that writes them** (clocks differ between phones): folding
  details into the activity sets `details_ms = max(now, info.edited_ms + 1)`; writing an info
  item sets `edited_ms = max(now, activity.details_ms + 1)`. A phone's own later edit always wins
  over what it has already seen; only truly simultaneous edits stay "the later sync wins", as
  today.
- **`details_ms` is a named extras field with its own tag**, replaced on every fold (not an
  unknown tag carried along).
- **Builds:** (b) reads `activity_info`, stamps `details_ms`, knows the kind, writes compressed
  bodies, and re-reads the listing once on first start (`sync_reread_v3`); the server is rebuilt
  with the kind before (c); (c) writes `activity_info`. (b) is the minimum version for (c).
- **The derived id is checked** when an info item is stored: it must match the activity id it
  carries, or it is refused. Local table: info id as key, activity id indexed; orphans ignored
  on reading but still listed so their deletions go out.
- **Sport stored as its key string**, so newer sports survive older readers (ADR 0026).
- Known and accepted: an info item left on the server after a fold is ignored (older stamp) until
  the next rename replaces it; an offline crop on one phone while another renames keeps one of the
  two (the later sync wins, as today); each info item costs one 16 KiB step on the server, only
  for activities edited after they were synced.
