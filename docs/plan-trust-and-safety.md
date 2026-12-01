# Trust and safety plan (2026-11-11)

Automatic moderation of unwanted and explicit content (images, videos and text) that works
without people in the loop for almost every case, resists spam and abuse, keeps posts encrypted,
and spreads the work so no single machine carries it.

**When:** Stage 12 in `docs/work-order.md`, right after federation (stage 11) is built, tested and
verified across every part of the app (owner, 2026-11-11). The cross-server parts below are built
then; the single-server parts are built in the same stage, first.

**Already in place (before this stage):** reports on every kind of item, with what the reporter
saw attached (sealed items cannot be read by the server); 20 reports a day per person; the owner's
review page (hide, clear a profile, suspend); block and mute; everything private by default;
invite codes for new accounts; photos re-encoded on the phone; per-account storage limits; text
cleaning of names, bios and opened sealed text (security audit, 2026-11-11).

## 1. Principles
1. **Decisions on the server, inspection on the phones.** The server cannot see inside sealed
   posts and is a 2-core PC; phones already open what they show, so they do the looking and send
   a score, never the content.
2. **No content leaves the phone for moderation.** Only scores, report reasons the reporter chose
   to reveal, and (across servers) fingerprints of confirmed items.
3. **Every signal is weighted by trust**, and trust is earned and lost automatically.
4. **Act in steps, reversibly**: blur before hide, hide before strike, strike before suspend.
   Everything except the legal exception can be appealed, and appeals are automatic too.
5. **Transparent**: the poster sees why; the owner sees a log of every automatic action.

## 1a. Coverage: every place content can be put
Nothing anyone can see is left out. Each surface gets the checks marked; "phone" means the
on-device check (before posting, and when opened), "server" means the server can check it itself
because it is not sealed, "report" means it can be reported.

| Surface | Kind | Phone | Server | Report | Notes |
|---|---|---|---|---|---|
| Profile picture | image | yes, before upload and when shown | yes: plain JPEG already checked; fingerprint match; owner-tunable model check if hardware allows | yes | shown in Feed, search, comments, clubs: high reach, so a stricter threshold |
| Cover banner | image | yes | yes, as above | yes | same as the profile picture |
| Display name, bio | text | yes | yes (word list, cleaning already live) | yes | sealed bios of private profiles: phone only |
| Username | text | yes, at sign-up | yes, at sign-up: a word list for offensive handles | yes | ASCII only already; renaming not possible, so refused up front |
| Post photos, videos, map pictures | image, video | yes | fingerprints only (sealed) | yes | video re-encoded on the phone |
| Post words, notes | text | yes | no (sealed) | yes | |
| Comments | text | yes | no (sealed) | yes | |
| Messages and group chats | text, image | yes, shown blurred to the receiver | no (sealed) | yes | private: the phone never flags a message on its own; only the receiver's report sends anything |
| Club name, description, picture | text, image | yes | yes for public clubs; phone only for locked clubs | yes | |
| Event title, place, details | text | yes | public events yes; sealed ones no | yes | |
| Challenge title | text | yes | yes when public | yes | |
| Route and segment names (shared publicly) | text | yes | yes | yes | |
| Live share names | text | yes | no (sealed) | yes | |
| Share pictures sent out of the app | image | made by the app from your own data | n/a | n/a | nothing from other people goes in |
| Anything added later | any | must be added to this table before release | | | rule for every new feature |

**Rule for new features:** any new place where people can put text, pictures, videos or files must
add a row here and get its checks before it ships (added to the release checklist).

## 2. Signals
| Signal | From | Weight |
|---|---|---|
| Report | a person | the reporter's trust (section 3) |
| On-device model score (image, video frames, text) | the phone of someone who opened it, or of the reporter | capped; counted only from accounts above a trust floor, since a modified app can fake it |
| Unprompted high-confidence flag | a phone that opened the item (score above a high bar) | as above, lower cap than a report |
| Blocks of the same account | many people | grows with distinct blockers in a window |
| Account patterns | server | new account posting to Anyone in bursts; near-duplicate posts; many follows then unfollows |
| Poster's history | server | standing strikes |
| Fingerprint match | known-bad list (local, then shared across servers) | decisive for confirmed items |

