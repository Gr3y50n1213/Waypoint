# ADR 0035: storage nodes anyone can run (2026-12-02, second version)

## Status
**Design reviewed once and rewritten; only the pure logic is built.** Decided by the owner on
2026-12-02: "build this federation out like we want, where they can all share, like work
together... where one server doesn't hold all information for one account, where things are
distributed, where you don't have to worry about if one server goes down, any of your data being
lost... built to scale, but for open source so that anyone can host." Builds on `PLAN.md` 6.1 and
`docs/design-collective.md`. An independent review of the first version found data-loss, privacy
and protocol faults; this version answers them. Choices here are the proposer's under the owner's
delegation, and the owner may change them.

## In plain words
- **Core nodes** know who has an account and which files belong to it. They are few and approved,
  because they see that bookkeeping (never the contents).
- **Storage nodes** hold extra encrypted copies of people's files. Anyone can run the program, on
  a spare computer with no domain name and no open ports, and ask to join. A storage node cannot
  tell whose copies it holds, cannot read them, and loses the ability to be read even in
  principle the moment the file is deleted.
- The work is done in steps. **Version 1 makes losing a server harmless**: files are copied onto
  several people's storage nodes, and the core still keeps its own copy. **Version 2 makes it
  true that no single server holds everything**: the core stops keeping files, and big files are
  split so that no node holds a whole one. Version 2 waits until version 1 has run for real.

## Version 1 (to build first)

### What goes to the pool
**Backups only** (the `blobs` table: activities, routes and so on, already sealed by the phone).
Photos and videos stay on the core for now: moderation, child-safety evidence, the NCMEC report and
photo fingerprints all read them directly, and public photos are readable by anyone.
**The core keeps its own copy of everything.** The pool only adds copies, so a fault in it cannot
lose data.

### A second lock before anything leaves the core
For each version of each item the core makes a random key and encrypts the item with it
(`waypoint_core::crypto::seal`, context `pool item v1/<item>/<version>`) before it goes anywhere.
The key stays in the core's manifest. So every copy is random-looking bytes even to someone who
could open the phone's seal, copies of one file at different nodes are the same ciphertext but
unrelated to any other item, and **destroying the manifest key makes every copy unreadable**, even
on a node that never deletes it. The phone's wrapped key never leaves the core.

### Roles and who may join
- A **storage node** is `waypoint-server storage`: a folder of files named by random ids and a
  small list of them. No accounts, no users connect to it.
- It **asks to join** (its public key, the room it offers, the name of who runs it); it holds
  nothing until the project **approves** it (an admin command on the core; later a STORAGE role in
  the signed node list, `core/src/nodes.rs`). Opening it to anyone without approval is a later step
  (version 3), because it needs the legal text for hosts and protection against floods of fake
  nodes. This keeps the 2026-11-13 decision "nodes are approved by the project first".

### Placement
Mirror: up to three whole copies (of the locked item) on three **different operators**, chosen by
rendezvous hashing (`SHA-256(item seed, copy number, node id)`), skipping nodes without room. With
fewer operators, fewer copies.

### The storage node only calls out
It opens every connection itself, to the core's **primary** over HTTPS, and asks for work (a long
poll of up to 30 seconds), so it needs no public address.
- **Requests** are signed with the node's key over the method, path, body hash, **a nonce the core
  gave in its last answer** and the core's node id, so a request cannot be replayed or sent to
  another core, and the node's clock does not matter. (This is a new label; today's node-to-node
  signature has no nonce and is not reused for this.)
- **Orders** (store, check, drop) are signed by the core's node key and carry the cluster term; the
  node pins the core's keys from when it joined and refuses an older term. Orders are given only
  **after a majority of core nodes holds the write that records them**.
- A copy in the cluster answers "go to the primary" instead of forwarding.

