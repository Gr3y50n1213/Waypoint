# ADR 0002: Cryptographic libraries

- Status: accepted (library choices); audit status of several crates is UNVERIFIED and tracked in open-questions.md
- Date: 2026-11-02

## Context
PLAN.md section 4 forbids custom cryptography and requires hybrid post-quantum schemes, OPAQUE, Argon2id and crypto agility. Versions below were read from crates.io on 2026-11-02. Licenses were checked against AGPL-3.0 compatibility. Nothing here has been audited by us.

## Decision
Use the RustCrypto and dalek families (pure Rust, no `unsafe` needed from our side, permissive licenses), pinned to exact versions in `Cargo.lock`:

| Need | Crate | Version seen | Maturity note |
|---|---|---|---|
| AEAD | `chacha20poly1305` (XChaCha20-Poly1305) | 0.11.0 | Mature family |
| Classical KEX | `x25519-dalek` | 3.0.0 | Mature, widely used |
| Classical signature | `ed25519-dalek` | 3.0.0 | Mature, widely used |
| PQ KEM | `ml-kem` (ML-KEM-768) | 0.3.4 | Newer; audit status unverified |
| PQ signature | `ml-dsa` (ML-DSA-65) | 0.1.2 | **Youngest, 0.1.x; highest risk** |
| PAKE | `opaque-ke` | 4.0.1 (stable; do NOT use the 4.1.0-pre line) | Reference-style implementation; confirm audit report |
| Password KDF | `argon2` | 0.6.0 | Mature |
| KDF | `hkdf` + `sha2`/`blake2` | 0.13.0 / 0.11.0 | Mature |
| Hygiene | `zeroize` 1.9.1, `subtle` 2.6.1, `getrandom` 0.4.3 | | Mature |
| Erasure coding (Phase 5b) | `reed-solomon-erasure` | 6.0.0 | Evaluate vs alternatives before 5b |
| Secret sharing (recovery) | `vsss-rs` | 6.0.1 | Evaluate vs `sharks` (0.5.0, small/older); decide before Phase 2 recovery work |

## Update 2026-11-03: device pairing
`ml-kem` 0.3.4 and `x25519-dalek` 3.0.0 are now used (`core/src/pairing.rs`), always together: the key that seals the master key comes from HKDF over both shared secrets and the whole transcript. The `ml-kem` README states the crate "has never been independently audited"; this is accepted for now because of the hybrid design, and recorded for the external audit that precedes any public launch. Only `getrandom` and `zeroize` are enabled; `hazmat` (deterministic encapsulation) is not. The crate's own Wycheproof and PKCS#8 tests run in its repository, not here; our tests cover the use: round trip, wrong device, wrong account or pairing, every kind of tampering, mixed halves, low-order keys, and the commitment check. `ml-dsa` is still not used.

## Update 2026-11-03: identity keys
`ed25519-dalek` 3.0.0 and `ml-dsa` 0.1.2 (ML-DSA-65) are now used, in `core/src/identity.rs`, always together: a hybrid signature is an Ed25519 and an ML-DSA-65 signature over the same labelled message and is valid only when both are. The `ml-dsa` README states the crate "has never been independently audited"; as with `ml-kem`, this is accepted because of the hybrid design and recorded for the external audit before launch. Features: `ml-dsa` with `alloc` and `zeroize` only (no `getrandom`, no `pkcs8`); signing uses the FIPS 204 deterministic variant (`sign_deterministic`) with the label as the context string. `ed25519-dalek` with `fast` and `zeroize`; verification uses `verify_strict`. All four identity keys come from one 32-byte seed through HKDF-SHA256 with a separate label each (X25519, ML-KEM-768 from a 64-byte seed via `from_seed`, Ed25519, ML-DSA-65 via `from_seed`). Our tests: same seed gives the same keys, labels and messages cannot be shifted, both halves are needed, every byte is checked, the claim binds account and name, the sealed seed opens only with its master key and account. The crate's own Wycheproof tests run in its repository, not here.

Note on the safeguard below: `identity.rs` and `pairing.rs` import the key-exchange and signature crates directly, alongside `crypto.rs`. They are still the only modules that do, and they expose only Waypoint's own types.

## Safeguards for the risky crates
1. **Narrow interface:** all crypto sits behind a small `waypoint-core::crypto` API (seal/open, wrap/unwrap, sign/verify, derive). No other module imports a crypto crate directly. Swapping a library then touches one module.
2. **Hybrid by design:** if a PQ crate has a flaw, the classical half still protects (and the reverse). This is the main mitigation for the young PQ crates.
3. **Versioned formats:** every blob and signature carries an algorithm-suite ID so suites can be replaced.
4. **Fallback option:** if `ml-dsa` or `ml-kem` is found unsuitable, switch to liboqs bindings via a new ADR.
5. **Tests:** NIST known-answer vectors for ML-KEM and ML-DSA, RFC vectors for X25519/Ed25519/XChaCha20/HKDF/Argon2, negative tests for tampering, wrong context and wrong epoch, and fuzzing.
6. **Gate:** no public release before an external audit (PLAN.md section 15). Until then the app must not be described as audited.

## Alternatives considered
- **libsodium bindings:** mature, but no ML-KEM/ML-DSA, and C code.
- **liboqs:** broad PQ support but C code and a "prototyping" stance; kept as fallback.
- **aws-lc-rs / rustls PQ:** strong for TLS, not a fit for our blob and signature formats.

## Consequences
We depend on young crates and must re-check their status at the start of Phase 2 and before launch. Exact versions are pinned; upgrades go through review.
