# Plan: federation (storage nodes first)

Design: `docs/adr/0035-storage-nodes-anyone-can-run.md` (read it first; it is the contract). This
file is the order of work. Each package ends with its tests green and a commit; nothing is turned
on for real until package P6.

## Rules for every package
- Everything stays **off by default**. The core never deletes its own copy in version 1.
- No new cryptography: `waypoint_core::crypto` (seal/open), `waypoint_core::ledger` (the RFC 9162
  Merkle log: `leaf_hash`, `Log::from_leaves`, `inclusion_proof`, `verify_inclusion`) and
  `waypoint_core::identity` (signatures).
- Every new endpoint says who may call it and what it may touch, and has refusal tests.
- New tables are classified in `server/tests/schema_classes.rs` and, if node-local, in
  `cluster.rs` `NODE_LOCAL`.
- After a package that touches protocol or deletion: an independent review (a reviewer that did not
  write it, told to try to break it).

## Packages
| # | What | Where | Done when |
|---|---|---|---|
| P1 | Pure logic: locking an item with a per-version key; Merkle root and audit proof of a piece; choosing holders on distinct operators | `server/src/pool/{lock,audit,place}.rs` | unit tests: round trip; wrong key or version fails; a changed or missing chunk fails the audit; no two copies to one operator; full nodes skipped |
| P2 | Core tables and registry: pool nodes (pending, approved, blocked), manifests, drop orders; `pool approve / list / block` admin commands; recovery flag set by `restore` | `server/src/pool/store.rs`, `db.rs`, `main.rs`, `ops.rs` | schema test; commands work; manifest changes only if the item version still matches; health withdrawal and account deletion destroy keys |
| P3 | Node protocol on the core: join, poll with nonce, piece download and upload, audit answers, drop confirmations; signed orders with the cluster term; copies say "go to the primary" | `server/src/pool/protocol.rs` | tests: unsigned, replayed, wrong-core, unapproved and other-node requests refused; orders signed; nothing ordered before the majority write |
| P4 | The storage node program: `waypoint-server storage`, a folder and an index, quota, obeys only signed current-term orders, never deletes on its own | `server/src/pool/node.rs`, `main.rs` | tests with a real core in the same process: store, audit, drop, full disk, bad order, restart |
| P5 | Core workers: place new and changed backups, audit after placing and then on a schedule, repair, drop | `server/src/pool/work.rs` | the ADR's test list, with several nodes: wiped node, silent node, offline node catching up on drops, core restored from an older backup deletes nothing |
| P6 | Hosting: a one-command guide and compose file for a storage node; `doctor` and stats lines; `what-the-server-sees.md`; privacy policy line; a trial with real nodes (the owner's PC plus one other machine) | `deploy/storage/`, docs | the trial's results written in `docs/state.md` |

## After version 1 (do not start before it has run for real)
- Version 2: offload, split pieces (branch `pool-coded` has the tested coder and the vetted-slot
  placement), photos and videos. The conditions are in the ADR.
- Phones using more than one core node (ROADMAP federation (a)): the signed node list in server and
  app, sign-in on any node, witness signatures. This is what keeps the service up when a core node
  is down; the storage pool does not do that.
- Version 3: open joining, splitting account bookkeeping.

## State
- 2026-12-02: design reviewed and rewritten (ADR 0035). Nothing else built on `main`.
