# Waypoint: instructions for any AI coding agent, and for new contributors

This file is the single starting point. It is written to work for any agent (Claude Code,
Gemini CLI, Codex, Cursor, a person). Other tools' files (`CLAUDE.md`, `GEMINI.md`) only point
here.

## What Waypoint is
A free, open-source (AGPL-3.0) fitness tracker and community. A Flutter app for Android, a Rust
core that does everything sensitive, and a Rust server that stores only locked data. Private
data is encrypted on the phone and the server cannot read it. Read `README.md` and `PLAN.md`
first.

## Read first, in this order
1. `PLAN.md` (what and why), `UI-SPEC.md` (how screens look and behave), `AGENT-GUARDRAILS.md`
   (the rules, section 4 is the code and server rules).
2. `docs/state.md` (what exists now), `docs/ROADMAP.md` (what is left, in order).
3. The decision records in `docs/adr/` that touch what you are about to change.
4. For anything that touches data: `docs/what-the-server-sees.md`, `docs/threat-model.md`,
   `docs/crypto-design.md`, `docs/api/`.
5. For anything a person sees: `docs/design/README.md`, `docs/brand.md`, `docs/ui-glossary.md`.

If two of these disagree, stop, write the conflict in `docs/open-questions.md`, and ask.

## Layout
| Folder | What |
|---|---|
| `core/` | Rust: cryptography, file formats, statistics, sync, privacy rules. The only place for these. |
| `ffi/` | Rust: the one bridge (`call(method, json) -> json`) between app and core |
| `app/` | Flutter app; Android code in `app/android/`; shared UI wrappers in `app/lib/design/` |
| `server/` | Rust server (axum, SQLite) |
| `deploy/` | Docker files and settings for hosting |
| `site/` | The website, built from the app's own policy files |
| `docs/` | Designs, decisions (`adr/`), protocol notes, guides |
| `tools/` | Developer tools (model rebuild steps, dependency check, map extract) |

## Rules that never bend
These ten are the complete core list for any agent. A tool's own file may add process rules for that
tool; follow both, and where they differ the stricter one wins.
1. **Security and privacy first, on every change.** Personal data is readable only on the
   person's own devices; anything sent to a server is end-to-end encrypted, or coarse and not
   tied to a person.
2. **Cryptography, parsing, statistics, sync and privacy hiding live in the Rust core only.**
   Never write your own cryptography; use the audited libraries already chosen (`docs/adr/0002`).
3. **The server never trusts the client.** Every endpoint checks identity, ownership and input
   ranges, and states who may call it. Every data endpoint has a two-account test (account B
   cannot read, change, list or delete account A's objects) and tests for anonymous and expired
   callers.
4. **No secrets in the repository**, in code, tests, docs or examples. No analytics or crash
   reporting. No new network destination without the owner's approval.
5. **No fake things in real paths:** no placeholder data, mocked responses or silent fallbacks
   that pretend something worked.
6. **Test everything, including what must NOT work.** A feature is done only when tests pass,
   you ran it, and you can show the result. Never write "this should work".
7. **One change, one purpose.** Small, focused diffs. Do not mix refactors with features.
   Search for an existing function before writing one.
8. **UI** uses only the wrappers in `app/lib/design/` and follows `UI-SPEC.md` and
   `docs/adr/0005-platform-design-languages.md`: Material 3 Expressive on Android, real native
   Liquid Glass on iOS, never imitated glass. **A new screen needs a mock-up the owner approves
   first.** The owner judges the look on a picture, not in code; redoing a built screen costs far
   more than redoing a picture. They usually answer "looks good" or list changes. Adding a UI package needs an ADR the owner approves (ADR 0005 is approved; it covers the
   packages in use).
9. **No emojis anywhere.** Never write a real location into the repository: tests, notes and
   screenshots use made-up points in the Paris area (reference point 48.8566, 2.3522).
10. **When unsure, stop and write the question** in `docs/open-questions.md`. A guess costs
    more than a question.

## Build and test
`BUILDING.md` has every command. In short, from the repository root:
```
cargo fmt --all -- --check
cargo clippy --locked --workspace --all-targets -- -D warnings
cargo test --locked --workspace
cd app && flutter analyze && flutter test
cd app/android && ./gradlew :app:testPlayDebugUnitTest :app:testFdroidDebugUnitTest
```
The full Android release build and the Rust workspace tests are heavy. If your machine is
small, run them on GitHub's computers (`.github/workflows/ci.yml` runs the Rust and app tests on every
push to `main`; the Android release builds and Kotlin tests run only in the private cloud check,
`docs/handoff/OPERATIONS.md`).

## Before you change something
| If you touch | Read, and run |
|---|---|
| A server endpoint | `AGENT-GUARDRAILS.md` 4.2 to 4.4; add the two-account test; `server/tests/` shows the pattern |
| A screen or its look | `UI-SPEC.md`, `AGENT-GUARDRAILS.md` section 3, `docs/design/README.md`; mock-up first for a new screen |
| A stored or sent format | `docs/crypto-design.md`, `docs/api/`, `docs/sync.md`; keep old data readable and test both |
| Privacy zones, start and end hiding | `docs/adr/0032-automatic-private-start-areas.md`, `core/src/places/` |
| Sync or conflicts | `docs/sync.md`, `docs/adr/0033-*` |
| Moderation, reports | `docs/adr/0028-*`, `0029-*`, `0030-*`, `docs/plan-trust-and-safety.md` |
| A dependency | `docs/dependencies.md`, `deny.toml`; versions at least two weeks old; `node tools/osv-check.js` |
| Anything before a release or a server rebuild | `docs/security-checklist.md` |

## How to work
1. Plan briefly (what, why, files, tests, risks) before anything larger than a small fix.
2. Reproduce a bug with a failing test first, then fix it. Then run the whole suite.
3. If the same area was patched three times, propose a clean redesign with an ADR instead.
4. Write an ADR (`docs/adr/`) for architecture, security and dependency decisions.
5. Update `docs/state.md` at the end of a piece of work.
6. Report in plain English: what changed, how you checked it, what you did not do, remaining
   risks. The owner does not read the code, so the report must be honest enough to rely on.
7. Use a second pair of eyes (another agent that did not write it) for cryptography, sign-in,
   sync and key handling, with instructions to try to break it.

## Known traps
- Number reading: positions are hashed bit for bit after travelling as text, so JSON numbers
  must be read exactly (`serde_json` with `float_roundtrip`, already set). Do not remove it.
- The photo-check models are rebuilt byte for byte by `tools/models/`; do not replace them
  without updating `app/assets/models/NOTICE.md` and the hashes.
- Release builds stop on integer overflow in this project's crates (`Cargo.toml`).
- Only arm64 and armv7 are packaged; a release build checks that every package holds the core.
