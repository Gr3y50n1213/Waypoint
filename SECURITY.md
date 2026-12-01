# Security

Waypoint is meant to hold private things: where people go, and their health data. Reports of
anything that weakens that are very welcome.

## Report a flaw privately

**Do not open a public issue.** On the repository's page, open the **Security** tab and choose
**Report a vulnerability**. Only the maintainer can read it.

Please say what you did, what happened, and what you expected. Test only against a server and
accounts that are your own. Do not send other people's data, activity files, or screenshots that
show where you are.

This is a small project without paid staff. Expect an answer within two weeks. When a fix is
ready, the report can be published with credit to you if you want it.

## What counts

Examples: reading or changing data of another account; the server (or its host) learning
something that `docs/what-the-server-sees.md` says it cannot; a way around privacy zones or
sharing choices; crashes or resource exhaustion that one stranger can cause; flaws in the
cryptography or the way it is used (`docs/crypto-design.md`).

## What is known

- **No independent security audit has been done yet.** The code has been reviewed many times by
  its maintainer and by AI agents, which is not the same thing.
- Limits that are accepted by design are written in `docs/threat-model.md`.
- Only the newest release receives fixes.
