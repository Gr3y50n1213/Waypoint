# AGENT GUARDRAILS: what to avoid, what look to build, how to prove it

Read this file at the start of EVERY session, together with `PLAN.md` and `UI-SPEC.md`. Copy sections 0, 4, 5, and 6 into `CLAUDE.md` so they load automatically.

Why this file exists: the visionary is not a programmer and relies on AI to write the whole app and server. That is exactly the situation where AI-built software tends to go wrong in predictable ways: it looks generic, it quietly ships security holes, it has no tests, and fixes break other things. This project is a privacy app that holds people's location history. It cannot afford those failures. Every rule below answers a problem that is well documented in AI-generated ("vibe coded") software (research notes and sources in section 8).

---

## 0. The ten rules that override everything

1. **No "done" without evidence.** A feature is done only when tests pass, you ran it, and you can show the result (screenshot, log, test output). Never write "this should work". Say what you ran and what you saw.
2. **Small changes, one concern at a time.** No sweeping rewrites. Each change gets a short plan first and a focused diff.
3. **Never invent cryptography or security shortcuts.** Use the audited libraries named in `PLAN.md` section 4. If unsure, stop and write the question in `docs/open-questions.md`.
4. **No secrets in code, ever.** No hardcoded keys, passwords, tokens, signing secrets, or default logins, including in docker-compose files, `.env` files, tests, and docs.
5. **The server never trusts the client**, and the client never trusts the server with plaintext. Every server endpoint checks identity AND ownership AND input ranges.
6. **No fake things in real paths.** No placeholder data, lorem ipsum, mocked responses, stubbed functions, fake testimonials, fake stats, or silent fallbacks that pretend something worked.
7. **Never touch real user data or production systems from an experiment.** Separate dev, test, and production. No destructive command without explicit confirmation from the visionary.
8. **One source of truth.** No duplicated logic. Before writing a function, search for an existing one. Crypto, parsing, and stats live in the Rust core only.
9. **Look the way `UI-SPEC.md` and section 3 say**, not the way an AI defaults to. If a screen looks like a template, redo it.
10. **When uncertain, ask or stop.** Guessing is the single biggest source of AI-code damage. A written question costs a minute; a wrong guess costs weeks.

**Standing order (the visionary, 2026-11-07):** personal data never leaves the device except encrypted end to end or coarse and not tied to the person; the client can never change server state beyond its rights; hardened logins, parameterised SQL only, everything legal. The audit checklist in `docs/security-audit-2026-11-07.md` is re-run before every server rebuild and every release.

---

## 1. The problems people have with AI-built apps, and what we do instead

| Common problem | How it shows up | What Waypoint does |
|---|---|---|
| Generic, samey look | Purple/indigo gradients, glow effects, emoji icons, nested cards, Inter-everywhere, three-cards-in-a-row, empty slogans | A specific, documented visual identity (section 3), a banned-pattern list, and a screenshot review before any screen counts as done |
| Hardcoded and default secrets | Predictable JWT keys, passwords in compose files, default admin logins | Secrets generated at first run, stored outside the repo, scanned for in CI (section 4.1) |
| Access control gaps | Login is checked but record ownership is not, so one user can read another's data; missing checks on leftover endpoints | Every endpoint declares who may call it and is tested with a second account (section 4.2) |
| No automated tests | Nothing catches silent breakage | Tests are part of every change and gate every merge (section 4.5) |
| No error visibility | Failures happen and nobody knows | Privacy-safe local/host error reporting and health checks (section 4.6) |
| Cost and abuse exposure | Anyone can hammer expensive endpoints | Rate limits, quotas, and size caps everywhere (section 4.3) |
| Server accepts anything | Impossible values stored, e.g. negative heart rate | Server validates ranges and shapes for everything it can see; clients validate what the server can't see (section 4.4) |
| Fix-and-break cycles | Each AI fix breaks something else; contradictions pile up as context is lost | Plan-first workflow, regression tests, ADRs, a living `docs/state.md`, small diffs (section 5) |
| Tangled, huge files | UI, database, and business logic mixed together | Layered structure with size and responsibility limits (section 4.7) |
| Silent edge-case errors | Duplicate submits, dropped connections, double-writes corrupt data | Idempotent operations, offline queue tests, conflict tests (section 4.8) |
| Agent damage to live data | Agent deletes or overwrites production | Environments separated, no production credentials in agent sessions (section 4.9) |
| Outdated or mismatched dependencies | Code written for different library versions | Pinned versions, scanner in CI, dependency log (section 4.10) |
| Builder cannot judge the code | Dependence on the AI to grade its own work | Independent verification steps, written plain-English reports, an external audit before launch (section 6) |

