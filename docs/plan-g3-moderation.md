# Plan: moderation that runs itself (Phase G item 3, ADR 0028), 2026-11-16

Server first; it is built **off** (`WAYPOINT_MODERATION=off`) so nothing changes for anyone until
the owner turns it on. App screens wait for the mock-ups to be approved (canvas
`YaciZrqvRwvMnbKXQuu8gJ`: sign-up age and rules, rules, a sensitive post, a hidden post and its
appeal, the child-safety report reason).

## Server
1. **Reason codes.** Reports gain a `code` beside the free text: `spam`, `harassment`,
   `danger`, `private`, `sexual`, `child`, `other`. Old apps send none: `other`.
2. **Tables** (layout +1): `mod_items` (kind, id, owner, score, state none/blurred/hidden,
   child_hold, updated); `strikes` (account, item, given_ms, cleared); `reporter_stats` (account,
   upheld, overturned); `appeals` (kind, id, account, made_ms, outcome); `mod_log` (time, kind, id,
   action, why). Report rows keep the weight they were counted at.
3. **Scoring** on each report (`moderation.rs`): the reporter's weight (age, standing, record,
   blocked by the poster, one count per person per 30 days), pile-ons merged (new accounts within
   10 minutes; one invite chain via `invites.used_by` and who made the code), the sum compared with
   `WAYPOINT_BLUR_AT` (1.5) and `WAYPOINT_HIDE_AT` (3.0). Hide uses the existing signed verdicts
   (`safety::set_hidden`). Blur is a new flag the feed and lists read.
4. **Strikes and standing**: given on hide, fade after 90 days; the limits per count go through
   the same place as `young.rs` (followers-only, one post a day, suspension).
5. **Appeals**: `POST /v1/appeals/{kind}/{id}` by the item's owner, once, within 30 days; the
   second look with weight 0.8 or more; restore, keep, or a split for the owner's page.
6. **Child safety**: a `child` report from weight 0.5 or more hides at once, sets `child_hold`
   (nothing deletes the item, its media or the report until the owner releases it), no strike
   yet, and an alert to the owner (push and the review page).
7. **The poster is told**: a notification of kind `moderation` naming the rule; `GET
   /v1/me/standing` lists active strikes, their end dates, and items that can be appealed.
8. **Owner's review page**: the action log with filters, the splits queue, the thresholds shown.
9. **Tests**: weights, pile-on merging, each threshold, fading, appeals both ways, child hold,
   a spam-report attack from fifty new accounts, a modified app sending fake codes.

## App (after approval)
Sign-up: year of birth checked on the phone only (13, or 16 by the phone's region where the law
asks), rules agreed; report reason "A child's safety"; blur with "Tap to show" and the Settings
choice; the hidden-post notice and appeal; standing in Account.

## Built in the app (2026-11-16, mock-ups approved by the owner)
- Sign-up: year of birth, checked on the phone only (community_rules.dart: 13, or the age the
  phone region's law sets, 14 to 16; only the year is asked, so a birthday later this year is
  assumed not to have come); the community rules and privacy policy agreed to. A refusal holds
  while the page is open.
- Community rules page (also in Settings, Privacy).
- Report reasons carry codes; "A child's safety" is new. Its note says the owner looks first
  (not "hidden at once" as in the mock-up), since the phone cannot tell whether moderation is on.
- Sensitive posts blurred in the Feed with "Tap to show" (the whole card, so words are covered
  too), or left out (Settings, Privacy, "Posts marked sensitive"). The mock-up's line about
  public lists, search and Explore was left out: nothing lists posts that way yet.
- "Your post was hidden" from the notification: the warning, what it means, the second look and
  delete. It names "the community rules", not the one rule, as the server does not say which.

## Not in this step
The on-device image and text model (its own design for the owner first), sharing verdicts across
the collective (D3 live), the legal texts (owner and a lawyer).
