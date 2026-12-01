# Contributing

Thank you for looking.

## What is welcome now

- **Bug reports and ideas:** open an issue. Never paste activity files, GPS tracks, other
  people's account names, or screenshots that show where you are.
- **Security flaws:** report them privately (`SECURITY.md`).
- **Code:** please open an issue first. **Pull requests from others are not being merged yet.**
  Publishing an iPhone app may need an extra permission added to the licence, which every author
  must agree to. Until that is decided, merging outside code would take the choice away. This
  page will change when it is settled.

## How changes are made here

Read `AGENT-GUARDRAILS.md`; it applies to people and to AI agents alike. In short:

- One concern per change, with tests, including tests of what must not work.
- Cryptography, file formats, statistics and privacy rules live in the Rust core only.
- The server checks identity, ownership and input ranges on every endpoint, and every new data
  endpoint has a two-account test.
- No secrets, no real locations (tests use made-up coordinates), no analytics, no emojis.
- Screens use only the wrappers in `app/lib/design/` and follow `UI-SPEC.md`.
- A new dependency needs a reason, a licence check and an entry in `docs/dependencies.md`. A new
  version is taken once it is at least two weeks old, unless it fixes a flaw that reaches us.
- Everything under "Tests" in `BUILDING.md` passes.

## Licence

The project is AGPL-3.0-only (`LICENSE`).
