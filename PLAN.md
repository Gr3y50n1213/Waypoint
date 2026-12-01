# PROJECT PLAN — Working title: "Waypoint"

A free, open-source, self-hostable fitness-tracking network. Feature-parity goal with Strava, but anyone can run a server, and servers can never read user data. Written for Claude Code to implement. Read the whole file before starting; follow the working rules in section 12.

---

## 1. Vision and non-negotiables

1. **Free for users, forever.** No ads, no tracking, no paywalled features. Funded by donations/volunteer hosts.
2. **Zero-knowledge servers.** A server host (including the project creator) must not be able to read activity data, GPS tracks, health metrics, messages, or private profile fields. Servers store ciphertext only.
3. **Anyone can host.** One small program, runs on Linux, Windows, macOS, Raspberry Pi, via Docker or a plain binary.
4. **Users are not trapped.** Identity is a keypair the user owns. Users can move servers, export everything, and import from other apps.
5. **Feature parity, own identity.** Replicate the capabilities of mainstream fitness-social apps, but do NOT copy their branding, trade dress, logos, or trademarked feature names (e.g. do not use "Summit", "Relative Effort", "Flyby", "Beacon", "Year in Sport"). Use plain descriptive names.
6. **Be honest about limits.** Some features (public leaderboards) require data to be visible by design. These are explicit, opt-in, and clearly labeled in the UI. See section 5.

## 2. Maps decision (final): OpenStreetMap stack

Do NOT use Google Maps or Apple Maps. Reasons: ToS forbids caching/storing, per-request fees, cannot be self-hosted, different look and data per platform, and every map request leaks user location to a third party.

Stack:
- **Map data:** OpenStreetMap, packaged as **Protomaps PMTiles** (single-file vector tiles served as static files with HTTP range requests; trivial for any host, works offline).
- **Renderer in clients:** MapLibre (MapLibre Native on mobile, MapLibre GL JS on web).
- **Routing:** Valhalla (self-hosted, supports run/bike/walk/hike profiles and elevation) as the optional server-side module; also bundle on-device routing for offline where feasible. Evaluate BRouter as lighter alternative for hosts on small hardware.
- **Elevation:** open DEM data (Copernicus / SRTM) packaged as tiles; client can also use barometer if present.
- **Geocoding/search:** Photon or Nominatim self-hosted, OR on-device search over downloaded regions. Queries leak intent, so proxy through the user's home server and never forward user identity.
- **Never** point production clients at openstreetmap.org tile servers (usage policy forbids it). Hosts serve PMTiles themselves or users download regions.
- **Offline regions:** user downloads a region before a trip. Required feature.
- Attribution to OpenStreetMap contributors must be visible (license requirement).

## 3. Architecture overview

```
 [Client apps]  <--HTTPS/WS-->  [Home server]  <--federation-->  [Other servers]
  iOS/Android/Web               ciphertext store                   replicate PUBLIC
  Rust core does all            + public index                     discovery data only
  crypto/parsing/stats          + optional modules
```

**Principle: all intelligence lives on the client.** Servers are dumb, replaceable storage and message relays. Statistics, charts, route analysis, heatmaps, segment matching of private data all run on the user's device.

### 3.1 Tech stack (decided; do not swap without writing an ADR)

- **Core library: Rust** (`waypoint-core`). Contains crypto, key management, sync engine, FIT/GPX/TCX parsing and writing, stats and training-load calculations, segment matching, local DB layer. One codebase shared by all clients and (where sensible) the server.
- **Clients:** **Flutter** UI (iOS, Android, Web, plus desktop later) calling the Rust core via `flutter_rust_bridge`. Native platform code (Kotlin/Swift) only for background GPS, BLE sensors, HealthKit, Health Connect, foreground services, push.
- **Server:** Rust (`waypoint-server`), single static binary, Docker image provided. Storage: SQLite by default (zero config), Postgres optional. Blob storage on local disk by default, S3-compatible optional.
- **Local client DB:** SQLite (via the Rust core), encrypted at rest with a key from the OS keystore.
- **License:** AGPL-3.0 for server and core (prevents closed forks of the network); permissive license for protocol spec documents.

## 4. Security and cryptography design

**Rule: never invent cryptography.** Use audited libraries only (libsodium bindings, RustCrypto crates, `ml-kem`/`ml-dsa` implementations or liboqs, `opaque-ke`). Write the threat model (`docs/threat-model.md`) BEFORE writing crypto code. Budget an external audit before any public launch.

### 4.1 Primitives
- Symmetric encryption: XChaCha20-Poly1305 or AES-256-GCM (256-bit keys are already quantum-resistant for symmetric use).
- Key exchange: **hybrid X25519 + ML-KEM-768** (combine secrets via HKDF so security holds if either holds).
- Signatures: **hybrid Ed25519 + ML-DSA-65.**
- Password handling: **OPAQUE** (augmented PAKE) so the server never sees the password or a password-equivalent. Argon2id for client-side key stretching.
- Hash/KDF: BLAKE2b / SHA-256, HKDF.

### 4.2 Identity and keys
- Account identity = long-term hybrid public key set. Username is a human-readable alias bound to the key; the key is the real identity.
- Account master key derived from password + a random secret. Also offer a **recovery phrase** (generated at signup, user must confirm they stored it). Lost password and lost phrase means lost data; say this plainly in the UI.
- Multi-device: new device is authorized by an existing device (QR code / short code), which wraps the account key to the new device key.
- **Login must feel like any normal app (visionary requirement).** The user sees a standard "create account / log in" screen with a username (or email) and password, on any device. Under the hood: OPAQUE authenticates without the server ever receiving the password, and the password (stretched with Argon2id) unlocks the user's encrypted key bundle downloaded from the entry node. Every activity, route, message, and photo is encrypted on the device with hybrid post-quantum key exchange (X25519 + ML-KEM-768) and symmetric 256-bit keys before it leaves the phone. The user does nothing extra.
  - **Honest tradeoff, shown plainly in the UI:** because nobody (not even the server) can read the data, nobody can reset a forgotten password and still recover the data. So signup offers, in order of friendliness: (1) a printable/savable **recovery key** the user must confirm they saved; (2) **passkey / device biometric** login on devices already authorized; (3) optional **trusted-contact recovery** (the key is split with threshold secret sharing among 3 to 5 friends who approve a recovery together). If the password is lost and none of these exist, the encrypted data is gone, though public profile data and the account name can be re-created.
  - **Email is optional** and used only for notices and server-side account verification, never for decrypting anything. "Sign in with Google/Apple" is NOT offered for the data key, because the identity provider would not be able to hold the secret without weakening the model; it may be offered later only as a convenience for the account name, never as the key.
  - Rate-limit and lock out online guessing at the entry node; use Argon2id parameters tuned per device; support password change without re-encrypting all data (wrap a random master key with a password-derived key).

### 4.3 Data encryption model
- Every activity gets a random **data key**. Activity blob (GPS stream, sensor streams, metadata, photos) is encrypted with it and uploaded.
- The data key is wrapped (hybrid KEM) for: the owner, plus each audience member allowed to see it.
- **Audiences:** private (owner only), followers, specific people, club. For followers, use a per-user "follower group key" that is rotated whenever a follower is removed; new activities use the new epoch.
- Revoking access cannot un-share what was already decrypted. Document this limitation in the UI.
- Feed items, kudos, and comments are encrypted to the audience of the parent activity. Comment authenticity via signatures.

### 4.4 What servers CAN see (be honest in docs and in-app)
Account public keys, approximate blob sizes, timestamps, IP addresses (unless user routes via Tor/VPN), and the social graph edges unless hidden by the mitigations below. Mitigations to build over time: padding blob sizes, batching/delayed uploads, sealed-sender style delivery for follows/kudos where feasible, optional Tor/proxy support, server logs off by default and IPs not persisted. Publish a plain-language "What the server sees" page.

### 4.5 Privacy features (all client-side where possible)
- **Privacy zones:** hide start/end around home/work. Trim applied on the client BEFORE any encryption/sharing, so even followers never get the true endpoints unless user allows.
- Default every activity to private; sharing is a deliberate choice, with a global default setting.
- Per-activity map visibility, hide pace/HR/power individually.
- Hidden profile mode (not discoverable); approve-followers mode.
- Strip EXIF/metadata from photos on-device.
- Local app lock (biometric/PIN).
- Full export and account deletion (delete ciphertext on server + signed deletion tombstone propagated across federation).
- Live-location safety sharing (like a "tell a trusted person where I am" feature): end-to-end encrypted, time-limited, auto-expiring; name it "Live Share".

### 4.6 Friend discovery by phone number and contacts (visionary requirement)

Goal: "find friends from my contacts" works like any mainstream app, without the server learning anyone's address book.

**Rules (all opt-in, off by default):**
- Phone number and email are **optional** and never required to create an account. An account can exist with a username only.
- A user who adds a phone number or email chooses separately whether it makes them *findable by contacts* (default: off). Being findable is not the same as being public: only people who already have your number in their contacts can find you, and nobody can browse or list numbers.
- Contact upload is a separate, explicit prompt ("Find friends from your contacts?"), explained in one plain sentence, and can be turned off and wiped at any time.
- The server **never receives raw contacts and never stores a usable list of who knows whom.**

