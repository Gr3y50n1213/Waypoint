# ADR 0034: automatic reports to NCMEC (2026-12-02)

## Status
Built behind a switch that is **off**, under the owner's standing delegation (2026-12-01,
"work autonomously") and inside ADR 0029 (no person reviews reported content). The trigger and the
legal posture are **open for the owner and a lawyer** (below). The wire format follows NCMEC's
public documentation and has **not** been checked against their schema (it needs a login) or their
test server; that is the first job after the operator is registered.

## Context
US providers that learn of apparent child sexual abuse material must report it to NCMEC's
CyberTipline (18 U.S.C. 2258A). ADR 0029 decided that the server sends the report itself, so that
nobody opens the material. Before this ADR the server hid and held reported items and kept a sealed
evidence copy (`moderation.rs`), but nothing sent a report. NCMEC publishes a web-service API
(https://report.cybertip.org/ispws/documentation): open a report (`/submit`), upload files
(`/upload`, `/fileinfo`), finish (`/finish`), or cancel (`/retract`).

## Decision
- **Off unless `WAYPOINT_NCMEC_URL` is set.** With some settings missing or weak, the server does
  not send and `doctor` says what is wrong. The login's password comes from a file
  (`WAYPOINT_NCMEC_PASSWORD_FILE`), never from the environment or a log. Addresses must be https
  (a loopback http address is allowed for tests only); redirects are not followed, so the login
  cannot be sent anywhere else.
- **Trigger: a hold confirmed by three independent members** (`confirm_if_agreed`), not the first
  qualifying report. One trusted member can hide and hold an item; it takes three who do not
  report together to make the server act as if it *knows*. This is the cautious reading of ADR
  0029's "a qualifying report". To report at the first report instead, move the one
  `cybertip_cases::enqueue` call to where the hold is set. **Lawyer:** which is right.
- **Cases** (`cybertip_cases`): one row per item (kind and id, state, tries, NCMEC's report number),
  no content, copied between a cluster's nodes like the holds they come from (so a node that takes
  over as primary knows what was already sent), worked only by a primary. States: queued, open
  (a report number is held, files being uploaded), finishing, sent, failed (rejected by NCMEC;
  needs the operator), skipped (nothing held, or a kind not built).
- **One report per case, whatever fails** (changed after an independent review on 2026-12-02). The
  state is written to the database *before* each step that cannot be undone: `open` as soon as
  NCMEC gives a report number (a crash then leaves a recorded open report, which the next try
  retracts), and `finishing` just before the finish is asked for. A case in `finishing` is only
  ever finished again, never opened anew, whatever fails (no answer, a refused login, an error);
  "already finished" counts as done. Only NCMEC answering that the report is gone (5001, 5101)
  starts a case over, after the usual wait. Any failure before the finish retracts the open
  report. Tries wait longer each time (a minute, doubling, at most six hours); a refused login
  waits an hour and shows as needing attention; the case is kept. `cybertip retry` makes waiting
  cases due at once but leaves a `finishing` case finishing.
- **What is sent:** the item as the server holds it (a public post's body and its media, wherever
  the body lists them, opened with the key that is in the public post; a locked item's encrypted
  bytes, labelled as such and not pretended to be readable; a profile's text and pictures count as
  readable only when the profile is public, because a private profile's text may be sealed by the
  phone while its epoch says 0), only media the post's own owner stored, the poster's account number and username while the account exists,
  the time, and the operator's contact. Every file is marked "not viewed by the provider". **Not
  sent:** IP addresses (none are kept), sign-in devices, passkey names, email, the reporters'
  identities. The operator's private process draft (step 5) lists more than this; adding any of it is
  a decision for the lawyer.
- **Limits.** At most 20 files, 64 MiB each and 128 MiB together per report (they are held in
  memory while the report is made); more are left out and the report says how many. Media is read
  one file at a time, with the database lock held only for each read.
- **Built for posts, comments and profiles.** Other kinds (club, event, route, message as revealed)
  are recorded as "skipped" and `doctor` shows them, so the gap is visible and not silent.
- **What the operator sees:** counts and fixed phrases in `doctor`, `stats` and
  `waypoint-server cybertip status`, and the moderation log (action and NCMEC's report number, never
  an item's content). Tested: no secret and no item text appears in any of them.

## Consequences
- The cases wait while sending is off. The evidence store is purged a year after a hold is
  confirmed, so **the operator must be registered within that year**, and `doctor` shows waiting
  cases in red until then. A case whose evidence has gone becomes "skipped: nothing is held".
- Left to build: cases from the website notice form; a push to the operator when a case fails (today:
  `doctor`, `stats`, the log); the UK National Crime Agency report; the kinds above; the optional
  NCMEC fields (annotations, victim details) that need a person's judgement or a lawyer's say.
- **First steps after registering:** ask NCMEC for test credentials; set `WAYPOINT_NCMEC_URL` to
  `https://exttest.cybertip.org/ispws`; `waypoint-server cybertip check`; send a test case; read
  NCMEC's answer for any schema complaint (a rejected case shows "NCMEC answered 4100"); then
  change the address to the production one (`https://report.cybertip.org/ispws`).

## Not verified
- NCMEC's schema and test server (above). Also whether NCMEC answers 5001 (not 5102) for a
  report that was finished and has since been processed: if it does, a lost finish answer followed
  by a long delay could produce a second report. The retry waits are minutes, far inside the hour
  after which an unfinished report is deleted, so this should not arise, but the test server will
  show it.

## Open points (for the owner and a lawyer)
- Whether an automatic report that nobody viewed, from three members' reports, meets 2258A, and the
  risk of reporting an innocent person when reports are false or coordinated (ADR 0029 lists the
  same).
- Whether the trigger should be earlier or later, and what a confirmed hold does to the account.
- Whether to send the extra account data listed in the process document.
