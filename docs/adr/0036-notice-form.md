# ADR 0036: a notice form for people who are not in the app

- Status: proposed. Nothing here is built. Reviewed once by an agent that tried to break it
  (2026-12-03); its points are worked in below.
- Date: 2026-12-03

## Context
- The terms, privacy policy and report page promise a form for anyone, member or not, to report
  illegal content, intimate images shared without consent, copyright infringement and child sexual
  abuse material (`site/src/report.md`; compliance review 3.1: US TAKE IT DOWN Act, DMCA 512, EU
  DSA 16 and 17, UK Online Safety Act). The website cannot go online until it exists.
- No person reads notices or reported content (ADR 0029). What arrives is acted on by rules.
- Every server has its own owner, so every server needs its own form. The project website is
  static pages with no scripts.
- The server keeps no internet addresses.

**The main danger.** A system that removes things when a stranger fills in a form, with nobody
looking, is a tool for silencing people. Assume the sender may be lying, make each lie cost
something, keep every action reversible where the law lets us, and put a ceiling on the damage
without letting someone use up the ceiling to shut out a real victim.

## Decision (proposed)

### Where it lives
- Served by the server itself: `GET /notice` (a plain HTML form, no scripts, no cookies, nothing
  loaded from elsewhere) and `POST /notice`. The website's report page links to its server's form.
- Off unless `WAYPOINT_NOTICES=on` **and** email sending is set up (`WAYPOINT_SMTP_URL`,
  `WAYPOINT_MAIL_FROM`). `doctor` says when the form is on without email, and counts mails that
  failed to send. A failed mail is tried again, and the page says what to do if none arrives.

### Nothing acts before the email address is confirmed
- A sent form is stored as waiting. The server emails a link holding a random 256-bit token (only
  its hash is kept), used once, good for 24 hours. Waiting notices are deleted after 24 hours.
- Opening the link shows the notice back to the sender. **The signature and the statements are
  asked here**, on this page, and only the button (a `POST`) confirms. Mail scanners open links, so
  a `GET` never acts; and someone whose address was typed by another person never signs by accident.
- The mail has a neutral subject and **no text the sender typed**, not even the kind of notice. It
  says how to ignore it and holds a "never write to me again" link (the address is kept only as a
  hash on a list).
- At most one unconfirmed mail a day to one address; limits per network address in memory like the
  other address limits; a daily ceiling on mails. **Intimate-image and child-safety notices have
  their own mail budget**, which the other kinds cannot use up.
- The pages send `Referrer-Policy: no-referrer`; a front proxy must not log paths (the rented
  server kit does not).

### Saying which item is meant
- The system can only act on an exact item. The app gains "Copy reference" on everything that can
  be reported (kind and id); a username alone identifies only that profile.
- The reference field keeps only a recognised kind and id. Everything else is thrown away, and
  anything after `#` is dropped before the text is looked at or stored: share links carry their key
  there, and a key must never reach the database or a log.
- **One identical answer** whether the item does not exist, is deleted, is locked, is already
  hidden or was just acted on, so the form tells a stranger nothing about a member's items. Only
  the shape of the form (a field missing) is answered "incomplete". [LAWYER: what DSA 17 requires
  the sender to be told.]
- What cannot be acted on: **messages** cannot be hidden at all (they are locked; the in-app
  report is the way). Locked items can be hidden but never matched or opened.

### What each kind does once confirmed and complete
| Kind | Needs | The system does | Poster | Undone by |
|---|---|---|---|---|
| Intimate image | name, signature, reference to **an item with a photo or video**, good-faith statement | hides at once, reversibly; keeps a sealed copy; marks identical public photos (ADR 0030) | told the rule and that a notice did it | nothing automatic |
| Copyright | name, postal address, phone, email, work, reference, both statements, signature | hides at once; keeps a sealed copy | told, and told plainly that a counter-notice gives their name, address and phone to the sender | only a counter-notice, after 10 to 14 working days, unless the sender says they went to court |
| Other illegal content | reference, why, name, email, good-faith statement | adds at most 1.0 to the item's score, however many notices; never one of the three reporters a hide needs; never counted at an appeal | told only if something is done | the app's appeal |
| Child sexual abuse material | reference (name optional) | a **real child-safety hold** (ADR 0028): hidden, copied as evidence, the poster cannot delete it, members' reports keep counting toward the three; the web notice is never one of them; no strike | told nothing | lapses after 30 days unless three members report |
| Complaint | a choice from a list | counted for the yearly report; about one's own content: how to appeal in the app | n/a | n/a |

Rules that follow from the code as it is today:
- A notice hide is logged as its own action (`notice_hidden`, decided = `notice`), and **the in-app
  appeal refuses it**, also when reports had hidden the item before. Without this the existing
  appeal would put it straight back.
- Web signals are stored apart from `reports` (which are tied to accounts), so they can never make
  a quorum, give a strike or move anyone's standing.
- A profile's photos are **not** cleared by a notice the way reports clear them today (that cannot
  be undone, open question 63): they are hidden and kept.
- No web notice gives a strike. Repeat copyright infringement is the one way web notices can
  close an account, in two steps: three uncountered notices from different senders about different
  items within 12 months stop public posting for 90 days; only if three more arrive **after** those
  90 days, within 12 months, is the account closed (the person can still export and delete). So
  one burst of false notices cannot close an account, and the person is warned first.
