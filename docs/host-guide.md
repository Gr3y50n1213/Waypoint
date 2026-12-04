# Running the Waypoint server at home with Cloudflare

The server runs in Docker on a computer at home. A Cloudflare Tunnel connects it to your subdomain (for example `waypoint.yourdomain.com`) without opening any port on your router.

## What you need
- A computer that stays on: Windows (Docker Desktop, or Docker Engine inside WSL 2), macOS (Docker Desktop), Linux, or a NAS with Docker; Intel or ARM; at least 1 GB of free memory and a few GB of disk.
- Your domain on Cloudflare (its nameservers point to Cloudflare).
- Docker with Compose.

## One-time setup
1. **Make the tunnel.** In the Cloudflare dashboard: Zero Trust, Networks, Tunnels, Create a tunnel, type "Cloudflared". Name it `waypoint`. On the "Install connector" step, copy the long token (the text after `--token`).
2. **Point the subdomain at it.** In the same tunnel, Public Hostnames, Add: a subdomain one level under your domain (`waypoint.yourdomain.com`; Cloudflare's free certificate does not cover two levels), service type `HTTP`, URL `localhost:8787`. Save.
3. **Settings.** Copy `deploy/.env.example` to `deploy/.env`. Put in your address (`WAYPOINT_PUBLIC_URL=https://waypoint.yourdomain.com`), the tunnel token, and a backup folder (`WAYPOINT_BACKUP_DIR`).
4. **Start.** From the repository folder: `docker compose -f deploy/docker-compose.yml --profile tunnel up -d --build`. The first build takes several minutes. Leave out `--profile tunnel` when the tunnel already runs on this computer (installed as a Windows service with the token instead): the server is published on `127.0.0.1:8787` of this computer for it.
5. **Data.** It lives in Docker's `waypoint-data` volume (SQLite needs a real Linux disk, which a shared Windows or macOS folder is not). A copy goes to the backup folder every day, kept 14 days.
6. **Check.** Open `https://waypoint.yourdomain.com/v1/health`; it should say `ok`. Then run `docker compose -f deploy/docker-compose.yml exec waypoint waypoint-server doctor`: it checks the data, secrets, free disk, clock, and that your public address reaches this very server (same server key), not an old copy.
7. **Build the app for it.** Follow `BUILDING.md` at the repository root (it has the flavour and signing rules), giving your address as `--dart-define=WAYPOINT_SERVER=https://waypoint.yourdomain.com`.

## On a rented server (VPS), with its own HTTPS
For a project node on a rented Linux server. It runs with no Cloudflare in front, so no company in
the middle sees who connects (`docs/plan-going-public.md`, section 10).

**The kit in `deploy/vps/` does all of the steps below from a first-boot file, and
`deploy/vps/RUNBOOK.md` walks a beginner through them** (key-only sign-in, firewall, updates,
Docker, settings, start, check, backups, a restore drill, an uptime check, updates). The numbered
steps here are what it automates.
1. **The server:** any Linux VPS with 2+ cores, 4+ GB of memory and 80+ GB of disk. Sign in with
   an SSH key only (no passwords), turn on automatic security updates, and open only ports 22, 80
   and 443 in its firewall. Install Docker Engine.
2. **The address:** point a DNS name (an `A` record, and `AAAA` for IPv6) at the server's address.
   In Cloudflare DNS, leave the cloud grey ("DNS only"), so traffic is not proxied.
3. **Settings:** copy `deploy/.env.example` to `deploy/.env` as usual, and add
   `WAYPOINT_DOMAIN=<that name>` and `WAYPOINT_PUBLIC_URL=https://<that name>`. Leave out the
   tunnel token.
4. **Start:** `docker compose -f deploy/docker-compose.yml -f deploy/docker-compose.vps.yml
   up -d --build` (add `--profile push` only once Google push is set up, below). Caddy gets the certificate by itself within a minute and renews
   it. The node reads each client's address from the `X-Real-IP` header that Caddy sets, and
   nothing else (`WAYPOINT_CLIENT_IP_HEADER`).
5. **The owner's review page** stays on the server's own `127.0.0.1:8788`. Reach it through SSH
   (`ssh -L 8788:127.0.0.1:8788 <server>`), never through the internet.

Neither Caddy nor the node writes down requests or addresses.

## Windows without Docker Desktop (Docker Engine in WSL 2)
Install Ubuntu from the Microsoft Store (or `wsl --install -d Ubuntu`), make sure `/etc/wsl.conf` has `[boot]` `systemd=true`, then in Ubuntu: `sudo apt install docker.io docker-compose-v2`. Run the compose commands from Ubuntu, with the repository at `/mnt/<drive>/...`. WSL starts only when something uses it, so add `deploy/windows/start-waypoint.vbs` to your Startup folder (Win+R, `shell:startup`) once: it starts Ubuntu hidden at sign-in, and Docker brings the server up.

## Recommended Cloudflare settings
- SSL/TLS mode: **Full** (the tunnel is already encrypted end to end to Cloudflare).
- Turn off anything that changes responses: Rocket Loader, Auto Minify, Email Obfuscation. The API returns JSON.
- Caching: leave the default (Cloudflare does not cache API responses unless told to).
- Optional: a WAF rate-limiting rule as an extra layer. The server limits each address on its own (600 requests a minute by default, `WAYPOINT_REQUESTS_PER_MINUTE`).

## More settings (in deploy/.env)
- `WAYPOINT_REGISTRATION`: `open`, `invite` (new accounts need a code from `waypoint-server admin invite`), or `closed`.
- `WAYPOINT_SMTP_URL` and `WAYPOINT_MAIL_FROM`: turn on email codes. For example `smtps://user:password@smtp.yourprovider.com:465` and `Waypoint <noreply@yourdomain.com>`. Without them, email stays off and the app says so. The address must encrypt (`smtps://`, or `smtp://` with `?tls=required`) unless the mail server is on the same computer; otherwise email stays off and `doctor` says why.
- `WAYPOINT_PUSH_RELAY_URL` and `WAYPOINT_PUSH_RELAY_TOKEN`: Google push through the relay (next section). UnifiedPush needs no setting.
- `WAYPOINT_MAP_SOURCE` (`auto`) and `WAYPOINT_MAP_MAX_ZOOM`: let phones download map squares from your server; it cuts them from the public Protomaps build and keeps them in `data/maps`, in whole blocks of 5 by 5 squares, and cuts each again when it is 30 days behind the newest build. Maps need no account (ADR 0013). Leave the source empty to turn map downloads off.
- `WAYPOINT_MAP_STORAGE_GB` (20): disk for map squares; past it, blocks are no longer filled. Squares phones ask for are still cut up to twice this, so allow for 40 GB at the default. No square is cut with less than 2 GB free on the disk.
- `WAYPOINT_TILES_PER_MINUTE` (3000) and `WAYPOINT_MAP_FILES_PER_HOUR` (60): map requests per address, counted apart from everything else so map downloads never lock people out, and whole map files per address per hour.
- `WAYPOINT_QUOTA_MB` (1024), `WAYPOINT_MEDIA_QUOTA_MB` (2048) and `WAYPOINT_WRITTEN_QUOTA_MB` (256): room per account for backups, for photos and videos, and for everything else it writes (posts, comments, messages, events, routes, segments, segment times, challenges, clubs, keys, signed versions and deletions, each counted with its signature and a little for its row). `WAYPOINT_REQUESTS_PER_MINUTE`: requests per address per minute.
- Fixed limits per account: 100,000 backup items, 1,000 segments, 20,000 segment times (500 on one segment), 500 challenges, 100 clubs owned, 2,000 conversations started and 10 push targets (the newest are kept). Email codes: 5 an hour per account and per address written to, 10 per network address.
- Limits that stop one person flooding the server (security audit 2026-11-07): `WAYPOINT_SIGNUPS_PER_DAY` (5 new accounts per address), `WAYPOINT_STORAGE_GB` (100, all accounts together), `WAYPOINT_NEW_SQUARES_PER_HOUR` (20), `WAYPOINT_NEW_PATHS_PER_HOUR` (6), `WAYPOINT_PAIRINGS_PER_HOUR` (20), `WAYPOINT_ROUTING_STORAGE_GB` (20). 0 turns a per-address limit off. `WAYPOINT_SIGNUP_POW_BITS` (20, at most 26; 0 asks for none) is the work a phone does before an account is made. `WAYPOINT_MODERATION` (on; `off` turns off moderation by weighted reports, ADR 0028 and 0029, which leaves every report leading nowhere, since nobody reviews reports) with `WAYPOINT_BLUR_AT` 1.5 and `WAYPOINT_HIDE_AT` 3.0 (a hide also needs three different reporters). The owner's page shows report counts and what the system did, never who reported whom. `WAYPOINT_NEW_ACCOUNT_LIMITS` (on; 0 turns it off) gives accounts in their first three days lower daily limits: 10 new posts, 30 comments, 200 cheers, 30 new follows, 10 new conversations and 300 messages in any 24 hours. Registration is invite-only unless `WAYPOINT_REGISTRATION=open` is set (or `closed`); make codes on the owner's review page or with `waypoint-server admin invite`.
- `WAYPOINT_ANDROID_CERTS`: more Android signing certificates (SHA-256, `AB:CD:...`, comma-separated) allowed to use passkeys with this server, besides the official app's. No debug key is built in: test builds signed with a debug key need that certificate listed here. Passkeys need `WAYPOINT_PUBLIC_URL` to be an https address; they are off otherwise.
- `WAYPOINT_ROUTING_SOURCE`: where the server fetches path data for routes that follow paths (one file per 5 by 5 degree square, a few hundred MB each, kept in `data/routing` and refreshed weekly). BRouter's public build by default; `off` turns it off, and drawn routes then use straight lines.

## Google push (instant notifications on phones without a UnifiedPush app)
Without this, phones check for news about every 15 minutes, or at once through a UnifiedPush app such as ntfy. With it, phones with Google Play services are woken at once through Google's push service (Firebase Cloud Messaging). The wake-up carries nothing: no names, no words, no account. Google learns only that a phone was woken.

The Google key stays in a small separate service, the relay (`waypoint-server relay`, the `relay` service in `deploy/docker-compose.yml`). The main server only knows each phone's push token and asks the relay to send the wake-up.

1. **Make a Firebase project** (free) at console.firebase.google.com, signed in with the Google account that should own it. Analytics can stay off.
2. **Add an Android app** to it with the package name `org.waypoint.waypoint_app`. Download `google-services.json` and put it at `app/android/app/google-services.json` (git ignores it). Builds made after that include the settings; builds without the file simply have no Google push.
3. **Make the relay's key:** Project settings, Service accounts, "Generate new private key". Save the file as `deploy/secrets/fcm-service-account.json` (git ignores `deploy/secrets/`). Keep it private: it can send pushes to every Waypoint phone. The relay inside Docker runs as user 10001 and must be able to read it, and nobody else on the computer should: on Linux `sudo chown 10001 deploy/secrets/fcm-service-account.json && sudo chmod 600 deploy/secrets/fcm-service-account.json`.
4. **In `deploy/.env`:** `WAYPOINT_PUSH_RELAY_URL=http://relay:8790/v1/ping` and `WAYPOINT_PUSH_RELAY_TOKEN=` a long random secret (at least 32 characters, for example from `openssl rand -hex 32`). The relay uses the same value.
5. **Start it:** `docker compose -f deploy/docker-compose.yml --profile push up -d` (with `--build` after a code change). `docker compose ... logs relay` should say "listening on 0.0.0.0:8790 for project <your project>".
6. **Rebuild the app** with the file from step 2 and install it. A phone without a UnifiedPush app then shows "Right away, through Google's push service" under You, Notifications.

## Off-site backups (a locked copy somewhere other than this computer)
Volunteers' computers can hold locked copies too, instead of or as well as the storage company below: see `docs/storage-node.md` (new; not yet tried with real volunteers).

The backup service copies the database and the server's keys to the backup folder every day. It also removes safety copies made before an update or rebuild (folders whose name starts `before-`, `pre-` or `post-` and holds the date) once they are older than 30 days, which is as long as the privacy policy lets any copy live. With off-site copies on, it also locks each day's copy with a backup key and sends it to S3-compatible storage (Cloudflare R2 works on its free tier). The storage company keeps bytes it cannot open.
1. Cloudflare dashboard, R2 Object Storage: create a bucket named `waypoint-backups`. Then Manage R2 API Tokens, Create API token: permission "Object Read & Write", applied to that bucket only. Note the Access Key ID, the Secret Access Key, and the S3 address (`https://<account id>.r2.cloudflarestorage.com`).
2. Copy `deploy/offsite.env.example` to `deploy/secrets/offsite.env` and fill it in. Make the backup key with `waypoint-server offsite key` and **write it down somewhere safe**: without it no copy can be opened, and with it anyone holding a copy can. The file holds secrets, so on Linux keep it readable by you alone: `chmod 600 deploy/secrets/offsite.env`.
3. Restart: `docker compose --profile push up -d`. The day's copy goes within the hour and is retried every hour until it has gone; copies older than `WAYPOINT_OFFSITE_KEEP_DAYS` (30 by default; set it in `deploy/.env`, which the server reads too) are removed. A folder that fails the backup check is never sent. Limits: one copy is sent in one piece of at most 2 GiB (photos and backups all live in the database), and packing it holds it in memory twice; once the database passes that, off-site copies stop with "the backup is too big to send in one piece" (local backups carry on).
4. To restore on a new computer: `waypoint-server offsite list`, then `waypoint-server offsite fetch <name> <folder>`, then with the server stopped `waypoint-server restore <folder>`. With Docker the commands run inside containers; the exact ones are in `deploy/vps/RUNBOOK.md`, "Restoring on a new server".

## Reporting child-safety cases to NCMEC (after you register)
When three independent members have reported an item as a child-safety concern, the server hides it, holds it as evidence, and reports it to the US National Center for Missing & Exploited Children's CyberTipline by itself, with nobody viewing the material (ADR 0029 and 0034). This is **off** until you are registered. Cases wait in the meantime (`doctor` shows them in red), and the evidence is kept for a year.
1. Register as an electronic service provider with NCMEC (the CyberTipline reporting API; they issue a username and password; ask for their **test environment** first). This needs the operator's name and a contact address.
2. Put the password in `deploy/secrets/ncmec-password`: a file holding only the password. Git ignores the folder. The server inside Docker runs as user 10001 and must be able to read it: on Linux `sudo chown 10001 deploy/secrets/ncmec-password && sudo chmod 600 deploy/secrets/ncmec-password`. (If it cannot, `wp doctor` says the setup is wrong and nothing is sent.)
3. In `deploy/.env` set the lines shown (commented) at the end of `deploy/.env.example`: the address (start with `https://exttest.cybertip.org/ispws`), your username, and a contact email for the report.
4. Start with the extra file: `docker compose -f deploy/docker-compose.yml -f deploy/docker-compose.ncmec.yml up -d`. On a rented server `deploy/vps/dc.sh` adds it by itself once the password file exists.
5. Check: `wp cybertip check` says "ok: NCMEC accepted the login". `wp cybertip status` shows counts (waiting, stuck, failed, sent, not sendable) and never an item. `wp cybertip retry` makes waiting cases due at once and failed ones queued again after you fix the cause; a case whose finish may already have gone through is only finished, never reported a second time.
6. Only after a test report is accepted on the test server, change the address to `https://report.cybertip.org/ispws`.
What it does not do yet, and what is open for a lawyer, is in `docs/adr/0034-automatic-reports-to-ncmec.md`.

## Several nodes as one cluster (the project's nodes; plan-d3.md)
Not needed for a single server. When the project runs more than one node, they work as one: one
**primary** takes the writes in order, the others **copy** it and serve reads, and a write is
answered only once most nodes hold it.
1. Every node of the cluster uses the same `opaque-setup.bin` and `name-key.bin` (copy them from the
   first node before the others start for the first time). Each keeps its own
   `server-identity.bin`.
2. On each node, `waypoint-server node-key` prints its public node key.
3. Set `WAYPOINT_CLUSTER` on each node:
   - the primary: `primary;term=1;peer=https://b.example|KEY_B;peer=https://c.example|KEY_C`
   - each copy: `copy;primary=https://a.example|KEY_A`
4. A hand-over (by hand, like the ledger's sequencer): stop the primary; run
   `waypoint-server cluster-status` on each node and pick the one at the highest entry; give it
   `primary;term=N+1;peer=...` (one more than the highest term shown) and point the others at it
   with `copy;...`. Entries from the old term are refused from then on. A node that reports it
   holds different entries needs a fresh copy from the new primary's backup.
5. Admin commands (hide, invite, suspend) run on the primary; a copy refuses them. Upgrade the
   copies first, then the primary (a newer layout's entries are refused by an older copy).
6. To take a node out for good, start it once with `WAYPOINT_CLUSTER=single`; a database that was
   in a cluster does not start alone otherwise.
7. Nodes reach each other over https only.
With two nodes, both must be up for a write; with three, any two. Reads go on either way.
**The app does not yet use more than one node:** it knows one address and pins that node's key, so a
second node is a live copy of the data, not a stand-in for phones. Do not run a group for real until
that is built (`docs/ROADMAP.md`).
The write log keeps what any node still lacks, and a week of the rest. A **new node** (or one
that lost its data) starts from a copy of the primary's newest backup, then catches up from the
log by itself.

## Moderation (from the server's command line)
**The review page:** with `WAYPOINT_ADMIN_BIND` set (the Docker setup sets it), open the link printed by `waypoint-server admin url` in a browser on the server computer (with Docker: `docker compose -f deploy/docker-compose.yml exec waypoint waypoint-server admin url`). It shows report counts, what the system did, suspended accounts with a button to lift a suspension, and makes codes for invite-only sign-up. Reports are weighed by the system and nobody reads them (ADR 0029). It answers only to this computer and only with its secret link; the tunnel never forwards its port.

`wp admin reports` shows counts of reports and what the system did, with no names and no content; `wp admin hide post <id>` hides a public item (also comment, club, event, segment, effort, route, challenge) and `unhide` shows it again; `wp admin clear-profile <username>` removes a profile's public text and photos; `wp admin suspend <username>` ends its sessions and lets it sign in only to appeal, download its data or delete itself (`unsuspend` undoes it); `wp admin delete <username> --yes` deletes an account and what is stored for it, as its owner would (a member found to be under 18, or an account the terms close; it cannot be undone, and an older backup you restore deletes it again; while it runs, a few requests to the running server may fail or wait a few seconds); `wp admin invite 5 14` makes five codes valid for 14 days. Hosts never see sealed content.

## Everyday commands
Run these from the repository folder; `wp` below means `docker compose -f deploy/docker-compose.yml exec waypoint waypoint-server`.
- **Is it up?** `wp health` (Docker also runs this every 30 seconds).
- **Numbers:** `wp stats` (counts only, no names).
- **Back up:** automatic, once a day, into `WAYPOINT_BACKUP_DIR` (14 kept). Copy the newest folder somewhere off the computer now and then. It holds the database and the three secret files (the name key `name-key.bin` labels usernames in the ledger); **without `opaque-setup.bin` no one can log in**, so keep it with every backup and keep backups private. Each backup is written to a hidden `.<day>.partial` folder, checked (the database passes SQLite's own check and the login secret is there) and only then renamed to its day, so a failed one leaves nothing behind and is tried again the next hour; only checked folders count towards the 14 or go off site. When the last backup failed, or none is newer than two days, `waypoint-server doctor` and the owner's review page say so in red; `waypoint-server stats` shows the hours since the last good one.
- **Restore:** if the server still runs, first `docker compose -f deploy/docker-compose.yml exec backup waypoint-server deletions /backups`, so that accounts deleted since the backup are deleted again (the backup service does this every hour; the server applies the list when it next starts). Then `docker compose -f deploy/docker-compose.yml down`, remove the volume (`docker volume rm deploy_waypoint-data`), then `docker compose -f deploy/docker-compose.yml run --rm -v <backup folder>:/restore waypoint restore /restore`, and start again. Restore refuses to overwrite existing data (or a journal left beside it). Everyone is signed out by a restore and signs in with their password or passkey again, because a backup also holds sign-ins that have ended since. On Linux the server inside Docker is user 10001 and must be able to read the folder (`sudo chown -R 10001:10001 <backup folder>`, on a copy).
- **Update:** `git pull`, then `docker compose -f deploy/docker-compose.yml up -d --build`. The database records its layout version: a newer server upgrades it, and an older server refuses to start on newer data instead of misreading it. The first start of a version that adds indexes (as the one of 2026-12-01 does) takes longer on a large database.
- **Logs:** `docker compose -f deploy/docker-compose.yml logs waypoint`. The server logs one start line and errors only, never requests or addresses.

## What Cloudflare and you, the host, can see
Cloudflare ends the HTTPS connection, so it sees what the server sees: request paths and sizes, times, and visitors' IP addresses. Neither of you can read activities, routes, keys or passwords: those are end-to-end encrypted or never sent. Public profile text and public photos are readable, because their owners made them public. See `what-the-server-sees.md`.

## Safety
- The server runs as a non-root user with a read-only filesystem and no added privileges, and it is not reachable from your home network except through the tunnel.
- Keep the computer updated, and keep `deploy/.env` private (it holds the tunnel token).
- A home internet connection or power cut makes the server unreachable. Phones keep every activity, so nothing is lost; backups resume when it is back.
