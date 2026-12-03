# ADR 0035: storage nodes anyone can run (2026-12-02, third version)

## Status
**Being built** (`docs/plan-federation.md` says what is done). Decided by the owner on
2026-12-02: "build this federation out like we want, where they can all share, like work
together... where one server doesn't hold all information for one account, where things are
distributed, where you don't have to worry about if one server goes down, any of your data being
lost... built to scale, but for open source so that anyone can host." Builds on `PLAN.md` 6.1 and
`docs/design-collective.md`. Choices here are the proposer's under the owner's delegation, and the
owner may change them.

**The second version of this design was wrong and is replaced.** It put an extra copy of each
backup on storage nodes, under a key that only the core held, with no way to send a copy back. If
the core was lost, the keys went with it, and nothing on the nodes could be used. Two reviews
missed this. What follows replaces it; the node program, its protocol, the checks and the approval
rules are kept.

## In plain words
- **Core nodes** (today's server) know who has an account and hold their data. They are few and
  approved.
- **Storage nodes** keep locked copies of the core's whole backup. Anyone can run the program, on
  a spare computer with no domain name and no open ports, and ask to join. A storage node cannot
  read what it holds.
- **If the core is lost**, its owner sets up a new computer at the same address, types in the
  backup key they wrote down, and the new computer collects the backup from the storage nodes:
  accounts, backups, posts, photos, everything as of the last complete copy. A copy is made once a
  day, so with nodes online that is usually less than a day old; if copies had been failing or
  nodes had been away, it is older (`doctor` says how old).
- What this does **not** do, said plainly: one core server still holds everything while it runs,
  and the service is down while that server is down. Those need more than one core node
  (ROADMAP, federation (a)) and version 2 below.

## Version 1

### What goes to the pool
The same whole backup the server already makes (the database and the secret files,
`ops::backup`), packed and locked exactly as an off-site copy (`offsite.rs`, ADR for work order
stage 2) with **the backup key** (`WAYPOINT_OFFSITE_KEY`), which only the server's owner keeps
off the server. No second format and no new cryptography. The packed backup is cut into parts of
8 MiB, each locked on its own (`crypto::seal`) behind a short readable label (the copy's name,
which part, how many) that is bound into the lock. A copy's name is a number and a random tail, so
no two copies ever share a name and their parts cannot mix. The number is the time it was made,
or one more than the newest copy's if that is higher: **names sort in the order copies were made,
whatever the clock did**, and "newest" everywhere means made last.

Once a day (UTC) the core makes a new copy; each part goes to up to three **different operators**
(rendezvous hashing, as before). A copy is **complete** when every part is held and checked on at
least one node. The core keeps the newest three complete copies (and the one being placed) and
orders older ones dropped. So something deleted from the server is gone from the pool within a few
days.
- A wrong clock changes nothing but the dates shown. Today's copy is skipped only when the copy
  made last is from today, and no more than one copy an hour is made or tried.
- Each copy is recorded with an id of the backup key that locked it. **When the key changes**,
  copies under the old key are not placed or counted any more, but are kept until the new key has
  a complete one.
- A copy that fails leaves nothing behind and is tried again after an hour.
- `doctor` calls the pool healthy only when the newest complete copy is dated today or the two
  days before.

The packed backup is held in memory while it is made, and the off-site limit of 2 GiB applies (a
database already past it is refused before any work). Sending only what changed is for later.

### What a storage node's owner can see
That it holds parts of a server backup, their size, when each copy was made, how many parts it
has, when they are checked and dropped, and the core's address. No names and no content.

### Roles and who may join
- A **storage node** is `waypoint-server storage`: a folder of files named by random ids, its own
  key, and the public keys it pinned (the core's, and the last three recovery keys).
- It **asks to join** (its public key, the room it offers, the name of who runs it; five new keys
  an hour per address, forgotten after a week if undecided); it holds nothing until the core's
  owner **approves** it, optionally under the operator name they know it by (names that differ
  only in case, punctuation or invisible characters are one operator). Opening it to anyone
  without approval is a later step (version 3). This keeps the 2026-11-13 decision "nodes are
  approved by the project first".

### The storage node only calls out
It opens every connection itself, to the core over HTTPS, and asks for work, so it needs no public
address.
- **Requests** are signed with the node's key over the method, path, body hash, **a counter that
  only goes up** and the core's id, so a request cannot be replayed or sent to another core.
- **Orders** (store, check, drop, send back) are signed by the core's node key and carry a term;
  the node pins that key from when it joined and refuses an older term.
- **Not in a cluster yet.** With `WAYPOINT_CLUSTER` set the pool stays off.

### Checking that parts are still there
A node gets the same questions until it answers, and loses the part after being asked three times
without answering. A part is given out at most three times, and one not fetched and checked in two
days is given up. Each part is hashed as a tree of 64 KiB chunks (the ledger's RFC 9162 Merkle
functions); a check asks for random chunks with their proofs. **A part counts only after its first
check.** A node silent for seven days loses its parts, and they are placed again elsewhere.
**Nothing is given up for silence or slowness until the core has been up for an hour with a steady
clock** (`pool/steady.rs`): after a week switched off, or a jump of the clock, every node looks long
gone, and giving up then would order good copies deleted.
(A node that fetches chunks from a second machine of its own when asked cannot be caught by this
or by any check at home-network speeds; different operators are what protects against that.)

### Getting it all back
- When a node joins, it is given the core's key and a **recovery public key** derived from the
  backup key (HKDF, `Identity::derived`), signed by the core for that node. The core sends it with
  every answer, so a node learns a new one after the key changes. A node remembers the last three,
  so copies under an earlier key can still be fetched with that key.
- On the new computer, with the backup key set and the same address:
  `waypoint-server pool recover <folder>` runs a small server that has only the recovery key's
  identity. A node that finds this identity at its core's address, and that it matches a pinned
  recovery key, reports which parts it holds and sends the ones asked for. It will do **nothing
  else** for that identity: no storing, no deleting.
- The new computer takes the newest copy (made last) for which every part has arrived and opens it in a side
  folder. A part that does not open is not accepted, and another node's is asked for. A copy that
  opens but is not a whole backup (`ops::verify_backup`) is passed over for the next newest. Only
  a whole backup is moved into the folder, readable by its owner only. A try that was stopped can
  be run again on the same folder and keeps the parts it had. Then `waypoint-server restore
  <folder>` as for any backup.
- Someone without the backup key cannot sign as the recovery identity, and could read nothing if
  a node did send them parts.

**Limits of recovery, accepted for version 1.**
- The recovery server cannot know the nodes, so it listens to anyone at the address. It keeps only
  parts that open with the key, and reads at most 16 requests at once. Someone flooding it with
  slow requests could delay a recovery, not corrupt it.
- A node tells recovery apart from the real core by an unsigned manifest. Someone who can already
  answer at the core's address could make nodes offer parts to them; the parts are locked, and the
  orders to send them must be signed with a pinned recovery key.
- Changing the key and losing the server before the new key has a complete copy leaves the old
  copies, which need the **old** key. So the old key is kept until `doctor` shows a copy under the
  new one.
- After a clock once ran ahead, copy numbers stay ahead of the real time. If an older backup (made
  before that) is then restored, the copies the server no longer knows keep higher numbers, and a
  later recovery would prefer them. Recovery prints the date it chose; a date in the future is the
  sign.
- A server restarted more often than once an hour never gives up a silent node, so that node's
  parts are not placed again until it runs for longer. (A copy still counts as complete only if its
  parts passed a check when placed.)

### Deleting
- **A node deletes a part only on a signed drop order** from the core. Never because it has not
  heard from a core, never because a core does not recognise it, and never for the recovery
  identity. So a core that is lost leaves the nodes holding the parts.
- **After a restore** the core starts in recovery (a marker file `restore` writes): no orders of
  any kind and no new copies until the operator runs `waypoint-server pool resume`, which lists
  the nodes first, since a restore can bring back an approval made before a later block. Request
  counters are raised at the restore, so older requests cannot be replayed. A node the restored
  core does not know is refused, asks to join again and waits for approval. Parts a restored core
  does not know about stay on their nodes (unused room): **every recovery leaves some**, at least
  those of the copy it came from, since the backup is made before the copy is recorded. An
  inventory that clears them is for later.
- A blocked node is still sent drop orders; orders no node takes in 90 days are forgotten.

### Settings
Core: `WAYPOINT_POOL=on` (off by default) and `WAYPOINT_OFFSITE_KEY` (the S3 settings are not
needed). Node: `WAYPOINT_STORAGE_CORE`, `WAYPOINT_STORAGE_DIR`, `WAYPOINT_STORAGE_MAX_GB` (at
least 20; on Linux and macOS it also leaves a tenth of the disk free) and
`WAYPOINT_STORAGE_OPERATOR`. The term in orders is always 0 until the pool works in a cluster.

### Before it is turned on for real people
A line in `docs/what-the-server-sees.md` and the privacy policy (locked backups are also kept by
other people's computers, who cannot read them), terms for hosts, a legal look, and a trial with
real nodes including a real recovery.

## Version 2 (after version 1 runs for real)
- **The core stops keeping every file** so that no one server holds everything: large files moved
  to the pool, split so no node holds a whole one (Reed-Solomon 4 + 2, built and tested on branch
  `pool-coded`), with every read going through one place that fetches them back.
- **Sending only what changed**, so a large server does not send everything each day.

## Version 3 and later
- Open joining without approval, with placement that reserves room for vetted nodes, limits,
  probation and terms for hosts.
- Several core nodes that phones can use (ROADMAP federation (a)), and splitting account
  bookkeeping across operators.

## Tests version 1 must pass before it is turned on
Several storage nodes against one core: parts reach different operators and only locked bytes
leave the core; a changed or wiped part is caught and placed again; old copies leave every node;
**the core's data folder is destroyed and everything comes back from the nodes with only the
backup key** (and a person can sign in and read what they backed up), also after a try that was
stopped and past a newer copy that is no backup; copies from a wrong clock or an earlier key push
nothing out; a wrong key recovers nothing; the recovery identity can order no deletion; a core restored from an older backup deletes
nothing; requests replayed, unsigned, signed for another core or from an unapproved node are
refused; a node refuses unsigned or old-term orders.