- A child-safety notice **without** an email address is accepted and counted, and hides nothing;
  the page says so, and points to the police, NCMEC and the Internet Watch Foundation.
- Kept text from the sender: only a copyright notice's description of the work (at most 200
  characters, shown to the poster as quoted plain text, links removed). No uploads.
- Sender and poster the same person: nothing special; the rules apply.

### Ceilings
Counted from the stored notices, so a restart does not reset them (each server counts its own).
- One sender (hash of the confirmed address): 3 acting notices a day; 20 for intimate images (a
  victim may have many).
- One poster: at most 3 items hidden by copyright notices in a day; intimate-image notices act for
  at most 3 different senders against one poster in 30 days (many items from one victim, but not a
  crowd); one child-safety hold started from the web in 30 days.
- Whole server: a daily ceiling on web hides, **with intimate-image and child-safety budgets of
  their own** that other kinds cannot use up. Past a ceiling, notices wait and `doctor` says so.
  The owner can switch the form to "accept, act on nothing" without opening any content.
  [LAWYER: what happens to the 48-hour duty when a ceiling holds a notice, and when its clock
  starts.]
- A sender whose copyright notice was countered and not taken to court gets no automatic action for
  180 days.

### What is stored, and for how long
- Per notice: kind, item reference, the poster's account id, times, state, the ticked statements,
  the sender's email and, where the law requires them, name, signature, postal address and phone.
- This is a letter to the operator, so it cannot be end-to-end encrypted: a stated exception to
  the rule that personal data reaches the server only encrypted or anonymous, and the privacy
  policy must list it. Never in logs, never on the owner's page (counts only).
- The notice tables go in the cluster's node-local list, or they would be copied to every server.
- Notices do not hang off `mod_items` (its rows vanish with the account). An account deleted while
  a notice is open closes the notice; the sender's details still age out as below.
- Deleted by age, also when the server opens: waiting after 24 hours; closed "other" and complaint
  notices after 6 months; intimate-image and copyright notices after 3 years. [LAWYER: periods.]
- Backups hold them until the copies age out. **A restore must hide again** what notices hid after
  the backup was made (a list kept outside the database, as `deletions.rs` does for deleted
  accounts) and must not bring back deleted contact details.

### Telling people
- The sender gets one mail when the notice is confirmed and one when it is closed, saying what was
  done in general terms, never anything about the poster.
- The poster gets the usual in-app notice with the rule and "decided by a notice".

## Where the public pages must change before the form goes live
- `report.md` accepts "username, what the item is and its date"; the form needs an exact reference.
  Someone without the app has no way to copy one. This is the weakest point for real victims.
- `report.md` promises to find and remove identical copies. ADR 0030 only blurs later look-alikes
  of public post photos; either search the existing public photos or change the words.
- `report.md` says a child-safety report is held for a year and sent to NCMEC; from the web alone
  it is held 30 days and not sent.

## Build order
1. Store, form, confirmation, limits, counts in `doctor`. No actions. Independent review.
2. Intimate image and copyright hides, appeal refusal, poster notices, sender mail, restore list.
   Independent review.
3. Counter-notice, the wait, restore, "gone to court", the repeat rule.
4. Illegal content and child safety. App "Copy reference" and notice screens (mock-ups first).

For a launch limited to the United States, steps 1 to 3 (with "Copy reference") cover the two US
duties.

Tests that must exist (each seen failing first): an unconfirmed notice never acts; a `GET` never
acts; forged, used and expired tokens fail; the mail holds nothing typed; the same answer for
missing, locked and hidden items; `#` and what follows are stored nowhere; every ceiling, and that
copyright floods leave the intimate-image budget whole; the app appeal refuses a notice hide; web
signals never reach a quorum or a strike; no internet address stored or logged; a member cannot
read, list or change any notice; notices are not copied to other cluster nodes; a restore hides
again and brings no deleted details back.

## Decisions (2026-12-03: the owner asked the agent to pick the best options)
1. Senders' contact details are stored: a legal notice cannot work without them. Kept as little
   and as briefly as above.
2. An intimate image taken down by a notice stays hidden: wrongly restoring one does far more harm
   than wrongly hiding a photo its poster still has on their phone. Nothing is deleted by the
   notice itself.
3. A child-safety notice from the web starts the real hold above.
4. Repeat infringers: the two steps above (the terms now say the same).

## For a lawyer
- Whether handling every notice by rule, with no person, meets DMCA 512 safe harbour, DSA 16(6)
  and 17, and the TAKE IT DOWN Act (including "identical copies").
- Whether a child-safety notice from the web is "actual knowledge" (18 U.S.C. 2258A), given that
  nothing is sent to NCMEC from it alone.
- What of a copyright notice or counter-notice must be passed to the other side.
- Whether the two-step repeat rule meets DMCA 512(i).

## Alternatives considered
- **Notices by email, read by a person:** against the owner's decision (ADR 0029).
- **A hosted form service:** gives senders' names and what they report to another company.
- **Proof of work instead of email:** needs scripts on the page, and costs an abuser little.
- **One form on the project website for all servers:** puts every host's notices through us.

## Consequences
- The website can go online once steps 1 to 3 are built and the pages are corrected, if the owner
  launches in the US only.
- A self-hosted server needs an email sending service before it can take notices.
- Determined abusers with many email addresses can still hide up to the ceilings, and a flood can
  still fill a budget and delay others. That is the price of acting without a person.
