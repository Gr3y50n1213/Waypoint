# ADR 0006: Phase 2 server stack and the OPAQUE dependency generation

- Status: accepted
- Date: 2026-11-03

## Context
Phase 2 builds `waypoint-server` and the account protocol (PLAN.md section 9). ADR 0002 chose the libraries in general; this records what was actually used and one correction found while building.

## Decision
- **Server:** axum 0.8 on tokio, SQLite through rusqlite (bundled, already in the core), one binary. Settings come from environment variables (`WAYPOINT_BIND`, `WAYPOINT_DATA`, `WAYPOINT_REGISTRATION=open|closed`). No request logging; one start-up line. TLS is terminated by a reverse proxy (Caddy in the compose examples) until the server needs its own.
- **Login:** `opaque-ke` **4.0.1** (the stable release; crates.io's default). Cipher suite: ristretto255, 3DH with SHA-512, Argon2id for stretching. The pre-release 4.1.0-pre line is not used.
- **Where the code lives:** the account protocol (both client and server halves) and the key bundle live in `waypoint-core` (`account.rs`, `keys.rs`), so the phone and the server run the identical security-critical code (PLAN.md 14, "exactly one implementation").
- **Password stretching:** Argon2id, 64 MiB, 3 passes, 1 lane, fixed for every account created with `KDF_VERSION = 1`. It cannot change for an existing account without the person re-entering the password, so the version is recorded and a later one can upgrade at the next login. (PLAN.md 4.1 says "tuned per device"; that is not possible with OPAQUE because the same cost must be used at login, so one strong setting is used instead and noted here as a deliberate difference.)
- **Correction to ADR 0002:** `opaque-ke` 4.0.1 is built on the older generation of its helpers, so the core uses `argon2` **0.5** (not 0.6), `sha2` **0.10** and `rand_core` **0.6** for the login code. Mixing the newer versions gives incompatible types. `hkdf` 0.12 matches `sha2` 0.10. The newer `sha2` 0.11 and `hkdf` 0.13 are not used for anything that touches OPAQUE.
- **Key unlock:** the OPAQUE *export key* (derived from the password, unknown to the server) is run through HKDF-SHA256 with a purpose label to get the key that wraps the random master key. The server stores only the wrapped bundle.
- **Identities:** the client name is bound into the credentials, so both sides use one shared `normalize_username` rule from the core.
- **Not yet (and why):** the post-quantum hybrid wrapping (`ml-kem`, `ml-dsa`) is not used in this slice because nothing is shared between people yet; it arrives with device authorisation and sharing, where `ml-dsa` 0.1.x remains the highest-risk crate (ADR 0002).

## Consequences
- The server holds password files, session hashes and the encrypted key bundle, and no password, export key or master key. Tests check this by scanning every request and every file on disk.
- The server secret (`opaque-setup.bin`) must be backed up with the database; without it every password file is useless. The server refuses to overwrite an existing one.
- Raising the stretching cost later needs the re-registration path (`KDF_VERSION` 2).
- Debug and test builds compile the Argon2, curve and SHA-2 crates optimised (workspace `Cargo.toml`) so tests run in seconds.
