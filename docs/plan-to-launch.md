# The plan to launch, from where we stand (2026-11-13)

This is the one plan from here to a public Waypoint. It brings together the work order
(`work-order.md`), the going-public plan (`plan-going-public.md`, which holds the reasoning) and
the owner's decisions so far. When they disagree, this file wins. The phases are in order; the
items marked "alongside" fit wherever there is room.

## The rules everything follows
1. **The community comes first, and its privacy matters** (owner, 2026-11-13: "do whatever is
   safest for the community"). Every trade-off is decided by that; `plan-going-public.md`
   section 10 lists the conflicts found and their fixes.
2. **One collective, not separate servers.**
   - Nobody belongs to, chooses or is stuck on a server.
   - Nodes contribute capacity and never own people.
   - One set of rules and one allowance apply everywhere.
3. **Everything online is free and available to anyone.** No ads, tracking, paid features or
   upsell.
4. **Launch when the safety list is done, with no date** (owner, 2026-11-13). A soft, invite-only
   test with friends comes first.
5. Every change has tests (including what must not be possible), a device check, docs, and the
   security checklist before any release or server rebuild.

## Decisions on record
| Decision | When |
|---|---|
| Federation before the public release; open sign-up; every online feature for anyone | 2026-11-13 |
| One collective (PLAN.md 6.1), not home servers | 2026-11-13 |
| Global usernames, no `@server` | 2026-11-13 |
| Nodes approved by the project first (signed public list, offline key); open later | 2026-11-13 |
| **Google push stays.** The Play build uses it by default; it carries no content. The F-Droid build cannot include Google's library under F-Droid's rules, so it uses UnifiedPush. Both builds are kept | 2026-11-13 |
| No school-group tags. **Groups** (clubs, teams) can be shown beside a member's name; each member chooses whether to show it, off by default | 2026-11-13 |
| A **medals and milestones** system (phase F) | 2026-11-13 |
| Claude Code on a monthly subscription: work in large, well-defined batches, one phase or package at a time | 2026-11-13 |
| Hosting budget not yet set: plan the cheapest safe start, and buy nothing until the owner sets it | 2026-11-13 |

## Where we stand
- **Built:**
  - recording, the encrypted log and analysis;
  - Feed, Maps, Log and You;
  - accounts with passkeys, encrypted sync, and devices added by QR code;
  - follows, posts, cheers, comments, messages, clubs, events, segments, routes, challenges,
    live share;
  - Health Connect, FIT, Strava import, sensors and indoor recording;
  - training load;
  - 39 sports and strength logging (Stage 5);
  - turn cues.
- **Live server:** one machine (this PC) behind a Cloudflare Tunnel. Test accounts only.
- **Branches:**
  - `stage5`: Stage 5 plus today's leftovers, not merged.
  - `stage6`: the watch design, waiting for the watch.

## Phase A: wrap up (days)
1. Install today's release build on the three devices and check it starts. *(Running now.)*
2. Merge `stage5`, then push: **owner OK needed**.
3. WP10: the server learns the new sports. **Backup first and owner OK.**

## Phase B: foundation, off this PC (1 to 2 weeks)
**For now (owner, 2026-11-13): use what we already have.** No domain or VPS is bought yet:
Waypoint stays on the owner's test address (kept out of the repository; it is personal), on this PC, behind the Cloudflare tunnel, and phase D
is built and tested here (D6 runs several nodes on this PC anyway). The steps below wait for a
budget. Two of them must still happen **before anyone outside testing joins**: a node with its
own HTTPS (no Cloudflare in front), and the final sign-in address, since passkeys are tied to
it.

1. **Owner steps first:**
   - trademark check on the name, then buy the domain;
   - set the monthly hosting budget;
   - create the VPS account(s) with two-factor sign-in.
2. **Website** on Cloudflare Pages: what Waypoint is, downloads, the privacy page, terms
   (drafts), the account-deletion page, costs.
3. **First project node on a VPS.** It accepts connections itself (its own certificate, no
   Cloudflare Tunnel in front), with SSH keys only and automatic security updates.
4. **Move the live server to it:** backup, a proven restore, the new address. Passkeys are made
   again under the collective's sign-in address (`id.<domain>`); only test accounts are
   affected.
5. **Maps:** the squares are stored in R2 and phones fetch them through the node, in large blocks
   plus decoys.
6. **Watching:** uptime alerts to the owner's phone, a status page, and a monthly restore drill.

*Done when:* the phones use the VPS, a restore is proven, and this PC can be switched off without
anyone noticing.

## Phase C: design the collective, then have it reviewed (about 1 week)
1. **A design note**, in plain words with the technical detail behind it:
   - how a node joins and the shared node list;
   - global usernames (fingerprints only);
   - signing in on any node with the phone's device key; passwords stay on a few nodes;
   - which data is copied to every node, which to a few, and which stays local;
   - repair, conflicts, quotas, moderation and push across nodes;
   - privacy-preserving key transparency.
2. **A threat review:** what a bad node, a crowd of fake nodes, or a stolen approval key could
   do, and what stops each.
3. **An independent review** by a separate, stronger model, then a plain-English summary for the
   owner. Nothing is built before the owner has read it.

## Phase D: build the collective (about 8 to 12 weeks; design v2 in `design-collective.md`)
At launch the project nodes work as **one cluster**:
- every project node holds everyone's data, sealed;
- one primary orders the writes;
- losing a node loses nothing.

Outside approved nodes hold public data, act as ledger witnesses and run caches, **but no private
data** until per-owner placement exists (after launch). That way no outside operator sees
everyone's metadata.

| Package | What | Size |
|---|---|---|
| D0 | A decision for every table on what is sealed and what is an honest, stated leak (`collective-d0-tables.md`, done 2026-11-13); `what-the-server-sees.md` updated as each change ships | done |
| D1 | Root key and node list; device keys; the ledger (name labels, key transparency, witnesses); signing in on any node; reset by credential | 2 to 3 weeks. **Started 2026-11-13:** core rules built and tested (ledger, node list, name labels, account entries); the server stores and checks entries and hands out proofs; sign-in with a device key, the credential node's co-signature (a new phone by password, and reset), sessions ending when a device is removed or the account is reset, and the Delete entry on account deletion (`docs/api/account-protocol.md`). Left: the app side (D5: each phone writes its first entries at its next sign-in), witness signatures between nodes (D3) |
| D2 | Everything signed: backup headers, edits and deletions, segments, routes and challenges, moderation verdicts | about 2 weeks. **Built 2026-11-13 on phase-d** (`docs/plan-d2.md`): signed backup headers, owner signatures, versions and signed deletions, signed verdicts. Left: requiring them once every app sends them; phones checking verdicts and others' versions once items come from several nodes (D3) |
| D3 | The cluster: write log, forwarding to the primary, majority writes, hand-over by hand | about 2 weeks. **Built and tested on this PC 2026-11-15** (branch d3-cluster, `plan-d3.md`): changes captured by triggers, the write log, signed node-to-node shipping, majority answers, forwarding, hand-over, catch-up and trimming. Not live: running it needs a second machine. Independent review in progress |
| D4 | Feed reads that reveal no follows, sealed follows and notifications, media in R2 | 1 to 2 weeks |
| D5 | The app: node list, signing in anywhere, checking signatures and the ledger | about 1 week. **Started 2026-11-13:** the phone makes its device key, checks its own account in the ledger, writes its first entry, joins with the password, and leaves on signing out (`docs/api/account-protocol.md`, "On the phone"). Left: signing in with the device key on other nodes, checking other people's keys against the ledger, screens for a failed check and for the ledger's device list (mock-ups first) |
| D6 | Attack tests on several nodes on this PC, then the project nodes, invite-only | about 1 week, then running |

*Done when:* any project node serves anyone, every feature works across them, and losing any one
loses nothing and nobody notices.

## Phase E: privacy and storage work required for launch (2 to 3 weeks; parts fit inside D)
1. **Less metadata:**
   - a different, unlinkable ID for each person on each storage node;
   - sizes padded to fixed steps;
   - batched uploads.
2. **Smaller data:**
   - the log compressed before it is encrypted. This is a storage-format change, so it gets an
     independent review first, and older apps must not be broken.
   - photos as WebP with a small preview;
   - video tuned for phones;
   - a rename uploads no track.
3. **Media in R2, served through nodes,** so the people a node can hold is not limited by its
   disk.
4. **Storage shown in Backup health,** with a note at 80% and 95%, gentle pausing at the limit
   (nothing deleted, kinds kept separate), and a short grace. Allowances: 1 GB log, 2 GB media,
   256 MB written, the same for everyone.

## Phase F: community features before launch (2 to 3 weeks)
1. **Medals and milestones.** Built to be motivating, never pushy: `AGENT-GUARDRAILS.md` bans
   pressure and badges for their own sake, and the owner asked for milestones the same way they
   asked for streaks.
   - **Worked out on the phone** from the person's own log; nothing new is sent to a node.
   - **Private by default.** Each medal, or all of them, can be shown on the profile.
   - **Never taken away, never a countdown, never a reminder to keep a streak going.** A medal
     marks something real that happened.
   - **Kinds:**
     - first times (first 5 km, 10 km, half, marathon; first 100 km ride; first strength
       workout);
     - lifetime distance or time per sport (100, 500, 1,000 km and so on);
     - personal records and best efforts (already measured);
     - weeks active (today's streak milestones become medals);
     - challenges completed;
     - segments (a personal best, or top places for people who joined the leaderboard);
     - for strength, records per exercise.
   - **Our own medal artwork** in the app's style (Material shapes, the person's accent), shown
     with the "new record" moment that already exists. A page lists them, including ones still
     ahead, shown plainly and without nagging.
   - **Mock-ups first,** to the owner for approval (UI process).
2. **Groups shown beside a name:** a club or team badge next to a member's name. Each member
   chooses whether to show it, off by default, and there is no special treatment for any kind of
   group.
3. *Alongside, if time allows before launch:* gear tracking (shoes and bikes, distance,
   replacement reminders), the yearly recap, and training plans from open templates. All of
   these run on the phone only.

## Phase G: safety for an open community (3 to 4 weeks)
1. **Abuse limits:** a small proof-of-work at sign-up, slower limits for new accounts, media size
   limits, rate limits (built). **Built 2026-11-16 on branch g1-abuse:** the proof of work
   (20 bits, `core/src/pow.rs`, `server/src/pow.rs`) and lower daily limits in an account's first
   three days (`server/src/young.rs`; numbers in `host-guide.md`). Media size limits were built
   with the posts.
2. **Community rules and a minimum age** at sign-up: 13, or 16 where a country requires it.
3. **The core of Stage 12 before launch** (safest for the community):
   - reports weighted by trust;
   - blur and hide steps, strikes that fade, appeals;
   - verdicts shared across the collective;
   - blocking bad nodes.

   The on-device check of photos shared beyond followers goes to the owner as a design first
   (`plan-going-public.md` section 10, item 7).
4. **Legal:** the privacy policy and terms, final; a written process for reports of child
   abuse material; a copyright agent if hosting from the US; a lawyer's review once; a yearly
   transparency report.

## Phase H: open the collective to other nodes (1 to 2 weeks)
1. **Hosting packages:** images, a one-command install, `doctor`, a host guide written for
   contributors.
2. **The node approval process:** an application form on the website, a trial period, the signed
   public list, the approval key kept offline.
3. **The repository goes public** (AGPL).
4. **Funding:** apply to Cloudflare's open-source programme, open GitHub Sponsors or Open
   Collective with a public costs page, and an NLnet application when their next call opens.
   I draft it.

*Done when:* an outside, approved node joins as a witness and holds public data and caches.
It holds private data only once per-owner placement is built (after launch).

## Phase I: release readiness (3 to 5 weeks; several steps are the owner's)
1. **Accessibility pass** (TalkBack, large text) and the translation framework.
2. **Outdoor accuracy test** (four laps of a 400 m track), a 60-minute screen-off recording, and
   the real-sensor checks *(owner)*.
3. **Two builds:**
   - Play, with Google push;
   - F-Droid, with UnifiedPush and no Google libraries, reproducible.
4. **Google Play** *(owner)*:
   - developer account, release key, Data safety and Health forms, service declarations;
   - **a closed test with at least 12 testers for 14 days.**
5. **Security:** a full network capture of a release build, the security checklist, and the
   threat model brought up to date.

## Phase J: launch
1. **Soft launch:** invite-only, with friends and testers, on the project node(s). Watch the load
   and the safety tools.
2. **Public:** open sign-up, gradually as capacity allows, with every feature for everyone; the
   costs page; an announcement.

## Alongside, whenever they fit
- **The watch app (Stage 6)** once the watch is paired: the design is chosen and ready.
- **Maps extras:** surface filter, an opt-in popularity layer, anonymous community routes.
- **The rest of Stage 7:** delayed sharing, encrypted share links. Phone-number friend finding
  stays off.

## After launch
- The erasure-coded storage pool (needs 6 independent operators).
- Opening node joining to anyone (audits and reputation).
- The rest of Stage 12.
- iPhone and iPad (needs a Mac build service, an Apple account and an iPhone), then a web
  version.

## Time, honestly
Adding the phases up gives roughly **5 to 8 months of building** at this PC's pace. The owner's
steps run in parallel: purchases, the trademark check, outdoor tests, the lawyer, the 14-day Play
test. The collective (phase D) is the biggest piece and the hardest.

## What the owner is asked for, in order
1. OK to merge and push `stage5`, and to do WP10 (backup first).
2. The trademark check on the name, then the domain.
3. The monthly hosting budget, then the VPS account(s).
4. Reading the collective design summary (phase C) before it is built.
5. Approving the medals mock-ups (phase F).
6. Approving the on-device photo check design (phase G).
7. Later:
   - individual or a small company;
   - the lawyer's review;
   - the Google Play account;
   - 12 testers;
   - the outdoor tests;
   - pairing the watch whenever possible.
