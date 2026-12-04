# Account protocol v1 (implemented 2026-11-03: registration, login, sessions, key bundle, recovery key, password change)

Code: `core/src/account.rs`, `core/src/keys.rs`, `server/`. Tests: `core` account and keys tests, `server/tests/accounts.rs`.

## What each side knows
| | Phone | Server |
|---|---|---|
| Password | yes (typed) | **never**, not even a hash it could attack |
| Export key (derived from the password) | yes, only while unlocking | never |
| Master key (protects all data) | yes, in memory and the OS keystore | never |
| Password file (OPAQUE record) | no | yes: useless without guessing the password once per try |
| Encrypted key bundle | yes (downloads it) | yes, as ciphertext it cannot open |
| Session token | yes | only its SHA-256 |

## Names
Lower-case, 3 to 32 characters of `a-z 0-9 . _ -` (`normalize_username` in the core, used by both sides). The normalised name is bound into the credentials. Account IDs are random 128-bit values, never counters.

## Create an account (OPAQUE registration, RFC 9807)
1. Client `register_start(password)` sends `{username, message}` to `POST /v1/auth/register/start`; the server answers `{message}` (409 if the name is taken, 403 if registration is closed).
2. Client `finish` stretches the password with Argon2id (64 MiB, 3 passes). It then asks `GET /v1/auth/pow` for `{challenge, bits}` and, when `bits` is above 0, finds the first `nonce` whose SHA-256 of `"waypoint-signup-pow-v1"`, the challenge's length and the challenge, and the nonce (8 bytes, big-endian) starts with `bits` zero bits (`core/src/pow.rs`; 20 bits by default, about a second on a slow phone). It sends `{username, message, pow: {challenge, nonce}}` to `POST /v1/auth/register/finish`; the server stores the password file and answers 201 `{account_id}`. A missing, wrong, expired (10 minutes) or already used answer is 400; one answer makes one account, and an answer whose account was not made (a name just taken) may be used again. The challenge is made from nothing the server keeps (a time, random bytes and a tag only that server process makes), so a restart refuses older ones and the phone asks again.
3. The client keeps the **export key** from step 2 and, after its first login, creates the key bundle.

## Log in (OPAQUE login)
1. `POST /v1/auth/login/start` `{username, message}` → `{login_id, message}`. A name that does not exist gets an answer of the same shape, so names cannot be probed.
2. The client checks the answer. A wrong password is detected **on the client** and nothing more is sent.
3. `POST /v1/auth/login/finish` `{login_id, message}` → `{session_token, account_id, expires_ms}`. A login id works once and for 60 seconds.
4. Both sides now share a session key, and the client holds the export key.