---

## 2. Stop-words: things the agent must never say or do

- Never say "should work", "probably fine", "looks good" without running it.
- Never mark a task complete when tests fail, were skipped, or do not exercise the new code.
- Never delete or weaken a test to make it pass. If a test is wrong, say so and explain.
- Never add `TODO` or a stub and then report the feature as finished. Unfinished work is listed explicitly in the phase report.
- Never silence errors with empty `catch`/`try` blocks, `unwrap()` on user input, or broad fallbacks.
- Never add a dependency to get past a problem without recording it in `docs/dependencies.md` with license and reason.
- Never copy code, text, icons, or assets from other apps or from unlicensed sources.

---

## 3. The look we are going for (visual identity brief)

One sentence: **a well-made field logbook for athletes**, plain, warm, precise, and trustworthy. It should feel like a good paper map and notebook turned into software, not like a startup landing page.

### 3.1 What it should feel like
- **Practical:** numbers first, large and legible. Real data on screen, not decoration.
- **Warm and earthy:** paper, ink, trail-marker orange, forest green, contour tan.
- **Calm:** no pressure, no hype, no confetti except a real personal record.
- **Specific:** every color, size, and word has a reason. If you cannot say why something is there, remove it.

### 3.2 Concrete choices (from `UI-SPEC.md` section 2; do not drift)
- Palette: paper off-white / ink dark / one accent (trail orange) / one support (forest green) / tan contour for map-style backgrounds. One dominant color, one accent, one neutral. Dark mode is first-class.
- Type: platform system fonts with tabular numerals for all stats. This is a deliberate native-feel decision (record in an ADR), so identity comes from numerals, layout, color, and wording rather than from a trendy typeface. Strong hierarchy through size and weight, not through effects.
- Shape: modest radii (8 and 12), 1px borders, flat fills. Almost no shadows.
- Icons: one outline family, consistent stroke, always paired with text on primary controls.
- Copy: plain, specific, human. Say what the thing does and for whom.

### 3.3 Banned patterns (the "AI look"). If a screen contains any of these, redo it.
1. **Purple, indigo, or blue-to-purple gradients** used as a default "tech" look.
2. **Neon or many saturated colors** competing equally.
3. **Glow, aurora, bloom, or blurred-blob backgrounds**, glassmorphism and frosted-glass panels as decoration, including any glass imitated with blur or shaders in Flutter. The one exception is the real, native iOS Liquid Glass supplied by system navigation components (tab bar, navigation bar, toolbars, sheets, menus) on iOS; never on content, lists, cards, charts, or live-recording numbers, and never on Android. See UI-SPEC section 7 and the skill `material-3-expressive-flutter`.
4. **Emoji used as icons, bullets, or navigation.**
5. **Cards inside cards** (more than one level of containment). Group with spacing, alignment, and type. Use a card only for something independently tappable.
6. **Three equal rounded feature cards in a row** with soft shadows and thin icons.
7. **Colored side bars or accent stripes** on every block, in different colors.
8. **Meaningless status dots**. Every dot maps to a defined state and has a text label somewhere.
9. **Everything rounded and padded the same amount**, giving a bubbly, undifferentiated look.
10. **Weightless copy**: "Build faster. Ship smarter.", "Welcome back!", "Unlock your potential", "Supercharge your training". Write like a person.
11. **Fake content**: invented testimonials, made-up user counts, placeholder avatars and names, lorem ipsum, stock illustrations as empty states.
12. **Centered hero-style layouts** on utility screens. Data screens are left-aligned, dense, and structured.
13. **Decorative motion** (bouncing, pulsing, floating) that conveys nothing. Motion only for state changes.
14. **Gamified pressure**: streak guilt, badges for their own sake, red notification dots used to nag.
15. **Upsell, lock icons, "Pro", "Premium", trials, or paywall screens.** There is nothing to sell.

### 3.4 What to do instead (positive rules)
- Establish hierarchy with **size, weight, spacing, and alignment**, not decoration.
- Use **tables and aligned columns** for real numbers (splits, records, leaderboards).
- Make the **map and the data** the visual centerpiece of activity screens; everything else is quiet.
- Use the accent color **only** for: the primary action, the active tab, the record button, the current selection. Define each use; do not sprinkle.
- Every empty state is one honest sentence and one action.
- Every screen is checked at: small phone, large phone, tablet; light and dark; normal and 200% text; Android and iOS styles.

