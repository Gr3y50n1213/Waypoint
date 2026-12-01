# Threat model

Date: 2026-11-17. This replaces the Phase 0 draft. It describes the system as it is built now,
on the main branch and the branches that went live on the test server, and says plainly what is
left. It is the project lead's own model, not an independent audit; PLAN.md section 15 still asks
for one before launch, and nothing here may be described as audited.

How to read each threat below:
- **Threat:** what someone could try.
- **Stops it today:** what is built, with the file that does it.
- **Left:** what still works for the attacker, or what is not built yet.
- **Severity:** how bad the part that is left is (critical, high, medium or low). Findings from
  the release check of the same day are in `docs/security-release-check-2026-11-17.md` and are
  marked "(finding Mx)" or "(finding Lx)" here.

## 1. What we protect

- **Activity data:** GPS tracks, heart rate, power, cadence, laps, notes, strength sessions,
  routes, and the follow list. These live on the phone and leave it only sealed (end to end).
- **Live position** during a live share. The most sensitive thing Waypoint handles: it says where
  someone is right now.
- **Private social content:** followers-only and club posts, comments on them, photos and videos,
  direct and group messages, private profile bio, photos and medals, private club names and
  descriptions, private events.
- **Keys:** the account master key, the identity keys, device keys, follower, club, chat and live
  share keys, the recovery key, passkey secrets.
- **Credentials:** the password (never sent), session tokens, the recovery key, passkeys.
- **Metadata:** who follows whom, who talks to whom, when people are active, network addresses,
  email addresses for notices.
- **The account itself:** the right to sign in, to keep one's name, and not to be locked out or
  impersonated.
- **The server's own secrets:** the OPAQUE setup file, the server identity key (node key), the
  name key for the ledger, the admin page token, the push relay's Google key, the off-site backup
  key and storage token, the Cloudflare tunnel token.
- **Integrity of shared state:** that nobody can forge, roll back, resurrect or un-hide posts,
  comments, backups, public routes, segments, challenges, events or moderation verdicts.
- **Evidence** held for child-safety reports.

## 2. Who and what we defend against (actors)

- **A curious server owner.** Has the whole database, the disk, the secrets and the logs, and can
  change the server's code. Must learn no private content. Can see metadata (listed in
  `docs/what-the-server-sees.md`).
- **A malicious node in the collective.** Today the collective is one cluster of the project's
  own nodes (`docs/plan-d3.md`), off unless `WAYPOINT_CLUSTER` is set. Later, outside nodes. A bad
  node may drop, delay, replay or try to forge.
- **A network attacker.** Wi-Fi, the mobile network, the internet path. Can watch and change
  traffic it carries.
- **A thief with the phone.** Locked or unlocked, for minutes or for good.
- **A stalker who knows the person.** Knows their username, their face, perhaps their home and
  habits; may follow them, may have had their phone in hand once, may be a former partner who
  was a follower or a live share viewer.
- **A modified client.** Someone running a changed app or scripts against the API, sending
  whatever bytes they like, lying about anything the phone normally decides (for example the
  photo check's answer on a report).
- **A spammer or abuser.** Many accounts, many addresses, floods of follow requests, reports,
  chat requests, uploads, or attempts to get someone blurred, hidden or suspended.
- **A compromised dependency.** A crate, a Dart or Android library, a Docker base image, a map or
  model file, or the build tools.
- **Google and Cloudflare as processors.** Cloudflare carries every request through the tunnel
  and ends TLS, and holds the off-site backup copies in R2. Google carries push wake-ups for
  phones with Play services (Firebase Cloud Messaging) and syncs passkeys in Google Password
  Manager.
- **A future quantum attacker** recording traffic now to decrypt later.

## 3. Trust boundaries

- **The phone's app sandbox.** Inside: the plain activity database (encrypted at rest with a
  Keystore-wrapped key), the master key, identity and device keys, the follow list. Everything
  that leaves goes through the Rust core (`core/`, `ffi/`), which seals it.
- **Rust core and the Dart and Kotlin layers.** Rust does every secret step; Dart carries
  messages and never sees a key except the typed password and, once, a new recovery key; Kotlin
  holds the Keystore-wrapped copies (`AccountStore.kt`, `DbKey.kt`) and the master key handoff
  methods that Dart may not call (`MainActivity.kt`, `hiddenAccountMethods`).
- **Phone to server.** HTTPS through Cloudflare. The server is not trusted with plaintext or with
  choosing keys; the phone checks signatures, the ledger and pinned keys.
- **Cloudflare edge to the home computer.** The Cloudflare tunnel. Cloudflare sees what the
  server sees, including bearer tokens in headers.
