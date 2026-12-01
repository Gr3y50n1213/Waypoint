# ADR 0003: Local activity storage

- Status: accepted
- Date: 2026-11-02

## Context
PLAN.md section 3.1 requires the on-device database to be encrypted at rest with a key from the OS keystore. SQLCipher would encrypt the whole file but needs a C build with OpenSSL, which is heavy on Windows, Android and iOS cross-builds, and adds a second crypto stack beside the one in ADR 0002.

## Decision
Use plain SQLite (`rusqlite`, bundled) and encrypt each activity ourselves with the audited XChaCha20-Poly1305 wrapper in `waypoint-core::crypto`. Rows hold only a random 128-bit ID and one ciphertext blob (activity serialized with `postcard`). The associated data binds the row's ID, so ciphertext cannot be moved between rows. A sealed canary row detects a wrong key at open. WAL mode and `secure_delete` are on. The 32-byte key is supplied by the platform layer from the OS keystore (Android Keystore, iOS Keychain, Windows DPAPI); core never stores it.

## What the database file still reveals
Number of activities, approximate size of each, and file timestamps. Not content, times, places or sensors. Padding can be added later if this matters.

## Consequences
- Filtering and statistics run in memory after decryption (fine at personal-log scale; revisit if logs reach many thousands of activities, e.g. add an encrypted summary index).
- Same format and code path can later carry the E2EE sync blobs (Phase 2).
- No SQLite-level search over activity fields; by design.
- Keystore integration is platform code and is not done yet.