**How matching works (privacy-preserving):**
1. **Verify ownership** of a phone number or email with a one-time code before it can be used for discovery. SMS has real per-message cost and carriers see metadata, so verify by email and by passkey/app-based methods first; offer SMS verification only where a project-funded or host-funded SMS provider exists, and never make it mandatory. Verification only proves ownership; it is not used to unlock data.
2. **Matching uses an oblivious protocol, not plain hashes.** Phone numbers have so few possible values that simply hashing them is trivially reversed, so do NOT send hashed contacts. Use an **OPRF-based private set intersection** (the client blinds each contact; the server applies a secret key without seeing the contact; the client compares results locally), plus a per-user query budget and rate limits so nobody can enumerate the whole number space. The server stores only keyed, salted identifiers of *consenting* users, rotated periodically.
3. **Results are shown only to the person searching**, and only for matches who opted in to being findable. A match leads to a normal follow request; nothing is shared until the other person approves.
4. **Honest limit:** the best-known production systems protect contact discovery with hardware enclaves that a self-hosted volunteer network cannot assume. Our OPRF plus rate-limit design leaks much less than hashing but is not information-theoretically perfect: a server operator who is also an attacker could still test specific numbers within the query budget. State this plainly in `docs/threat-model.md` and the in-app privacy page.

**Alternatives that need no phone number (build these first, they are the privacy-best path):**
- Search by username, share a profile **QR code** or invite link, "add nearby" via short-range device-to-device exchange, club and event rosters, and tapping a friend's shared activity.
- Optional on-device "suggested people" from your own contacts and training partners, computed locally.

**Federation:** discovery queries are scoped to the user's own entry node by default; cross-server discovery works through username@server addresses and invite links, not by broadcasting contact data between servers.

**Delivery:** phone and email contact discovery ships with Phase 3 (Social), after username, QR, and invite-link discovery.

## 5. The hard problem: public/competitive features

Segments, leaderboards, public heatmaps, and discovery require some data to be visible. Rules:
- Everything is **private by default**; participation in public features is explicit opt-in per feature, shown in plain words ("Servers can see your time on this segment").
- **Segments:** a segment definition (polyline, bounds, name) is public data. Matching a user's activity against segments is done **on the client**. If the user opts in, the client publishes only a **signed segment effort**: `(segment_id, elapsed_time, date, pseudonymous or chosen display name)`. The track itself is never published.
- **Leaderboards** are computed by servers from public efforts and replicated between servers.
- **Anti-cheat (best-effort, state this honestly):** client-side plausibility checks (speed limits per sport, GPS jump detection, device-motion consistency), signed efforts, community flagging, and a trust score for devices. Cannot be perfect without seeing raw data; accept that. Optionally support "verified efforts" where the user chooses to reveal the underlying track to the segment owner/moderators.
- **Heatmaps:** personal heatmap computed on-device. Global/community heatmap is built only from opt-in contributions of aggregated, quantized, thresholded tile counts (minimum number of distinct contributors per tile; consider differential privacy noise). Never build it from raw tracks.
- **Discovery:** public clubs, events, segments, routes, and opt-in public profiles are indexed by servers and searchable across the federation.

## 6. Federation / distributed network