- **The server process.** Trusts nothing a client sends: every endpoint checks the session,
  ownership and input ranges (`server/src/routes.rs` `authenticate`, each module's handlers).
- **The owner's computer.** The review page (port 8788) and the command line are reachable only
  on this computer (`deploy/docker-compose.yml` publishes on 127.0.0.1). Local backups and
  `deploy/secrets/` live here.
- **Between nodes.** Signed requests over HTTPS, checked against the configured node keys
  (`server/src/cluster_net.rs`).
- **The push relay.** A separate container holding the Google key; only the server reaches it,
  with a shared secret (`server/src/relay.rs`).
- **Off-site storage.** Cloudflare R2 holds sealed backup files only (`server/src/offsite.rs`).
- **Third parties the server calls.** Map, terrain and routing sources, UnifiedPush servers named
  by phones, Google's push and token endpoints, a mail server if set up. They see the server's
  address, never the phone's.

## 4. Threats, by part of the system

### 4.1 Passwords and signing up

- **Threat:** the server owner or a thief of the database learns or guesses passwords.
  - **Stops it today:** OPAQUE (RFC 9807, `opaque-ke`); the server stores a password file, never
    the password or a hash it could test without the OPAQUE setup file. The master key is wrapped
    with a key derived from OPAQUE's export key after Argon2id stretching (64 MiB, 3 passes;
    `core/src/account.rs`, `core/src/keys.rs`).
  - **Left:** whoever holds both the database and `opaque-setup.bin` (the server owner, or anyone
    who gets a local backup folder) can run offline guesses, slowed by Argon2id. A weak password
    falls. The phone asks only for 8 characters. Said in `docs/design-collective.md` section 3.
  - **Severity:** medium (inherent to any password scheme; strong passwords and passkeys are the
    answer).
- **Threat:** online guessing of someone's password.
  - **Stops it today:** every login start that does not finish counts against the name; 5 free,
    then a lock that doubles up to 15 minutes (`server/src/limiter.rs`, `routes.rs`
    `login_start`). A missing name is treated like a real one.
  - **Left:** the lock is per name, so anyone can keep another person's password login locked
    (accepted; passkeys, device keys and existing sessions are not affected).
  - **Severity:** low.
- **Threat:** scripted mass sign-ups.
  - **Stops it today:** invite-only by default (`lib.rs`, anything but an explicit "open"), 5
    accounts per address a day (`ratelimit.rs` `signups`), a proof of work of 20 bits with an
    HMAC-tagged challenge (`server/src/pow.rs`, `core/src/pow.rs`), lower limits for accounts in
    their first three days (`server/src/young.rs`), per-account and server-wide storage caps. A
    sign-up takes its place in the day's count before the work is done, so requests held open
    together cannot pass it (2026-12-01).
  - **Left:** someone with many addresses and patience can still make accounts; the example
    settings file turns registration open (finding L10).
  - **Severity:** low.

### 4.2 Sessions and fresh sign-in rules

- **Threat:** a stolen session token (from a lost phone, a log, a proxy) is used to take over the
  account.
  - **Stops it today:** tokens are 256-bit random, stored only as SHA-256, sent in a header (never
    a URL), last 30 days, and end on logout, password change, recovery and suspension
    (`routes.rs`). Anything that can lock the owner out or hand out the master key needs a
    "fresh" sign-in: a password or passkey sign-in of the last 5 minutes (`routes.rs` `fresh`).
    That covers changing the password, replacing the recovery key, the key bundle, adding and
    removing passkeys, approving a new phone, ledger changes other than a phone taking itself out,
    the co-signature, and deleting the account. A session made with a device key is never fresh.
    A password sign-in begun before a password change or a recovery cannot be finished after it
    (2026-12-01).
  - **Left:** a session made by approving a new phone with a QR code counts as fresh for 5 minutes.
    It may not approve further phones or co-sign a reset, but it may change the password, replace
    the recovery key, remove passkeys, take the owner's other devices out of the ledger and delete
    the account (finding M1). A stolen non-fresh session can still read and post as the person,
    and can sign the person's other devices out (`DELETE /v1/devices/{id}` needs no fresh
    sign-in); the owner gets back in with the password. It can also say no to the health backup,
    which empties the server's copies of health items: accepted, because withdrawing consent must
    stay easy (decided 2026-12-01; the phones keep their copies).
  - **Severity:** medium (M1); low for the rest.
- **Threat:** Cloudflare or anyone who controls the tunnel reads bearer tokens.
  - **Stops it today:** nothing technical: Cloudflare ends TLS. Tokens alone cannot do the fresh
    steps above, and no token opens any sealed data.
  - **Left:** Cloudflare could act as any signed-in person for ordinary steps, the same as the
    server owner could. The collective design drops Cloudflare in front of nodes later
    (`docs/design-collective.md` section 3).
  - **Severity:** low today (one party trusted to host); to revisit when outside nodes exist.

