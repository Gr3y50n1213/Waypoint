# Finishing the server (decided 2026-11-03)

The visionary's decisions:
- **Scope:** one server with every feature the app will need, built now. Federation and the storage pool (PLAN.md 6, 6.1) come later, but every ID, signature and key epoch is already designed so they slot in without schema changes.
- **Hosting:** a computer at home, reached through a web domain with **Cloudflare** (a Cloudflare Tunnel, so no ports are opened on the home network).
- **Push:** content-free wake-up pings. UnifiedPush works now; Google's service switches on once a Firebase project exists (through a small push relay that holds the Google credentials).
- **Email:** built, off until a mail provider is configured.

## What Cloudflare sees (honest)
Cloudflare ends the HTTPS connection, so it sees request paths, sizes, times and IP addresses, the same metadata the server sees. It does not see activity content, keys or passwords: those are end-to-end encrypted or never sent (OPAQUE). Profile text and public photos are readable by it, as they are public by the owner's choice. This is written in `what-the-server-sees.md` and the Privacy center.

## Stages (each one is tested and committed on its own)
| # | Stage | What it adds |
|---|---|---|
| S1 | Foundation | Config file plus environment, schema versions and migrations, per-IP limits (trusting Cloudflare's client address only when told to), structured operational log with no user data, backup and restore, `doctor`, admin stats with no content, signed transparency manifest, Dockerfile, Compose file with Cloudflare Tunnel, host guide |
| S2 | Follower keys | Audience key epochs: the owner uploads a group key wrapped to each approved follower's identity keys and signed; followers fetch theirs; removing a follower marks the epoch for rotation |
| S3 | Shared activities and the Feed | Posts (activity, route, note) for an audience (followers, public, club), stored as ciphertext except public ones; chronological feed; edits and deletion tombstones |
| S4 | Cheers, comments, notifications | Cheers and comment threads (comments encrypted to the post's audience); a metadata-only notification inbox; push pings |
| S5 | Messages | Direct and small group conversations with key epochs, ciphertext messages, read markers the user can turn off, mute |
| S6 | Clubs and events | Club identity from its own key, signed membership and admin grants, join requests, public or private clubs, club posts, events and RSVPs, the anchor field |
| S7 | Segments, leaderboards, routes, challenges | Public segments, signed segment efforts and leaderboards, flagging, public routes, challenges with signed entries |
| S8 | Push and email | Device push registration (UnifiedPush endpoints, relay for Google), the push dispatcher; optional email with one-time code verification over SMTP |
| S9 | Safety and administration | Reports (public content, or encrypted content revealed by its recipient), admin actions (hide public content, suspend, invite codes, registration modes), mute |
| S10 | Export and deletion | `GET /v1/me/export` returns everything the server holds about the account; deletion covers every table |

The app screens for these features come later and each will get a wireframe first (CLAUDE.md UI process). The API is documented in `docs/api/social-api.md` and `docs/api/account-protocol.md`.

## Status (2026-11-03): all ten stages built and tested
Every stage above exists on the server, with end-to-end tests that use the real OPAQUE client, real identity keys, real envelopes and real signatures (`server/tests/`: accounts, audience, posts, clubs, platform). Not yet done:
- **The Docker image has not been built here** (no Docker on this computer). Build it on the home server: `docker compose -f deploy/docker-compose.yml up -d --build`.
- **The Google push relay** is a separate small service, not written yet; UnifiedPush works without it.
- **Email** has been tested with the built-in test outbox, not a real mail provider.
- **The app** uses accounts, sync, devices, profiles and identity keys so far. Follower keys, posts, the Feed, comments, clubs, messages, segments, push and email have no screens yet.
- **Federation and the storage pool** (PLAN.md 6, 6.1) are later by decision; ids, signatures and key epochs are ready for them.