- **Home-server model** (Matrix/Mastodon-like). Each user has a home server but identity is the keypair, so moving servers is a re-registration plus data migration, not a loss of identity or followers.
- Servers expose a documented HTTP API (OpenAPI spec in `docs/api/`) and a server-to-server API with signed requests.
- **Phase 1 is single-server, designed so federation can be added without breaking the schema.** Federation arrives in Phase 4. Do not skip designing for it (use globally unique IDs derived from keys, not auto-increment IDs).
- Replicated across servers: public segments, public profiles, public clubs/events, segment efforts, follow requests, and encrypted blobs for remote followers (fetched from the author's home server and cached).
- Data availability: see section 6.1 (redundancy) and 6.2 (Docker hosting). The client always keeps a full local copy and can re-upload elsewhere.

### 6.1 Redundancy: a RAID-style distributed storage pool

Goal: user data survives individual servers going offline, with no host able to read it. Because every blob is already end-to-end encrypted, storing pieces on untrusted volunteer servers leaks nothing about content.

Durability layers (cumulative):
1. **Device copy:** full local copy on every user device (always).
2. **Home server:** primary encrypted store.
3. **Mirror replication (Phase 5a, simple and robust):** each blob is copied to 2 additional servers chosen by the user or automatically.
4. **Erasure-coded pool (Phase 5b, the "RAID" layer):** the encrypted blob is split with Reed-Solomon coding into **k data shards + m parity shards** (default k=4, m=2: any 4 of 6 shards rebuild the blob; tolerates 2 servers lost, 1.5x storage overhead versus 3x for full copies). Each shard goes to a different operator. Think RAID 6 across the internet. This is the same idea used by Tahoe-LAFS and similar systems; study them before designing.

Rules for the pool:
- **Placement:** pick shard holders using rendezvous (consistent) hashing over the known pool nodes, with constraints: no two shards on the same operator, prefer different regions/ASNs, never the home server for more than one shard.
- **Integrity:** every shard has a hash and an authenticated header; the client verifies after reconstruction. A malicious or corrupted shard is detected and discarded; reconstruction uses other shards.
- **Health audits:** pool nodes are challenged periodically (random byte-range hash with a fresh nonce) to prove they still hold the shard. Failed or offline nodes lose reputation and are removed after a grace period.
- **Automatic repair:** a repair worker (runs on the home server, and also on any client when online) detects missing shards and regenerates them from the surviving ones, placing them on new nodes. Repair requires the shards only, not the decryption key (parity is computed on ciphertext).
- **Fairness:** reciprocity. Each pool node stores roughly as much for others as its own users consume (soft quota with a grace margin). Users of a closed/private server can opt out of contributing but then rely on mirrors only.
- **Minimums:** erasure mode is enabled only when at least 6 independent operators exist in the pool; below that, automatic fallback to mirror replication (3 copies).
- **What a shard holder sees:** random-looking bytes, shard ID, size, and which server uploaded it. Nothing else.
- **Anonymous pool nodes (visionary requirement):** a pool node is not linked to any user account. It stores opaque shards for anyone in the network. Users never see or choose pool nodes; the client and home server place shards automatically. Host admins cannot choose which users or shards they store and cannot see what they are. Admins configure only resource limits (disk, bandwidth) and a block-list of misbehaving peer SERVERS (by public key). Everything in this section (placement, audits, repair, rebalancing, shard expiry) is fully automatic; no human step.
  - Abuse protection must be automatic and content-blind: per-peer quotas and rate limits, reciprocity accounting, proof-of-work or signed-allowance tokens (a home server vouches for its users' shard uploads), maximum shard sizes, and automatic eviction of peers that fail audits or flood storage. Without these, a fully open store can be filled by attackers at the hosts' expense.
  - Document the host-liability question (hosting encrypted data the host cannot read) in the host guide; get legal advice per jurisdiction.
  - **Users never need to run or choose a server (visionary requirement).** Most users will never host anything. The app automatically assigns each new user an "entry node" (the role previously called home server): a server run by the project or by volunteers, selected by capacity, region, and health. Signup is just "create account" with no server choice shown (advanced users can pick one). Identity is the user's keypair, so the entry node is replaceable at any time and the app can switch or migrate automatically if a node is slow, full, or offline. Design the entry-node role to be as stateless and interchangeable as possible, so any server with the role can serve any user after a signed challenge-response login. Any server can run `role = entry`, `pool`, or both. (Everywhere else in this document, "home server" means the user's current entry node, and `role = home` means `role = entry`.)
  - **Minimum resource profile (visionary requirement).** Hosts choose how much to contribute, but never below a defined floor, so nodes do not crash or degrade the network. Define the floors in `docs/host-requirements.md` and enforce them in software: `waypoint-server doctor` and startup checks refuse to enable the `pool` or `entry` role below the floor and explain why. Starting values to validate by testing (not final): pool role needs at least 20 GB committed disk, 1 GB RAM, 10 Mbps upstream, and about 90% monthly uptime; entry role needs higher RAM/CPU and uptime. Hosts can go above the floor with admin-set caps for disk, bandwidth, and CPU. Machines below the floor may run a "light" role (relay/cache only) that stores no user shards.
  - **Crash protection:** committed disk is accounted for and never over-promised; the node stops accepting new shards at about 90% disk use; bandwidth and CPU caps are enforced; background work (repair, audits) is throttled and yields to the host's normal use of the machine; real capacity is verified by audits, and nodes that consistently fall short are automatically demoted from the pool.
- **Public data** (segments, public routes, clubs) is fully replicated, not erasure-coded, since it is small and must be fast to read.
- **Deletion:** signed deletion tombstones propagate to shard holders; holders must delete within a documented window.
- **Honest limits:** if too many shards disappear before repair, data is unrecoverable from the network, which is why device copies always exist. Show a plain "Backup health" indicator in the app (device copy, home server, pool status).

### 6.2 Docker and easy hosting

> **Owner, 2026-11-13: one collective.** All servers ("nodes") work together; nobody belongs to,
> chooses or is stuck on one, and one set of rules and allowances applies everywhere (as 6.1
> says). Where 6.2 and 6.4 below speak of picking a home server, per-server registration policy,
> or a club's members' data staying on the club's own hardware, the collective model in
> `docs/plan-going-public.md` section 3 replaces them. A club's node adds capacity to the whole
> collective; its members are not tied to it.

- Official multi-arch images (amd64 and arm64, so Raspberry Pi and cheap VPSes work) published to GitHub Container Registry and Docker Hub. Images are small, run as non-root, support read-only root filesystem, include a health check.
- **Quick start must be one command plus a compose file.** Provide `docker-compose.yml` examples for: minimal home server; server + automatic TLS reverse proxy (Caddy); server + optional modules (tiles, routing, geocoding); pool-only storage node.
- **Node roles** via config: `role = entry | pool | both` (plus the low-resource `light` relay/cache role). A pool-only node stores shards for others and needs no user accounts. Resource floors and admin-set caps are described in section 6.1.
- Config via environment variables and a single config file; sane defaults; volumes for data and config documented.
- CLI helpers: `waypoint-server init`, `doctor` (checks DNS, TLS, ports, disk, clock, versions), `backup`, `restore`, `migrate`, `pool status`.
- Templates/guides for Unraid, TrueNAS, Synology, Umbrel/CasaOS, and bare-metal (systemd unit; Windows service; macOS launchd).
- Updates: versioned images, documented upgrade path, optional automatic updates, and a protocol version check so servers refuse to talk to dangerously outdated peers.
- Resource profile documented: minimum Raspberry Pi-class hardware for a small server; storage and bandwidth guidance.
- A public **server directory** (opt-in listing) so new users can pick a home server, showing region, registration policy, uptime, pool participation, and the server's signed transparency manifest (see section 16).
- **Hosting UX:** `docker run waypoint-server` works with sensible defaults. Config file for domain, storage path, quotas, registration policy (open, invite-only, closed), and optional modules (routing, geocoding, tiles). Auto TLS via ACME/Caddy-style helper. Admin dashboard shows only operational stats (storage, bandwidth, user count), never content.
- **Moderation without reading content:** hosts moderate only public content, and encrypted content that a recipient voluntarily reports (client reveals the reported item with proof of signature). Hosts can suspend accounts, block other servers, and set quotas. Spam/abuse resistance: rate limits, proof-of-work or invite codes for open registration, reputation for new accounts.

### 6.3 Clubs under federation

Principle: **a club is not tied to one server.** Members can live on any entry node, and the club survives any single server going away.

- **Club identity:** every club has its own hybrid key pair (same primitives as section 4.1). The club ID is derived from its public key, never from a server address or a counter. Founders hold the admin keys; admin rights can be delegated to other members by signed grants and revoked the same way.
- **Public clubs:** name, description, rules, join policy, event listings, and the opt-in leaderboard are public data. They are replicated across servers (same mechanism as public segments and routes), signed by the club key, and searchable from any entry node.
- **Private clubs:** posts, comments, member list, and events are encrypted to a **club group key**. Servers store and forward only ciphertext. Membership changes use the same epoch scheme as followers (section 4.3): adding a member wraps the current key for them; removing a member rotates the key so new posts are unreadable to them. State this limit plainly: removed members keep what they already saw.
- **Club anchor (coordination, not ownership):** one entry node acts as the club's anchor, the place where new posts and membership changes are ordered and first stored. The anchor is a convenience, not a requirement:
  - Every anchor action is signed by club admins or members, so an anchor can delay or drop messages but cannot forge them or read private content.
  - The club's signed state (member list, admin grants, recent posts) is replicated to a small set of other nodes, chosen automatically; members' own devices also keep full copies.
  - If the anchor goes offline for longer than a grace period, the next replica takes over automatically, or admins can move the anchor manually with one signed "move" message. Members are never asked to do anything.
  - Large clubs may spread posting across several nodes later; do not build that before it is needed.
- **Default anchor choice:** the entry node of the founder at creation time. It is changed automatically if that node is slow or unhealthy.
- **Moderation:** club admins moderate their own club (remove posts, remove members, ban). Server hosts can only act on public club listings (hide from the directory, block a abusive server); they cannot read or edit private club content.
- **Leaderboards and challenges:** club leaderboards are built only from members' opt-in signed segment efforts or signed challenge entries (section 5), never from raw tracks.
- **Before federation (Phases 3 and 4):** everything lives on the single project server, but club IDs, signing, key epochs, and the anchor concept are already implemented as above, so Phase 5 only adds replication and failover. No schema change should be needed.
- **Tests:**
  - A private club with members on 3 servers works end to end.
  - Killing the anchor mid-conversation lets the club continue on a replica with no lost posts.
  - A removed member cannot decrypt posts from the next key epoch.
  - A malicious anchor that forges or alters a post is detected and rejected by member clients.

### 6.4 Why people run servers: host incentives and sustainability

Principle: **do not rely on altruism alone.** Volunteers run servers for non-money reasons, but the project must stay reliable even if few do. Design for three layers: a funded backbone, motivated organizations, and enthusiasts.

**Layer 1: funded backbone (project responsibility, from day one).** A small number of always-on entry nodes and pool nodes run by the project, paid for by donations and sponsors (open funding page with public costs). Users' devices always keep full copies, so the network stays safe even if volunteers leave. Publish the monthly cost and funding status openly. No crypto tokens or coin-style rewards (they attract scams and regulatory trouble and do not fit a free, privacy-first project).

**Layer 2: organizations that benefit directly.** Offer a "run a server for your people" path with the tools they need:
- Running and cycling clubs, schools and teams, coaches, running stores, race organizers, gyms, companies running wellness challenges, and families.
- What they get: their members' data stays on hardware they trust, faster local sync, club admin tools (member approval, moderation, anchor for their clubs), their own signed transparency card, and control over registration (open, invite-only, closed).
- One-page setup guide per audience (club, family, school), and a Docker template that includes sensible defaults for a small group.

**Layer 3: enthusiasts and self-hosters.** Motivations: privacy conviction, supporting open software, the homelab hobby, having a useful always-on node. Make it nearly free of effort:
- One-command install, auto-updates, automatic repair and throttling so it never hogs the machine, runs fine on a spare Raspberry Pi, NAS, or old PC.
- Presence in the places self-hosters look: Unraid, TrueNAS, Synology, Umbrel, CasaOS app stores and templates.

**Built-in rewards that do not compromise the model:**
- **Reciprocity headroom:** servers that contribute verified storage and uptime earn extra storage and redundancy headroom for their own users (for example more backup copies and higher quotas). Every user still gets a sufficient free baseline and every feature; contribution never unlocks features, only extra capacity. Credit is earned only by audited proof of storage and uptime so it cannot be faked.
- **Impact dashboard for hosts:** plain numbers (data kept safe, uptime, shards held, users served) with no content. Optional public directory listing with uptime and region, shown factually, not as gamified ranks.
- **Recognition:** a public thank-you page for hosts (opt-in), and host names/links on their transparency card if they choose.
- **Optional user donations to a host:** an entry node's transparency card may carry a donation link; the app shows it as plain information, never as a payment flow inside the app, and never gates features.
- **Cost sharing:** simple guide to splitting hosting costs for a club or friend group.

**Make hosting safe, or good people will not do it:**
- Clear host guide on what a host can and cannot see (nothing readable), takedown handling for public content, and the legal question of hosting encrypted data (get advice per jurisdiction).
- Content-blind abuse protection and block-lists (section 6.1), so a host is never forced to look at user data.
- A host can leave at any time: graceful drain (the node hands its shards to others before shutting down) so quitting never harms users.

**Honest expectations:** most users will never host anything, and the number of volunteer nodes will probably be small at first. Success means a dependable funded core plus a growing group of organization-run and hobbyist nodes. Track these numbers publicly and review the plan if the pool stays below its minimum (6 independent operators) for long.

## 7. Feature list (parity target)

Implement in the order given in section 9. Use our own names.

**Recording**
- GPS recording with reliable background operation (Android foreground service, iOS background location), crash recovery (save every few seconds, resume after app kill), auto-pause, manual pause, laps, manual splits, countdown start.
- Sport types: the 7 launch sports in section 7A get full, verified support. Other types (row, ski, snowboard, kayak, climb, etc.) are added after launch through a data-driven sport-definition system; until then users can log them as "Other" with manual entry.
- Live screen with configurable data fields (pace, speed, distance, time, HR, cadence, power, elevation gain, lap data), audio cues, screen-always-on option, large-text high-contrast mode.
- Bluetooth sensors direct: heart rate straps (BLE HR profile), cadence/speed, power meters, foot pods.
- Barometric elevation where available; GPS smoothing and elevation correction using DEM.
- Manual activity entry; edit and trim activity; merge and split.
- Interval workout builder with on-screen/audio guidance.
- Watch apps (watchOS and Wear OS) and home/lock-screen widgets on both phone platforms are required features; see section 7B for the design and build order. Until they ship, rely on health/watch integration.

**Analysis (all computed on device)**
- Map with track, splits table, pace/speed, HR, elevation, cadence, power charts with zoom and hover/scrub synchronized to map position.
- Personal records and best efforts (fastest 1k/5k/10k/half/marathon, 5s/1min/20min power, etc.).
- Training load and fitness/fatigue/form model using documented open formulas (TRIMP-style, CTL/ATL/TSB). Name it "Training Load". Document formulas in `docs/metrics.md`.
- Weekly/monthly/yearly summaries and calendar view.
- Personal heatmap.
- Zones (HR, power, pace) with auto-estimate and manual set.
- Gear tracking (shoes, bikes) with mileage and replacement alerts.
- Goals (distance/time/elevation per period) and streaks.

**Social**
- Profiles, follow/follow-request, feed (chronological by default; no manipulative algorithm), likes (call them "Kudos"-style but name them plainly, e.g. "Cheer"), comments with mentions, photos on activities, activity tagging of training partners.
- Clubs (public/private), club feeds, club leaderboards, events, group challenges (distance/time/elevation, with opt-in public leaderboard).
- Notifications (see 8.4 for push).
- Blocking, muting, reporting.
- **Share card (visionary requirement): share a run or workout with its stats and route to anywhere.** Works for every sport; sports without GPS (strength, yoga, treadmill) get a stats-only card.
  - **Image card:** generated entirely on the device from the activity: route drawn on an OSM-based map (with the required "© OpenStreetMap contributors" attribution), plus the user's chosen stats (distance, time, pace/speed, elevation, heart rate, power, sport, date, PRs). Several layouts, light/dark, square and story-size formats, and a transparent overlay version to place on top of a photo. Sent through the phone's normal share sheet to any app (messages, social media, email, save to photos). No server involved, so this works even offline.
  - **Per-card privacy controls:** toggle the map, the stats, and each individual stat; choose "route shape only" with no map background or place names; privacy zones are always applied, so the start and end near home are cut off before the card is drawn. Default is the safe version, and a preview shows exactly what will be shared. Card images carry no embedded location metadata.
  - **Share link for people without the app:** optional, user-initiated link to a read-only web view of one activity. The activity stays end-to-end encrypted; the decryption key lives in the part of the URL after the `#`, which browsers never send to a server, and the web page decrypts it locally. Links can have an expiry, be revoked at any time, and the app states plainly that anyone holding the link can view that activity. Revoking deletes the server copy; it cannot un-see what was already viewed or saved.
  - **Share to followers inside the network** stays the normal audience mechanism (section 4.3); the card and the link are the "send it outside" options.
  - Delivery: image card in Phase 1 (works without any server); share link in Phase 3.
- **Stats overlay on photos and videos (visionary requirement).** The user picks a photo or video from their library (or records one), and the app draws the activity on top of it, then saves or shares the result.
  - **Photo:** the transparent card layouts from above placed on the photo; move, resize, and choose which stats show.
  - **Video:** the overlay can be static (the final stats) or **animated and synced to the activity**: the route draws itself, and live values (pace, heart rate, power, elevation, distance) change as the video plays, using the recorded timeline. Sync works by matching the clip's recording time to the activity timeline automatically, with a manual offset slider when the clock does not line up (clips from another camera, or time zone issues). Multiple clips can be joined into one video with the overlay continuous across them.
  - **Everything runs on the device**, offline, with no upload of the video anywhere. Use the phone's built-in hardware video encoders and platform media frameworks (Android Media3/MediaCodec, iOS AVFoundation) instead of bundling a heavy codec library; if a third-party codec library is ever needed, record its license and patent position in `docs/dependencies.md` first (AGPL project; avoid GPL-only or patent-encumbered bundles).
  - **Privacy:** the same per-stat toggles and privacy zones apply to the overlay (a route animation never shows the hidden start/end near home). Strip location and device metadata from the exported video by default. Show a preview of exactly what will be exported.
  - **Output:** common formats and sizes (including vertical story format and square), saved to the photo library and sent through the share sheet. Include "OpenStreetMap contributors" attribution whenever a map is drawn.
  - **Practical limits:** rendering long or 4K video is slow and battery-heavy, so export runs as a cancellable background job with progress, offers 720p/1080p choices, and warns about storage. Test on low-end Android phones, and on the iPhone through TestFlight builds.
  - Delivery: static photo overlay with the Phase 1 card work; animated video overlay after Phase 3, as its own task (it is a large feature on its own).

**Routes and discovery**
- Route builder (tap-to-draw with snap to roads/trails by sport, elevation profile, distance), import GPX, export GPX/TCX/FIT, turn-by-turn cues, offline maps, "routes near me" from public routes, round-trip route suggestions (generated with routing engine).
- Segments: create, star, explore nearby, leaderboards with filters (all-time, year, age/weight class are opt-in profile fields).
- Search for people, clubs, segments, routes across the federation.

**Data**
- Import: GPX, TCX, FIT, bulk import of another app's data-export archive.
- Export everything at any time in open formats.
- Sync from health platforms and devices (section 8).

## 7A. Launch sports (top 7) and accuracy requirements

Implement each as a **sport definition** (data-driven: allowed sensors, metrics, charts, summary fields, auto-pause rules), so adding sports later needs no core changes. Order = build order. (The 7th slot is swappable; confirm with the visionary if desired.)

| # | Sport | Subtypes | Data sources | Key metrics and rules |
|---|-------|----------|--------------|-----------------------|
| 1 | **Run** | road, trail, treadmill | phone GPS, BLE HR, foot pod, watch/health import | pace, splits (km/mi), moving vs elapsed time, cadence, grade-adjusted pace, elevation gain, auto-pause. Treadmill: no GPS; distance from foot pod, calibrated phone accelerometer, or manual entry; always label source |
| 2 | **Ride** | road, gravel, mountain, e-bike, indoor trainer | phone GPS, BLE speed/cadence, BLE power meter, FTMS trainer, BLE HR | speed, distance, power (avg, normalized, max), cadence, elevation, auto-pause. Estimated power from a physics model must be labeled "estimated". E-bike rides are excluded from public leaderboards by default. Indoor: trainer/sensor data, no GPS |
| 3 | **Walk** | casual, power walk | phone GPS, steps from Health Connect/HealthKit, BLE HR | distance, pace, steps (from health platform, not derived from GPS), low-power GPS mode |
| 4 | **Hike** | day hike, backpacking | phone GPS, barometer, offline maps | elevation gain/loss, moving vs total time, trail names from OSM, offline maps and route-following, battery-saver mode, Live Share safety feature, estimated remaining time |
| 5 | **Swim** | pool, open water | watch/health import, manual entry, GPS track for open water | pace per 100 m/yd, laps, strokes, stroke rate and SWOLF when provided by a watch. **Honest limit:** phone-only pool lap counting is not supported at launch (phones cannot track pool swims reliably); pool swims come via watch import or manual entry. Open-water GPS accuracy is limited; show a data-quality warning |
| 6 | **Strength** | gym, bodyweight | manual logging, BLE HR, health import | exercises, sets, reps, weight, rest timer, workout templates, volume load, estimated 1RM (Epley formula, labeled as an estimate), PRs per exercise |
| 7 | **Yoga and mobility** | yoga, stretching, general workout | manual, BLE HR, health import | duration, HR, notes, import from health platforms; no GPS |

**Accuracy requirements (acceptance gates for Phase 1):**
- Write `docs/accuracy-testing.md` with a repeatable protocol. Test every sport against a reference device (GPS watch or bike computer) on the same route.
- Targets: GPS distance within +/-2% of reference in open sky; elevation gain corrected with DEM data and within a documented tolerance; HR and power values must be exactly what the sensor reported (no smoothing in stored data).
- Calories, estimated power, 1RM, and training load are always labeled as estimates, with formulas in `docs/metrics.md`.
- Every activity carries a **data quality flag** (GPS gaps, jumps, missing sensor data) shown plainly to the user.
- Units: metric and imperial everywhere, switchable at any time.

## 7B. Widgets and watch apps (visionary requirement)

Both are required on both ecosystems: widgets on Android and iOS, and companion apps on watchOS and Wear OS.

### 7B.1 Phone widgets
- **Android:** home-screen widgets (Jetpack Glance / App Widgets) in several sizes. **iOS:** WidgetKit home-screen and lock-screen widgets, plus Live Activities for an in-progress recording (section 10).
- **Widget set (own design, own names):**
  1. *This week:* distance, time, activity count for the current week, with progress toward a goal.
  2. *Goal progress:* one goal with a plain progress bar and exact numbers.
  3. *Last activity:* sport, key stats, small route shape.
  4. *Training Load:* fitness/fatigue/form mini chart.
  5. *Quick start:* start a recording in a chosen sport with one tap (opens Record, pre-selected).
  6. *Streak/calendar:* week strip showing days with activity (neutral, no guilt wording).
  7. *Recording controls* (Android notification-style widget and iOS Live Activity): elapsed time, distance, pause/lap.
- **Data and privacy:** widgets read only from a small, pre-computed **summary snapshot** the app writes to shared storage (Android app storage / iOS app group). The snapshot holds numbers only, never GPS tracks, and is encrypted at rest with a key in the OS keystore/keychain (shared with the widget extension through a keychain access group on iOS). Widgets make no network calls. A setting hides widget contents on the lock screen (iOS) or shows a neutral placeholder until unlocked. Route shapes in widgets respect privacy zones.
- Update strategy: the app refreshes snapshots after each save/sync and on a schedule within OS limits; show "updated X ago" when stale. Widgets must look correct in light/dark, at all sizes, and with large text.
- Delivery: widgets 1, 2, 3, 5 with Phase 1 (they need only local data); widgets 4, 6 with Phase 3; Live Activity and recording-controls widget with Phase 1 alongside background recording.

### 7B.2 Watch apps
Native apps, because Flutter does not run on watches: **Wear OS** in Kotlin with Compose for Wear OS (build and test on the visionary's Samsung Galaxy Watch first); **watchOS** in Swift with SwiftUI and HealthKit workout sessions (built on cloud Mac runners, tested through TestFlight on a real Apple Watch; the visionary must confirm access to an Apple Watch, otherwise iOS-watch testing is limited to the simulator). Shared logic comes from the Rust core where practical (file formats, stats); UI is native per platform.

**Core design decision: the watch records, the phone encrypts and uploads.**
- The watch records sensor data and GPS locally (standalone, with the phone left at home) and stores it in a local file (FIT-compatible).
- On reconnect, it hands the file to the paired phone over the platform channel (Wearable Data Layer on Wear OS, WatchConnectivity on watchOS). The phone imports it, runs analysis, encrypts, and syncs it with the normal pipeline. The watch itself never holds account keys and never talks to a Waypoint server, so a lost watch cannot expose the account.
- Optional later: direct watch upload for cellular watches, only after a separate threat-model review of keys on the watch.

**Watch app features (own design, own names):**
1. **Record** for the 7 launch sports: sport picker, start/pause/lap/finish, auto-pause, on-wrist data pages (configurable fields), haptic and audio cues, GPS and heart rate, sport-specific data (pool lap counting and stroke data on watches that provide it, which resolves the pool-swim limit in section 7A for supported watches).
2. **Strength and yoga logging** with a rest timer and set counter.
3. **Route following** with simple direction cues for a saved route.
4. **Summary after a workout** and a sync status indicator.
5. **Glanceable surfaces:** watch-face complications (watchOS) and tiles/complications (Wear OS) showing this week's totals and goal progress, using the same snapshot idea as phone widgets.
6. **Live Share** start/stop from the wrist.
7. **Crash/battery safety:** save every few seconds, resume after reboot, battery-saver GPS mode, clear low-battery warnings.

Accessibility and design: follow each watch OS's conventions, large readable numerals, high contrast, glove-friendly buttons, same palette and wording as the phone app (UI-SPEC section 2). Support the latest two major versions of watchOS and Wear OS.

**Honest constraints:** watch GPS accuracy and battery life depend on each device; background execution rules differ per watch OS; HealthKit workout sessions on watchOS and Health Services on Wear OS are the correct APIs and must be used instead of custom sensor polling; Wear OS hardware varies widely (test the Galaxy Watch first, then others when possible).

**Delivery:** Wear OS app first (Phase 6a), then watchOS (Phase 6b), after the phone recording and sync pipeline is stable. Before then, watch workouts still arrive through Health Connect and Apple Health (section 8).

**Detailed plan (2026-11-02):** `docs/watch-plan.md` refines this section: Health Services ExerciseClient for recording, ChannelClient to send the journal file, the existing Rust recorder reused on the watch if a spike (W0) shows it runs and beats Health Services on distance, delivery steps W0 to W5 (heart rate to the phone first, then standalone recording, tiles, strength and yoga, pool swim), and the watchOS equivalents. Nothing is built; open questions for the visionary are listed at the end of that file.

## 8. Integrations (do on-device wherever possible)

**Key principle:** server-side OAuth integrations would let our server (or a third party) see plaintext data, which breaks the privacy model. Therefore: **integrations run on the client**, which pulls data, then encrypts it before upload. Where a vendor only offers server-to-server webhooks, provide an OPTIONAL "bridge" that the user can self-host or accept transiently, with a clear in-app warning that the bridge briefly sees plaintext; the bridge must immediately encrypt to the user's public key and keep nothing.

### 8.1 Platform health
- **Apple Health (HealthKit):** read workouts, routes, HR, steps, sleep; write workouts back. iOS only, on-device.
- **Android Health Connect:** read/write equivalent data. (Google Fit APIs are being retired; do not build on them. Verify current status before starting.)

### 8.2 Device ecosystems (verify each API's current terms; several require developer-program approval)
- **Garmin:** the official Garmin Connect developer APIs require a business application and approval. Do not block the project on this. Priority path: (1) FIT file import (manual and via file share), (2) Garmin data arrives through Apple Health / Health Connect, (3) apply for Garmin developer access in parallel, (4) optional later: a watch app via Connect IQ.
- **Wahoo, Polar (AccessLink), Suunto, Coros, Fitbit/Google, Amazfit/Zepp:** evaluate each API's terms and OAuth model; implement as client-side sync where allowed. Treat each as its own task with its own acceptance test.
- **Direct file import** from any device that writes FIT/GPX/TCX is the universal fallback and must be excellent.
- **Bulk import of Strava export archive:** required feature to help people migrate.

### 8.3 Sensors
BLE standard profiles (Heart Rate, Cycling Speed and Cadence, Cycling Power, Running Speed and Cadence, FTMS for trainers). ANT+ only if hardware support is feasible (mostly Android with ANT radio); lower priority.

### 8.5 Connector parity with Strava (visionary requirement: support everything Strava supports)

Goal: every device, platform, and app that connects to Strava also connects to Waypoint, inbound (get activities in) and, where the other party allows it, outbound (send activities out). Source list taken from Strava's public compatibility page, checked November 2026; re-check at the start of Phase 6 because the list changes.

**Connector list (each is its own tracked task with its own acceptance test, in `docs/connectors.md`):**
- **Watches and wearables:** Apple Watch, Wear OS (incl. Samsung Galaxy Watch), Garmin, COROS, Polar, Suunto, WHOOP, Oura, Withings, Fitbit/Google, Amazfit/Zepp, Huawei Health, Samsung Health, Fi Collar.
- **Bike computers and sensors:** Wahoo, Hammerhead, Bryton, CATEYE, Sigma, SRM, Stages, XOSS, Magene, MIO, iGPSPORT, Trackhead.
- **Indoor and smart trainers:** Zwift, Tacx, TrainerRoad, Wahoo SYSTM, ROUVY, FulGaz, Kinomap, iFIT, Peloton, Apple Fitness+, F45, lululemon Studio.
- **Other fitness platforms and apps:** MapMyRun/MapMyRide, Nike, Runkeeper, Carv, trimm, FORM swim goggles, and any app that exports GPX/TCX/FIT.

**Four connection methods, used in this priority order per brand:**
1. **Platform health layer (on-device):** Apple Health and Android Health Connect. Many watches and apps already write into these, so one integration covers many brands. Known gaps: Apple Health sync is limited to what the source app writes; GPS routes and some metrics may be missing. Test each brand to see what actually arrives.
2. **Direct vendor API (on-device OAuth):** the app signs the user in to the vendor (Garmin, Polar, Suunto, COROS, Wahoo, WHOOP, Oura, Withings, Fitbit/Google, etc.), stores the vendor token encrypted on the device, pulls activities directly from the phone, then encrypts them before upload. The Waypoint server never sees the vendor token or the plaintext.
3. **Connector Gateway (optional, for vendors that only push data to a server webhook):** many vendors (Garmin Health/Activity API, Polar AccessLink, Suunto, COROS, Wahoo) deliver data by pushing to a registered server, not by letting a phone pull it. A gateway is a small, open-source, stateless service that receives the push, immediately encrypts the payload to the user's public key (hybrid post-quantum), puts the ciphertext in the user's mailbox, and keeps nothing else. Honest limit: the gateway briefly sees plaintext in memory, so (a) it must be audited and reproducibly built, (b) anyone can self-host their own, (c) the app tells the user plainly "this connector briefly passes through a relay", (d) the user can choose manual file import instead. Never write plaintext to disk or logs. The gateway holds only a vendor-user-ID-to-public-key mapping.
4. **File import/export:** FIT, GPX, TCX from any device or app, plus bulk-archive importers (including Strava's export archive). Must be excellent because it is the universal fallback.

**Outbound (Waypoint to others):** write finished workouts back to Apple Health and Health Connect; export FIT/GPX/TCX; upload to other services where their terms allow it (e.g. Garmin, Strava, and similar sites). Treat every outbound upload as a user-initiated, clearly labeled share to a third party, since the data leaves the encrypted network.

**Hard external constraints (cannot be solved by engineering; plan around them):**
- Most vendor APIs (Garmin Connect developer program, Polar, Suunto, COROS, Wahoo, WHOOP, Oura, Fitbit/Google) require the developer to apply, sign terms, and be approved, often with a business or company identity and sometimes with user-count thresholds or fees. Waypoint is a competitor to Strava, and a vendor may refuse or restrict approval. Apply for each in parallel from Phase 2 onward; expect some to take months or be denied.
- Vendor terms can forbid storing or redistributing their data, or require a vendor logo/attribution; read each agreement and record the findings in `docs/connectors.md` before building.
- Strava's own API terms (June 2026 update) restrict what third parties can do with Strava data (limits on showing it to other users, a cap on users for the standard tier, subscription requirements for developers, and a ban on AI uses). Do NOT make a live Strava API sync a launch requirement. The Strava export archive import is the safe path for migration, and any Strava API use must be reviewed against the current agreement first.
- Some connections run through the vendor's cloud only (for example Apple Watch workouts only reach third parties through Apple Health). Where a vendor offers no third-party access, say so in the connector table rather than promising support.
- Order of delivery: file import and Health Connect/Apple Health first (Phase 1 to 2), then direct on-device APIs where approved, then the gateway (Phase 6), then the long tail of brands. Show a public, honest "Connector status" page (supported, in progress, blocked by vendor).

### 8.4 Push notifications
Use platform push (APNs/FCM) only as a wake-up signal with NO content (payload is an opaque ping; the app fetches and decrypts locally). Support UnifiedPush on Android for users avoiding Google services. Each host can optionally run a push relay; provide a default relay run by the project.

## 9. Roadmap and acceptance criteria

**The current order of work, given the hardware and servers available, is `docs/work-order.md` (2026-11-07).** The phases below keep their acceptance criteria.

Each phase ends with a demoable build and a written test report. Do not start a phase before the previous one's acceptance criteria pass.

**Phase 0: Foundations (spec, no UI)**
- Repo scaffold (section 11), CI, linting, `docs/threat-model.md`, `docs/crypto-design.md`, `docs/api/` skeleton, `docs/metrics.md`, ADR template.
- Accept: threat model and crypto design reviewed by the visionary and written so a non-expert can understand them.

**Phase 1: Private tracker (single user, offline-first, no server)**
- GPS recording that survives backgrounding, screen lock, low battery mode, and app kill (test on at least 2 Android devices and 2 iPhones, 60+ min activities).
- Local DB, FIT/GPX/TCX import and export, activity detail screen with map + charts, splits, PRs, summaries.
- OSM maps with offline regions; BLE heart rate strap.
- Accept: record a 2-hour ride and a 10k run, kill the app mid-activity and resume with no data loss, export valid GPX/FIT that opens in other tools, GPS distance within normal tolerance versus a reference device.

**Phase 2: Server and E2EE sync**
- `waypoint-server` single binary, OPAQUE login, device authorization, E2EE blob sync across a user's own devices, recovery phrase flow, account export/delete.
- Accept: a server operator with full database + disk access (test this explicitly) cannot recover any activity content; automated test proves server-stored data is indistinguishable from random without client keys; second device restores everything.

**Phase 3: Social (single server)**
- Profiles, follows/approvals, audience key wrapping, feed, cheers, comments, photos, privacy zones, notifications, blocking/reporting.
- Accept: removing a follower prevents them from decrypting new activities; privacy zone trim is verified on follower-visible data; feed works with 1,000 simulated users.

**Phase 4: Public features and discovery**
- Segments with opt-in signed efforts, leaderboards, clubs, events, challenges, route builder with routing engine, public routes, opt-in aggregated heatmap, search.
- Accept: public efforts reveal nothing but the declared fields; plausibility checks reject synthetic cheating test cases.

**Phase 5a: Federation and mirror replication; Phase 5b: erasure-coded storage pool (section 6.1)**
- Server-to-server protocol, cross-server follows, replication of public data, account migration, backup mirroring, host admin dashboard, moderation tooling, multiple-server test network (at least 3 servers in CI).
- Accept (5a): users on different servers can follow and see each other's shared activities and public leaderboards; a user migrates servers and keeps followers; blobs survive loss of the home server via mirrors.
- Accept (5b): in the CI test network (minimum 8 containers), kill any 2 pool nodes and every blob still reconstructs; the repair worker restores full redundancy automatically; a corrupted shard is detected and rejected; no pool node can read content.

**Phase 6a: Wear OS app. Phase 6b: watchOS app** (section 7B.2). Accept: a workout recorded on the watch with the phone left behind appears on the phone with no data loss, is encrypted before upload, and the watch holds no account keys.

**Phase 6: Integrations and polish**
- Apple Health, Health Connect, Wahoo/Polar/Suunto/Coros/Garmin paths per section 8, Strava archive import, interval workouts, gear, goals, accessibility audit, localization framework, external security audit, public beta.

## 10. UI and design direction

The user explicitly does NOT want a trendy "luxury/modern/AI-generated" look. Aim for **honest, practical, and warm**, like a good paper logbook or a well-made field instrument.

Principles:
- **Utilitarian clarity over decoration.** Plain flat surfaces, real borders, solid colors. No Flutter-drawn glass or glassmorphism (the one exception is real, native iOS Liquid Glass in system navigation, see below), no gradients as decoration, no glowing neon, no floating blobs, no purple-to-blue "AI" palettes, no oversized rounded-everything cards, no emoji as UI.
- **Familiar, not copied (visionary requirement).** People coming from other fitness apps should feel at home within seconds, but Waypoint must never look or read like a copy. Applies to every screen, flow, and framework decision:
  - **Keep what is conventional:** standard patterns users already know, such as a bottom tab bar, a feed of activity cards, a big start button on the record screen, a map with charts under it, splits tables, profile pages with follower counts, and share sheets. These are common ground across the whole category and across the operating systems' own guidelines, not any one app's property.
  - **Be different in the details:** our own layout, spacing, type, color palette (earthy, section 10 above), icon set, illustrations, empty-state copy, button labels, and screen-by-screen composition. Do not trace or screenshot another app and rebuild it. Do not copy exact screen layouts, signature visual devices, proprietary iconography, color schemes, or wording.
  - **Process rule:** design from the user's task ("what is this person trying to do here?") and from the wireframe/style guide in `docs/design/`, not from reference screenshots of a specific competitor. If a competitor's screen is studied for usability lessons, write down the lesson in words (`docs/design/lessons.md`) and design our own answer from that. Before Phase 1 UI is finalized, put our home, record, and activity-detail screens side by side with the best-known competitors (visionary review) and adjust anything that reads as a near copy.
  - **Where we can do better on purpose:** plainer labels, denser real numbers, no upsell clutter, calmer behavior, clearer privacy wording (see the other principles in this section). Our differences should come from those principles, not from change for its own sake.
  - Same rule for code and frameworks: use open libraries and our own implementation; never copy another app's code, assets, or text. Feature names stay plain and descriptive (section 1, item 5).
- **Words over mystery icons.** Label buttons and tabs with text; icons only as support. Use the same word for the same thing everywhere (a short glossary in `docs/ui-glossary.md`).
- **Logical, predictable structure.** Five bottom tabs at most, in this order (see 18.7): Feed, Maps (routes/segments/explore), Record (centre), Log (history, stats, training), You (profile/settings). Settings searchable. Every screen answers: where am I, what can I do, how do I go back.
- **Dense but readable.** Show real numbers and tables; don't hide data behind taps. Large tap targets for use while moving; Record screen readable at arm's length in sunlight (high contrast, huge numerals, optional glove-friendly mode).
- **Typography:** system fonts (or one well-licensed humanist sans such as a free open font) at generous sizes; tabular numerals for all stats so numbers line up.
- **Color:** a restrained, earthy palette (e.g. paper off-white, ink dark, a trail-marker orange/green accent, a map-contour tan). Light and dark themes, both first-class. Color never the only carrier of meaning.
- **Calm behavior:** no streak-shaming, no dark patterns, no engagement-bait notifications, no upsell screens (there is nothing to sell). Chronological feed. Honest empty states that explain what to do next.
- **Plain-language privacy:** every sharing control states in one sentence who can see what. A "What can the server see?" screen exists.
- **Accessibility:** WCAG AA contrast, screen-reader labels, dynamic type, reduced motion, colorblind-safe chart palettes.
- **Native on both platforms, never outdated.** The app must feel like it belongs on each OS, and keep feeling current as the OS evolves:
  - Android follows **Material 3 Expressive** (edge-to-edge, predictive back gesture, spring motion, system dynamic color as an optional theme, adaptive icons). iOS follows **Apple's design language with real native Liquid Glass** (swipe-back, native navigation and tab bars, native sheets, haptics, SF system font). Never apply Material 3 Expressive on iOS or Apple styling on Android. Prefer real native controls/system components so OS updates restyle them automatically. Details and implementation rules: `UI-SPEC.md` section 7 and the skill `material-3-expressive-flutter`.
  - Keep the app's own identity (palette, wording, layout logic) identical across platforms; let platform-specific behavior (navigation, gestures, dialogs, pickers) follow each OS.
  - Glass is allowed only as real, native iOS Liquid Glass in the navigation layer (tab bar, navigation bar, toolbars, sheets, menus), never on content, lists, cards, charts or live-recording numbers, never on Android, and never imitated in Flutter with blur or shaders. Otherwise follow the plain, utilitarian look defined above.
  - Platform surfaces for recording: Android ongoing notification and widget; iOS Live Activity, Dynamic Island, lock-screen controls; home-screen widgets for weekly stats on both.
  - Support the latest two major versions of iOS and Android at minimum; check the then-current OS versions at build time and re-test every release. Run a design review against each new OS major release.
  - Dynamic type / font scaling, dark mode, landscape and tablet layouts, and large-text accessibility are tested on both platforms.
- First deliverable for design: a low-fidelity wireframe set and a one-page style guide (`docs/design/`) for the visionary to approve BEFORE building polished UI.

## 11. Repository layout

```
/waypoint
  /core            Rust: crypto, sync, parsers (FIT/GPX/TCX), stats, segments, db
  /server          Rust: API, storage, federation, optional modules
  /app             Flutter app (iOS/Android/Web) + platform channels
    /android       Kotlin: background GPS service, Health Connect, BLE
    /ios           Swift: background location, HealthKit, BLE
  /bridge          Optional integration bridge (OPTIONAL, self-hosted)
  /docs            threat-model, crypto-design, api (OpenAPI), metrics, design, ADRs
  /deploy          Dockerfile, compose examples, systemd unit, Windows service notes
  /tests           integration, security, federation harness
```

## 12. Working rules for Claude Code

1. Build in phase order; work in small, reviewable commits; write an ADR in `docs/adr/` for any architectural decision.
2. Never write custom cryptographic primitives. Use only the libraries named in section 4 (or equivalents with an ADR). All crypto code gets unit tests with known-answer vectors and negative tests.
3. Never log or transmit plaintext user data to the server. Add an automated test that scans server code paths for plaintext user fields.
4. Keep the Rust core free of UI and platform code; platform specifics go through narrow interfaces.
5. Every feature ships with tests; GPS and sync features need simulated-track test fixtures (include GPX files for run, ride, tunnel/GPS-drop, and cheating cases).
6. Dependencies: prefer well-maintained, permissively or AGPL-compatible licensed libraries; record each in `docs/dependencies.md` with license and reason.
7. When something is uncertain (API terms, store policies, library maturity, post-quantum library status), stop and write the question in `docs/open-questions.md` instead of guessing. Ask the visionary when a product decision is required.
8. Do not copy any other app's name, branding, art, copy, or trademarked feature names. Reimplement behavior from public specs and your own design.
9. After each phase, produce a short plain-English summary of what works, what doesn't, and known risks.
10. **Official documents (2026-11-02).** `CLAUDE.md`, `UI-SPEC.md` and `AGENT-GUARDRAILS.md` are part of this plan and are read at the start of every session. For UI work the skill `material-3-expressive-flutter` is mandatory, and `docs/adr/0005-platform-design-languages.md` records the verification of Flutter support. If any of these disagree, the newest one the visionary shared wins; record the conflict in `docs/open-questions.md`. Screens use only our shared wrapper components, and no screen is built before its wireframe is approved.

## 13. Known risks (tracked, not hidden)

- Background GPS on iOS/Android is a platform minefield; budget real-device testing time early.
- Garmin and some vendor APIs gate access; file-based fallback is mandatory.
- Cheating/trust on public leaderboards is only partially solvable.
- Metadata leakage (social graph, timing, IPs) cannot be fully eliminated; document and mitigate.
- Volunteer-hosted servers vary in uptime; backup mirroring and local-first clients are the mitigation.
- Moderation of public content and illegal-content liability for hosts; provide tooling and clear host guidance (legal advice needed per jurisdiction).
- App store review and policy compliance (HealthKit, background location, privacy labels).
- Post-quantum libraries are newer; use hybrid schemes, keep crypto agile (versioned formats) so algorithms can be swapped.
- Project needs sustained funding and maintainers; plan donation/sponsor channels early.

## 14. Decisions confirmed by the visionary

- Launch sports: the top 7 in section 7A.
- Platforms (REVISED): the visionary has no Mac, and iOS apps can only be built with Apple's tools on macOS. Therefore: **develop and test on Android first** (visionary has several Android phones and a Samsung Galaxy Watch and a Fitbit). Keep all code cross-platform (Flutter UI + Rust core) so nothing blocks iOS. **iOS is built in the cloud** using macOS CI runners (GitHub Actions macOS runners or Codemagic) and distributed through TestFlight to the visionary's iPhone; this requires a paid Apple Developer account. Platform-specific iOS code (background location, HealthKit, BLE, Live Activities) is written carefully and tested on the real iPhone via TestFlight builds; expect slower iteration there. Web client after Phase 2. UI must feel native and current on both (section 10).
- Test devices: Android phones (several), iPhone (via TestFlight), Samsung Galaxy Watch (Wear OS; data via Samsung Health / Health Connect), Fitbit (verify current Fitbit/Google API and Health Connect sync status before building; do not assume).
- Server language: Rust (axum + tokio, SQLite/Postgres, single static binary). Shared Rust core for crypto, protocol, and file formats between server and clients, so there is exactly one implementation of the security-critical code.
- Name: Waypoint. License: AGPL-3.0.
- Team: solo visionary + Claude Code. See section 15 for the solo-mode plan.
- Goal: as full-featured as possible, close to mainstream apps in capability, with our own identity, free for everyone, anyone can run a server (Docker), with RAID-style distributed redundancy.

## 15. Solo-mode plan (visionary + Claude Code only)

How the plan changes versus a funded team:
- **One phase at a time, always shippable.** No parallel workstreams. Each phase ends in something real people can use. Phase 1 (private tracker) is released publicly on its own; it is useful without any server and builds an early user base and testers.
- **Boring technology, minimal custom code.** Use existing libraries for everything non-differentiating (maps, routing, parsers where mature, OPAQUE, PQ crypto, erasure coding, ACME/TLS). Custom code is limited to the product logic and glue.
- **Automate quality, since there is no QA team.** CI on every commit; unit, property-based, and integration tests; fuzzing for FIT/GPX/TCX parsers and the sync/federation protocol; a Docker-compose multi-server test network that runs nightly; simulated GPS tracks for regression.
- **Defer the expensive extras** until the core is solid: the watch apps (they are required, but built after the phone core works; see section 7B), ANT+, global heatmap, events, challenges, localization. Phone widgets are small and ship earlier (section 7B). The core (recording, E2EE sync, social, segments, federation, pool) comes first.
- **Things Claude Code cannot do alone, and the visionary must arrange:**
  1. Developer accounts: Apple Developer Program (annual fee) and Google Play Console (one-time fee); app store submission and review responses.
  2. Real-device testing: recruit beta testers (TestFlight, Play internal/closed testing). GPS and background behavior must be tested outdoors on many phones.
  3. **An independent security review of the cryptography and protocol before public launch.** This is not optional and cannot be self-done. Budget or seek an open-source security audit program.
  4. Legal basics: privacy policy, terms, trademark check on the name "Waypoint" (a common word; verify availability), guidance on hosting-liability for volunteer operators.
  5. Hosting for project infrastructure: website, docs, push relay, directory, and a few bootstrap pool nodes. Donation channel (e.g. open collective) set up early.
  6. Moderation and community: a code of conduct, report handling, and eventually volunteer moderators.
- **Realism:** this is a very large project. Phases 0 to 2 are a realistic first public milestone; the full vision arrives incrementally. Never skip security tests to go faster.

If a real team is added later, the work splits into parallel tracks after Phase 0: (1) mobile native recording and platform integrations; (2) core/crypto (needs a dedicated, experienced cryptography reviewer); (3) server, federation and pool; (4) design and UX research; (5) QA and device lab; (6) community, docs, and moderation. Phase order stays the same; phases 3 to 5 can overlap.

## 16. Additional ideas implemented by the project lead

1. **Free yearly recap**, computed entirely on-device (the kind of feature other apps put behind a paywall). Ships with Phase 3.
2. **Server transparency manifest.** Every server publishes a signed manifest (software version, log and retention policy, pool participation, registration policy, jurisdiction). The app shows it in plain language before signup and in settings.
3. **Delayed sharing (anti-stalking).** Option to share activities with followers after a delay (e.g. 30 min to 24 hours) and to hide start/end areas by default, so no one can follow a person's live position or learn routines. Live Share is the only real-time feature and requires explicit recipients.
4. **Reproducible builds and signed releases**, plus distribution outside the big stores (F-Droid, direct APK, desktop builds) so the project is not dependent on a single store.
5. **Sandboxed on-device plugins (WebAssembly)** for custom metrics, charts, and importers. No network access for plugins by default. Later phase (after Phase 6).
6. **Backup health indicator and "buddy backup":** friends can mirror each other's encrypted data on their own servers.
7. **Local training plans** from open, published templates, generated on-device, with no cloud AI and no data leaving the phone.

## 17. Remaining open questions for the visionary (original list; items 1 to 4 are now decided in section 14)

1. Which sports matter most at launch? [running, cycling, walking/hiking]
2. Priority platform first? [Android + iOS together; web client after Phase 2]
3. Final project name and license preference? [working title "Waypoint", AGPL-3.0]
4. Who is the team and budget (solo + Claude Code, or contributors)? This affects scope of Phase 5 and the security audit.

### 14.1 Update (2026-11-02): test devices and device classes
- Android test devices: a large tablet, a small tablet, a mid-range phone and a low-end phone. Shared devices are never disrupted: no installs, reboots or settings changes without the visionary's say-so.
- The UI must be clearly **tablet and iPad friendly**, and **landscape is supported on tablets only** (phones stay portrait). See ADR 0004 and the "Phones, tablets and iPad" section of `docs/design/style-guide.md`.
- The project toolchain is isolated from other projects (its own Android SDK, Gradle home and pub cache); see `BUILDING.md`.

## 18. Visionary additions (2026-11-02)

These were requested by the visionary on 2026-11-02. Where an item changes an earlier section, that section is updated too (section 10 tab order). Everything here follows the non-negotiables in section 1 (free, zero-knowledge, no copying of other apps' branding, art or text).

### 18.1 Map views (extends section 2)
- **Styles the user can switch between:** (1) **Standard**, a clean simplified road/trail map; (2) **Terrain** (the "geographic" view): hillshade, contour lines and trail detail, best for hiking and trail running; (3) **Satellite**, aerial imagery with optional labels.
- **Light and dark follow the phone's system setting** automatically for Standard and Terrain (with a manual override in settings). Satellite is imagery and is not themed, but its labels and controls are.
- **Honest constraint on satellite:** OpenStreetMap contains no imagery, and the big commercial imagery services (Google, Apple, Esri, Mapbox) forbid caching, self-hosting and offline use, which breaks section 2 and the zero-leak model. Satellite therefore uses only **openly licensed imagery**: Copernicus Sentinel-2 (free, about 10 m resolution, global), US NAIP (public domain, about 1 m), and national open orthophoto programs where available (many European countries). Quality varies by region and the app says so. Imagery tiles are packaged as downloadable offline regions like the vector map. Licenses and attribution for each source go in `docs/dependencies.md` before use. Open question: hosting cost of raster tiles for volunteer servers (see `docs/open-questions.md`).
- **Terrain data:** contours and hillshade are generated from open DEM data (Copernicus / SRTM, section 2) and packaged with the map regions.
- All styles work offline for downloaded regions, show the required "OpenStreetMap contributors" and imagery attributions, and never send the user's location to a third-party tile server.

### 18.2 Routes: community, personal, and smart (extends section 7 "Routes and discovery")
- **Community routes, shared anonymously.** Users can publish a route from their own activity or from the route builder. By default a published route carries **no author identity**: no username, no link to the original activity, no timestamps. The route is trimmed by the user's privacy zones first (the first and last stretch near home or work are removed), and the app previews exactly what will be published. Authors may opt in to being credited. Published routes are public data (section 5), replicated across servers, and searchable ("routes near me", by sport, distance, surface, elevation).
- **Popularity without tracking:** a route's "how often it is run or ridden" and the community heat shown on the map come only from opt-in, aggregated, thresholded counts (section 5), never from raw tracks.
- **Make your own:** tap-to-draw builder that snaps to roads or trails depending on sport, shows an elevation profile, distance and surface breakdown, works offline for downloaded regions, and exports GPX/TCX/FIT. Save privately, share to followers, or publish anonymously.
- **Smart suggestions that depend on the exercise** (round trips, out-and-backs and point-to-point):
  - Road running and walking: pavement and footpaths, low-traffic streets, sidewalks and park paths preferred, busy roads avoided.
  - Trail running and hiking: trails and tracks preferred, with a hilliness setting and technical-difficulty hints from OSM tags.
  - Road, gravel and mountain biking: surface type (paved, gravel, singletrack), bike lanes and low-traffic roads, avoid stairs and footpaths where bikes are banned, climb limits.
  - Common controls: target distance or time, loop vs out-and-back, flat vs hilly, avoid busy roads, prefer quiet routes, and "popular" (opt-in community heat) vs "new ground".
  - Engine: Valhalla (section 2) with a costing profile per sport, plus on-device scoring of candidates. Suggestions are generated on the user's entry node or on device without sending identity; document what the routing server sees (start point and preferences) in `docs/what-the-server-sees.md`.

### 18.3 Record screen polish and more exercises (extends sections 7 and 7A)
- A more polished Record flow: sport picker with recent and favourites, GPS-ready indicator, countdown, huge numerals, configurable data fields (pages the user can swipe), audio cues, lock-screen and wearable controls, auto-pause and lap controls that are easy to hit while moving, and a clear finish-and-review step with trimming. Designed to the style guide (section 10) and tested at phone and tablet sizes (ADR 0004).
- **Many more exercises.** The sport-definition system (section 7A) is extended well beyond the launch seven: rowing, swimming variants, skiing and snowboarding, climbing, paddling, skating, HIIT, cardio machines, team sports, plus a large **strength exercise library** (exercises, muscle groups, equipment, sets, reps, weight, rest timer, templates, 1RM estimates). The library is open data we write ourselves or take from permissively licensed sources recorded in `docs/dependencies.md`. Ship order: launch sports first, then add sports as data (no core changes).

### 18.4 Health and wearable sync (extends section 8)
- Already planned and confirmed as a priority: Apple Health, Android Health Connect, and the device list in 8.5 (Samsung Galaxy Watch via Samsung Health / Health Connect, Fitbit, Garmin, Polar, Suunto, COROS, Wahoo, WHOOP, Oura, Withings, Amazfit and others). Rings and sleep/recovery devices (Oura, WHOOP, Withings) are included for sleep, HRV, readiness and body metrics, shown in the Log under "Training" and used by Training Load.
- Order of delivery stays: file import and Health Connect / Apple Health first, then direct APIs where approved, then the gateway. The connector status page stays honest about vendor limits.

### 18.5 "You" tab: a free, better profile (extends section 7 Social)
- Profile with photo, bio, sports, optional location, and a public/followers/private visibility choice per section.
- Stats the user owns: weekly/monthly/yearly totals, personal records, streaks (never shame-based), goals, gear, Training Load fitness/fatigue/form, and the free **yearly recap** (section 16). Things other apps put behind a subscription are free here, computed on device.
- Followers, following and requests; achievements for effort, not engagement; privacy settings in one place; a "What can the server see?" page; account, devices, recovery key, and export/delete.
- **Our twist:** everything on the You tab works offline and is private by default; sharing is a deliberate choice.
- **Profile sharing:** a personal **QR code** and a shareable **profile link** (username@server style, section 6) so friends can follow with one scan or tap. Links never reveal private profile fields. Builds on section 4.6.

### 18.6 Social: feed, interactions and messages (extends section 7 Social)
- Chronological **Feed** of activity cards from people and clubs the user follows, with a map or stats preview, photos, and the audience shown.
- **Interaction buttons** with plain words and consistent glossary terms: **Cheer** (the like action), **Comment** (threads, mentions, photos), **Share** (share card, link, or to a club), plus save. No emoji used as UI.
- **Messages:** end-to-end encrypted direct messages and small group chats (same key-epoch scheme as clubs, section 6.3), with activity and route attachments, read receipts the user can turn off, mute and block. The server relays ciphertext only.
- Notifications are wake-up pings with no content (section 8.4). Clubs, events and challenges as in sections 6.3 and 7.
- "Bells and whistles" are welcome when they respect the principles in section 10: no dark patterns, no engagement bait, no algorithmic feed.

### 18.7 App structure and polish (updates section 10)
- **Tab order** (decided by the visionary, to match what people already expect from fitness apps): **Feed, Maps, Record (centre, emphasised), Log, You**. This replaces the earlier order "Record, Feed, Maps, Log, You". Clubs live under Feed and You rather than taking a tab. Button order inside screens (for example share, cheer, comment on an activity; start, pause, lap, finish on Record) follows the same familiar order.
- **Familiar but not copied** still applies (section 10): conventional placement and order are common ground; our palette, type, icons (original SVG set, no emojis), wording and layouts stay our own. A visionary review against well-known apps happens before the UI is finalized.
- A dedicated **UI polish pass** runs after the Phase 1 recorder is solid: spacing, type scale, empty states, motion, accessibility audit, and light/dark review on phone and tablet.
- Light and dark themes follow the system setting (already implemented for the app theme; maps follow in 18.1).

### 18.8 Where this lands in the roadmap
- **Phase 1 (current):** recorder, log, detail, import/export, tablet layout, tab reorder and Record polish. The offline Standard map with light/dark follows once the map renderer is integrated (needs a vector-tile renderer such as MapLibre, and map packaging).
- **Phase 1b (new, before Phase 2):** map styles (Standard, Terrain, Satellite where licensed), offline regions, route builder, smart suggestions, expanded sport and exercise library, UI polish pass.
- **Phase 3 (Social):** feed polish, Cheer/Comment/Share, profile and QR/link sharing, encrypted messages, clubs.
- **Phase 4:** published community routes, aggregated popularity, segments and leaderboards.
- **Phase 6:** health, wearable and ring connectors as already described.
