# D4.4: follows the server cannot see (design for the owner's decision, 2026-11-13)

Part of `docs/plan-d4.md`. Today the server keeps a `follows` table (who follows whom, accepted or
asked) and addresses follower keys to each follower's account (`group_keys.member_id`). About 20
queries in 11 server files use it: the Feed, who may read a followers-only post, follow requests,
the followers and following lists, live share viewers, chat requests, push and profile counts.
The approved design (section 7) says the server should keep none of it.

## How it would work
1. **Asking to follow.** Your phone sends the request **sealed to the other person's identity
   keys** and **without your sign-in** (the server sees only that someone asked them something,
   and from which network address). Inside: who you are, signed, and a new random **mailbox ID**.
2. **Approving.** Their phone opens it, and if they approve (or their profile is public), seals
   their follower key to you and leaves it under that mailbox ID. Your phone collects it from the
   mailbox, again without your sign-in.
3. **Reading their followers-only posts.** From each follower key comes a **feed token**
   (`HKDF(key, "feed token")`); the owner's phone publishes only its hash. Your phone shows the
   token to fetch their posts, without your sign-in, so the fetch says nothing about who you are.
   Public posts need no token.
4. **Lists and counts.** Who you follow and who follows you live on your phones (in the sealed
   backup). A profile's counts are the owner's own, signed by them.
5. **Removing a follower** is a new follower key, as today, just not left in their mailbox.
6. **Chat requests** from people you follow are accepted by your phone, since the server no longer
   knows who follows whom.
7. **Moving over.** Each phone copies its lists from the server once; each owner's phone gives
   every current follower a mailbox ID through the last account-addressed key; then the server's
   table is emptied.

## What people would notice (the decisions)
- **Following a public profile is no longer instant.** It completes when that person's phone next
  opens the app (it has to hand out the key). Option: public profiles post publicly and need no
  key, so following them is instant for public posts and only their followers-only posts wait.
- **The Feed loads person by person** (one small request each, so the requests cannot be put
  together into your follow list). With many follows, a refresh takes longer; the app would fetch
  in the background and keep what it has.
- **Approvals need the owner's phone**, not the server.
- **Honest limit:** the server still sees network addresses and timing. Requests without sign-in
  stop it tying a feed read to an account, but someone watching the server and your connection
  together could still guess; a VPN or Tor answers that, as the privacy page already says.

