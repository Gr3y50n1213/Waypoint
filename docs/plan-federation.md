# Plan: federation (storage nodes first)

Design: `docs/adr/0035-storage-nodes-anyone-can-run.md` (third version; read it first, it is the
contract). This file is where the work stands and what comes next.

## Rules
- Everything stays **off by default**.
- No new cryptography: `waypoint_core::crypto` (seal/open), `waypoint_core::ledger` (the RFC 9162
  Merkle functions) and `waypoint_core::identity` (signatures and derived identities).
- Every new endpoint says who may call it and what it may touch, and has refusal tests.
- New tables are classified in `server/tests/schema_classes.rs`.
- **Anything that claims to protect data is tested by losing the data and getting it back.**
- After a change to the protocol, keys, deletion or recovery: an independent review (a reviewer
  that did not write it, told to try to break it).

## Version 1: locked server backups on storage nodes
| Piece | Where |
|---|---|
| A locked, labelled part of a backup | `server/src/pool/part.rs` |
| Checks that a part is still there; who holds what | `pool/{audit,place}.rs` |
| Records, node approval, retention, daily copy, placing | `pool/{store,work,admin,steady}.rs` |
| Protocol with nodes | `pool/{protocol,wire}.rs` |
| The storage node program and its guide | `pool/node.rs`, `deploy/storage/`, `docs/storage-node.md` |
| Getting a lost server back | `pool/recover.rs` |
| Tests | `server/tests/{pool,pool_flow}.rs` |

## Still to do before it is turned on for real people
- A trial on separate real computers, including a real recovery (the owner's PC plus at least one
  other machine, then a rented server). Rehearsed on one cloud machine (State, 2026-12-03).
- A line in `what-the-server-sees.md` and the privacy policy; terms for hosts; a legal look.
- A reminder in `doctor` that the backup key must be written down away from the server.

## Later
- Send only what changed, so a big server does not send everything each day (the whole copy is
  held in memory while made; 2 GiB limit).
- Clear parts a restored server no longer knows about.
- Version 2: large files moved to the pool and split, so no one server holds everything (branch
  `pool-coded` has the tested coder and the vetted-slot placement).
- Phones using more than one core node (ROADMAP federation (a)): the signed node list in server and
  app, sign-in on any node. This is what keeps the service up when a server is down.
- Version 3: open joining, splitting account bookkeeping.

## State
- 2026-12-02: the second design (an extra copy of each backup) was built, reviewed, and then found
  to be useless for recovery: its keys lived only on the server it was meant to protect, and
  nothing could be sent back. Replaced the same day by the third design (the whole backup, locked
  with the owner's backup key, with recovery). Built, and tested by destroying a server's data and
  getting it back from nodes with only the key. Not tried with real nodes. Off on the live server.
- 2026-12-02, later: an independent review of the third design found ways recovery could fail while
  `doctor` looked fine (copies of one day sharing a name; no fall back from a bad copy; a wrong
  clock; a changed key; a failing copy retried without end), plus smaller faults. All fixed with
  tests before anything was merged. A second pass over those fixes found two wrong-clock faults,
  and the same look found that a server switched off for a week would have ordered its good copies
  deleted. Copies are now ordered by a number that only goes up, and nothing is given up until the
  server has been up an hour.
- 2026-12-03: tried as separate programs on one throwaway cloud machine
  (`deploy/storage/pool-test.sh`, the cloud check's `pool` job): a server and three nodes, the
  server and one node destroyed, the backup returned by the other two with only the key, the same
  node key, secrets and database, and a new complete copy on the two left. The first run showed that
  following the guide left the recovered pool off while `doctor` said ok, and nodes approved after
  the day's copy came back as waiting. `doctor` and `pool resume` now say so, and the guide asks
  for `WAYPOINT_POOL=on` before the recovery.
