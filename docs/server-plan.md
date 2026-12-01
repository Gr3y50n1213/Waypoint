# Server, accounts, sign-in and finding people: status and plan (2026-11-02)

## Update 2026-11-03: Phase 2 has started
- **Built and tested:** account creation and login with OPAQUE (the password never reaches the server), sessions, guess limiting, the encrypted key bundle, and a running server binary (health, manifest, accounts). Details: `docs/api/account-protocol.md`, ADR 0006. 40 new tests; the real binary was started and called over a socket.
- **Not built yet:** recovery key, password change, device authorisation, encrypted blob sync, export and deletion, the app side (no screen talks to the server), Sign in with Apple or Google, friends and the rest of Phase 3.
- The "What exists today" list below is the state before this update.

## What exists today (honest)
- **The server is an empty stub.** `server/src/main.rs` prints "Hello, world!". No accounts, no login, no sync, no database, no API.
- **Specs, thin:** `docs/crypto-design.md` (30 lines, key hierarchy summary), `docs/threat-model.md` (37 lines), `docs/what-the-server-sees.md` (14 lines), `docs/api/openapi.yaml` (34-line skeleton). PLAN.md sections 4, 4.6, 5, 6 hold the real design.
- **Client crypto pieces that exist:** XChaCha20-Poly1305 encryption helpers and key generation in `core/src/crypto.rs`, and the encrypted local database (key kept in the Android Keystore). This protects data on the phone only.
- **Not built at all:** OPAQUE login, device authorisation, recovery key, passkeys, key wrapping, E2EE sync, follows, feed, audiences, user search, contact discovery, Apple or Google sign-in, notifications, federation, the storage pool.
- Nothing in the app talks to a server; the Privacy center and Backup health pages say so.

## Build order (PLAN.md section 9, unchanged)
**Phase 2 (server and E2EE sync), the next big stage**
1. Finish the specs: crypto design with test vectors, the account and device protocol, the API (OpenAPI).
2. `waypoint-server`: axum, SQLite, config, health check, Docker image.
3. Accounts with **OPAQUE** (password never reaches the server), Argon2id, rate limits, lock-out.
4. Key bundle: master key wrapped by the password key; **recovery key** shown once and confirmed; device authorisation by QR or short code.
5. E2EE blob sync: each activity encrypted with its own key; server stores ciphertext; second device restores everything.
6. Account export and deletion.
7. The test PLAN.md demands: a server operator with full database and disk access cannot read any activity.

**Phase 3 (social, one server)**: profiles, follow requests and approval, audience key wrapping, feed, cheers, comments, blocking, reporting, privacy zones, notifications, user search by username, QR and invite-link friending.

## Sign-in methods and how they fit end-to-end encryption
The rule in PLAN.md 4.2: nobody but the user can decrypt, so a login provider can prove *who you are* but cannot hold *the key*.
| Method | How it works here | Notes |
|---|---|---|
| **Username and password** | OPAQUE login; the password also unlocks your key bundle | The main path. Forgotten password plus no recovery means the data is gone |
| **Email** | Optional contact and verification (one-time code), and may be used as the account name; never decrypts anything | Needs a sending domain and mail service |
| **Phone number** | Optional. Verified by code; findable-by-contacts is a separate, off-by-default choice (OPRF matching, PLAN.md 4.6) | SMS costs money per message and carriers see metadata; build email and username first |
| **Sign in with Apple, Google** | The provider's sign-in proves identity to your entry node, so you can log in with one tap. **It cannot unlock your data.** The data key is unlocked by a **passkey** (synced by iCloud Keychain or Google Password Manager) or the recovery key | This is a change from PLAN.md 4.2, which said "not offered for the data key". It stays true; the new part is offering the one-tap identity login. Needs a decision (below) |
| **Passkeys** | Device biometric login. WebAuthn's PRF extension can derive a key that wraps the master key, which gives "sign in with a tap" and end-to-end encryption together | **Not verified**: how widely PRF is supported on current Android, iOS and in Flutter. Must be tested on the real devices before promising it |
| **Trusted-contact recovery** | Key split among 3 to 5 friends (PLAN.md 4.2) | Library choice open (vsss-rs or sharks) |

## Finding people
1. Search by username; profile QR code and invite links; nearby add; club and event rosters (all work without any phone number).
2. Contact matching by phone or email using the oblivious protocol in PLAN.md 4.6, opt-in only, after the above. Its honest limit is already written in the threat model.
3. Federation (username@server) in Phase 5.

## What I need from the visionary
1. Decision: add **one-tap Sign in with Apple and Google as identity logins** with passkey or recovery key for the data key (my recommendation), or keep username, password, email and phone only (PLAN.md 4.2 as written).
2. For Sign in with Apple: the Apple Developer account (already needed for iOS). For Google: a Google Cloud project to register the app. Both are free to set up except Apple's yearly fee.
3. For email and phone verification: a sending domain for email; for SMS, a provider and a budget. I suggest email first and no SMS until there is funding.
4. Where the first project server will run, and a domain name.
5. Approval to start Phase 2 once Phase 1's remaining field tests are done (60 minute recording, measured route walk, strap), or in parallel since they need your time, not mine.
