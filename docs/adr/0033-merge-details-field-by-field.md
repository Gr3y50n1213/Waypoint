# ADR 0033: two phones editing one activity merge its details field by field

Status: accepted 2026-11-28 (project lead, under the owner's run order; open question 53,
recommended to the owner on 2026-11-28 with no objection). Built the same day.

## Context

When two phones edit the same activity between syncs, the old rule (docs/sync.md) kept the
version of the phone that synced second and sent it over the first one's; the first phone's
edit was then replaced with no copy kept. Guardrails 4.8 say never to overwrite local data
silently. The common case is two different fields: a name changed on one phone, notes added on
another.

An activity's name, notes, sport, effort and workout log travel inside the activity item itself
(plan-e2.md: separate details items are read but no phone writes them yet). The phones could not
merge: each kept only a fingerprint of the version it last synced, so it could not tell which
side changed what.

## Decision

1. **A base.** For each activity it has synced, each phone keeps, sealed in its own store, the
   base of a later merge: that version's details and a fingerprint of everything else (the
   "body": track, samples, laps). It is written in the same transaction as the item's sync record
   (`set_synced_with_base`) and removed with it. After a send, it is kept only if the bytes here
   are still the ones sent; otherwise the old base goes, so a merge never runs against a wrong
   one. It is data the phone already holds; nothing new leaves the phone.
2. **Merging instead of keeping local.** When a version of an activity comes down and this phone
   has edited its own since (the old "edited here, keep local"), and a base is kept, the version
   is downloaded, its signature and counter checked as for any download, and merged
   (`core/src/activity_merge.rs`):
   - the body comes from the side that changed it; if both changed it, there is no merge and the
     old rule stands;
   - the details merge field group by field group (name; notes; sport with its variant and own
     name; effort; workout log; each extra tag; `core/src/details_merge.rs`): unchanged here takes
     theirs, unchanged there keeps ours, the same change is that change, and different changes go
     to the later edit (its details stamp), on a tie the larger value, so every phone picks the
     same.
   The merged version is stored, the record takes the server's number and fingerprint, and the
   merged version goes up over it. The other phone, whose copy is untouched since it sent it,
   takes the merged one, so both agree.
3. **No base, no merge:** an activity last synced by an older app keeps the old rule. A deletion
   still beats an edit, as before.
4. **Same field changed on both phones:** the later edit wins, and the other is not kept. It is
   the one case left where an edit is replaced; showing such a clash would need new UI (mock-up
   first).
5. **"Later" is the activity's edit stamp,** not a time per field: every write on a phone (a
   trim included) stamps the whole activity, and a phone whose clock runs ahead wins a field both
   changed. The result is still the same on every phone and one of the two values is kept
   (review of 8641912, 3).
6. **When no merge runs** (both changed the body, a version does not read, or it is not signed),
   or the other version never comes down, this phone's version is kept whole and sent over the
   other one, exactly the old rule; it is set to go past the listed version before the download
   is tried (review of 8641912, 1, 2 and 4). So a download that fails once falls back to the old
   rule for that version (review of 78c539d).
7. Separate details items (`activity_info`, plan-e2.md build c) get the same treatment when
   phones start writing them; `details_merge.rs` is already the rule they will use.

## Consequences

- The common case (different fields) loses nothing; docs/sync.md and open question 53 updated.
- One extra sealed note per synced activity on each phone (a few hundred bytes).
- Older apps keep the old rule; mixed phones still converge, because a phone that did not merge
  sends its version over and the merging phone's next pull takes it as an untouched copy.
- Tests: the merge rules in the core (different fields, same field, ties, sport group, extra
  tags, body from the side that changed it, both bodies changed); the base kept and dropped with
  its record; two devices editing different fields and the same field end to end, converging
  with nothing left to send.
- Review: an independent review of the build (sync, guardrails 5.10).