## Guessing limits
OPAQUE lets a client with the wrong password stop after step 1, so the server cannot see a "bad password" directly. It therefore counts **every login start that is not completed** per name (real or not). Five free, then a lock of 30 seconds that doubles to a maximum of 15 minutes, with `429` and `Retry-After`. A completed login clears the count. Still to do: a per-address limit (needs the proxy's forwarded address) and proof-of-work or invite codes for open registration (PLAN.md 6.2).

## Key bundle
`master = random 32 bytes`. `wrapKey = HKDF-SHA256(export key, label "waypoint/v1/bundle-wrap-from-password")`. `bundle = 0x01 || XChaCha20-Poly1305(wrapKey, context "waypoint/key-bundle/v1/" + account_id, master)`. The context ties the bundle to one account. A wrong password, a different account or tampering all fail the same way.
- `PUT /v1/me/key-bundle` `{bundle}` (signed in, at most 16 KiB) stores it; `GET` returns it (404 until uploaded).
- Changing the password re-wraps the same master key (`keys::wrap`), so no data is re-encrypted.

## Recovery key (`core/src/recovery.rs`)
- The phone makes a random 256-bit **recovery key** and shows it once as 11 groups of 5 characters (Crockford base32: no I, L, O or U; upper or lower case, spaces or dashes all accepted). A 16-bit checksum catches typos before anything is sent.
- From it the phone derives, with HKDF-SHA256 and separate labels, a **wrapping key** (seals a second copy of the master key, bound to the account, with a different context from the password bundle so the two cannot be swapped) and an **auth token** (proves possession). The server stores the recovery bundle and **only the SHA-256 of the auth token**.
- `PUT /v1/me/recovery` `{bundle, check}` (signed in) sets or replaces it.
- **Recovering** (password forgotten): `POST /v1/auth/recover/start` `{username, auth, message}` (message = an OPAQUE registration request for the new password). A wrong key, no recovery set up and no such account all answer 401 the same way, and attempts are limited like logins. On success: `{recovery_id, account_id, message, bundle}`. The phone opens the recovery bundle with the recovery key, finishes the new password's registration and sends `POST /v1/auth/recover/finish` `{recovery_id, message, key_bundle, recovery_bundle, recovery_check}`.
- Recovering replaces the password, re-wraps the **same** master key (no data lost), **signs out every session**, and installs a **new recovery key**, because the old key's auth token was shown to the server once. The phone shows the new key to save.
- The server never sees the recovery key itself; tests scan every request and file for it.

## Password change
- Needs a **fresh login** (at most 5 minutes old, `fresh_login_ms`), so a stolen session alone cannot change the password. Otherwise 403 "sign in again".
- `POST /v1/me/password/start` `{message}` then `POST /v1/me/password/finish` `{message, key_bundle}`: OPAQUE re-registration and the same master key wrapped under the new password. Other devices are signed out; this one stays signed in. The recovery key keeps working.

## Signing out
`POST /v1/auth/logout` (signed in) ends that one session on the server, so a copied token stops working. Other sessions stay.

## Blob sync (built)
Code: `server/src/blobs.rs`, `core/src/sync.rs`, `ffi/src/sync_api.rs`, `app/lib/sync_service.dart`. Tests: `server/tests/accounts.rs` (storage), `server/tests/signed_blobs.rs` (signed headers), `core` sync and store tests, `ffi/tests/account_flow.rs` (two phones, one account).

**What is stored.** Each activity, route, strength item and the follow list is one blob; an activity's details (name, notes, sport, effort, sets) can also be their own small blob of kind `activity_info`, with an id derived from the activity's (`core/src/details.rs`, `docs/plan-e2.md`), so a rename sends no track. Since build b the phone compresses the plain bytes first (raw deflate, behind a mark inside the sealed bytes; inflating stops at 32 MiB), then pads them to a multiple of 16 KiB (256 KiB above 1 MiB), seals them with a fresh random blob key (XChaCha20-Poly1305, context `waypoint/blob/v1/<kind>/<id>`), and seals that key under the account's master key (context `waypoint/blob-key/v1/<kind>/<id>`). Binding kind and id into both contexts means the server cannot hand a phone one blob in place of another. The server keeps the ciphertext and the wrapped key and can open neither. It sees the id (a random 128-bit value), the kind word, a rounded size, and when each blob changed.

**Endpoints** (all need a session; all blobs belong to the caller's account only):
- `GET /v1/storage` returns your own use against each allowance: `{backups, media, written}`, each `{used, limit}` in bytes.
- `GET /v1/blobs?since=N` lists changes after version N, oldest first: `{items:[{id, kind, seq, size, deleted, counter, tombstone?}], next, more}`, 500 per page. `seq` is a per-account counter that rises with every change; `counter` is the item's own signed counter (0 for one made before signatures); `tombstone` is a signed deletion's header (base64).
- `GET /v1/blobs/{id}` returns `{kind, seq, counter, wrapped_key, data}` (base64). 404 if unknown, 410 if deleted.
- `PUT /v1/blobs/{id}` with `{kind, wrapped_key, data, base_seq}`. `base_seq` is the version being replaced, 0 for a new blob. A different number means another phone changed it first: 409. Over the account's storage limit: 413. Blobs are at most 16 MiB. Ids are 32 lower-case hex characters; kinds are 1 to 16 lower-case letters.
- `DELETE /v1/blobs/{id}`, with `{kind, tombstone}` (the signed deletion) from an up-to-date phone, leaves a deletion marker (the bytes are removed, the id, a new version and the signed deletion stay) so other phones learn of it. 404 if there was no such blob. A deleted id can be used again as a new blob, with a counter past the deletion's.

**Signed headers (built 2026-11-13 on branch phase-d, plan-d2.md D2.1).** A blob from an up-to-date phone is version 2: `[2]`, then its header and signature (each a 4-byte little-endian length and the bytes), then the sealed bytes. The header (postcard) holds the account ID, kind, id, a per-item **counter**, and the SHA-256 of the wrapped key (length first) and sealed bytes; it is signed with the account's identity key (label `waypoint blob header v1`). A deletion is the same header with no body.
- The server checks every version-2 blob and every signed deletion against the identity keys the account published (400 if they do not check, or none are published). A counter must go past the one stored, deletions included (409 otherwise, as for a clash). Once an item is signed, an unsigned version or deletion of it is refused (400 "this item is signed: update the app to change it"), so an older app cannot turn it back. Anything not starting with byte 2 is stored as before: made before signatures.
- The phone signs with a counter one past the highest it has seen for the item (`sync_seen` in its database, kept after the item goes and cleared only when another account signs in). It refuses, and never applies, a version or deletion whose header does not check, whose counter is below one it has seen, or that is unsigned after it saw the item signed. Its own change that wins over a listed one (edited on both, or deleted here) goes out with a counter past the listed one.
- Signing needs the identity keys open: the sync run opens them first, and leaves an item for next time if it cannot.
- **Honest limit:** this stops a node passing off an old version or bringing back a deleted item to a phone that saw the newer one. A phone that never saw the newer one cannot tell; the cluster's majority writes (D3) answer that. Older apps cannot change items once a newer app has signed them, until they are updated.
- The storage limit is `WAYPOINT_QUOTA_MB` (default 1024). Blob bytes live in the SQLite database for now; moving them to files comes with the storage-pool work.

**What a phone remembers** (`sync_state` in its own database): for each synced item, the server's version and a fingerprint (SHA-256) of the plain bytes at that point, plus the cursor and which account it last synced with; and (`sync_seen`) the highest signed counter seen for each item. Signing in as a different account clears this memory; the activities stay and go to the new account.

**A sync run** (`ServerSyncService`): pull changes since the cursor, then send what changed here, then pull again. For each change the server reports, the core decides:
- already known (our own upload): nothing;
- new, or changed elsewhere while unchanged here: download and open it;
- deleted elsewhere while unchanged here: delete it here too;
- edited here and edited elsewhere: **this phone's version is kept and replaces the other** (the later sync wins);
- edited here and deleted elsewhere: the edit wins and goes up again as a new item;
- deleted here and edited elsewhere: the deletion wins.
A 409 on upload triggers one more round, which records the clash and then sends this phone's version. Items that cannot be sent (413) or opened (damaged or from a different key) are counted and skipped, not fatal.

**When it runs:** at launch, after a login, a few seconds after a save, edit or delete, and when "Back up now" is tapped on the Account page.

**The master key after a restart.** The Rust core holds it in memory. After a login or recovery the Android layer copies it from the core into the Keystore-protected file `account.master.enc` (never through the UI), and gives it back at the next start. If it cannot, the Account page shows Backup as Off and asks for the password once. Signing out deletes it.

**Not yet:** a Wi-Fi-only option, moving blob bytes out of SQLite, and syncing anything but activities and routes (settings, photos, gear).

### Health data: the member's choice (built 2026-11-17)
Backing up health data (kinds `activity` and `activity_info`) is asked separately and can be
taken back (GDPR article 9; docs/compliance-review-2026-11-17.md 2.10).
- `GET /v1/backup/health` answers `{"on": bool}`: on unless the member said no.
- `PUT /v1/backup/health {"on": false}` empties every stored health item at once: the row keeps
  only its id, kind and counter, is marked `withdrawn`, and is left out of `GET /v1/blobs`, so no
  phone is told to delete its own copy. New health items are then refused with 403
  `{"error": "health backup is off"}`; other kinds go on as before.
- `PUT /v1/backup/health {"on": true}` lets them in again. The phone forgets what it sent
  (`sync_forget_health`) and sends everything as new with a higher counter, so an old version
  can still never be replayed.
- A stolen session token can stop the health backup, but cannot delete anything a phone holds.
- The app sends the choice at the start of the next sync run until the server has it, and
  offers health items for upload (`sync_pending {"health": true}`) only after a yes. A phone that
  gets the 403 takes the answer as its own.

## Devices and adding a device (built and checked on two devices)
Code: `server/src/devices.rs`, `core/src/pairing.rs`, `ffi/src/account_api.rs` (`account_pair_*`), `app/lib/account_service.dart`. Wireframes: `docs/design/wireframes/device-screens.html`.

**Device names.** The phone sends its manufacturer and model (for example "Samsung SM-A135U"), never the name its owner gave it: that name often holds a person's name ("Danielle's Tab"), and the server would then store it in plain text. A session with no name reads "Unnamed device". Renaming a device is a later addition.

**Device list.** Every session is a device. `POST /v1/auth/login/finish` takes an optional `device_name` (trimmed, 40 characters, no control characters). `GET /v1/devices` returns `{devices:[{id, name, created_ms, last_seen_ms, current, device?}]}`; `id` is the first 16 bytes of the session token's SHA-256 in hex, from which the token cannot be found; `device` is the fingerprint (base64) of the device key the session belongs to, when known, so the phone can find it in the ledger. `DELETE /v1/devices/{id}` ends that session (404 if it is not this account's) and stops that device key signing in with `/v1/auth/device/finish` until it proves itself again after a password sign-in (`/v1/auth/device/trust`). Taking a device out of the ledger is a `RemoveDevice` entry, signed by the identity key and another device, and needs a fresh sign-in. The last-seen time is written at most once a minute.

**Adding a device without the password** (hybrid X25519 + ML-KEM-768, ADR 0002; PLAN.md threat 8):
1. The **new device** makes fresh keys from random seeds and a random 16-byte **secret**, and sends its public keys (X25519 32 bytes, then the ML-KEM-768 encapsulation key 1184 bytes) and a name to `POST /v1/pair/start` (no account). The server answers `{pair_id, poll_token, expires_ms}` (5 minutes). The device shows a QR code `waypoint-pair:2:<pair_id>:<commitment>:<secret>` (hex), where the commitment is SHA-256 (with a label) of its two public keys. The secret travels by camera only (or by the code copied as text) and is never sent to the server. The code never holds the poll token.
2. The **signed-in device** scans it, fetches the keys with `GET /v1/pair/{id}`, and checks them against the commitment from the code. A mismatch (the server swapped the keys) stops everything. It makes an ephemeral X25519 key, runs both key exchanges, and derives a key with HKDF-SHA256 over both shared secrets and the code's secret, with the whole transcript (account id, pairing id, the new device's keys, the ephemeral key, the ML-KEM ciphertext) as context. That key seals the master key (XChaCha20-Poly1305, bound to the account and pairing ids). It sends `{eph_pub, pq_ct, sealed}` to `POST /v1/pair/{id}/approve`, which needs a login from the last 5 minutes. The server then creates the new device's session.
3. The **new device** polls `GET /v1/pair/{id}/result` with the poll token in `x-pair-token`. `pending`, `denied`, or `approved` with the session token and the three values above, handed over once. It runs the exchanges, mixes in its own secret and opens the master key. Unknown, expired and wrong-token answers are all 404. `POST /v1/pair/{id}/deny` refuses.
- If either key exchange is broken, the other still protects the master key. Tests check that mixing in a value from another pairing, tampering with any part, a low-order key, the wrong device, and the wrong account or pairing all fail, and that the master key never appears in a request or on the server's disk.
- **Only someone who saw the code can answer it** (review 2026-12-01). The server has the new device's public keys but not the secret, so an approval it makes up, with a master key of its own, does not open, and the new device keeps nothing. Someone who sees the code can still approve it from their own account (finding L5 of the 2026-11-17 release check).
- **Older apps.** A signed-in device still approves a version 1 code (`waypoint-pair:1:<pair_id>:<commitment>`, no secret; the key is derived under that version's own label), so a new device with an older app can join. A new device of this version accepts only an approval made with its secret, and an older app cannot read its code: update the signed-in device first.
- Up to 2,000 pairings wait at once; none can be started without that cap being free.

**Deleting the account.** `DELETE /v1/me` (a login from the last 5 minutes) removes the account, its password record, recovery key, sessions, devices and every blob. The name can be registered again, with nothing left from before. Local activities are not touched.

## Profiles, following and blocking (built; design in docs/social-plan.md)
Everything here is what a person chose to show. No activity data and no keys. All need a session unless said.

| Call | What it does |
|---|---|
| `GET /v1/profile`, `PUT /v1/profile` | Your own profile: `display_name` (40 characters), `bio` (200), `public`, `findable`, counts, `has_avatar`, `has_cover`, `photo_rev`. A new profile is **private and not findable**. Text is single-line; control characters, zero-width characters and direction overrides are removed. Going **public** accepts waiting requests; going **private** deletes the stored photos |
| `PUT /v1/profile/photo/{avatar,cover}` (`{"data": base64 JPEG}`), `DELETE` same | Public profiles only (409 otherwise). The server **checks the JPEG's segment headers and refuses** anything with EXIF, XMP, ICC, comments, a thumbnail, other frame types, more than 512 x 512 (avatar) or 1280 x 640 (cover) pixels, or more than 96 KiB (avatar) or 256 KiB (cover). It never decodes the picture |
| `GET /v1/people/{username}` | Another person's profile: name, `public`, `relation` (`self`, `none`, `requested`, `following`), `follows_you`. **Bio, counts and photos only for a public profile or your own.** A name that does not exist and a name that has blocked you or that you blocked get the **same 404** |
| `GET /v1/people/{username}/photo/{kind}` | The photo (base64) of a public profile; 404 for a private one or a block |
| `GET /v1/search?q=` | Findable people whose username **starts with** `q`. At least 3 characters, at most 20 results, 30 searches a minute per account (429 with `retry_after_s`), never yourself, never anyone blocked either way. `_` and `%` are plain characters |
| `POST /v1/follow/{username}`, `DELETE` same | Follow (public: at once; private: a request) or cancel/unfollow. Doing it twice changes nothing. At most 5,000 follows per account and 500 waiting requests per person |
| `GET /v1/followers`, `/v1/following`, `/v1/requests`, `/v1/blocks` | Lists (up to 500) |
| `POST /v1/requests/{username}/approve` and `/decline`, `DELETE /v1/followers/{username}` | The owner's answers to requests, and removing a follower |
| `POST /v1/blocks/{username}`, `DELETE` same | Block removes both follows and hides each from the other; unblock does not bring the follows back |

**What the server sees:** usernames, display names, bio, the two switches, the follow graph and block list, and public photos. This is the honest limit stated in the threat model: it knows who follows whom. Deleting the account removes the profile, photos, follows, requests and blocks in the same step (the database cascades), and the name can be registered again with a clean profile.

**Identity keys (built).** Each account has identity keys (`core/src/identity.rs`): X25519 and ML-KEM-768 to receive, Ed25519 and ML-DSA-65 to sign, all from one random seed. The first device with the master key makes them after sign-in and publishes `PUT /v1/me/identity` `{public, claim, sealed}`: the public keys, a hybrid signature over the keys, account id and username (the claim), and the seed sealed under the master key. The server checks the claim before storing and refuses a second, different identity (409). Other devices of the account read `GET /v1/me/identity` and open the seed with the master key, refusing it if it does not make the published keys. Others read `GET /v1/people/{username}/identity` `{account_id, public, claim}` (never the sealed seed; blocks hide it) and check the claim on the phone.

**Fingerprint and safety code.** SHA-256 over a label and the public keys. Shown as a **safety code** (the first 20 bytes as eight groups of four Crockford base32 characters) on Share profile and on someone's profile, for comparing in person.

**Profile codes.** Version 2, once the keys exist: `waypoint-profile:2:<fingerprint, 64 hex>:<username>@<server>`. Version 1, `waypoint-profile:1:<username>@<server>`, is still written before the keys exist and still read. The app opens a code only for its own server.

**Remembered keys (trust on first use).** The phone remembers each person's fingerprint the first time it sees their keys (in its own settings, key `keys:<server>:<username>`). Later views compare: the same keys, **changed** keys (a warning; no new follow or request is offered until the person checks the safety code with them and taps "The codes match; trust the new keys"), keys that **do not match a scanned code** (a warning with no way around it), or keys whose **claim does not check out** (a warning). A code scanned from someone's screen is the strongest proof and replaces an older memory when it matches. Unfollowing stays possible in every case.

**Photos on the phone.** The phone re-encodes every photo before keeping or sending it (`ProfilePhotos.kt`): decoded at reduced size, turned upright, cut to the shape (avatar 1:1 at 384 px, cover 3:1 at 1080 x 360, never enlarged), converted to the standard colour space, and written as a new JPEG at the highest quality of 82 down to 52 that fits the size limit. A re-encoded bitmap carries none of the original file's data. The copy kept on the phone is that re-encoded picture, so the owner sees their photos even on a private profile.

## The ledger and device keys (built 2026-11-13 on branch phase-d; not released)
Design: `docs/design-collective.md` sections 4 and 5. Rules: `core/src/account_log.rs`,
`core/src/ledger.rs`, `core/src/names.rs`, `core/src/device_login.rs`. Server:
`server/src/ledger.rs`, `server/src/device_login.rs`.

**What is stored**, all of it public by design: each account entry (an account ID, public keys,
a name label and a day), the label each account holds, and signed heads. Never a username: a
label is a VRF output only the name key can make.

| Endpoint | Who | What |
|---|---|---|
| `GET /v1/ledger/head` | anyone | `{head, name_key}`: the newest signed head (postcard `SignedHead`) and the name key's public half |
| `GET /v1/ledger/consistency` | anyone | proof that a newer head extends an older one |
| `GET /v1/ledger/accounts/{id}` | anyone | the account's entries, each with a proof that it is in the head |
| `GET /v1/names/{username}` | signed in | `{label, proof, account_id}`: the name's label, the VRF proof, and who holds it |
| `POST /v1/ledger/entries` | signed in | `{entry}` (base64 postcard `SignedEntry`) → `{index}` |
| `POST /v1/ledger/cosign` | fresh password, passkey or QR-approval sign-in | `{entry}` (base64 postcard `Entry`) → `{node, signature}` |
| `POST /v1/auth/device/start` | anyone | `{account_id, device}` (the device key's fingerprint) → `{login_id, challenge}`; 300 starts an hour for each address (the same for `passkeys/login/start`) |
| `POST /v1/auth/device/finish` | anyone | `{login_id, signature, device_name?}` → `{session_token, account_id, expires_ms}` |
| `POST /v1/auth/device/trust` | fresh password or passkey sign-in | `{login_id, signature}` (a challenge from `device/start`) → 204 |

**Adding an entry.** The server checks, in this order: it is the caller's own account; the day
is today; fewer than 10 entries today; it is not a Delete; a password or passkey sign-in of the
last 5 minutes, except for a first entry or a device taking itself out (403 "sign in with your
password to do this"); the signatures and the order
(`account_log::apply`); a label is the caller's own username's and no other account holds it;
a first entry names the identity keys the account already published. Errors: 400 refused, 403
not your account, 409 not the next entry or the name is taken, 429 too many today.

**What an entry does to sessions.**
- First entry, added device, reset: the session that brings it belongs to that new device from
  then on.
- Removed device: its sessions end, and so do sessions no device is known for, other than the
  caller's.
- Reset: every session but the caller's ends.

**Co-signature.** The node signs as the credential node only when all of these hold: the
session was made less than 5 minutes ago with the password, a passkey, or another device's
approval (QR code, which itself needs a fresh password or passkey sign-in on that device; never
a device key); the entry is for the caller's account, dated today, and is the next in its
chain; and it is one of two changes:
- **Add a device** (a new phone with no older phone signing for it);
- **Reset** (new identity keys and one new device, generation up by one), with the password or
  a passkey only: a reset puts out every device, so another device's approval is not enough.

The signature alone changes nothing: the entry still needs the identity key's signature (add a
device) or the new keys' signatures (reset), and is then sent to `/v1/ledger/entries`.

**Device sign-in.** The phone signs `{node fingerprint, account_id, challenge}` with its device
key (`device_login::sign`); the node fingerprint is the one the phone holds for the node it
means to reach, never one the server names. Starting reads nothing, so the answer is the same
whether or not the account or the device exists. A challenge lasts 60 seconds and is good for
one try. Every failure is the same 401.

A session made this way is an ordinary session, **except** that it never counts as a fresh
login: no password change, no approving or adding a device, no taking out another device, no
account deletion, no co-signature (403 "sign in with your password to do this").

**After a password change or recovery** no device signs in with its key any more, except the
one that changed the password (when its session belongs to a device). A device gets back in by
signing in with the new password and, within 5 minutes, answering a `device/start` challenge at
`/v1/auth/device/trust`; that session then belongs to the device. The node keeps only which
devices may sign in (`device_trust`), no times.

**Identity keys.** Once an account has entries, `PUT /v1/me/identity` accepts only the identity
the ledger names (409 otherwise). After a reset or rotation there, sending the new identity
replaces the stored one (200).

**Deleting the account** (`DELETE /v1/me`, fresh login): the node first writes a Delete entry it
signs itself, which closes the chain and frees the name label, then removes the account.

**On the phone** (`app/lib/ledger_join.dart`; the checks and signing in `ffi/src/ledger_api.rs`).
After a sign-in, once the identity keys are open, in the background and with nothing on screen:
1. The phone opens its device key, or makes one the first time. It is kept only on this phone,
   sealed under the master key (bound to `device/{account_id}`); signing out forgets it.
2. It reads `/v1/ledger/head` and pins the node key the first time (per server address); a node
   showing another key later is refused. Signed node lists replace this pin once the offline
   root key exists.
3. It reads its account's entries and checks them: the head's signature; each entry in the head;
   the head only grows since the one it kept (`consistency`); no entry it saw before is gone; the
   rules (`account_log::apply`); and the identity keys named are its own. The newest entries may
   not be in a head yet (heads are signed at most once a minute): they still need every
   signature and the chain, and are counted as pending.
4. No entries yet: it writes the first one. Not in the ledger yet: right after a password or
   passkey sign-in, or after another device approved it by QR code, it asks for the
   co-signature and adds itself; otherwise it waits for the next such sign-in. In the ledger
   already: after such a sign-in it proves its key (`device/trust`). A strong sign-in starts
   this at once, without waiting for Feed or You to be opened.
5. Signing out, it takes itself out (unless it is the account's last device) and forgets its key
   and what it checked.

6. When the saved sign-in is refused at app start (its 30 days are up), the phone signs in again
   with its device key (`LedgerJoin.signInWithDevice`), at the node it pinned only. The node says
   no to a device that was signed out or taken out of the record and after a password change;
   then the phone is signed out as before. That session never counts as a fresh sign-in.
7. Someone else's published keys are checked against their entries and their name's label
   (`account_ledger_check_other`) before they are trusted or remembered. Keys the ledger
   contradicts, or an account it marks deleted, get the warning a bad claim gets ("It may not be
   them") and are never sealed to; only a code scanned from their own screen outweighs it. A
   ledger out of reach, or an account from before the ledger, leaves the other checks to decide.
8. Linked devices shows the record's devices and whether it checks out; a record that does not
   check out has its own page and stops this phone approving new devices.

What is not done yet: signing in on a second node of the cluster (it needs the signed node list,
which needs the offline root key, D3).

**Known limits, said plainly (review of 2026-11-16):**
- "absent" can be made up: a server swapping in its own keys for someone it serves for the first
  time can name a new account ID with no entries, and the phone then trusts them on first sight,
  as before the ledger. Keys already remembered still show as changed. The fix needs the server
  to prove which account holds a name's label, and the name key to be pinned (it comes from
  `/v1/ledger/head` and is not pinned yet); both come with the signed node list.
- Keys first seen while the ledger cannot be reached are trusted for now but not remembered,
  so a server that keeps the ledger out of reach keeps them at first sight.
- Stopping approvals while the record does not check out is a guard in the app's screens, held
  in memory: it is not a security control on its own. The server's rules are.
- Signing out a session not yet tied to a device key (its phone never finished proving its key)
  stops every trusted key on the account that has no session of its own, since any of them could
  be that phone; those phones need the password to come back.

## Other endpoints
`GET /v1/health` → `ok`. `GET /v1/manifest` → software, version, protocol, `kdf_version`, registration policy and what is stored; **not signed yet** (`"signed": false`). `GET /v1/me` (signed in). Request bodies are limited to 64 KiB.

## Sessions
Random 256-bit token, 30 days. Only its SHA-256 is stored. `Authorization: Bearer <token>`.

## In the app (built)
Wireframes: `docs/design/wireframes/account-screens.html`. Code: `app/lib/account_service.dart` (steps and HTTP), `app/lib/account_screens.dart` (Sign in, Recovery key, Recover account, Account), `ffi/src/account_api.rs` (the secret work), `app/android/.../AccountStore.kt` (saved sign-in).
- **Split of work.** Rust does every secret step (password stretching, OPAQUE, keys, recovery key) behind `account_*` calls and holds the master key in memory only. Dart carries messages to the server over `dart:io` (no HTTP package) and never sees a key. It does see the typed password and, once, the text of a new recovery key.
- **Saved sign-in.** Token, account id, name and two flags are one small file encrypted with an Android Keystore key (`AccountStore`). The master key is not saved; it comes back at the next login. (The sync step will keep it in the Keystore.)
- **Server address.** Set at build time with `--dart-define=WAYPOINT_SERVER=https://...`. With none, the account screens are hidden and the app makes no network calls. Plain `http` is accepted only for 127.0.0.1 or localhost, for a test server reached with `adb reverse`; debug builds allow cleartext to those two names only, release builds allow none.
- **Network permission.** `INTERNET` was added. Nothing but the account screens uses it.
- **Sign-up** runs register, login, uploads the key bundle, then makes a recovery key. The recovery key is stored on the server only when the person taps Done (confirmed) or Skip (after the acknowledgement); if the app closes first, nothing is stored and the Account page says "Not set up".
- **Changing the password or replacing the recovery key** logs in again with the password typed, which both proves it and gives the fresh login the server asks for.
- **Typed checks.** Names and a minimum password length of 8 are checked on the phone (the server never sees passwords).
- **Google and Apple** buttons are shown and say "not available yet".
- Copy marks the clip sensitive and clears it after 60 seconds if it is unchanged; Save to file uses the system "save as" picker.

## Not built yet (next steps, in order)
0. Follower keys (the group key with epochs, wrapped to each approved follower's identity keys and signed by the owner), shared activities and the Feed, private-profile fields, cheers and comments (docs/social-plan.md, build order 2 to 4). Mute and report on a profile. Replacing identity keys on purpose (after a lost account, with the old safety code shown as changed).
1. A Wi-Fi-only option for backup, and a way to see what is waiting.
2. A first-launch offer to sign in (the Welcome screen of UI-SPEC 5.1) and a server address people do not have to build in.
3. Trusted-contact recovery (PLAN.md 4.2 option 3) and passkeys (option 2).
4. Rename a device. Then **signed blob headers** with per-device signing keys (hybrid Ed25519 + ML-DSA-65).
5. **Account export** (everything as GPX/FIT files).
6. Sign in with Apple or Google as identity only, and passkeys (docs/server-plan.md), after the decision on open question 34.