### 3.5 The review ritual (every screen, before it counts)
1. Screenshot it in the 12 combinations (device size x theme x text size, per platform).
2. Run the **squint test** (blur the screenshot: can you still tell what matters most?) and the **swap test** (could this screen belong to any random app? If yes, make a specific decision to change that).
3. Check against the banned list in 3.3, line by line, and write the result in the review file `docs/design/reviews/<screen>.md`.
4. Visionary signs off from screenshots.

---

## 4. Code and server rules

### 4.1 Secrets and defaults
- Every secret (signing keys, database passwords, tokens, push-relay keys) is **generated randomly at first run** by `waypoint-server init` and stored outside the repo, with strict file permissions.
- Never write a secret literal in code, config examples, compose files, tests, or docs. Examples use obvious placeholders that **fail to start** the server if left unchanged (the server refuses to run with a placeholder or empty secret).
- No default admin account, no default password, no test credentials in production images.
- CI runs a **secret scanner** and fails on any finding. Add a unit test that fails if known weak strings (e.g. `secret`, `password`, `changeme`, `supersecretkey`) appear as keys.
- Never log secrets, tokens, or key material. Never put secrets in URLs, except where `PLAN.md` explicitly designs it (share links keep the key after the `#`).

### 4.2 Authentication, authorization, ownership
- Every endpoint has a comment/schema line stating: **who may call it, what they may touch**. No endpoint exists without one. Remove leftover/debug endpoints before every release.
- Check **ownership on every object access** (activity, blob, club, message, shard allowance). A valid login is not permission.
- Authentication runs on the server side and never depends on client-side checks.
- **Required test for every data endpoint:** create two accounts; as account B, try to read, change, list, and delete account A's objects by ID. All must fail with no data leak. Also test anonymous callers and callers with expired tokens.
- Admin/host functions are separate from user functions and never expose content (there is none to expose, by design). Test that an admin cannot read anything beyond operational stats.

### 4.3 Abuse, cost, and rate limits
- Rate-limit every endpoint, with stricter limits on registration, login attempts, search, contact discovery, share-link creation, and storage uploads.
- Per-account and per-peer **quotas** (storage, bandwidth, requests). Maximum sizes for every upload, shard, header, and field. Reject oversized input early.
- Anti-enumeration: uniform responses and timing for "user exists" style checks where feasible; query budgets for contact discovery (`PLAN.md` 4.6).
- Resource caps on background jobs; repair/audit work must be throttled (`PLAN.md` 6.1).

### 4.4 Validation
- Server validates **shape and range** for every field it can see: sizes, timestamps in sane windows, enum values, coordinate bounds, counts. Reject impossible values; never store them quietly.
- Because most content is encrypted, content-level validation (e.g. heart-rate range, GPS jumps) happens **on the client before encryption** and again on the receiving client. Do not ask the server to validate what it cannot read.
- Use parameterized queries only. No string-built SQL. Treat all external data (files, vendor API payloads, imported archives, URLs) as hostile; parsers are fuzzed (`PLAN.md` 15).
- Fail closed: if validation cannot run, the operation fails.

### 4.5 Tests are mandatory
- Every feature ships with tests in the same change: unit, integration, and for security-relevant code, negative tests (what must NOT work).
- Crypto: known-answer vectors, tamper tests (flip a bit, must fail), wrong-key tests, replay tests.
- Sync/offline: duplicate submit, dropped connection mid-upload, two devices editing, clock skew, app killed mid-write.
- Server: a CI job starts the server, runs the two-account ownership tests, and runs the "operator with full database access cannot recover content" test from `PLAN.md` Phase 2.
- Tests must actually exercise the code (use coverage checks). A test that passes without touching the feature is a failure.
- **Deploy gate:** nothing is released unless the full suite, linters, secret scan, and dependency scan pass. Do not bypass the gate.

### 4.6 Error visibility without breaking privacy
- No third-party analytics or crash-reporting SDKs in the app. No telemetry that includes activity data, locations, or identifiers.
- Instead: structured local logs with sensitive fields excluded by construction; a **user-initiated** "send diagnostics" that exports a sanitized report the user can read first; host-side operational metrics (errors, latency, disk) for server admins; health-check endpoints; alerts for hosts. Document exactly what each contains in `docs/telemetry.md`.
- Errors are never swallowed. Each failure path logs a useful, non-sensitive message and shows the user a plain-language result.

