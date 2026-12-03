# Security checklist

Run this before every server rebuild and every release, and write down the result as a new
"Re-run" section at the end of `docs/security-audit-2026-11-07.md` (the owner's rules call that
file's checklist: it is this one). Run both dependency tools in item 7.

1. Every new or changed endpoint: who may call it and what it may touch; a test where a second
   account and an anonymous caller try it and fail.
2. Every new SQL statement uses bound parameters only.
3. Every new stored column: is it personal? If so, ciphertext, or public by the person's choice,
   or listed in `what-the-server-sees.md`.
4. Every new thing anyone can trigger has a limit per address and an overall bound (time, size,
   count).
5. No personal data, token or address in logs, error messages or URLs.
6. No secret in code, config examples, tests or docs.
7. Check dependencies: `node tools/osv-check.js` (the OSV database: RustSec, GitHub advisories)
   and `cargo deny check`; fix or record findings.
8. Phone: nothing new leaves the device unencrypted; no new third-party address; new secret
   screens use `SecretScreen`.
9. Update the privacy wording and `what-the-server-sees.md` when what the server sees changes.