### 4.3 Recovery key

- **Threat:** someone uses or replaces the recovery key to reset the password.
  - **Stops it today:** the key is 256-bit random, shown once on a screen that blocks screenshots
    (`app/lib/secret_screen.dart`). The server keeps only the SHA-256 of a token derived from it
    and a sealed copy of the master key (`core/src/recovery.rs`). Wrong keys answer like missing
    accounts and are limited like logins. Replacing it needs a fresh sign-in, except a new
    account's first key within 30 minutes (`routes.rs` `put_recovery`). Recovering ends every
    session, stops every device key and removes every passkey, then issues a new recovery key
    (`routes.rs` `recover_finish`).
  - **Left:** anyone who finds the written key can take the account and all data. A QR-approved
    phone can replace it within 5 minutes (finding M1).
  - **Severity:** low (beyond M1).

### 4.4 Passkeys

- **Threat:** a fake app, a phishing site or a copied passkey signs in.
  - **Stops it today:** WebAuthn checks in `server/src/passkeys.rs`: challenge taken once, origin
    (the server's https address or the Android app by its signing certificate), RP ID hash, user
    presence and verification, ES256 or RS256 signature, a counter that may not go back. Its own
    CBOR reader has size and depth limits. The passkey's PRF secret seals a copy of the master key
    on the phone (`core/src/passkey.rs`); the server cannot open it. Adding or removing a passkey
    needs a fresh sign-in; recovery and a password change remove them all (the change since
    2026-12-01).
  - **Left:** a host that lists a debug certificate (`WAYPOINT_ANDROID_CERTS`, for test builds)
    trusts any app signed with that key; the server has none built in since 2026-12-01 (finding
    M3), only the project's upload key. Passkeys sync through Google Password Manager,
    so the person's Google account protection matters (Google's passkey sync is end to end
    encrypted on its side). Passkeys are not in the ledger yet (planned,
    `docs/design-collective.md` section 4).
  - **Severity:** low.

### 4.5 Device keys, adding a phone, and the ledger

- **Threat:** the server swaps in its own keys for someone ("key substitution"), so it can read
  what people seal to them.
  - **Stops it today:** identity keys are signed claims checked on the phone; phones remember each
    person's keys on first sight and warn loudly on change; safety codes and scanned profile codes
    (`core/src/identity.rs`); envelopes are signed by their sender (`core/src/envelope.rs`); and
    the key-transparency ledger: an append-only Merkle log of account entries with signed heads,
    VRF name labels instead of names, and consistency proofs (`core/src/ledger.rs`,
    `core/src/account_log.rs`, `core/src/names.rs`, `server/src/ledger.rs`). The phone checks its
    own entries, the head's signature and growth, and checks other people's keys against their
    entries before trusting them (`ffi/src/ledger_api.rs`, `app/lib/ledger_join.dart`).
  - **Left (from `docs/api/account-protocol.md`, known limits):** a server can claim a made-up
    "absent" account for someone the phone has never seen, and the phone then trusts it on first
    sight; the name key is not pinned yet; keys first seen while the ledger is unreachable are
    trusted for now (not remembered). There are no witnesses yet, so one server could show
    different histories to different phones. With one node, that node can also sign a reset by
    credential alone and put in keys it holds; since 2026-11-19 keys that came from a reset are
    shown to others as changed until they compare codes or choose to trust them, and someone
    else's keys are refused with a head older than the newest this phone checked (full review
    2026-11-17). The fix is the signed node list with the offline root key and witnesses (D3,
    `core/src/nodes.rs`).
  - **Severity:** medium (a malicious server can still mount first-contact substitution).
- **Threat:** someone adds their own phone to the account.
  - **Stops it today:** pairing by QR code: the new phone's keys are bound by a commitment in the
    code, the master key travels in a hybrid X25519 plus ML-KEM-768 exchange bound to the whole
    transcript (`core/src/pairing.rs`). The code also carries a random secret that only the camera
    sees and that is mixed into the key, so the server cannot answer in the approving phone's
    place with a key of its own (2026-12-01). Approval needs a fresh password or passkey sign-in
    on the old phone, and a phone approved by QR code cannot approve another
    (`server/src/devices.rs`).
    Ledger device additions need the identity key's signature and either another device or the
    server's co-signature after a fresh credential (`server/src/ledger.rs`).
  - **Left:** the new phone accepts whichever account approves its code; someone who sees the code
    on screen and approves it first makes the new phone join their account (finding L5). A phone
    approved by mistake gets the master key, which no rule can take back.
  - **Severity:** low (L5); the mistaken approval is inherent.
