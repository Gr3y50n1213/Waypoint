# Phase D2: everything signed (plan, 2026-11-13)

Design: `docs/design-collective.md` section 6; tables: `docs/collective-d0-tables.md` (rows marked
D2). Goal: no node can serve an old version as new, bring back something deleted, or quietly
un-hide something. Built on branch `phase-d`, one package at a time, each with its tests and docs
before the next starts.

## What is signed today
Posts, comments, chat messages, segment efforts and challenge entries carry the author's
identity-key signature (`core/src/signed.rs`), checked by the server. Nothing else is: backups,
deletions, edits, segments, public routes, challenges, events and hides are not.

## Packages, in order

| # | What | Where |
|---|---|---|
| D2.1 | **Built 2026-11-13.** **Signed backup headers.** Each backup item carries a header inside its data: account, kind, id, a per-item counter, and the SHA-256 of its sealed bytes, signed with the identity key. A deletion is a signed header with no body (a tombstone). The server refuses a counter that does not go up, and an unsigned write over a signed item. The phone refuses a header that does not check, a counter below one it has seen, and an unsigned item once it has seen that item signed. Older items stay readable, marked "made before signatures", until next written. | core `sync.rs`, server `blobs.rs` + `db.rs`, bridge `sync_api.rs`, app sync |
| D2.2 | **Built 2026-11-13** (required once every app signs: a later server setting). **Owner signatures on segments, public routes, challenges and events** (new ones), checked by the server; older ones marked "made before signatures". | core `signed.rs`, server, app |
| D2.3 | **Built 2026-11-13** (versions are the time in ms; see below). **Signed edits and tombstones** for posts, comments, messages, routes, segments, efforts, challenges and events: the server keeps the signed tombstone, so nothing deleted can come back. | core, server, app |
| D2.4 | **Built 2026-11-13** (server side; phones check them once items come from more than one node, D3). **Hides are signed verdicts** by a node with the moderation role, never a plain flag; the app shows a hidden item as hidden only with a valid verdict, and keeps hiding it. | core, server, app |
| D2.5 | **Done 2026-11-13, as each package went in:** audit re-runs, privacy wording, `collective-d0-tables.md` rows marked done. Left for later: a server setting that requires signatures and versions once every app sends them. | docs |

## D2.3 in detail (written 2026-11-13, before building it; built the same day)
Deleting alone is not enough: sharing a route, stopping, and sharing it again reuses its id, so a
deletion cannot simply forbid the id. Every editable or deletable item gets a **version** instead,
as backups did in D2.1:
- A **version stamp**: the writer signs `(kind, id, parent, version, digest of the item's own
  signed message)` with label `waypoint item version v1`. It travels beside today's signatures, so
  older apps that check posts and comments keep working unchanged.
- A **signed deletion**: `(kind, id, parent, version)` with label `waypoint delete v1`. The server
  keeps it (a tombstone) after the item goes.
- The server refuses a version that does not go past the stored one, deletions included; once
  an item is stamped, an unstamped write or deletion of it is refused ("update the app"). An item
  can come back only with a version past its deletion.
- Kinds: posts, comments, segment efforts, shared routes, segments, events. Chat messages are
  already cleared per member; challenges cannot be deleted.
- Phones take the version from the item they have (the server says it), plus one.

## Choices
- **Identity key, not device key, for backup headers.** Every device of the account holds the
  identity key, the phone that reads a backup always knows the account's own identity, and a
  node can check it against the ledger. A device key would also need the history of which
  devices were in the account when each item was written. A stolen phone is answered the same
  way either way: a reset rotates the identity key, and the resetting phone signs the headers
  again (part of the reset step, D5, not built yet).
- **Counters, not times.** A counter per item says which version is newer without telling the
  server when anything happened.
- **Honest limit:** signatures stop a node passing off an old or deleted version, but only for a
  phone that saw the newer one. A node that hides a change from a phone that never saw it is
  caught by the cluster (D3: writes go to a majority), not by signatures.

## After the code review (2026-11-13)

An independent review of the built code (Opus, read only) found these; fixed, with tests:

- **Names**: the phone now cleans a route, segment or challenge name with the server's own rule
  (moved into the core, `core/src/text.rs`) before signing it. Before, a name with a phone emoji
  (which carries an invisible joiner) or a trailing space was refused.
- **Versions** more than a day ahead of the server's clock are refused (versions are times), so
  nobody allowed one write can set a number the owner can never go past.
- **Backup**: a listed counter is used only to go past it, and a number no phone would make is
  ignored; a bad deletion in a listing is refused instead of stopping the run; one item the server
  refuses is skipped, not the whole backup; signed counters stay far below the largest number.
  On the first run of this app each phone reads the whole backup list once more, so items an
  older app skipped come down now.

Deploy order: back up the database, update the server first, then the phones. Layout 10 does not
run on an older server, so a rollback is a restore of that backup.

Re-sign pass (2026-11-14): each phone sends items backed up before signatures again, signed,
25 per backup run once its keys are open, so after a few runs none is left unsigned and the
server can no longer replay or remove them unnoticed (`sync_pending`, `RESIGN_PER_RUN`).

Left for later: rotating identity keys (D5) must re-sign or accept earlier keys; a hide does not
survive delete and re-create; the effort auto-hide sets a plain flag; `/v1/versions` and
`/v1/verdicts` show times to any signed-in user who knows an id; version checks and records are
not one transaction.
