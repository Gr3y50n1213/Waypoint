# ADR 0028: reports weighted by trust, blur and hide, fading strikes, automatic appeals (2026-11-16)

Status: proposed. Built off by default (`WAYPOINT_MODERATION=off`) and switched on only after the
owner has looked at the thresholds on real reports (`plan-trust-and-safety.md` section 10, step
8). Screens: mock-ups first, for the owner's approval, before any app work. Plan:
`docs/plan-trust-and-safety.md`; launch plan Phase G item 3.

## Context
- Today a report goes to the owner's review page and nothing happens until the owner acts. For an
  open community that is too slow, and one person cannot read every report.
- The server cannot read sealed items (followers-only posts, comments on them, messages). Only
  what a reporter chooses to reveal can be judged, and only public items can be blurred for
  everyone by the server.
- The server keeps no client addresses (`what-the-server-sees.md`), so "reports from one
  connection" cannot be merged. Invite chains and account age can.
- Existing pieces: reports (20 a day each), hidden items with signed verdicts, suspended
  accounts, the owner's review page, invite codes, new-account limits (`young.rs`).

## Decision
1. **A report is a signal, weighted by the reporter's trust.** Weight runs from 0.05 to 2.0:
   - starts at 0.2 for an account under 7 days old and grows linearly to 1.0 at 90 days, if the
     account has no active strike;
   - each report of theirs that was upheld multiplies it by 1.25 (up to 2.0); each one overturned
     on appeal halves it (down to 0.05);
   - a report from someone the poster blocked counts half;
   - one reporter's reports of the same person count once in 30 days, at their highest weight.
2. **Pile-ons count once.** Reports on one item within 10 minutes from accounts under 7 days old,
   or from accounts that joined through the same invite chain, merge into one signal with the
   highest weight among them.
3. **Score and action, per item.** The score is the sum of its signals (later also the phone's
   on-device model score, which is advisory and capped at 1.0 so a modified app cannot hide
   anything alone).
   - Below 1.5: nothing.
   - 1.5 or more: **blurred** for everyone ("Sensitive. Tap to show"; a setting to never show),
     and out of public lists, search and Explore.
   - 3.0 or more: **hidden** for everyone, the poster is told which rule and can appeal, and the
     poster gets a **strike**.
   Thresholds are server settings (`WAYPOINT_BLUR_AT`, `WAYPOINT_HIDE_AT`).
4. **Strikes fade.** Each strike stops counting 90 days after it was given. Active strikes:
   1, a notice; 2, posting to followers only for 7 days; 3, one post a day for 14 days; 4,
   suspended for 30 days; 5, suspended until the owner looks. A strike cleared on appeal is gone.
5. **Appeals are automatic.** One appeal per item, within 30 days. The second look counts only
   signals from reporters with weight 0.8 or more. Under 1.5: restored, the strike cleared, and
   each reporter's weight halved. 3.0 or more: kept hidden. In between: a split, which goes to the
   owner's review page with a push to the owner's phone.
6. **Child safety is never left to scores.** A report with reason "child safety" from an account
   in good standing (weight 0.5 or more) hides the item at once, keeps it as evidence (never
   deleted by anyone but the owner), gives no strike until the owner confirms, and alerts the
   owner at once. The owner's steps, including the report to NCMEC in the US, are written in
   `docs/legal/child-safety-process.md` (to write with the legal items).
7. **What is kept.** Per report: item, reason, time, reporter, weight at the time; per item: score
   and state; per account: strikes with their times and the reporter weight. Nothing about
   addresses or devices. Report text stays on the node that took it and is never shared across
   the collective (verdicts and standing are, later, per `plan-trust-and-safety.md` section 8).
8. **Every automatic action is logged** for the owner's review page, with filters, so the owner
   can spot-check without reading every report. A yearly transparency report counts them.

## As built (2026-11-16, branch g3-moderation)
- Scores act on posts and comments only; every other kind waits for the owner as before.
- "One invite chain" cannot be told yet: invite codes are made by the owner only, so the pile-on
  rule merges new accounts reporting within ten minutes. It gains invite chains if members ever
  make codes.
- A post put back on appeal is scored again from reports made after it, and cannot be appealed
  a second time. The reports it overturned stop counting.
- A child-safety hold stays until the owner releases it; an appeal of one always waits for the
  owner. Neither the poster nor anyone else can delete a held post or comment. A hold needs a
  reporter of weight 0.5 or more who has been a member for 30 days.
- After an independent review (2026-11-16): reports from new accounts together add at most 1.0
  to an item (one pile-on chain or many), so they can never blur or hide alone at the usual
  thresholds; credit for an upheld report goes only to counted reports, never the poster's own
  and never for a new poster's item, so a ring cannot farm trust on throwaways; a report of an
  item the reporter cannot see is kept for the owner but never counted; an appeal with no
  long-standing reporter at all waits for the owner instead of restoring (in a young community
  that would overturn honest new reporters); the appeal is one transaction; the owner's own
  suspensions are logged and never lifted by fading strikes; posting limits apply to new posts
  and to making a post public, never to editing one as it is.