- **Threat:** a stolen, unlocked phone keeps signing in, or removes the owner's other phones.
  - **Stops it today:** device-key sign-in (`server/src/device_login.rs`) proves the phone, not
    the person, so those sessions are never fresh. Removing other devices from the ledger needs a
    fresh sign-in. Changing the password or recovering stops every other device key until it
    proves itself again after a password sign-in. A Delete entry from a phone is refused; only the
    server writes one after a fresh sign-in.
  - **Left:** see 4.11 (the phone). A thief who also knows the password wins, as the design says.
  - **Severity:** low.

### 4.6 Private data on the server (backups, profiles, clubs, events)

- **Threat:** the server owner reads activities, routes, strength logs, the follow list, private
  profile fields, private club names, private event details.
  - **Stops it today:** every backed-up item is compressed, padded to 16 KiB steps (256 KiB above
    1 MiB), sealed with its own key (XChaCha20-Poly1305 with a random 24-byte nonce, format
    version and context as associated data), and that key sealed under the master key, both bound
    to the item's kind and id (`core/src/sync.rs`, `core/src/crypto.rs`). Private profile bio,
    photos and medals are sealed with the follower key; private club names and challenge titles
    with the club key; private events with the club or follower key. The server refuses readable
    versions of these (`server/src/profiles.rs`, `server/src/clubs.rs`).
  - **Left:** sizes (rounded), kinds and times are visible; listed in `what-the-server-sees.md`.
    That page misses a few things the server does see (finding L4).
  - **Severity:** low.
- **Threat:** the server hands a phone an old version of an item, brings back a deleted one, or
  swaps one item for another.
  - **Stops it today:** signed headers on backups with a per-item counter (plan-d2 D2.1); owner
    signatures on posts, comments, segments, routes, challenges; signed versions and signed
    deletions (`server/src/versions.rs`, `core/src/signed.rs`); signed hide verdicts. Phones
    refuse anything older than they have seen.
  - **Left:** a phone that never saw the newer version cannot tell; majority writes and witnesses
    answer that later.
  - **Severity:** low.

### 4.7 Followers-only posts, sealed and locked posts, follows the server cannot see

- **Threat:** the server or a non-follower reads followers-only posts or their media, or learns
  the follow graph.
  - **Stops it today:** posts and comments for followers are sealed under the owner's follower key
    of the current epoch; each photo or video has its own key carried inside the sealed post
    (`core/src/media.rs`), after its location and camera data are removed (WebP re-encode,
    `PostMedia.kt`; MP4 scrub in the core). Removing a follower starts a new epoch. Follows are
    kept on the phones (`core/src/follow_list.rs`); follow requests arrive sealed and without
    sign-in (`server/src/inbox.rs`); follower keys wait under random mailbox IDs; followers read
    with a feed token that does not name them (plan-d4-follows).
  - **Left:** network address and timing can still link a reader to an account; reacting to a
    post shows the server that you can read it; a removed follower keeps what they already saw;
    blocked people see public things like anyone. Sealed notes to one person are capped at 1,000
    kept, so a flood from many addresses can push genuine follow requests out.
  - **Severity:** low (documented limits).
- **Threat:** a follower screenshots or forwards private content.
  - **Stops it today:** nothing can, by nature.
  - **Severity:** accepted.

### 4.8 Messages and chats

- **Threat:** the server reads messages or adds someone to a chat.
  - **Stops it today:** chat keys with epochs, sealed per member in signed envelopes; messages
    sealed and signed (`server/src/conversations.rs`, `core/src/envelope.rs`). Chat requests are
    limited per address.
  - **Left:** the server sees who is in which chat and when messages are sent. Membership is
    managed by the server, so a malicious server could add a member to the list, but that member
    gets no key unless a member's phone seals one to them.
  - **Severity:** low.

### 4.9 Live share