### Checking that copies are still there (audits)
Each piece is hashed as a tree of 64 KiB chunks (the ledger's RFC 9162 Merkle functions,
`waypoint_core::ledger`); the core keeps the root. A check asks for random chunks with their
proofs, which only a node that still has those bytes can give. There are no secrets and no limit
on the number of checks. **A copy counts only after its first check**, right after it is placed.
(A node that fetches chunks from a second machine of its own when asked cannot be caught by this
or by any check at home-network speeds; different operators are what protects against that.)

### Repair
A node not heard from for 7 days, or failing a check, loses its copies, and the core places new
ones on other nodes (it has its own copy to make them from). Seven days because home computers
sleep and lose power, and the core's copy means there is no hurry.

### Deleting
- Deleting or overwriting an item destroys the old version's manifest key (crypto-shredding) in
  the same transaction, and records a **drop order** for each holder, kept until the node
  confirms. A new version is placed before the old one is dropped; manifests change only if the
  version they were made for is still current.
- **A node deletes a piece only on a signed drop order.** Never because it has not heard from a
  core, and never because a core does not recognise it. A core restored from an old backup
  therefore deletes nothing; pieces it does not know are reported, and kept.
- **After a restore** the core starts in recovery (`WAYPOINT_POOL_RECOVERY`, set by `restore`),
  issuing no drops until the operator says the restore is the one they meant.
- Account deletion deletes its items. A child-safety hold on a **post or profile** is unaffected:
  those are not in the pool in version 1.
- Health data: when a member takes back consent, the items are withdrawn on the core as today and
  their pool keys destroyed at once.

### What is copied between core nodes, and load
Only what changes rarely: node approvals, manifests (item, version, key, root, holders) and drop
orders. Who is online, nonces, polls and audit timing stay in memory or in node-local tables, so
hundreds of polling nodes do not flood the write log. Pieces being sent are staged in files, not
SQLite rows.

### What a storage node's owner can see
Locked piece sizes (rounded), random ids, when pieces arrive, are checked and are dropped, and the
core's address. Pieces arriving or being asked for together can suggest they belong to one
account; no names, no content. `docs/what-the-server-sees.md` is updated when the pool is turned
on, not before.

### Settings
`WAYPOINT_POOL=on` on the core (off by default). `WAYPOINT_POOL_COPIES` (3). On a storage node:
the core's address, its key, a folder, and the most bytes to use (never filling the disk past 90%).

## Version 2 (after version 1 runs for real)
- **The core stops keeping files** (offload): only once there are enough approved operators, only
  when the pool holds at least one more good copy than it needs, with every read going through one
  place that fetches it back (no column read directly), the core keeping the disk room to take it
  all back, and a bulk "prepare my restore" step so a new phone is not slow.
- **Split pieces** (Reed-Solomon 4 data + 2 spare), so no node holds a whole item. Built and
  tested on branch `pool-coded` (`server/src/pool/codec.rs`, any 4 of 6 rebuild).
- **Photos and videos**, with their reads moved behind the same one place and the evidence rules.

## Version 3 and later
- **Open joining** without approval: unvetted nodes only ever add copies on top of vetted ones
  (placement that reserves slots for vetted nodes is on `pool-coded`), limits on their share of
  bandwidth, probation, and terms for hosts reviewed by a lawyer.
- **Splitting the account bookkeeping** across operators (`design-collective.md` section 10), and
  the phone using the signed node list so losing a core node does not stop the service.

## Not done by any of this (say plainly)
Version 1 does not stop one core server holding everything, and does not keep the service
reachable if the core phones talk to is down (that is ROADMAP, federation (a)).

## Tests version 1 must pass before it is turned on
Several storage nodes against one core on this computer: copies reach different operators; a
node's data wiped or changed is caught by a check and replaced elsewhere; every piece comes back
byte for byte and opens with the manifest key; a node silent past the limit is replaced; a deleted
or overwritten item is dropped everywhere, including by a node that was offline; **a core restored
from an older backup deletes nothing**; a request that is replayed, unsigned, signed for another
core or by an unapproved node is refused; a node refuses an unsigned or old-term order; a full node
is given nothing; health withdrawal destroys the keys; account deletion drops everything.
