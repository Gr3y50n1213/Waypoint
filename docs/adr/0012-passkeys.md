# ADR 0012: Passkeys, and no "Sign in with Google or Apple"

Status: **accepted 2026-11-06**: the visionary wants passkeys and left the details to the project lead ("passkeys for sure; whatever is best overall"). Closes open question 34.

## The problem
Signing in today is a username and password (OPAQUE: the server never learns the password), and the password also unlocks your data: it wraps the master key that every activity, message and post key hangs from. A new phone needs both. People expect a one-tap sign-in.

## Decision
**Passkeys, as an extra way in that also unlocks your data.** The password and the recovery key stay; nothing that works today is removed.

- **Adding a passkey** (signed in, You, Account, Passkeys): the phone asks Android to make a passkey for your Waypoint server's domain (for the visionary's server, `waypoint.example.org`), with the **PRF extension**. PRF makes the passkey produce a fixed secret for Waypoint that never leaves the phone's secure storage unasked and is never sent anywhere. From it the phone derives a wrapping key (HKDF, label `waypoint/v1/bundle-wrap-from-passkey`) and seals a copy of the master key with it (XChaCha20-Poly1305, bound to the account and the passkey's id), exactly as the recovery key does (`core/src/recovery.rs`). The server stores the passkey's public key and that sealed copy, and can open neither.
- **Signing in on a new phone:** "Sign in with a passkey". Android shows your passkeys (they sync through Google Password Manager); one tap and a fingerprint or face. The server checks the passkey's signature (WebAuthn), starts a session and returns the sealed copy; the same tap gave the phone the PRF secret, so it opens the master key. No password typed, data unlocked.
- **When a passkey cannot unlock** (a password manager without PRF): it is refused at creation with a plain message, so no passkey exists that signs you in but cannot open your data.
- **Losing a phone** does not lose a passkey (it is in your Google account); removing a passkey under Passkeys deletes it and its sealed copy from the server.

## Why not "Sign in with Google or Apple"
- It cannot unlock your data (Google and Apple do not give an app a secret to wrap keys with), so it would need the password or a passkey anyway.
- Passkeys already give the one-tap sign-in, and they sync through the same Google (or Apple) account.
- It would tell Google or Apple each time you sign in to Waypoint, and tie the account to them. A passkey tells them nothing about Waypoint use.
- Apple's App Store rule that requires Sign in with Apple applies only to apps that offer other third-party sign-ins; with none, it does not apply.

## What has to be built
1. **Core:** the passkey bundle (wrap and open the master key from a PRF secret), with tests.
2. **Server:** WebAuthn registration and sign-in (challenge, origin and RP ID checks, user presence and verification, ES256 and RS256 signatures, signature counter), the passkey list and removal, and `/.well-known/assetlinks.json`, which tells Android the app may use passkeys for the server's domain (the app's signing certificate fingerprints; the debug key now, the Play keys later, ADR 0011).
3. **Phone:** Android Credential Manager (androidx.credentials) to make and use passkeys with PRF; Passkeys under You, Account; Sign in with a passkey on the sign-in screen.

## Checked first (2026-11-06)
- Google Password Manager passkeys support PRF ([Corbado, March 2026](https://www.corbado.com/blog/passkeys-prf-webauthn)); Credential Manager passes the extension through ([react-native-passkey notes](https://unpkg.com/react-native-passkey@3.4.0/README.md)). Some third-party providers did not, at least in 2025 ([AliasVault](https://docs.aliasvault.net/mobile-apps/android/autofill.html)): hence the refusal rule above.
- To confirm on the test phones before relying on it: PRF on the A13 and the S20 FE with Google Password Manager.

## Built (2026-11-07, branch ui-overhaul)
- **Core** `core/src/passkey.rs`: the bundle (HKDF label above, XChaCha20-Poly1305 bound to the account id and the credential id); refuses an empty, short or all-zero PRF output. Bridge: `account_passkey_wrap` and `account_passkey_unlock` (`ffi/src/account_api.rs`).
- **Server** `server/src/passkeys.rs`: `POST /v1/passkeys/options`, `POST /v1/passkeys` (add), `GET /v1/passkeys`, `DELETE /v1/passkeys/{id}`, `POST /v1/passkeys/login/start` and `/finish`, `GET /.well-known/assetlinks.json`. The relying party id is the host of `WAYPOINT_PUBLIC_URL` (https only; passkeys are off without it, and the manifest says `"passkeys": false`). Origins accepted: `https://<host>` and `android:apk-key-hash:<the app's certificate>` for the certificates in `OFFICIAL_APP_CERTS` plus `WAYPOINT_ANDROID_CERTS`. Challenges: 32 random bytes, one use, five minutes, tied to the account for adding, at most 20,000 open. Its own small CBOR reader with size and depth limits; signatures checked with ring. Table `passkeys` (deleted with the account; in the data export).
- **Phone:** `WaypointPasskeys.kt` (androidx.credentials 1.6.0 with the Play services provider, and its R8 keep rule); `splitPasskeyAnswer` takes the PRF secret out of every answer before anything is sent (tested: the secret never appears in any request). When a password manager gives the secret only on use, the phone uses the new passkey once with a challenge of its own to get it. Sign-in page: "Sign in with a passkey" (shown only when the phone and the server both can); the "Continue with Google / Apple" placeholders are gone. You, Account, Passkeys: list, add (asks for the password first if the key is closed), remove.
- **Tests:** core 3, bridge 1, server 8 (a real P-256 passkey made with ring through every check), app 20.
- **Still to do:** try it on the A13, the S20 FE and the tablet with Google Password Manager (needs the server rebuilt first, so assetlinks.json is live); add the Play app signing key's SHA-256 to `OFFICIAL_APP_CERTS` when Play signing starts (docs/google-play.md).