### 4.7 Structure and size
- Keep layers separate: UI (Flutter) / application logic / Rust core / storage / platform channels. UI code never contains business or crypto logic.
- One responsibility per file. Soft limit ~400 lines per file and ~60 per function; exceed only with a written reason.
- No dead code, no commented-out blocks, no unused dependencies. Remove what you replace.
- Consistent naming from `docs/ui-glossary.md`. Same concept, same word, in code and UI.

### 4.8 Data integrity
- Operations that can be retried are **idempotent** (upload, sync, follow, kudos): repeating them cannot duplicate or corrupt.
- Use transactions for multi-step writes; define conflict rules for multi-device edits (documented in `docs/sync.md`) and test them.
- Never overwrite local data silently. Show conflicts or keep both versions.
- Units and rounding: store raw values in SI units with full precision; convert only for display. Test unit conversions and rounding.
- Time: store UTC with the original offset; test daylight-saving changes, time zones, and clock drift.

### 4.9 Environments and destructive actions
- Separate **dev / test / production** with separate credentials. The agent never has production credentials in a coding session.
- Migrations are reversible or backed up; destructive operations (drop, truncate, delete-account, bulk delete) require an explicit confirmation from the visionary and a backup first.
- The agent never "cleans up" data on a real device or server it did not create in the current session.
- Backups exist and **restores are tested**, not assumed.

### 4.10 Dependencies and builds
- Pin versions; commit lockfiles. Run a vulnerability scanner in CI and check whether a flagged function is actually reachable before dismissing or panicking.
- No abandoned or unmaintained packages for security-critical work. Record license and reason in `docs/dependencies.md`.
- Reproducible builds where possible (`PLAN.md` 16).
- Check current versions and docs before using an API. Do not invent function names; if a library call is uncertain, read its docs or source, or ask.

### 4.11 Platform-specific traps (Flutter, Android, iOS)
- Use adaptive widgets and design tokens; no hard-coded colors, sizes, or fonts in screens.
- Long lists use lazy builders; charts and maps handle 100k-point tracks without freezing (profile on a low-end phone).
- Background GPS, Bluetooth, health APIs, and widgets are native code with their own tests; do not fake them in Dart.
- Handle every permission state (granted, denied, permanently denied, restricted) and every OS lifecycle event (backgrounded, killed, low-memory).

---

## 5. How the agent works (process rules)

1. **Start each session** by reading `PLAN.md`, `UI-SPEC.md`, this file, and `docs/state.md` (a short living summary of what exists, what is in progress, known issues, and decisions made). Update `docs/state.md` at the end of the session so context is not lost.
2. **Plan before coding.** For anything larger than a small fix, write a short plan (what, why, files touched, tests, risks) and wait for the visionary's go-ahead on product decisions.
3. **Test first for bugs.** Reproduce with a failing test, then fix, so the bug cannot return.
4. **One change, one purpose.** Do not mix refactors with features. Do not "improve" unrelated code.
5. **After a fix, run the whole suite**, not just the nearby test, to catch fix-and-break regressions.
6. **Do not pile fixes on a shaky base.** If the same area has been patched three times, stop and propose a clean redesign with an ADR.
7. **Write ADRs** for architecture, security, and dependency decisions. When a past decision is relevant, read it before contradicting it.
8. **Report in plain English** after each task: what changed, how you verified it, what you did NOT do, remaining risks. The visionary is not reading the code, so the report must be honest enough to rely on.
9. **Review your own diff** before finishing: remove leftovers, check the banned lists, confirm tests cover the change.
10. **Use a second pair of eyes** on high-stakes work: spawn a separate review pass (a different agent or session that did not write the code) for crypto, auth, sync, and key handling, with instructions to try to break it.

---

## 6. Verification the visionary can do without reading code

You do not need to understand the code to catch the big problems. Ask the agent to do these and show you the result:

1. **Second-account test:** "Show me that user B cannot see user A's activity by guessing its ID." Expect a recorded test and a screenshot or log.
2. **Server-operator test:** "Show me what is in the database and on disk for one activity. Is any of it readable?" Expect random-looking bytes only.
3. **Secrets check:** "Show me the secret scanner results and where each secret comes from at runtime."
4. **Tests gate:** "Show me the last CI run and what it checked. What happens if a test fails?"
5. **Kill test:** record an activity, force-close the app midway, reopen: nothing is lost.
6. **Offline test:** airplane mode for a full workout, then reconnect: it syncs once, no duplicates.
7. **Screenshots of every screen** in light/dark and large text, with the banned-list review file.
8. **Plain-English report** after each phase: works / does not work / risks.
9. Before launch: an **independent security audit** (`PLAN.md` section 15). The agent cannot grade its own cryptography.