## Size
Two to three weeks: core (requests, mailboxes, tokens), server (anonymous endpoints with their own
limits, the move-over, about 20 queries rewritten), app (lists on the phone, the Feed fetching,
approvals on the phone, chat requests), and tests on two phones. It changes how follows feel, so
the screens it touches (follow button states, requests, the Feed's loading) get mock-ups first.

## Recommendation
Build it, with the public-profile option above (public posts stay instant), before outside
testers join. It is the largest privacy gain left: today a broken-into server would hand over the
whole follow graph.

## Decided (2026-11-13, the owner put me in charge: "it has to meet the goals and be practical and easy for users")
Build it, with these choices so nothing gets harder for people:
- **No screen changes.** The follow button, requests and lists look and work as now; only where
  the data lives changes.
- **Public profiles:** their public posts need no key, so following one shows them at once. Their
  followers-only posts and the approval follow when their phone next checks in, which it already
  does in the background.
- **Feed tokens from the newest key.** `token(owner, epoch e) = HKDF(follower key of the newest
  epoch, "waypoint feed token v1" || e)`. On every new epoch the owner's phone publishes the
  hashes of the tokens for all its epochs again, so a removed follower, who lacks the newest key,
  can no longer fetch even old posts, as today.
- **Moving over without anyone redoing anything.** A phone with the new app reads its old lists
  once, then asks again everyone it follows, with a new mailbox ID; their phones approve those at
  once because the old list says they were followers. The server's table goes in the release
  after every app has moved.
- **Chats:** you can start one with someone who approved you as a follower: your phone shows their
  current feed token, which proves it without the server learning anything more. (Today either
  side following was enough; this is a little narrower.)
- **Live share** viewers are chosen by the owner's phone, which knows the follows; the server
  checks only that a viewer is on the owner's list (sealing that list is D4.5).
- **The lists themselves** live in the phone's encrypted database and travel in the sealed backup
  as one item that merges entry by entry (added and removed, each with its time), so two phones
  never undo each other's follows.
- **Limits on the parts without sign-in:** requests per network address and per recipient a day,
  sizes capped, and the recipient's phone drops anything whose signature does not check.

### Packages
| # | What |
|---|---|
| D4.4a | **Built 2026-11-13.** Core: the sealed request, answer and unfollow notes (signed by the sender's identity, sealed to the recipient's), mailbox IDs, feed tokens, the mergeable follow list. |
| D4.4b | **Built 2026-11-13** (chats as requests, owner-signed counts and live viewers by the owner's list go with D4.4c, since each needs the app). Server: the inbox (sending without sign-in), mailboxes, published token hashes, reading posts by token without sign-in, owner-signed counts, chats by token, live viewers by the owner's list. The old follow endpoints stay for the move-over. |
| D4.4c | **Built 2026-11-13** (lists on the phone and in the backup, asking and approving, the Feed by token, chat requests, live viewers, counts, and the move-over: once per account, the old lists come to the phone and every follower is handed a mailbox ID). App: the lists on the phone, asking and approving through the inbox, collecting keys from mailboxes, the Feed by person with tokens, the move-over. |
| D4.4d | **Left, for a release after every app has the new version (a set upgrade date):** the server's follow table, its old endpoints and the old account-addressed follower keys go. Until then they stay read-only for the move-over. After every app has moved: the server's follow table and old endpoints go. |

## After an independent review (2026-11-13): changes to the decided plan
An independent review found real gaps; each was checked against the code and taken in. These
replace the matching points above.
1. **Approvals and key hand-outs happen when the owner opens the app.** The background checker
   (`NewsWorker.kt`) is plain HTTP and never opens the account's keys, so "in the background" was
   wrong. The server can still wake the owner with a notice that says only "a new follow request"
   (it knows the inbox has something, not from whom). The privacy page says plainly that a
   request completes when the other person next opens Waypoint; public posts still show at once.
   A background worker that opens the keys is possible later (the master key is not tied to the
   screen lock) and is noted, not built now.
2. **Chats: every chat starts as a request,** as `collective-d0-tables.md` already chose. Your
   phone checks its own lists before starting one (so the "either of you follows the other" rule
   and its message stay as today), and the recipient's phone accepts it only if its lists agree.
   No token is shown, so the server learns nothing new. (Showing a feed token to start a chat would
   have told the server the follow.)
3. **Cheering or commenting on a followers-only post tells the server you can read that person's
   posts,** since the token goes with a signed-in request. Unavoidable without anonymous reactions;
   the privacy page says so.
4. **Reads without sign-in are kept apart from signed-in ones:** their own HTTP client with no
   kept-alive connection, a random delay after the signed-in sync, and a few decoy reads. The
   privacy page states the remaining limit (network address and timing; a VPN or Tor answers it).
5. **Moving over** uses step 7 above: the owner's new phone gives each current follower a mailbox
   ID, sealed to them through the old account-addressed path, once. No re-requests, no inbox
   flood, no approving from the old list. The old table stays read-only until a set upgrade date,
   then goes.
6. **The inbox:** a large cap per recipient and a small one per network address; each request
   carries a signed time and its mailbox ID, and phones drop old or repeated ones, so neither a
   flood nor a replayed request does harm. The recipient's phone drops requests from people it
   has blocked.
7. **One feed token per owner,** `HKDF(newest follower key, "waypoint feed token v1")` (per-epoch
   tokens added nothing, since all came from the newest key). The owner signs its hash; it travels
   in a header, never the address; compared in constant time.
8. **Never losing the graph:** the follow list's backup is automatic and restored before the social
   screens show; the server can list the mailboxes in an owner's scope that lack the newest key, as
   it does today for followers, so a second phone of the owner fills the gaps.
9. **Also:** profiles shown in the lists are cached, and public profiles can be read without
   sign-in; personal events from people you follow, the data export and the server's counts stop
   reading the follow table; equal times in the merged list break ties the same way everywhere.

## After the code review (2026-11-13)

An independent review of the built code (Opus, read only) found these; all are fixed, with tests:

- **Blocking** now takes the person off the list both ways, off every live share, and starts a
  new follower key they never get, so their feed token stops working.
- **A mailbox note** counts only from someone you already follow who has no mailbox yet (the
  move-over). Before, anyone could make you "follow" them and get their chats auto-accepted.
- **Live shares**: removing a follower, unfollowing, blocking, or an unfollow note takes the person
  off every share of yours at once (`DELETE /v1/live/viewers/{username}`). The phone also shows
  only shares from people it follows both ways.
- **Times**: a note's date is never taken as later than now, and your own changes are always
  dated after the last one held, so clock skew cannot make approving or removing do nothing.
- **Public posts** of someone you follow are read without sign-in even before their key arrives.
- **Feed**: people are read together, each after a short random start, not one after another;
  keys are collected once a run, and only one owner's mailbox when one post needs it.
- **Move-over** is marked done only when all three old lists loaded and everyone was found;
  followers still without a mailbox get one on a later refresh. Notes are kept for a year, not
  two weeks. A note that failed for want of a connection stays in the inbox.
- **Lookups**: someone's keys and public profile are read without sign-in, so going through your
  lists does not tell the server who is on them. The old signed-in key path is skipped for anyone
  followed the new way.
- **Chats**: a request is accepted on its own only when the one who started it is someone you
  know; requests are limited per address. Until the move-over has run, the server's old list
  decides as before.
- **Serving keys** empties only the mailboxes of people this phone removed; a mailbox another of
  your phones made is left alone.
- **Inbox limits**: 120 notes per address an hour (room for a move-over), and 300 per recipient
  an hour counted apart from what is kept.

Left for later (written down, not urgent): two phones on one account can each run the move-over
(duplicate mailbox IDs, harmless); mailbox rows grow by one per key per follower; the Feed reads the
40 newest follows; Dart's TLS session cache may link a no-sign-in connection to a signed-in one.

### A second check of those fixes (2026-11-14)

A second independent review (Opus, read only) of the fix commit found four more; fixed, with tests:

- **Chat requests** are decided by who brought you in (`invited_by`, kept by the server for each
  member: the one who started the chat, or the admin who added you), not by the member order,
  which the server does not guarantee. Adding people as requests is limited like starting chats.
- **A junk note cannot jam the inbox**: a note whose sender name is not a real username is
  dropped when opened, and only a passing failure (too many requests, the server down) keeps a
  note waiting; anything else drops it.
- **Blocked people stay blocked**: the phone reads your own block list before the inbox and drops
  any note from someone on it, so a blocked person cannot follow you again.
- **Keys and photos of other people** are looked up without sign-in everywhere (Feed, lists,
  chats), and kept for the run. A public profile's photo is read without sign-in; a private one's
  is not served to anyone else, as before.

Also: the move-over is done once the three old lists loaded (people with no keys yet keep
following the old way); handing out mailboxes skips anyone who cannot be looked up; list rows
load together and a failed lookup is not kept; one item refused by the server is skipped only for
a per-item reason, so a missing key setup still stops the backup visibly.

Known and accepted: a blocked person can still read your public posts, profile and photo by not
signing in, as anyone can; IPv6 addresses are limited one by one, not per network.
