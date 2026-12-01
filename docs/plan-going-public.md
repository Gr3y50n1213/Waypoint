# Going public: how Waypoint runs, and the road there (2026-11-13)

The owner has not run an online service before and asked for "the logic of it all": what has to
exist, who runs what, what it costs, how it is kept safe, and in what order to build it. Two
decisions from the owner shape everything here (2026-11-13):

- **Federation comes before the public release.** Waypoint goes public as a network of servers,
  not as one server that federates later.
- **It is one collective, not separate servers (owner, 2026-11-13, as PLAN.md 6.1 always said).**
  All servers work together; nobody belongs to or is stuck on one; nobody chooses a server.
  People who run one add capacity to the whole collective. An earlier draft of this file
  described home servers, `name@server` and clubs hosting their own; that was wrong and is
  corrected below.
- **Every online feature is available to anyone.** Open sign-up, nothing paid, nothing held back.

PLAN.md section 6 already describes federation and the storage pool; this file is the practical
side: the pieces, the running of them, the order of work and the decisions still to make. Prices
are rough (November 2026) and must be checked when buying.

## 1. The pieces, in plain words

| Piece | What it does | Where it runs | Who runs it |
|---|---|---|---|
| **The app** | Records, keeps your full log on the phone, encrypts everything before it leaves | Phones | Each person |
| **Website** (`waypointfitness.app`, name to confirm) | What Waypoint is, downloads, privacy policy, terms, account deletion page, host guide, server list, costs and donations, status | A static site: Cloudflare Pages (free) | Project |
| **Nodes** (today's "server") | Together they hold everyone's encrypted data and serve every feature: accounts, backups, follows, feed, messages, clubs, segments, routes, challenges, push. Any node serves anyone | VPS machines, and later any machine someone contributes | Project first, then anyone who contributes a node. No account belongs to a node |
| **The collective protocol** | Nodes copy data to each other, share the list of nodes, and take over for each other | Built into every node | Every node |
| **Node list** | The live, signed list of nodes and their health, shared between nodes; the app uses it to reach any healthy node | Every node | The collective |
| **Maps and path data** | The map squares and path data the phones download | Cut by a job, stored in Cloudflare R2, served through Cloudflare | Project (any server can also serve its own) |
| **Push relay** | Wakes phones that use Google push. Messages carry no content | Beside one project server | Project (it holds the project's Google push key) |
| **Backups** | Locked nightly copies of each server, plus every phone's full copy | Cloudflare R2, plus phones | Each server's host |
| **Storage pool** (PLAN.md 6.1) | Encrypted pieces of backups spread over many servers | All servers that join it | Later: needs 6 independent operators |

What stays true throughout: servers hold only encrypted data and the little they must see
(`docs/what-the-server-sees.md`). The phone always keeps a full copy, so a server going away
never loses anyone's log.

## 2. Why a VPS, and which parts go where

- **This PC stays the place to build and test**, plus a test server. It is not a good public
  server: one machine, home internet, and if it is off or the disk fails, everyone's sync and
  social features stop.
- **Project servers go on rented virtual machines (VPS).** Start with two at different providers
  in different regions, for example one in the US and one in the EU. Two servers are also what
  makes federation real from day one, and either can carry people if the other is down.
  Starting size: 2 to 4 CPU cores, 4 to 8 GB of memory, 80 to 160 GB of disk. That is roughly
  $6 to $25 a month each, depending on the provider. SQLite on a good disk handles thousands
  of people; growth means adding servers, not a bigger one.
- **The website does not need a VPS.** It is static pages, so Cloudflare Pages hosts it free and
  fast, and there is no machine to keep patched. The account deletion page Google asks for can
  be a page on the website that sends people to the app or to their server's own deletion page.
- **Maps do not belong on the user-data servers.** Map squares are large and downloaded often.
  Put them in Cloudflare R2: storage is about $0.015 per GB a month and downloads are free. That
  keeps the VPS small and its bandwidth bill flat.

## 3. The collective, in plain words (PLAN.md 6 and 6.1)

- **Nobody belongs to a server.** Your identity is your keys, and your username is unique across
  the whole collective (just a name, no `@server`). The app talks to whichever node is healthy
  and near. If one goes away, it uses another and you do not notice.
- **Your encrypted data lives in the collective, not on one machine.**
  - Copies sit on several nodes, chosen automatically and never two on the same operator.
  - Mirrors come first; the erasure-coded pool follows once there are 6 or more independent
    operators.
  - Any node can serve you once you prove who you are with your keys. Your phone still keeps
    the full copy.
- **Shared things are copied to every node,** each signed so no node can change them: public
  routes, segments, efforts and leaderboards, challenges, public club listings and public
  profiles.
- **Private things are stored like backups:** encrypted, on several nodes. That covers posts,
  comments, messages and private clubs. A club's "anchor" is only whichever node is ordering its
  posts right now; another takes over automatically (PLAN.md 6.3).
- **Nodes are contributors, not owners.**
  - Running a node gives disk and bandwidth to everyone.
  - Operators set only resource limits, and can block a peer node that misbehaves. They cannot
    choose whose data they hold, and cannot read it (PLAN.md 6.1).
  - One set of rules and one allowance apply everywhere.
- **Clubs, teams and families** who want to help can run a node. It adds capacity to the whole
  collective; their members are not tied to it and carry on the same if it goes away.

What must be built (Stage 11, "the collective"; the IDs, signatures and key epochs it relies on
already exist):

1. **Node identity and the shared node list:** node keys, a signed list passed between nodes,
   health checks, protocol versions, and refusing dangerously old nodes.
2. **Node-to-node API with signed requests,** plus a delivery queue that retries.
3. **Global usernames:** a signed name registry copied to every node. The first claim wins,
   confirmed by several nodes; renames and releases are signed too.
4. **Sign in anywhere:** each account's sign-in record (password record, devices, passkeys) is
   copied to several nodes, so any of them can let you in.
   - Passkeys are tied to one web address, so the app uses the collective's own address (for
     example `id.waypointfitness.app`) and every node can check them.
5. **Placing encrypted data:**
   - several nodes per item, never the same operator twice;
   - mirrors;
   - automatic repair when a node disappears;
   - checks that nodes still hold what they promised.
6. **Feed, follows, cheers, comments, messages and push across nodes:** the phone fetches from
   any node holding the data.
7. **Shared public data on every node,** with signatures and rules for conflicts.
8. **Club anchors and automatic take-over.**
9. **One allowance across the collective:** each person's use counted across nodes with signed
   tallies.
10. **Moderation for the whole collective:** one set of rules, reports, shared verdicts, and
    automatic blocking of nodes that misbehave.
11. **How a new node joins and earns trust** (decision 8 below). A node can drop or delay data
    but never read or forge it, and copies on other nodes cover what it drops.
12. **Key transparency, brought forward from Stage 7.** A public log of account keys that phones
    check, so no node can quietly swap someone's keys.

This is more work than plain federation (global names, sign-in anywhere, keeping copies in
step): plan about 8 to 14 weeks rather than 4 to 8.

Testing goes in three steps:

1. Several nodes in containers on this PC.
2. The two project VPS nodes plus a PC node, invite-only, including pulling the plug on one.
3. An outside node joins before launch.

## 4. "Available to anyone": what open sign-up needs

Open sign-up invites abuse, so these come before it:

- **Abuse limits:**
  - a small proof-of-work at sign-up;
  - limits on new accounts for their first days (follows, posts, messages a day);
  - rate limits (already built);
  - limits on photo and video size;
  - a storage quota for each person, with the same generous baseline for everyone (to decide,
    for example 2 GB).
- **Safety baseline:**
  - report and block (built);
  - the admin review page (built, never on the internet);
  - community rules shown at sign-up (Google requires these for apps where people post);
  - a minimum age;
  - suspensions;
  - blocking other servers.
- **Trust and safety (Stage 12)** was planned for after federation. Two choices: launch with the
  baseline and build Stage 12 while the network is still small, or finish Stage 12 first.
  Recommended: the baseline, plus on-device checks of photos before they are shared, before
  launch; the rest soon after.
- **Legal (get advice; this is not legal advice):**
  - Privacy policy, terms and a minimum age: 13, and 16 where a country requires it for
    consent.
  - People in the EU bring GDPR duties. Export and deletion already exist, and end-to-end
    encryption keeps what we hold small.
  - In the US, registering a copyright (DMCA) agent protects a host of user uploads.
  - US providers must report child sexual abuse material they become aware of. We need a
    written process for reports.
  - Whether to run this as yourself or through a small company (an LLC limits personal
    liability). A lawyer should look at all of this once before launch.
- **One set of rules for the whole collective.** Node operators contribute capacity; they do not
  set rules for people, and nobody is on "their" node.

## 5. Running it day to day

- **Accounts and access:**
  - Two-factor sign-in on everything: the registrar, Cloudflare, the VPS provider, GitHub,
    Google Play.
  - Passwords and the backup key in a password manager, with the backup key also printed and
    kept offline.
  - SSH keys only on the servers. No password logins.
  - The admin page is reached through an SSH tunnel, never opened to the internet.
- **Updates:**
  - Every change is tested here, built by GitHub Actions into a server image, tried on a
    staging server, then rolled out to one project server and then the other.
  - The security checklist (`security-audit-2026-11-07.md`) is run before each release, as now.
- **Watching:**
  - A free uptime check pings each server and the website every minute and alerts your phone.
  - A status page shows the same.
  - `waypoint-server doctor` checks disk, certificates, clock and versions.
- **Backups:**
  - Nightly locked copies to R2 (built).
  - A restore drill once a month onto a spare machine, so we know the copies work.
- **When something breaks:**
  - Phones keep working offline and catch up later.
  - The status page says what is wrong.
  - A short runbook in the host guide covers common failures: a server down, disk full, a bad
    update rolled back, a leaked secret rotated.
- **Being one person:** state honestly on the website that this is a small project. With two
  servers in two places, one going down is an inconvenience, not an outage.

## 6. Money, roughly

| Item | Cost |
|---|---|
| Domain (`.app`) | about $15 to $20 a year |
| Two project VPS | about $12 to $50 a month together |
| Cloudflare Pages, Tunnel, DNS | free |
| R2 (maps and backups) | free for the first 10 GB, then about $0.015 per GB a month, with free downloads |
| Uptime checks | free tiers |
| Google Play developer account | $25 once |
| US copyright agent (if hosting from the US) | $6 every 3 years |
| Lawyer review before launch | varies; worth it once |
| Apple (later, for iPhone) | $99 a year, plus a Mac build service |

So expect about **$15 to $70 a month** at the start. PLAN.md 6.4 plans a public costs and
donations page. No ads, no paid features, no crypto.

## 7. The order of work to a public launch

Each step has an end point that must be met before the next step starts.

0. **Now:**
   - Finish Stage 5: merge, push, and the server learning the new sports (WP10).
   - Owner checks the name's trademark, then buys the domain.
1. **Foundation (about 1 to 2 weeks):**
   - Website on Cloudflare Pages, with the legal page drafts.
   - First VPS set up with a staging copy.
   - The live server moves from this PC to the VPS: backup, restore drill, new address.
   - Passkeys are re-added, since passkeys belong to a web address. Today only test accounts
     have them.
   - Map squares move to R2.
   - Uptime checks and the status page.

   *Done when:* the phones use the VPS, a restore from backup has been proven, and this PC can
   be switched off without anyone noticing.
2. **The collective (Stage 11 plus key transparency; the biggest piece, about 8 to 14 weeks):**
   - A design note and threat review first.
   - Then the twelve items in section 3, each with tests that also check what must not work.
   - Then the second VPS joins in a different place.

   *Done when:* any node serves anyone, every feature works across nodes, and pulling the plug
   on any one node loses nothing and nobody notices.
3. **Hosting packages (Stage 10, about 1 to 2 weeks):**
   - Images, a one-command install, `doctor`, the host guide, joining the directory.
   - The repository becomes public before anyone else hosts. AGPL means server hosts must
     offer the source anyway.

   *Done when:* an outside node joins the collective and takes its share.
4. **Open sign-up readiness (section 4, about 2 to 3 weeks):** abuse limits, quotas, the safety
   baseline, the Stage 12 decision, and legal pages reviewed.
5. **Release readiness (Stage 9, about 3 to 5 weeks, partly the owner's):**
   - Accessibility pass and the translation framework.
   - Outdoor accuracy test.
   - F-Droid build.
   - Google Play: account, Data safety and Health forms, and a closed test with at least 12
     testers for 14 days, which new personal developer accounts must do.
   - A full network capture of a release build, and reproducible signed builds.
6. **Public launch:** open sign-up on the project servers, the directory live, the costs page,
   and an announcement.

**Alongside, whenever they fit:**
- The watch app, once the watch is paired.
- Gear tracking, the yearly recap and training plans (phone-only).
- The rest of Stage 7 (delayed sharing, encrypted share links).
- Maps extras.

**After launch:** the erasure-coded storage pool (needs 6 independent operators), the rest of
Stage 12, and iPhone once there is a Mac, an Apple account and an iPhone.

These times are for the building and testing, on this PC's pace. The owner's steps (accounts,
purchases, outdoor tests, the lawyer, the 14-day Play test) run in parallel and can set the
real pace.

## 8. Decisions for the owner

1. **The name:** keep "Waypoint" after a trademark check, or choose the final name now (domain,
   app id and passkeys all follow it).
2. **VPS provider and regions**, for example one US and one EU at two different providers.
3. **Run it as yourself or through a small company.**
4. **Stage 12 before launch, or the recommended baseline first.**
5. **The free storage baseline for each person** (for example 2 GB).
6. **Fully open sign-up from day one, or a short waitlist** while watching the load (both keep
   every feature for everyone).
7. **When the repository becomes public:** at step 3 at the latest.
8. **How nodes join: decided 2026-11-13 (owner: "whatever is safest for the community").**
   - Nodes are approved by the project at first. The list is signed, and the list and the rules
     are public.
   - Later, joining opens to anyone, once audits, slow trust-building and limits for each
     operator are proven.
   - One person running many fake nodes is the attack this stops.
9. **Usernames: decided 2026-11-13, one unique name across the collective.** Later: optional
   group tags shown beside a name, for a club or a school team (the owner's idea, for after
   launch).

## 9. Storage: what each person gets, going over, and fitting many people on a server

Asked by the owner on 2026-11-13. These are proposals until decided.

**What a server holds for a person** (the phone always keeps everything itself):
- **Their log backup:** activities, routes, routines, encrypted. Today about 40 bytes per
  second of recording, so roughly 100 to 150 KB for an hour, or 20 to 60 MB for a busy year.
  The server keeps only the current version.
- **Photos and videos in posts:** by far the biggest part. A photo is up to 2048 px (a few
  hundred KB to about 1 MB); a video is up to a minute of 720p (several MB).
- **Written things:** posts, comments, messages, events, shared routes. Small.

**Limits already built:** the server has a separate quota for each kind, set with
`WAYPOINT_QUOTA_MB`, `WAYPOINT_MEDIA_QUOTA_MB` and `WAYPOINT_WRITTEN_QUOTA_MB`:
- log backup: 1 GB;
- photos and videos: 2 GB;
- written things: 256 MB;
- a cap for the whole server (`WAYPOINT_STORAGE_GB`, 100 GB).

Each item also has its own size limit.

**Proposed allowance for everyone, across the whole collective:** the same as today's defaults.
Never paid, never different between people, never dependent on which nodes hold your data. In practice:
- 1 GB of log backup is decades of training once compressed.
- 2 GB holds thousands of photos.

It is one allowance, counted across the collective (section 3, item 9).

**Going over, gently (to build):**
- The app shows usage per kind in Backup health, and a plain note at 80% and 95%.
- At the limit, nothing is ever deleted. Only new uploads of that kind pause, and the phone
  keeps everything.
  - A full photo allowance never stops log backups, follows or messages.
  - A short grace (about 10% for 30 days) keeps a post from failing halfway through a trip.
- The app offers a clear way out: remove old photo or video posts.
- Hard refusals are only for abuse (flooding). Today an over-quota upload shows a generic
  error; that changes.
- **Long-dormant accounts:** a policy to decide, for example kept for 3 years without a sign-in,
  then removed after a notice. The phone copy is untouched either way.

**Fitting many people on a server and keeping costs low (to build, in order of effect):**
1. **Photos and videos in object storage (R2), not on the server's own disk.** It is about $0.015
   per GB a month with free downloads, and it is encrypted, so R2 sees nothing. The server's
   disk then holds only the database, and the people a server can hold is no longer set by its
   disk.
2. **Smaller media, made on the phone:**
   - photos as WebP at about 1600 px (about half the size of today's JPEG);
   - a small preview with each photo, so feeds load previews first and the full photo only on
     tap;
   - video bitrate tuned for phone screens.
3. **Compress the log before it is encrypted:** store positions as small steps rather than full
   numbers, then compress. Expect about 5 times smaller backups.
   - Compressed sizes can hint at what is inside, so sizes are padded to a few fixed steps (Stage
     7, "less metadata").
   - Separately, a rename or a note should not upload the whole track again.
4. **Store each post once.** Followers get only a small key wrap, never a copy. Other servers
   cache what they fetch for a while and drop it, never keeping a permanent copy.
5. **Keep the phones doing the heavy work** (as now): analysis, segment matching, heatmaps, map
   drawing, route paths. The server only stores and forwards.
6. **Maps on R2** (section 2), so map traffic never touches the servers.

**Rough capacity, with media on R2:**
- A small VPS (4 GB memory, 160 GB disk) should hold on the order of 10,000 people's accounts,
  backups and social data; the processor and memory are not the limit for a Rust server with
  SQLite.
- Their photos and videos (say 300 MB each after a year) would be about 3 TB in R2, roughly $45
  a month.

These are estimates to check with a load test before launch (part of step 4 in section 7).

## 10. Community safety and privacy review (2026-11-13)

The owner's rule: the community comes first and its privacy matters. These are the places where
something in this plan pulls against that, and what we do about each. Each one is adopted unless
the owner says otherwise.

1. **Cloudflare in front of the nodes.**
   - **Conflict:** a Cloudflare Tunnel opens the encrypted connection at Cloudflare. One company
     would then see every person's address, timing and which actions they take. It can never
     see content, but it sees a great deal of metadata.
   - **Fix:** project nodes on rented servers accept connections themselves, with their own
     certificates (Caddy or the server itself). Cloudflare is kept for the website, DNS, and
     files that are the same for everyone. A home node may still use a tunnel, with that noted
     on the node list.
2. **Map downloads give away rough location.**
   - **Conflict:** asking R2 for map squares tells Cloudflare which area an address is
     interested in.
   - **Fix:**
     - Phones fetch maps through a node, so Cloudflare sees the node, not the person.
     - Downloads come in large blocks (about 500 km across, as ADR 0013), with decoy blocks
       mixed in.
     - Nodes keep no record of who asked for what (as now).
3. **Data on several nodes means more machines see metadata.**
   - **Conflict:** each node holding a person's copies sees sizes and sync times, and could learn
     who follows whom.
   - **Fix:**
     - Storage nodes see a different, unlinkable ID for each person on each node, not the
       account.
     - Sizes are padded to a few fixed steps, and uploads are batched (from Stage 7, now
       required for launch).
     - Follow lists are stored sealed, so only the two people and the key wraps know about a
       follow.
4. **The global username list could list everyone.**
   - **Conflict:** new profiles are private and not findable, but a registry copied to every node
     would let any node list all users.
   - **Fix:**
     - The registry holds only a one-way fingerprint of each name, enough to check whether a
       name is taken, never a readable list.
     - Looking someone up needs their exact name.
     - Honest limit: common names can still be guessed one at a time, so lookups are
       rate-limited.
5. **The public key log (key transparency) could list everyone too.**
   - **Fix:** use the privacy-preserving kind, which proves a key is correct without publishing
     names (as in CONIKS and similar designs).
6. **Project approval of nodes puts trust in the project's key.**
   - **Conflict:** whoever holds that key decides which machines join. It is a protection, but a
     stolen key could let bad nodes in.
   - **Fix:**
     - The approval key is kept offline, never on a node.
     - Approvals are public and can be revoked.
     - More than one approver is required later.
     - Node operators share only what is needed (a contact and the machine's key), never more.
7. **Checking photos on the phone (Stage 12).**
   - **Conflict:** scanning people's own photos is exactly what privacy communities object to.
     Even scores sent from a phone reveal something, and false matches hurt real people.
   - **Fix:**
     - Checks run only on photos and videos about to be shared beyond a person's followers (in
       public, in a club, or in a challenge), never on private messages or a person's own log.
     - The phone decides on its own whether to blur or ask "share anyway?".
     - Nothing about the check is sent anywhere unless the person posts and someone then
       reports the post.
     - The design goes to the owner before it is built.
8. **Group tags for schools and clubs (later).**
   - **Conflict:** a school team tag can point to a child's school.
   - **Fix:**
     - Tags are opt-in.
     - Tags for school groups are visible only to members and approved followers.
     - Tags are never shown to the public or searchable for accounts under 18.
9. **Phone-number friend finding (Stage 7).**
   - **Conflict:** even with the privacy-preserving design, a dishonest node could test numbers
     within the rate limits.
   - **Fix:** off for launch. It is built only if people ask for it, and then only from
     project-approved nodes, opt-in on both sides.
10. **Legal requests and logs.**
    - **Conflict:** nodes in many countries can be asked for what they hold.
    - **Fix:**
      - Nodes keep no address logs (already true: addresses stay in memory for a minute).
      - Nodes hold only sealed data.
      - The project publishes a yearly transparency report of requests received.
      - Node rules forbid extra logging.
11. **Google push.**
    - **Conflict:** Google sees that a phone was woken, never why.
    - **Fix:** UnifiedPush comes first (as now), the F-Droid build has no Google at all, and the
      app says plainly which one it uses.

Nothing else in this plan conflicts with the community's privacy as far as this review can see:
- no ads, tracking or analytics;
- end-to-end encryption throughout;
- full copies on people's own phones;
- one set of rules for everyone.

Each item above becomes a test, including tests that check what must not be possible, and an
entry in `docs/threat-model.md` when it is built.