- **Threat:** the server or a stranger sees where someone is right now.
  - **Stops it today:** a fresh key per recording, sealed to each chosen viewer in a signed
    envelope; every update sealed under it (`server/src/live.rs`, ADR 0009). Privacy zones and the
    first and last 200 m are hidden by default. The server refuses blocked viewers, allows at
    most 20 viewers and 3 running shares, deletes everything at the end or after 12 quiet hours.
    Live share runs only while recording, shows "Live: sharing with" on the screen and the
    notification, and stops in one tap.
  - **Left:** the server sees who watches whom, when a share starts and ends and how often updates
    arrive (that is, when the person is out and for how long); this is not yet on the "what the
    server sees" page (finding L4). Since follows moved to the phones, the server no longer checks
    that viewer and owner follow each other; the owner's phone offers only mutual follows and the
    viewer's phone shows only shares from people it follows both ways, but a modified app can
    name anyone who has not blocked it as a viewer (the target's phone is woken; it shows nothing).
    A stalker who is a chosen viewer sees the live position for that recording; removing them
    takes them off at once.
  - **Severity:** low.

### 4.10 Clubs and events

- **Threat:** outsiders read a private club or event, or someone takes over a club.
  - **Stops it today:** private club content, name, description, challenge titles and event
    details are sealed under the club key with epochs; admin rights and membership changes are
    checked on the server; club badges show only for public clubs (`server/src/clubs.rs`).
  - **Left:** the server knows who is in which club and when events happen. Public events are
    public by choice (a meeting place can say where someone will be).
  - **Severity:** low.

### 4.11 The phone: thief and stalker

- **Threat:** a thief with a locked phone reads Waypoint's data.
  - **Stops it today:** the activity database is encrypted with a random key wrapped by an
    Android Keystore key; the session file and the master key are wrapped the same way
    (`DbKey.kt`, `AccountStore.kt`). Android backup and device transfer are off for all app data
    (`AndroidManifest.xml`, `data_extraction_rules.xml`). Notifications show "Something new" on
    the lock screen (`NewsWorker.kt`, `RecordingService.kt` public versions).
  - **Left:** the Keystore keys are not tied to the screen being unlocked, and there is no app lock
    yet (finding L8). With the phone unlocked, or with a forensic tool on a phone that has been
    unlocked since it started, everything Waypoint shows is readable. The last exported GPX, TCX
    or FIT file stays in the app's cache until the next export (finding L9).
  - **Severity:** low to medium, depending on the phone's own lock.
- **Threat:** a stalker with brief access to an unlocked phone adds a lasting way in.
  - **Stops it today:** approving another phone, adding a passkey, changing the password or the
    recovery key all need the password or a passkey typed now. A device-key session cannot do any
    of them. Linked devices lists every phone, with its key fingerprint, and a phone can be taken
    out.
  - **Left:** they can read everything on screen, read messages, and set up a live share only if
    they start a recording. Someone who knows the person's password (a former partner) can do all
    of the above; changing the password puts out every other phone.
  - **Severity:** low (beyond knowing the password).
- **Threat:** a stalker learns where the person lives or trains.
  - **Stops it today:** privacy zones cut the parts of a route inside them, and around start and
    end, on the phone before anything is shared (`app/lib/privacy_zones.dart`); new profiles are
    private and not findable; activities are private by default; photo location data is removed.
  - **Left:** public segment times, public routes and public events say where someone was, by the
    person's choice; the app warns first. Routes, posts and Health Connect records shared by an
    app from before ADR 0032 (not yet released) keep their old gaps, which could be recomputed
    from the start time or activity id (review findings C1, C1b), until they are deleted and
    shared again. Since ADR 0032 every end is hidden by a place (a zone, or an area made the first
    time a route started or ended there), the same circle on every phone of the account for every
    route from it, at a larger size for files on the same centre (`core/src/places`): the
    circles of many activities from one home give its circle's centre, so the home is within the
    area's move of that centre (50 m at the default) plus where in the area the person tends to
    start. A start after a late GPS lock uses the same place with a wider circle on the same
    centre (two outer rings). Known limits: where routes leave the circle points back toward the
    place they started from, so many hundreds of shares from one exact place narrow it to tens
    of metres (measured: 200 m hide distance, 400 shares, within 20 m for about half the homes;
    ADR 0032 point 6b), whatever the circle; tens of shares narrow it little; with health backup off, two phones keep two lists, so one place can have two circles
    whose overlap narrows it about twice; Health Connect writes and file exports made before the
    list was first pulled since the app started use a provisional area that may be dropped
    after the pull, so a later share there can show a second circle (posts and public items
    always wait for the pull); a server that keeps serving a phone an older places list, never
    the newer one, can make it create a second area for a place (signed counters stop a replay
    only for a version the phone has seen); a home on an area's reuse edge is narrowed about two
    times (the edge is blurred by a secret amount). A privacy zone at the usual start is still
    the strongest choice.
  - **Severity:** low with the places list; high for what was shared before ADR 0031.
- **Threat:** two people share one phone or tablet, signing in one after the other.
  - **Stops it today:** what the first account made never goes into the second's backup
    (`ffi/src/sync_api.rs` `sync_begin`); its follow list is put aside; waiting posts and a kept
    live share go out only as the account that made them (`post_queue.dart`, `live_resume.dart`).
  - **Left (by design, 2026-11-19):** the Log, privacy zones and body details belong to the phone,
    not the account, so the second person sees the first's activities and can change the zones
    the first person's next shares use. Two people who do not trust each other should not share
    one phone. Open review findings C2 and C3 (who owns an item made before the first sync, and
    sync records lost on a switch) are being fixed.
  - **Severity:** medium for a shared phone; none for a phone with one person.

### 4.12 Moderation and reports

- **Threat:** a ring of accounts gets an innocent post blurred or hidden, or an account suspended.
  - **Stops it today:** scores weighted by the reporter's age, standing and record; new accounts
    together add at most 1.0; one count per reporter per poster per 30 days; reports of items the
    reporter cannot see do not count; credit for upheld reports is not given for new posters'
    items; appeals with a second look by long-standing reporters only, or the owner
    (`server/src/moderation.rs`, ADR 0028). Moderation is on unless `WAYPOINT_MODERATION=off` (since 2026-11-17, ADR 0029: nobody reviews reports).
  - **Left:** long-standing members acting together can still hide items and give strikes; that
    is the design's trade-off.
  - **Severity:** low while off; medium once on, until thresholds are tuned on real reports.
- **Threat:** a modified app lies about its photo check on a report.
  - **Stops it today:** the check's yes counts only on "Sexual content" and "Danger or violence"
    reports, only from members past their first week, 0.5 each and 1.0 in all, so it cannot blur
    or hide anything alone; the owner's list shows it as the check's word only.
  - **Left:** because it adds up to 1.0 on top of reporters' weights, two long-standing members
    with modified apps reach the hide threshold (3.0) where three would be needed otherwise, and
    the appeal's second look counts it too, so the appeal also fails (finding L1).
  - **Severity:** low.
- **Threat:** a reporter makes up what a sealed message or post said.
  - **Stops it today:** nothing checks it. The owner's page shows the reporter's text as "What the
    reporter saw" (`server/src/admin_web.rs`).
  - **Left:** an owner acting on it could suspend an innocent person (finding M4).
  - **Severity:** medium.
- **Threat:** the poster of child-abuse material destroys the evidence after a report.
  - **Stops it today:** a child-safety report from a trusted member hides the item at once and
    sets a hold; the poster cannot edit or delete a held post, its photos or a held comment.
    Deleting a post or an account first copies held items, sealed as they were, into an evidence
    store (`keep_held_comments`, `keep_held_of_account` in `server/src/moderation.rs`). An id a
    hold was ever on is not used again, and a copy already kept as evidence is never written
    over (2026-12-01).
  - **Left:** known abuse images cannot be matched by hash (no access to those databases).
  - **Severity:** low for keeping the evidence.

### 4.13 The on-device content check

- **Threat:** explicit or violent photos reach people who did not choose to see them.
  - **Stops it today:** NudeNet 320n and a CLIP B/32 image model run on the phone through tract
    (pure Rust, `ffi/src/content_api.rs`, `ContentCheck.kt`). The poster's phone warns and marks
    the post sensitive (the mark travels inside the sealed post). Each viewer's phone runs the
    nudity check on photos it opens and blurs them whatever the poster's app did (map pictures,
    video frames, transparent, animated and oddly shaped pictures included since the safety
    review of 2026-11-17; a file it cannot read is blurred). No photo and no score leaves the
    phone; the only log line is the time taken.
  - **Left:** the violence check runs only when posting or reporting (owner's decision), so a
    modified app can post gore unblurred until people report it. The models miss things (no
    explicit test set was used); bias toward women and lighter skin is a known risk. Viewers'
    phones decode strangers' photos, so Android's image decoders face hostile files (they always
    did, for any photo).
  - **Severity:** low.

### 4.14 Push

- **Threat:** a push reveals content, or the server is made to call internal addresses.
  - **Stops it today:** pushes carry nothing but "something changed"; at most one per person every
    20 seconds; notifications of the same kind coalesced. UnifiedPush addresses must be https and
    resolve only to public addresses, checked when saved and again before each send, and the
    request goes to exactly the checked addresses with no redirects (`server/src/push.rs`).
    The address is read by the same parser that sends the request; an account keeps its newest
    ten targets, and each account is sent to apart, so a slow push server delays nobody else
    (2026-12-01).
    Google push goes through the relay with a shared secret; the relay holds the Google key and
    sends data-only messages (`server/src/relay.rs`). Firebase auto-start and analytics are off.
  - **Left:** Google and the UnifiedPush server see when a phone is woken. The server stores the
    push address or the Google push token per phone (finding L4: the token is not on the "what
    the server sees" page). The address filter misses a few IPv6 forms that can lead to private
    IPv4 addresses (finding L6).
  - **Severity:** low.

### 4.15 Network and Cloudflare

- **Threat:** a network attacker reads or changes traffic.
  - **Stops it today:** HTTPS only; release builds refuse plain HTTP (Android default; debug
    builds allow only 127.0.0.1 and localhost); all private content is sealed end to end anyway;
    passwords never travel (OPAQUE).
  - **Left:** no certificate pinning, so a rogue certificate authority or a phone with a
    user-installed certificate could watch metadata and tokens, though not sealed content.
  - **Severity:** low.
- **Threat:** Cloudflare (a processor) misuses what it sees.
  - **Stops it today:** it sees only what the server sees: paths, sizes, times, addresses, tokens,
    public items, sealed bytes. It cannot read sealed content.
  - **Left:** it sees every visitor's address and could act as a signed-in person for ordinary
    steps. Named as a processor (`docs/host-guide.md`).
  - **Severity:** low.

### 4.16 Backups

- **Threat:** someone gets a backup and reads data or guesses passwords.
  - **Stops it today:** the database holds sealed data. Off-site copies are packed and sealed with
    a 256-bit backup key (XChaCha20-Poly1305 bound to the file name) before they leave
    (`server/src/offsite.rs`); the R2 token is limited to one bucket.
  - **Left:** the daily local copies (`WAYPOINT_BACKUP_DIR`) hold the database and the OPAQUE
    setup, server key and name key unencrypted, written with default file permissions; whoever
    reads them can run offline password guesses, read email addresses and reports, and make
    ledger name labels (finding L7). The backup key sits in `deploy/secrets/offsite.env` on the
    same computer, so off-site sealing protects against the storage company, not against someone
    on the computer.
  - **Severity:** low (the computer itself is trusted).

### 4.17 The owner's review page and its token

- **Threat:** someone else uses the review page to hide items, suspend people or make invite
  codes.
  - **Stops it today:** its own port, published on 127.0.0.1 only; the tunnel forwards only 8787;
    a 128-bit random token compared in constant time; the Host header must name this computer, so
    another web page cannot reach it by DNS rebinding; a strict Content-Security-Policy,
    no-referrer, no framing; every action is a POST carrying the token; it refuses on a cluster
    copy (`server/src/admin_web.rs`). It never shows sealed content.
  - **Left:** the token is in the address, so it lands in the browser history, and new invite codes
    are put in the address too (accepted earlier as L1 of the 2026-11-07 audit). The token file is
    written with default permissions (finding L7). The tunnel container shares the server's
    network, so only the Cloudflare dashboard's settings keep 8788 off the internet (finding L13;
    the token still stands in the way).
  - **Severity:** low.

### 4.18 A malicious node in the collective

- **Threat:** a node drops, delays, replays or forges writes, or splits the ledger.
  - **Stops it today (cluster, off by default):** a write counts only once a majority holds it;
    log entries carry their term and the term before them; a node holding different entries is
    refused; node requests are signed and checked against the configured keys; HTTPS only, no
    redirects; names checked against the node's own schema before any SQL (`server/src/cluster.rs`
    `known`); phones verify signatures on items, so a node cannot forge content or un-hide. A
    node that is not a copy reads nothing sent to the cluster's route, a copy checks the
    primary's signature before it reads the body, and it passes an upload on only for someone
    signed in (2026-12-01).
  - **Left:** all project nodes share the OPAQUE setup and name key, so any node can run offline
    guesses and make name labels. Sessions and device trust are shared too (a sign-in on one is
    good on all, `cluster.rs`), so a session token stolen from one node works on every project
    node until it expires or is signed out. No witnesses yet, so the primary could equivocate on the ledger.
    No outside nodes until placement exists, by design.
  - **Severity:** low while all nodes are the project's own.