### On-device model
- One small image model (a few MB, TFLite) for explicit content; video is checked by sampling
  about one frame per second (clips are at most 60 s); a word list plus a small classifier for
  text.
- Runs when an item is opened (results cached by item id), before posting (the poster is warned
  and may cancel), and when reporting (the score is attached).
- Never blocks the phone: background isolate, at most one item at a time, skipped on low battery.
- The model version is part of the score so old versions can be weighed down.

### Video re-encoding (built in this stage)
Every posted video is rebuilt on the phone (like photos already are), so no crafted file or hidden
data passes through. Today videos are checked as real videos, cut to 60 s and stripped of
metadata, but not re-encoded.

## 3. Trust
- **Reporter trust** starts low for new accounts, grows with account age in good standing and with
  reports that were upheld, and drops when a reported item is restored on appeal.
- **Account standing**: strikes (section 4) fade after months without new ones.
- **Server trust** (after federation): each server's verdicts are weighted by how often they
  agreed with others; a server that keeps sending wrong verdicts is weighed down, then ignored.

## 4. Actions (automatic, by score)
| Score | Action |
|---|---|
| Low | nothing |
| Medium | blurred for everyone ("Sensitive, tap to show"; a setting to never show); out of public lists, search and Explore |
| High | hidden for everyone; the poster is told why and can appeal; a strike |
| Repeat strikes | posting limited to followers, then posting slowed, then a temporary suspension, then suspension |

Thresholds live in server settings so the owner can tune them; defaults are written into the ADR.

## 5. Abuse resistance
- **Pile-ons count once**: reports within minutes from new accounts, one invite chain, or one
  connection are merged into one signal.
- Reports from someone the poster blocked, or repeated reports of one person by the same reporter,
  count for less.
- False reporters lose trust automatically when an item is restored.
- Existing limits stay: 20 reports a day, invite codes, rate limits.

## 6. Appeals (automatic)
- An appeal triggers a second look with stricter rules: only reports above a higher trust bar, the
  model score, and the poster's standing.
- Clear results resolve themselves (restore, or keep hidden). Only a genuine split reaches the
  owner's review page.
- A restored item clears the strike and lowers the trust of those who reported it.

## 7. The legal exception: child sexual abuse material
Cannot be fully automated. A suspected case is hidden immediately, kept as evidence (not deleted),
and the owner is alerted at once; the law requires reporting it to the authorities (in the US,
NCMEC). The design note states the steps for the owner; nothing is shown to anyone else.

## 8. Across servers (after federation is verified)
- Servers share **verdicts** ("account suspended for explicit content"), **fingerprints** of
  confirmed items (perceptual hashes of images and video frames, so a known file is caught at once
  anywhere without anyone seeing it), and the **standing** of accounts that act across servers.
- Never shared: content, report text, or who reported.
- Each server scores only its own users' content, so the work divides with the network.
- Shared signals are weighted by server trust (section 3); a server may opt out of any list.

## 9. Owner tools and transparency
- The review page gains a log of automatic actions with filters, the tuning settings, and the
  appeal splits queue.
- An alert (push to the owner's phone) for the legal exception and for appeal splits only.
- The poster's notice says which rule applied and how to appeal.
- Community rules shown and accepted at sign-up (Google Play requires this for apps where people
  post; reports and blocking are already in place).

## 10. Order of work inside stage 12
1. ADR (thresholds, weights, privacy, legal exception) and the community rules text.
2. Server: trust and standing tables, signal intake, scoring, actions, strikes, appeals, log.
3. Phone: on-device model (image, video frames, text), scores on open, before posting and with
   reports; blur and "tap to show"; appeal screen; notices.
4. Video re-encoding on the phone.
5. Abuse resistance (pile-on merging, reporter trust updates).
6. Federation: verdict, fingerprint and standing exchange with server trust.
7. Tests: unit tests for scoring and pile-on merging; end-to-end tests for each action and appeal;
   a red-team pass (spam reports, brigading, a modified app sending fake scores); device checks.
8. Owner review of thresholds on real data, then switch on.

## 11. Limits, said plainly
No system catches everything: expect some false blurs and some misses. The automatic appeal and
fading strikes keep it fair; the log lets the owner spot-check without reading every report.
