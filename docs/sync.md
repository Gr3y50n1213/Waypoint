# Backup sync: the conflict rules

How the phones of one account agree on each item in the end-to-end encrypted backup. The
server stores sealed blobs it cannot read; every rule below runs on the phones (core
`sync::decide`, bridge `ffi/src/sync_api.rs`). Written 2026-11-28 from the code; the guardrails
(section 4.8) ask for these rules to be written down and tested.

## What each phone remembers

- For each item it has synced: the server's number for the version it last saw (`seq`) and a
  fingerprint of the bytes it had then (`hash`). This is the item's sync record.
- For each item: the highest signed counter it has seen. A version or deletion with a counter
  not above it is refused as a replay, from the server or from anyone else.
- Every version and every deletion is signed with the account's identity keys (plan-d2.md).
  The server keeps a counter per item and refuses one that does not go up.

## When a change comes down from the server

| Server says | This phone | Result |
|---|---|---|
| A version this phone made or already applied | anything | nothing to do |
| Deleted | does not have it | nothing to do |
| Deleted | has it, unchanged since last sync | deleted here too |
| Deleted | has it, edited here since | kept here, and sent up again as new |
| Changed | never had it | downloaded |
| Changed | had it, deleted it here, deletion not sent yet | the deletion goes out and wins |
| Changed | has it, unchanged since last sync | downloaded |
| Changed | has it, edited here since | an activity: merged (below); anything else: kept here, and the next push sends this phone's version over it |

In short: an untouched copy follows the server; an edit here is never silently overwritten; a
deletion here beats an edit elsewhere. Tests: core `sync.rs` tests, `ffi/tests/account_flow.rs`.

## Health backup off and on again

Health items (activities, their details, routes, strength sets, the places list) leave the
phone only while the person's answer to health backup is yes.

- **Off:** the server empties those items at once and leaves them out of the listing, so no
  phone deletes its own copy. Each phone forgets what it sent of them (its records go to
  `seq` 0) but keeps their fingerprints, so an edit made meanwhile is still told apart from an
  untouched copy.
- **While off:** nothing about health items is sent, deletions included. A deletion made then
  is held on the phone.
- **On again:** each phone sends its items up as new, with higher counters, so the server never
  mistakes them for replays. A held deletion goes out too and wins, so the other phones'
  copies do not bring the item back (review 2026-11-25, core L1).
- **A phone that was away** while another said no (and maybe yes again) learns of it from the
  listing, which says how many times the account has said no. When the count rises above the
  highest it has noted, it forgets what it sent before deciding anything listed, so an item
  only it had goes back into the backup (review of 306d78d, 3). Seen for the first time above
  0, the same happens once. A count that goes back down is ignored, so a server cannot make a
  phone send everything on every run by flipping it (review of fa8cca6, 2 and 3).
- **A clash after a yes:** when an item sent as new meets a copy another phone sent first, the
  phone fetches that copy at once and decides on it with the rules above (an untouched copy
  takes it, an edit here goes over it in the next round). It does not wait for the listing,
  which may never show that copy again (review of 306d78d, 4). A deletion refused because its
  counter is behind is settled the same way. The clash answer says the counter the server
  holds, and the phone's next try goes past it, even for a copy a "no" emptied, which cannot
  be fetched (review of fa8cca6, 1).
- **Design note (review of e78a3d9, 4):** a phone that kept "this phone only" while another of
  the account's phones turned backup on again does not download later versions of an item it
  deleted. When it says yes, possibly much later, its deletion still wins, edits made since on
  the other phone included. This follows the rule above; the person deleted it on this phone.
- A deletion sent without a signature never reaches the other phones while backup is off, so
  a stolen sign-in token alone cannot delete what the phones hold.

## One phone, several accounts

A shared tablet keeps every account's items apart:

- When a different account signs in, everything on the phone that has a sync record or is
  stored there is noted as the leaving account's. That includes items already deleted whose
  deletion is still held. Those items, their edits and their deletions never go into the new
  account's backup, and its health-backup choice does not touch them. A run switches the phone
  to its account before it sends that account's health choice, and the core refuses the
  choice's step for any other account.
- The follow list and the places list are put aside for the leaving account and its own come
  back, in the same transaction as the switch, so a phone stopped halfway never files one
  account's list under the other.
- When the first account is back, its held edits and deletions go up as normal.

## Things that make a sync safe to repeat

Uploads, deletions and pulls are idempotent: a dropped connection, a repeated run or an app
killed midway sends the same signed version again, and the server answers it as already done
or as a clash settled at once as above.

When two phones edit the same activity between syncs, the phone that syncs second merges them
against the version both last synced (ADR 0033): its details field by field (name, notes,
sport, effort, workout log), and the body (track and samples) from the side that changed it.
Different fields both survive; the same field changed on both goes to the later edit, and the
other is not kept. If both changed the body, or the activity was last synced by an older app,
the phone that syncs second keeps its version and sends it over. Routes, routines and the other
items keep that rule.