### 4.19 Supply chain

- **Threat:** a dependency, base image, model file or build tool is malicious or vulnerable.
  - **Stops it today:** exact versions in `Cargo.lock` and `pubspec.lock`; a licence allow list
    (`deny.toml`); an OSV check script (`tools/osv-check.js`); pinned versions for the riskiest
    crates (`tract-onnx`, `zip`, `flate2`, `rusty-s3`); models shipped with the app, no download at
    run time; no third-party analytics or crash SDKs.
  - **Left:** `ml-kem` and `ml-dsa` have never been independently audited (ADR 0002); the hybrid
    design means the classical half still protects. Docker base images are pinned by tag, not
    digest (finding L12). Reproducible builds and signed releases are not set up yet.
  - **Severity:** low to medium (unaudited post-quantum halves, mitigated by hybrid).

### 4.20 Maps, routing and other open endpoints

- **Threat:** anyone uses the open map endpoints to fill the disk or make the server fetch for
  them.
  - **Stops it today:** per-address hourly limits for new squares, path files and whole map files,
    an overall cap on waiting work, and storage caps on path data and on filling out map blocks
    (`server/src/maps.rs`, `tiles.rs`, `routing.rs`, `ratelimit.rs`). Whole map files are sent a
    piece at a time, and their hourly limit holds against requests sent together (2026-12-01).
    Map squares in 500 km blocks so a request says little about where someone is.
  - **Left:** the server and Cloudflare see which map tiles an address looks at (accepted, ADR
    0013). The per-address tables are cleared entirely when 100,000 addresses are being tracked,
    so someone with very many addresses can reset every limit (finding L2). A map square a
    phone asks for is still cut past the map storage cap, so there is no total cap on those: the
    per-address hourly limit is what holds back someone asking for square after square.
  - **Severity:** low.