- Four strikes suspend until one fades (so up to 90 days), not a fixed 30 days.
- Child-safety holds, changed after the safety review of 2026-11-17 (C1), since ADR 0029 leaves
  nobody to release one: one qualifying report (a member for 30 days, weight 0.5 or more, no
  active strike; the "two upheld reports" condition was dropped) hides and holds the item for
  30 days only, with no strike, no notice to the poster and nothing sent anywhere. The hold
  lapses by itself (the server's hourly upkeep) unless three independent qualifying members
  reported it within those 30 days (accounts not made within a week of each other; invite chains
  cannot be told yet), in which case it stays held, still with no strike and nothing sent. A
  lapsed hold counts nothing against the poster: the item stays hidden, and the poster may delete
  it or appeal, decided by the second look alone (kept only if long-standing members' reports
  reach the hide score). One reporter starts at most two holds in 30 days (a third waits for a
  second reporter), never on their own post or twice on one item, and loses the fast path for
  180 days after two of their holds lapse. An appeal during a hold waits and is not used up. Open
  for the owner: what follows a hold that stays (since 2026-12-02 a confirmed hold is reported to
  NCMEC by the server when the operator is registered, ADR 0034), and a notice to the
  poster when a hold lapses (the "Your post was hidden" page speaks of a warning and offers no
  appeal without a strike).
- Open, for the owner: deleting an account deletes its held items too (a legal hold may need to
  outlive the account); the owner is not yet pushed for holds and appeal splits (they show on the
  moderation log in the database, which the review page does not show yet); a suspended account cannot sign in to appeal.

## As built (2026-11-17, branch moderation-rules)
Safety review of 2026-11-17 (H5, H6, M6, M7, L1, L2), decisions delegated by the owner. With ADR
0029 nothing waits for a person any more; where the notes above say "waits for the owner", this
replaces them.
- On by default: `WAYPOINT_MODERATION=off` turns it off.
- Ring limits: a hide needs at least 3 different reporters as well as the hide score; each
  reporter counts at most 1.0 toward a hide and the appeal's second look (more trust only
  speeds up a blur); two reporters who reported the same items together 3 or more times in 90
  days count as one, for the hide quorum and for keeping a child-safety hold (whose independence
  test also keeps the same-week rule). Credit for an upheld report only when the poster had been
  a member for 30 days at the time of the report, and never between co-reporters.
- Every kind leads somewhere: routes, segments, efforts and challenges like posts; a profile
  has its photos, cover and bio cleared with a strike; a club or event is hidden with no strike;
  a message report stops the reporter and sender messaging each other (the reporter can lift
  it), and 3 or more independent members' message reports about one sender in 30 days give one
  strike, appealable as a case. The owner is told which rule (the reason code most reported).
- Appeals: kept only with the hide score from three different long-standing reporters;
  otherwise restored (blurred on a split), reporters overturned only when long-standing members
  reported and found too little. Five strikes suspend like four, until fewer than four count.
- A suspended account signs in to an appeal-only session (docs/api/suspended-session.md).
- A lapsed hold leaves the item hidden and tells the poster it was hidden after a report, under
  the child-safety rule, with no strike and no record against them.
- Every moderation notice, strike and hidden item carries `rule` (the code that decided it) and
  `decided` (`reports`, `hold`, `appeal`); reporters learn the outcome (`report_upheld`,
  `report_no_action`), naming nobody (EU DSA articles 16(5) and 17; mock-up 5).
- Report privacy: no report text is kept; reports settle (item put back, appeal decided, 30
  days after a hide with no appeal, or 90 days with nothing done) and then keep no reporter and
  nothing revealed; reports, hold starters, reporting pairs and message stops stay on the node
  that took them; the owner's page shows counts and actions only.
- Blurs, hides and their notices happen at a random moment within the hour after the deciding
  report; holds act at once.
- Still open: what follows a hold that stays (the NCMEC report is built, ADR 0034; hash matching,
  the checked reveal and invite chains for independence are not); the evidence store is built.

## Consequences
- Brigading by new accounts or one invite chain is blunted; long-standing members carry weight.
- Some false blurs will happen; blur is mild, hide needs more, and appeals clear mistakes.
- Followers-only and sealed items can be reported (with what the reporter reveals) and hidden
  for the reporter, but only the poster's own followers ever see them, so the server's actions
  there are limited to strikes and hiding.
- Thresholds and weights are guesses until real reports exist; the owner tunes them before the
  system is switched on.
