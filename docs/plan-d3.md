# Phase D3: the cluster (design 2026-11-13; built and tested on this PC 2026-11-15)

Design: `docs/design-collective.md` section 9. At launch the project's nodes form one cluster:
one **primary** takes writes in order, the others hold copies and serve reads, and a write counts
once a majority holds it. Building it can be done and tested on this PC (several nodes on
different ports, D6); running it for real needs a second machine, which waits for a budget.

## How writes reach the other nodes: SQLite changesets
The server keeps everything in one SQLite database. Three ways to copy it were weighed:

| Way | For | Against |
|---|---|---|
| **Changesets** (SQLite's session extension, in rusqlite behind the `session` feature) | Records exactly the rows each write changed, whatever code made them; applied on the other nodes as is; no change to the 30-odd handlers | The capture must wrap every write; tables that stay per node must be left out |
| Shipping the write-ahead log | Copies the file exactly | Low level, easy to get wrong, all or nothing (no per-node tables) |
| Replaying requests | Simple to picture | Handlers use the time and random values; replays would differ |

**Chosen: changesets.** Each time a request lets go of the database, the changes it made are read
from the session, given the next number in the primary's write log (`(term, seq)`), stored, and
sent to the other nodes, which apply them in order. A node that falls behind asks for the log
from where it stopped; one too far behind takes a fresh copy from the newest backup and catches up
from there.

## The pieces
- **Write log** (`cluster_log`): `term, seq, changeset`, kept a few days for nodes that fell
  behind. The term goes up with each change of primary (a signed, by-hand step, as for the ledger's
  sequencer).
- **Majority:** the primary answers a write only once a majority (counting itself) has stored its
  log entry. With two nodes that is both: if one is down, writes wait and phones queue them;
  reads go on.
- **Forwarding:** any node passes a write request to the primary unchanged and hands back its
  answer; reads are served locally.
- **What stays on each node** (left out of the changesets): sessions and device trust (a node's
  own sign-ins; "sign in anywhere" uses device keys, D1), pending sign-ins, rate limits, map
  tiles and routing files (each node fetches its own), and push wake-ups (sent by the primary
  after a write).
- **Things kept in memory** that a copied write must refresh: the ledger's Merkle log (rebuilt
  from `ledger_entries` when they change), and caches of profiles and keys.
- **Media files** on disk are copied by the same log (their bytes go with the row), until media
  moves to R2 (D4.6).
- **Node to node:** each request is signed with the sending node's key and checked against the
  signed node list (`core/src/nodes.rs`), over HTTPS.

## Tests (D6, on this PC)
Two and three nodes on different ports: a write on a replica reaches the primary and every node;
a node killed mid-write loses nothing that was acknowledged; a node that comes back catches up; a
partitioned primary cannot acknowledge writes alone; an old log entry replayed by a node is
refused; reads stay correct during a hand-over; chats ordered by `(term, seq)` merge by
`(created time, message ID)` after a hand-over.

## Size
About two weeks to build and test here. Nothing about it changes what people see.

## Built (2026-11-15, branch d3-cluster)
- **Capture:** triggers on every copied table (not SQLite's session extension, which needs a C
  toolchain on every build machine), so applying is plain SQL with names checked against the
  node's own schema (`server/src/cluster.rs`).
- **The log:** the database lock writes the next entry on a primary when a request lets go; a
  failure to log stops writes.
- **Between nodes** (`cluster_net.rs`): signed requests; the primary sends its log to each peer;
  a write is answered once a majority holds it (503 and retry otherwise); a copy passes writes
  on, signing the real client's address for the primary's limits.
- **Changed from the design:** sign-ins and trusted devices are copied like everything else (a
  write passed on to the primary must carry a sign-in it knows), and the nodes share the
  password and name secrets; each keeps its own node key.
- **Tests:** three nodes on real ports, a copy down, a hand-over with a refused old term,
  forged entries.
- **D6 on this PC (2026-11-16):** a copy switched off in the middle of writes loses nothing that
  was answered, and a primary cut off from both copies answers no write as safe (503, reads go
  on); a node outside the cluster, signing with its own key, cannot push entries.
- **Hand-over by hand, a rule found by a flaky test (2026-11-16):** hand over only to a copy that
  holds every entry the old primary has, and wait for it before the old primary steps down (it
  stops sending then). A copy that is behind cannot catch up afterwards, and the others then
  refuse it as diverged.
- **Left for D6:** a fresh copy from a backup
  for a node too far behind, chat order after a hand-over, and running it for real (needs a
  second machine).

## Independent review (2026-11-15, Opus, read only) and the fix list
Must fix before live: (1) log matching ignores the term: ship each entry's own term with prev
(term, seq), check on the copy, answer "diverged", Held = (term, seq), never count an ack above
newest; (2) lock-order deadlock (append takes db then ledger; ledger GETs take ledger then db);
(3) 2 MB body limit and bulky hex+base64 encoding wedge replication: explicit limit, byte-capped
batches, binary encoding; (4) hot loop on 409: back off when the ack does not move; (5) a copy's
own writes break apply on foreign keys: apply with foreign keys off, keep copies from writing
copied tables where possible; (6) copies keep the log forever and deleted data lingers: trim on
copies, shorter retention, say so on the privacy page; (7) ledger heads signed by whichever node
answers: serve ledger routes from the primary; (8) read-your-writes through a copy: primary
returns the seq, the copy waits for it; (9) pairing polls on a copy: forward them; (10) plain
http between nodes: refuse except loopback, no redirects; (11) take and append not atomic: one
transaction, delete only what was read.
Should fix: admin and CLI on a copy; triggers record only keys and rows are read at take time
(cost, REAL precision, trigger order); leftover triggers on a node that left; strip client
headers in forward; forwarding loops; node routes outside the public rate limit; cache the
verified client; cluster status command and a persisted promised term; a distinct "kept but not
yet safe" answer; upgrade order; pk names checked as the pk.

### Fixed (2026-11-15, same day)
All eleven must-fix items: entries carry their own term and the term before them, and a copy
holding a different entry says so (the primary leaves it alone and logs it); the ledger lock is
taken before the database's; changes are read as rows at logging time and sent as compact binary
in batches of about 8 MB under a 256 MB limit; the sender backs off when a copy does not move;
copies apply with foreign keys off; every node keeps a day of log (privacy page says so); ledger,
name and pairing requests on a copy go to the primary; a write passed on is held by the copy
before it answers; https only between nodes, no redirects; logging is one transaction that clears
only what it read. Also: triggers note only keys (no precision loss, no large rows built in SQL,
no trigger order), the change counter skips quiet requests, client headers are stripped when
passing on, a loop is refused (508), node routes are outside the public limits, the promised term
is recorded, `cluster-status`, admin commands refused on a copy, a cluster database does not
start alone without `WAYPOINT_CLUSTER=single`, a node cannot list itself as a peer.
Then: the review page refuses on a copy too, and every append carries a hash of the shared name
and password secrets, which a copy checks (a node set up with its own secrets is refused).
Left: a distinct "kept but not yet safe" answer, per-node in-memory limits after a hand-over, the
forwarded client's signature verified once per request, and running it for real (a second
machine).

### Those leftovers (settled 2026-12-01)
- The distinct answer is built: 503 with `"kept": true`; the app says the change is kept and
  still being copied, and does not invite a second try.
- Per-node limits stay per node, on purpose: they are counted by network address, and copying
  addresses between nodes would spread personal data to buy little. A hand-over starts the
  new primary's counts from zero; this is accepted.
- The forwarded client's signature is checked once per request (2026-11-27).
- Still open: running it for real on a second machine.