### 4.21 A future quantum attacker

- **Threat:** traffic and stored data recorded now are decrypted later.
  - **Stops it today:** key exchange is hybrid X25519 plus ML-KEM-768 and signatures hybrid
    Ed25519 plus ML-DSA-65, both halves required; symmetric keys are 256-bit; formats are
    versioned.
  - **Left:** the ledger's VRF name labels are classical, so a quantum attacker could list names;
    OPAQUE and TLS are classical (TLS protects only metadata here).
  - **Severity:** low.

### 4.22 One account, or anyone, filling or stalling the server

- **Threat:** someone uses up the disk, the memory or the database lock for everyone.
  - **Stops it today:** a share per account for backups, photos and videos, and for everything
    else it writes (signatures and rows counted); a most number of each kind of thing per account
    (`server/src/room.rs` `check_count`); a budget for the whole server; uploads are refused
    before their body is read when the sender is not signed in; a page of posts is cut by size
    as well as by count; adding up what is kept reads only indexes (2026-12-01).
  - **Left:** many accounts together can still use up the server's budget; the total is added up
    once a minute, so room freed by deletions is noticed a minute late; the account download is
    built whole in memory (signed in only, bounded by the account's shares); a page of posts is
    still encoded while the database lock is held.
  - **Severity:** low.

## 5. Known limits, said plainly

- A follower who has seen something keeps it; removing them protects only what comes next.
- A lost password and a lost recovery key (with no passkey) means private data is gone.
- Whoever holds the server's database and OPAQUE setup can guess passwords offline, slowly.
- The server sees metadata: who is in which club and chat, who watches whose live share, when
  people post and sync, rough sizes, network addresses while connected, and email addresses
  people add. The full list is `docs/what-the-server-sees.md` (with the gaps in finding L4).
- Until the signed node list and witnesses exist, a malicious server can substitute keys for a
  person the phone has never seen, and could show different ledger histories. The ledger check of
  someone else's keys (a reset, an older head) holds only against an honest node on first contact:
  a malicious node can serve a fresh Create, a shortened list or no entries (review finding C4).
- A thief who has the unlocked phone and the password can take the account.
- Five accounts, however new, can hide anyone's segment time by flagging it, with no appeal
  (accepted 2026-12-01).
- Ledger proofs are open to anyone and cost the server more as the ledger grows; only the
  per-address request limit holds this back (accepted 2026-12-01).
- Moderation by reports can be gamed by long-standing members acting together; the owner's
  review is the backstop.
- The content check misses things and can be wrong; it never hides or punishes anyone alone.
- A profile under a child-safety hold whose owner deletes the account can no longer be reported by anyone new: the hold runs its 30 days on the reports it has, then lapses and its copy goes, unless three members already confirmed it (decided 2026-11-26: nothing is kept beyond what the law requires).
- Reports carry no content of sealed items: what older apps sent is dropped since 2026-11-25, so
  a report of a sealed item counts only by its reporter's standing.
- Contact discovery by phone number (PLAN.md 4.6) is not built; when it is, an owner who is also
  an attacker can test chosen numbers within the query budget.
- A compromised phone or operating system defeats every protection on that phone.
- Nothing here has had an independent audit.

## 6. Open items by severity (2026-11-17)

- **Medium:** M1 (QR-approved phones count as a fresh sign-in), M2 (child-safety holds did not keep the evidence; closed since), M3 (release signing falls back to the debug key, which passkeys trust; closed
  2026-12-01), M4 (report reveals cannot be checked), first-contact key substitution until the node list and
  witnesses exist, offline password guessing by whoever holds the server's secrets.
- **Low:** L1 to L14 in the release check, and the accepted limits above.
- Nothing critical or high is known today.

## 7. What would change this model

- Outside nodes holding private data (placement): every node then becomes a party to defend
  against, and the shared OPAQUE setup must split per node (`docs/design-collective.md`).
- Moderation switched on: M2 must be fixed first, and the thresholds tuned.
- Contact discovery by phone number or email.
- A watch app (Stage 6): a new device class with its own keys and storage.
- iOS: its own Keychain, backup and notification rules.
- Leaving Cloudflare in front of the server.
