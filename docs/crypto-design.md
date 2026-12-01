# Crypto design (DRAFT, Phase 0)

Rule: never invent cryptography. Audited libraries only. All formats are versioned for crypto agility.

| Purpose | Choice | Candidate library (chosen in ADR 0002) |
|---|---|---|
| Symmetric AEAD | XChaCha20-Poly1305 (256-bit) | RustCrypto `chacha20poly1305` |
| Key exchange | Hybrid X25519 + ML-KEM-768, combined with HKDF | `x25519-dalek`, `ml-kem` |
| Signatures | Hybrid Ed25519 + ML-DSA-65 | `ed25519-dalek`, `ml-dsa` |
| Password auth | OPAQUE (server never sees password) | `opaque-ke` |
| Key stretching | Argon2id (tuned per device) | `argon2` |
| KDF / hash | HKDF, BLAKE2b / SHA-256 | RustCrypto |
| Secret sharing (recovery) | Shamir threshold | to evaluate |
| Erasure coding (Phase 5b) | Reed-Solomon k=4, m=2 | `reed-solomon-erasure` or similar |

## Key hierarchy (summary)
Random master key wrapped by a password-derived key (so password change needs no re-encryption) and by the recovery key. Per-activity random data key, wrapped per audience member via hybrid KEM. Follower/club group keys use epochs, rotated on removal.

## Adding a device
The master key travels to a new device sealed under HKDF-SHA256 of the X25519 secret, the ML-KEM-768 secret and a random 16-byte secret from the new device's QR code, with the transcript as context (salt `waypoint/v2/pairing-key`). The code also commits to the new device's public keys. The server carries every message but never sees the code, so it can neither swap the keys nor make up an answer. Details and the older version 1 code: docs/api/account-protocol.md.

## Status
Post-quantum crates are newer: maturity and audit status must be checked before choosing (see open-questions.md). No crypto code is written yet.

## Hardening rules (Phase 0 review)
- **Context binding:** every AEAD call and signature includes associated data: format version, purpose label, account ID, object ID, key epoch.
- **Nonces:** XChaCha20 with random 192-bit nonces; a key is never reused across purposes (derive sub-keys with HKDF and distinct labels).
- **Hybrid is mandatory:** the shared secret is HKDF(classical || post-quantum || transcript). A hybrid signature is valid only if both signatures verify.
- **No downgrade:** minimum accepted format version is stored per account and only moves up.
- **Key verification:** safety code / QR comparison, key pinning with change warnings, and a signed append-only key log (key transparency).
- **Secrets hygiene:** `zeroize` on all key material; constant-time comparisons (`subtle`); no secrets in logs, errors, or debug output.
- **Randomness:** OS CSPRNG only (`getrandom`).
- **Testing:** known-answer vectors, negative tests (tampered ciphertext, wrong context, wrong epoch), and fuzzing of all parsers.
