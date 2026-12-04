# Roadmap: what is left, in order

Status on 2026-12-03. The longer reasoning is in `docs/plan-to-launch.md` and
`docs/plan-going-public.md`; this file is the short, ordered list an agent can work from. An item
is **done** only when its tests pass, you ran it and can show the result, the docs match, and
`docs/security-checklist.md` was run for anything that changes what the server sees.

## Already built and checked
Recording, the encrypted log and analysis; Feed, Maps, Log and You; accounts, passkeys,
encrypted sync, devices added by QR code; follows, posts, cheers, comments, messages, clubs,
events, segments, routes, challenges, live share; Health Connect, FIT, GPX, TCX, Strava import,
Bluetooth sensors, indoor recording; training load; 39 sports and strength logging; medals; group
badges; privacy zones and automatic start areas; abuse limits, weighted reports, appeals; the
on-device photo check; the key-transparency ledger, signed data and the server cluster (tested on
one computer); Play and F-Droid builds; CI on GitHub (Rust, app, licences, secrets; Android builds in the private cloud check).

## First, since 2026-12-03: federation
The owner: a personal project for now (friends and family), and federation has to work. Follow
the steps and checks at the top of `docs/plan-federation.md` (F1, then F2). The items below that
only matter for strangers (website, notice form, registrations, stores) are parked.

## Suggested order for the next agent
Done since 2026-12-01: the hosting kit, automatic child-safety reporting (off until the operator
registers), storage nodes (off), and deleting again after a restore. Next:
1. **What the owner has answered:** fill the policy blanks (`docs/publishing/QUESTIONNAIRE.md`).
2. **The website notice form** (A2): the website cannot go online without it. The design is
   `docs/adr/0036-notice-form.md` (reviewed once, decisions made 2026-12-03; nothing built). Build
   it in the ADR's order. Also before the Play release: the optional email screen in the app
   (mock-ups first), so an account can be deleted without the app.
3. **The rest of A2** (notices and appeals).
4. **A real trial** of the server kit on a rented server, then of storage nodes with a real
   recovery (`docs/plan-federation.md`). Both are rehearsed on throwaway cloud machines
   (2026-12-03); the real ones need the owner.
5. Extras (A7 to A10) only after the owner has launched a small invite-only test.

## A. Can be built now, with no outside decision
Each item says where to start and what "done" means.

1. **Child-safety reporting automation.**
   - Built 2026-12-02 (ADR 0034): the automatic CyberTipline report from a confirmed hold, a case
     queue with retries, counts in `doctor`/`stats`/`cybertip status`, tested end to end
     against a stand-in for NCMEC, switched off until the operator is registered (the one-year
     purge of evidence already existed). It follows NCMEC's public documentation and has **not**
     been checked against their schema or test server.
   - Left: after the operator registers, run it against NCMEC's test server and fix what it
     reports; cases from the website notice form; a push to the operator when a case fails; the
     UK report; the kinds not yet gathered (club, event, route, message as revealed); the lawyer's
     points in ADR 0034.
2. **Legal-driven features.** Built: "Download what the server holds", the health backup consent,
   the one-time heart-rate note, appeal while suspended (in the app), trimming old reports and the
   moderation log, dropping internet addresses on time, deleting again after a restore, outcomes
   told to reporters in the app, and the rule named when a post is hidden. Each `[NEEDS CODE]`
   note on the pages says what is still missing (checked against the code 2026-12-03): the website
   notice form with its automatic handling, counter-notices and the repeat-infringer rule; notices
   when an item is only blurred or the operator acts by command; an appeal from the web form (a
   blur has no appeal at all); an email address screen, or remove email from the policies. Also: a
   notice the operator can show all members. New screens need mock-ups the owner approves first.
3. **Federation, the rest.** The owner's direction (2026-12-02): anyone can host, files spread
   across servers, no data lost when one goes down. **Storage nodes first:** design
   `docs/adr/0035-storage-nodes-anyone-can-run.md`, build order `docs/plan-federation.md`
   (version 1 is built: locked server backups on nodes and recovery from them; off unless switched on; rehearsed on one cloud machine, not yet on separate real computers). The cluster, ledger and signed data are built
   and tested on one computer (`docs/plan-d3.md`, `docs/plan-d2.md`, `docs/design-collective.md`). **Today phones get
   nothing from a second node:** the app knows one address and pins one node's key; the signed node
   list (`core/src/nodes.rs`) is built and tested but not used by the server or the app; witness
   countersigning is not built. Left, in order: (a) use the node list, sign in on any node and add
   witness signatures; (b) attack tests across several server containers (D6) and a real run;
   (c) outside operators holding only public data; (d) placement, before any outside operator holds
   private data (`design-collective.md` section 10).
4. **Hosting kit.** Built in `deploy/vps/` (start with its `RUNBOOK.md`): a cloud-init file, a
   settings script, helper and update scripts, a restore drill and an uptime check. CI checks the
   files (`check-kit.sh`); the private cloud check also runs the first-boot file on a throwaway
   Ubuntu 24.04 machine (`boot-test.sh`) and then builds, starts, backs up, updates and restores a
   whole node there (`node-test.sh`, from 2026-12-03). **Not tried:** a rented server with a real
   name and a public certificate, and a real off-site storage company (a stand-in is used). Left:
   that first run, a prebuilt server image from CI (so a server need not compile for 15 to 40
   minutes), and the node approval tooling (signed public list). Starting points:
   `deploy/vps/RUNBOOK.md`, `docs/host-guide.md`, `docs/plan-going-public.md` section 10.
5. **F-Droid.** The recipe passes F-Droid's own lint in CI. Left: tag `v1.0.0` (a release: ask the
   owner), check that two builds of the same commit are identical, and open the merge request.
6. **Website.** Deploy-ready (`site/`, checked in CI). It waits on the domain, the policy blanks and
   the notice form: do not put it online before the form exists (`docs/publishing/WEBSITE.md`).
7. **Translations.** The framework (ARB files), English first.
8. **Extras.** Gear tracking (shoes, bikes, replacement reminders), the yearly recap, training
   plans from open templates. All run on the phone only.
9. **Wear OS app.** The design is chosen (`docs/watch-plan.md`); needs a paired watch.
10. **Maps extras.** Surface filter, an opt-in popularity layer, anonymous community routes.

## B. Needs the owner (an agent cannot do these)
- Check that the name "Waypoint" is free to use; buy a domain.
- Set a hosting budget; rent the servers. With two nodes every write needs both up; three nodes
  is the real fault-tolerant setup (`docs/host-guide.md`, cluster section).
- Decide who runs the service legally; fill in the blanks in `app/assets/privacy_policy.md`,
  `terms.md`, `health_data.md` and `site/src/`; have a lawyer read them.
- Register for the child-safety reporting service and any copyright agent a lawyer advises.
- Google Play account and a closed test of 12 testers for 14 days; F-Droid merge request.
- Real-world tests: outdoor accuracy on a 400 m track, a 60-minute recording with the screen
  off, real sensors, a watch.
- The App Store licence decision before any iPhone release (`docs/apple/`).

## C. After launch
The erasure-coded storage pool (needs six independent operators); opening node joining to anyone;
iPhone and iPad (`docs/apple/APPLE-AGENT-PROMPT.md`); a web version; an independent security
audit (none has been done yet).