---

## 7. Reference material: what to gather and from where (for the visionary)

**Do not copy screens from Strava or any competitor.** Rule from `PLAN.md` section 10: familiar, not copied. You may use a competitor's app yourself to learn what the user needs to do on each screen, but record that as *words*, e.g. "user needs to see pace and elevation while scrubbing the chart", and let the agent design its own answer.

Good places to look instead, each for a different reason (save links and notes, not copies of copyrighted screenshots into the repo):

| Source | What to take from it |
|---|---|
| **Apple Human Interface Guidelines** and **Material 3 guidelines** (official sites) | The native conventions that keep the app looking current on both operating systems |
| **Utilitarian map and outdoor apps** (for example Organic Maps, OsmAnd, CalTopo, Gaia GPS) | How to make a map-first, data-dense app feel practical rather than flashy |
| **Printed maps, topographic sheets, field notebooks, trail signage** (your own photos are best) | Palette, line weight, labeling, and the "paper and ink" feel |
| **Privacy-focused apps** (for example Signal) | Plain-language privacy wording and calm, honest onboarding |
| **Accessibility checklists** (WCAG, platform accessibility docs) | Contrast, text size, and screen-reader rules |

**How to present it to the agent:** make a folder `docs/design/references/` with, for each reference, a short note (a paragraph or bullet list) with three headings: *What we like*, *Why it works*, *What we will NOT take*. Your own photos of maps, signs, and notebooks can go in as images. Third-party screenshots stay out of the repo or are kept as private study material; the notes carry the lessons. The agent reads the notes, not the screenshots, and designs from them.

If you want to show the look quickly: write 5 to 8 adjectives ("plain, warm, precise, field-notebook, calm, honest"), list 3 things you love and 3 things you hate from apps you have used, and attach 5 to 10 of your own photos. The agent turns that into the style guide for your approval before building polished screens.

---

## 8. Research notes and sources behind these rules

Problems documented about AI-generated ("vibe coded") apps, and the sources consulted (November 2026). Treat the figures as indicative: several come from selected samples or vendor research, not neutral surveys.

- **Design tells.** Common signs of a generated UI: neon palettes, decorative glow, emoji used as UI, purple gradients, cards inside cards, multicolored side bars, meaningless status dots (The Fountain Institute). Other tells: one default font everywhere, indigo-to-purple gradients, three rounded cards in a row, weightless headline copy, thin generic line icons (925 Studios). The shared fix: make deliberate, specific decisions about type, palette, layout, and tone instead of accepting defaults.
- **Audit findings.** In 26 audited AI-built apps, 23 had no working automated tests and 17 of 21 third-party apps had no error tracking. Many had cost-exposure paths, cross-customer data access (login checked but not record ownership), missing access checks on leftover endpoints, and servers that accepted impossible values such as negative heart rates (Axon Build; the apps were selected for review, so this is not a general rate).
- **Secrets and defaults.** In an analysis of about 20,000 generated apps, injection flaws were less common than expected, but hardcoded secrets and default credentials were the most frequent real problem (one predictable signing-key string appeared in about 5.7% of apps) (Invicti).
- **Broader risk list.** Hardcoded secrets, client-side authentication, no input validation, overly broad database access; fix-and-break cycles, lost context, duplicated logic, giant tangled files, framework version drift; silent data-integrity errors; an agent deleting a production database; skipped backups and environment separation; unpredictable costs (Softr, Kaspersky, Glide).

Sources:
- [7 Signs a UI Has Been Vibe Coded, The Fountain Institute](https://www.thefountaininstitute.com/blog/signs-vibe-coded-ui)
- [AI Slop Fonts and Gradients: The Tells That Give Away AI Design, 925 Studios](https://www.925studios.co/blog/ai-slop-design-tells)
- [The Biggest Problem With Vibe Coding, From 26 Audits, Axon Build](https://axonbuild.com/blog/what-goes-wrong-with-vibe-coded-apps)
- [Security issues in vibe-coded web apps, analyzed, Invicti](https://voltron81.invicti.com/blog/security-labs/security-issues-in-vibe-coded-web-apps-analyzed)
- [Everything that can go wrong when you vibe code an app, Softr](https://www.softr.io/blog/what-can-go-wrong-when-you-vibe-code)
- [Top 5 problems with vibe coding, Glide](https://www.glideapps.com/blog/vibe-coding-risks)
- [Security risks of vibe coding and LLM assistants, Kaspersky](https://www.kaspersky.com/blog/vibe-coding-2025-risks/54584/)
