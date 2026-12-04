# Open questions

1. PQ crates: ADR 0002 picks ml-kem 0.3.4 and ml-dsa 0.1.2 (young). STILL UNVERIFIED: independent audit status of ml-kem, ml-dsa, opaque-ke 4.0.1. Re-check before Phase 2 and before launch.
2. Trademark/name availability for "Waypoint" (common word). Visionary to check.
3. Fitbit/Google API and Health Connect sync status: verify before building (PLAN.md section 14).
4. Google Fit retirement status: verify.
5. Docker not installed (needed for server packaging). Flutter installed on D: (see dev-setup.md).
6. Resolved: "rc" was a typo for /rc. Still open: trademark check for the name "Waypoint".
7. Secret sharing library for trusted-contact recovery: choose vsss-rs vs sharks (or other) before Phase 2 recovery work.
8. Erasure coding library: confirm reed-solomon-erasure suitability (maintenance, performance on ARM) before Phase 5b.
15. vector_map_tiles is a beta (9.0.0-beta.9): watch for a stable release that supports the current flutter_map, or switch to MapLibre Native if rendering speed or maintenance becomes a problem.
9. Satellite imagery: confirm licenses and hosting for Sentinel-2 (Copernicus), NAIP and national open orthophotos; decide the raster tile format (PMTiles raster) and who pays for hosting and bandwidth. Commercial imagery providers are not usable (no caching or offline use).
10. Terrain style: pick the contour and hillshade generation pipeline from open DEM data and estimate its storage size per region.
11. Map renderer: confirm the Flutter MapLibre binding and its PMTiles support on Android and iOS before Phase 1b.
12. Smart route suggestions: choose Valhalla costing profiles per sport vs BRouter, and decide what the routing server learns (start point, preferences) while keeping it separate from user identity.
13. Clubs placement now that the tab order is Feed, Maps, Record, Log, You: confirm clubs live under Feed and You.
14. Exercise library source: write our own open dataset or adopt a permissively licensed one, and record the licenses.
16. Routing engine for snapping drawn routes to roads and trails, route suggestions, and the Surface filter: pick Valhalla or BRouter, decide whether it runs on device or on an entry node, and package routing data per region (see PLAN.md 18.2).
17. Elevation for drawn and imported routes: needs a DEM pipeline (Copernicus or SRTM tiles packaged per region) so climb and difficulty are real, not "unknown".
18. A full network capture of a map session in a release build, to prove no connection is made (currently checked only by looking at the sockets in a debug build).

## Conflicts between documents (found 2026-11-02, not resolved by the agent)

19. **Glass.** `PLAN.md` section 10 says "No glassmorphism" and "do not copy decorative OS effects". `UI-SPEC.md` section 7 and `AGENT-GUARDRAILS.md` 3.3 allow real native iOS Liquid Glass in navigation chrome only. The agent follows UI-SPEC and the guardrails (they override). Please confirm and update the PLAN.md wording.
20. **Motion.** `UI-SPEC.md` 2.5 says motion is 150 to 250 ms and functional. The skill says Android uses Material 3 Expressive spring physics, which has no fixed duration and may overshoot slightly. Decide whether springs are allowed everywhere, or only in navigation and selection, with the fixed-duration rule kept on data screens.
21. **Shape.** `UI-SPEC.md` 2.3 says nothing larger than radius 12 except chips and the record button. The skill allows expressive shape morphing for the Record button, selection states, loading indicators and personal-record moments. Confirm that list.
22. **Wording of the stance.** `UI-SPEC.md` section 1 first bullet says "Material 3 on Android" and "does NOT mean glassy", while the fourth bullet says Material 3 Expressive and Liquid Glass. Suggest editing the first bullet so the section does not contradict itself.
23. **Cupertino.** `UI-SPEC.md` 2.6 says "Cupertino on iOS". The skill says real native controls through platform views, because Flutter's Cupertino widgets do not draw Liquid Glass. Confirm native controls are the intended meaning.
24. **Card radius.** UI-SPEC says 12; PLAN.md section 10 says no oversized rounded cards. 12 was used. Say if you want it smaller.

## Decisions needed before UI work continues

25. Approve or change `docs/adr/0005-platform-design-languages.md` (move to the standalone `material_ui` and `cupertino_ui` packages, one wrapper layer, own Expressive wrappers on Android, native controls on iOS).
26. Wireframes: required by `UI-SPEC.md` section 10 before more screens. Two examples (Record and Activity detail, Android and iPhone) are in `docs/design/wireframes/example-record-and-detail.html` for the visionary to react to. The other six screens follow once the style of these is approved.
27. iOS: needs a macOS build service pinned to the Xcode that carries the Liquid Glass SDK, an Apple Developer account, and an iPhone for checking. Decide when to start.
28. Accent colour use. The guardrails restrict the accent to the primary action, active tab, record button and current selection. The route line on maps and thumbnails, and the heart-rate chart line, are currently accent-coloured. Decide whether data lines may use the accent.
29. Light accent and warning values were darkened to pass AA (accent #B83A08 instead of #C2410C, warning #8F5A06 instead of #A16207). Confirm, or choose other values.

## Answered by the visionary (2026-11-02)

- Item 19 (glass): real Liquid Glass is for iOS only, in system navigation. Not on Android, never faked.
- Item 28 (accent on data lines): decided by the agent from the documents. The accent stays on the primary action, active tab, record button and current selection. Routes, zone bars, the calendar and summary bars use the support green. Heart-rate and power lines use ink. Start dots are ink, end dots are green. Difficulty shows green, amber and red with words.
- Item 29: the light theme is accepted as it is for now.
- Dark theme moved closer to black: bg #0B0D0B, surface #141714, surfaceAlt #1C201C, border #2C322C (UI-SPEC section 2.1 updated).
- The UI overhaul comes after the current build work is finished.

## Resolved by making the newest documents official (2026-11-02)

The visionary said the latest documents (`UI-SPEC.md`, `AGENT-GUARDRAILS.md`, the skill and the colour decisions) are the official version, and that anything older should be edited to match. `PLAN.md`, `UI-SPEC.md` and `docs/design/style-guide.md` were edited. Result:

- 19 (glass): resolved. Real native Liquid Glass on iOS navigation only. `PLAN.md` section 10 updated.
- 20 (motion): resolved. Fixed 150 to 250 ms or system springs on iOS and on data-dense screens; Material 3 Expressive springs on Android navigation and selection, through central motion tokens. `UI-SPEC.md` 2.5 updated.
- 21 (shape): resolved. Expressive shape morphing only for the Record button, selection states, loading indicators and personal-record moments. `UI-SPEC.md` 2.3 updated.
- 22 (wording of the stance): resolved. `UI-SPEC.md` section 1 first bullet edited.
- 23 (Cupertino): resolved. Real native Apple controls through platform views or a thin native layer. `UI-SPEC.md` 2.6 updated.
- 24 (card radius): resolved. 12 stays.
- 28 (accent on data lines): resolved, see above.
- 29 (light colours): resolved. Light accent #B83A08 and warning #8F5A06 stay.

Still open: 25 (approve the package choices in ADR 0005: which packages, own wrappers versus a vetted community package), 26 (wireframes), 27 (when iOS starts).

## Decided by the visionary (2026-11-02, after the first wireframes)

- Record shows the three most recent sports as cards, each with its own Start, plus an Other sports button that opens a searchable sheet (recent row, grouped list). A new sport moves to the top and the third drops out. First launch: Run, Ride, Walk. Based on a reference screen the visionary shared; lesson in `docs/design/lessons.md`.
- Shorter wording: "Add manually"; the share button is just "Share" (the generated picture is the "share picture").
- Layers: content, controls, sheet; real Liquid Glass only in the iPhone controls layer. Maps follow light and dark.
- One fixed route colour for all recorded data, the same in light and dark: `trail` #D4247C (agent's pick, contrast 3.1 to 1 or better on every surface tested). Replaces the earlier green and ink split for routes and chart lines.
- Option 2 wireframes (`docs/design/wireframes/option-2-record-and-detail.html`) are the working direction. Remaining wireframes (Feed, Maps, Log, You, Share, Privacy) wait for approval of this style.

Code is not changed yet. At the overhaul these need to change: route and chart colours to `trail`, Record sport picker, "Add manually", "Share", map light and dark, the layered layout.

## Round 3 feedback (2026-11-02), applied to the wireframes only

- Record has a plain, solid background. No map behind the sport cards, buttons or sheets. (Activity detail keeps its map.)
- Orange is too close to another fitness app. Proposed replacement: ink blue (#1D4E89 light, #7DB2EE dark; 8.4 to 1 and 8.8 to 1). Alternatives shown on the wireframe page: lake teal and pine. **Pending approval.** `UI-SPEC.md`, the style guide and `app/lib/theme.dart` still say orange until the colour is confirmed.
- iPhone sheets (Other sports and the Activity detail sheet) float inset from the screen edges with fully rounded corners, as iOS 26 sheets do, instead of ending in sharp corners at the bottom. Android sheets stay attached to the bottom edge with rounded top corners.

## Round 4 (2026-11-02): map back on Record with a blur behind the menu

The visionary asked for the map to return on Record, blurred behind the menu and clearing toward the top edge of the menu. Drawn in the wireframes three ways:
- **iPhone:** real system blur and glass behind the cards. Allowed (real native glass in the controls layer).
- **Android, default:** solid sheet, map clear above it. Follows `UI-SPEC.md` section 7, which says Android has no glass effects.
- **Android with blur:** shown for comparison and marked not allowed. It would be drawn by the app, which `AGENT-GUARDRAILS.md` 3.3 and the skill ban (imitated glass). Agent recommends the solid-sheet version. **Decision needed:** keep the rule, or change `UI-SPEC.md` 7 and the guardrails to allow blur on Android.
- Honest limit: iOS applies its own blur strength. The exact "fades out toward the top edge" curve may not be controllable with system components; a close match is expected, an exact one is not guaranteed. To be checked on a real iPhone.

## Round 5 (2026-11-02): remaining screens, menus and large screens, drawn as wireframes

`docs/design/wireframes/option-2-all-screens.html` draws Feed, Maps, Log, You, Privacy center, Share, Recording and Finish, three menus (Activity More, Sport options, Map layers) and layouts for tablet, iPad and foldable in portrait and landscape. Proposed rules, **pending approval** (not yet in `UI-SPEC.md`):
- Window width decides layout: under 600 dp portrait only, one pane, bottom tabs; 600 to 839 dp rotates, rail or sidebar, one pane; 840 dp and up rotates, rail or sidebar, two panes. This extends ADR 0004 (tablets rotate, phones do not) and includes foldable cover screens (phone), unfolded inner screens (tablet) and resizable windows.
- Recording is never interrupted by rotating, folding or resizing.
- Foldables: buttons never sit on the crease; half-open (tabletop) splits numbers and map above, controls below.
- Wide Feed stays in a centred readable column.
- Not drawn yet: loading, empty and error states, Clubs, Challenges, Segments, route builder, Messages, Notifications, Search.
Rules to confirm: the Finish and save screen is new (the app currently saves immediately).

## Approved by the visionary (2026-11-02): "build it all and test now"

Items 25 (package choices), 26 (wireframes) and the proposals in rounds 3 to 5 are accepted. The plan is `docs/design/overhaul-plan.md`. Item 27 (iOS) is still the visionary's to arrange; no iOS work starts.

## Tracking accuracy (2026-11-02, visionary's walk test)

Item 30: the A13 recorded about 1.57 miles (shown in kilometres) on a walk where a Fitbit Charge 6 said 1.45 miles: about 8% too high, outside the 2% target. (First reported as 2 times; that was a units mix-up.) Cause: GPS wobble being summed. Smoothing fix built and tested in simulation on 2026-11-02 (`docs/accuracy-testing.md`); a measured-route walk on real phones is still needed before Phase 1 can be called done.

## Added 2026-11-02 (after the large-screen and options stages)
31. **Online map tiles** (docs/maps-plan.md section 2): project-hosted PMTiles (recommended), the Protomaps hosted API (ask them about non-commercial scope), or another provider. Needs a decision before the map can continue past a downloaded region.
32. **Map renderer** for terrain hillshade and contours: custom painting on flutter_map, or MapLibre as PLAN.md 2 says. Needs an ADR.
33. **Terrain and satellite data licences** (docs/maps-plan.md sections 3 and 4): read the Mapterhorn attribution page; confirm Copernicus DEM, SRTM and 3DEP terms; confirm USGS NAIP service terms for app traffic. Satellite: NAIP for the United States and the 2016 Sentinel-2 layer elsewhere; no other provider's imagery.
34. ~~**Sign in with Apple and Google**~~ **Decided 2026-11-07 (ADR 0012):** passkeys instead, which also unlock the data; no Google or Apple sign-in. Still to check: PRF on the real devices with Google Password Manager.
35. **Auto laps** shipped as loop detection only (docs/design/auto-laps.md); interval detection and a "Smart, Distance, Off" setting wait for real interval tracks.

## Added 2026-11-02 (watch planning)
36. Watch model, Wear OS version, LTE or not (sets minimum OS and permissions): see `docs/watch-plan.md`, question 1.
37. Which phone the watch is paired to, given the shared test phones must not be disturbed; Wi-Fi debugging on the watch: questions 2 and 3.
38. Apple Watch ownership and model for the later watchOS app: question 4.
39. Watch priority: heart rate to the phone first (W1) or standalone recording first (W2): question 5.
36 answered: Galaxy Watch5 41 mm LTE (Wear OS 4 confirmed; a later version is unknown until checked on the watch). 38 answered: no Apple Watch yet. The Play Console account for the watch is agreed. 37 answered (2026-11-02): the Watch5 pairs to the S20 FE. 39 is still open (W1 heart rate to the phone, or W2 standalone recording, first). Item 41, health app sync defaults (docs/health-sync-plan.md), answered 2026-11-02: watch heart rate is automatic; writing to Health Connect is an option, off by default; the Watch5 has no Samsung Health workouts, the visionary's Fitbit (Google Health) can be a test source, and whether it writes to Health Connect is unverified.
40. Spike W0 results decide whether the Rust recorder runs on the watch (CPU architecture, battery) and whether our distance beats Health Services' own; also GPS accuracy and battery on the Galaxy Watch are unverified until measured.

## Added 2026-11-06 (UI overhaul build, ADR 0007)
41. **Streak week rule.** A streak is weeks in a row that reach a weekly activity target (2 to 5, default 3, any sport). The prototype started weeks on Sunday; the app uses Monday everywhere else, so the built streak starts weeks on Monday. Needs the visionary's answer on the week start, the time zone used for a week boundary, and whether a rest or holiday week may be skipped.
42. **Guardrail conflicts, decided by the visionary.** Streaks and the flame badge depart from banned pattern 14 in `AGENT-GUARDRAILS.md` ("gamified pressure"): they were asked for in a motivating, never scolding form. The new palette (default Moss, tinted Slate surfaces, user-chosen accent) and the larger rounded shapes replace `UI-SPEC.md` section 2 where they differ; the guardrails and UI-SPEC text should be updated to match ADR 0007.
43. **Route colour against Moss.** The fixed pink route (D4247C) and the Moss accent are at nearly the same brightness (1.12 to 1), so the old 1.5 to 1 brightness test was replaced by a hue test. Route lines now have a white casing in the route picture; the real maps (Record, Maps, activity page) need the same casing for people who cannot tell pink from green.
44. **Accent one step darker than the prototype.** Existing contrast tests require the accent to reach 4.5 to 1 on the page and raised surfaces, so the light-theme Moss is #327659 instead of the prototype's #398463.
45. **Activity screen map placement.** The approved prototype shows a scrolling page with the map in the Analysis tab; the visionary's 2026-11-04 choice (Activity C: map on top, panel pulled down for a near-full map) was kept when asked on 2026-11-06. Everything else on the screen follows the prototype.
46. **Own profile cover.** The You tab no longer shows the cover photo (the approved layout has none); the cover still shows on other people's profiles and in Edit profile. Say if it should come back above the name.
47. **Built since the 2026-11-06 note:** the Cheers list (the server already had the endpoint, no server change), message previews in the Messages list, the Offline and Waiting-for-a-connection banners with Try now, Share this on the streak sheet, Data fields, Route to follow with the On route and Off route chip, shared and nearby routes (item 48), and in the finish pass (item 49) interval workouts, the My activities and Heatmap map layers, share pictures over a photo or as a see-through sticker, and a live Climb number. **Still not built:** Live share (needs a privacy design with the visionary: it would share a live position, so the keys and who can see it must be agreed first, never invented). Live calories and cadence were built after the visionary said yes (2026-11-06): calories need your weight under You, Your body (age and sex optional), and cadence asks for the Physical activity permission when the Cadence number is chosen.
48. **Shared and nearby routes (ADR 0008, built on the phone on 2026-11-06 against the server that already had it; no server change).** A route page has Share with everyone and Stop sharing. Sharing first says what it means, trims the first and last 300 m (or more if the privacy setting is larger) and everything inside privacy zones, keeps only the longest remaining stretch, refuses under 1 km, and sends only the line, the name and the sport, with the username the server already shows. The Maps tab has Explore, Routes and Segments when signed in: Explore lists shared routes in the map box (never the person's position, at least about 5 km across, at most 2 degrees), by sport, ordered Shortest, Longest or Name, and a chosen route can be followed or saved. Segments lists the segments in the box and opens the existing leaderboard page. **Closest** (added in the finish pass): the server now sends each listing's area, and the phone orders by the middle of the searched map; older servers fall back to Shortest. **Not built:** a popularity count or a shared heatmap, anonymous public routes, road-aware smart routing, and paging past the server's 200 routes per area.
49. **Finish pass (2026-11-06, the visionary asked to finish everything possible before they come in).** Built and tested: the Google push relay on the server (`waypoint-server relay`, compose profile `push`, host guide "Google push") and Google push on the phone (only with the owner's Firebase settings; UnifiedPush still comes first); route listings carry their area (Closest); interval workouts (set up per sport in Record, options; the recording service speaks each step, buzzes and starts a lap, with the screen off too); My activities and Heatmap map layers (from the phone's own log, nothing leaves the phone) and Segments in the layers opens the Segments view; share pictures with a Plain, Photo or Clear background; a live Climb number; speed work (tabs built on first open, hidden tabs' animations paused, idle Record no longer redraws every second, photos and faces decoded at the size drawn, the log read off the screen's thread); layout fixes from a new sweep of every tab at five sizes and three text sizes (test/layout_sweep_test.dart). **Release builds:** the devices ran debug builds (about 10 s to open on the A13); a release build opens in well under a second. The first release build stopped at start (the code shrinker removed WorkManager's database class); fixed with android/app/proguard-rules.pro. **For review:** the interval sheet and live step, the map layer switches, and the share backgrounds use the approved components but were not drawn in the prototype first. **Waiting:** the live server stopped answering because WSL hung; restarting WSL (`wsl --shutdown`, then the Waypoint startup shortcut) needs the visionary's OK, and the server rebuild with the relay and the route areas follows (back up first). The phone handles the older server: Closest falls back to Shortest, and Google push stays off until the relay runs.
50. **Decided and built (2026-11-06):** live share (ADR 0009; server and phone built, live once the server is rebuilt), routes that follow paths (ADR 0010; snap-to-paths built, path data through the server once rebuilt; suggested loops and the Surface filter next), the signing key (ADR 0011; the build is ready for a release key, docs/google-play.md lists what Play asks for; the key is made with the visionary when publishing).

## Decided 2026-11-07
Items 19 to 29 and 41 to 46 were handed to the project lead by the visionary and are decided in `docs/adr/0014-design-decisions-expressive.md`.

## Open 2026-11-25 (goals check and independent review)
51. **Many shares from one start point (ADR 0031, second review #1).** Each activity's hidden start is moved independently, so a follower who collects many activities starting at the same place (20 to 40 loops from home, no privacy zone there) can fit the start from where each route reappears. Options: (a) tie the move to a coarse place cell instead of the activity, so repeated starts share one gap (cell edges need care); (b) notice repeated starts on the phone and suggest a privacy zone there (a new prompt: mock-up first); (c) only say it on the privacy page: "for the place you start from most, add a privacy zone". Recommended: (c) now, (b) with the next UI work. Owner to choose.
52. **How long a confirmed child-safety hold's records are kept (review finding S4).** A confirmed hold never ends: who reported it and the moderation rows are kept for ever, which goes beyond what-the-server-sees.md. The evidence copy itself is purged after a year (18 U.S.C. 2258A(h)). Needs a decision, likely with the lawyer already on the list: an end date for the rest, or a command to close a hold.

## Decided 2026-11-25 (owner)
- **51:** "do whatever's best that meets our goals and works out for the long term." Decided by the project lead: automatic private start areas (ADR 0032, to be written and given a second review before it is built): the phone notices where routes usually start and end, and hides one fixed, randomly moved circle there, as a privacy zone does, instead of moving the gap per activity. Until it ships, the privacy page says to add a privacy zone where you usually start.
- **52:** "as long as we legally have to, because we wouldn't want to keep it more than we have to." Built: a confirmed child-safety hold ends when its evidence is purged, one year after confirmation (18 U.S.C. 2258A(h), the one-year preservation of a reported item); who reported it and the hold's own records then go as for any settled report. For the lawyer: whether anything else requires longer, such as a law-enforcement preservation request (18 U.S.C. 2703(f)), which would need a way to mark one item as kept.

## Open 2026-11-28
53. **Decided and built 2026-11-28 (ADR 0033): activities merge field by field.** Was: **Two phones editing the same item between syncs (docs/sync.md).** The phone that syncs second keeps its version and sends it over the first one's; the first phone's edit is replaced at its next sync with no copy kept. Guardrails 4.8 ask to show the clash or keep both. Options: (a) keep the replaced version on the phone as a hidden earlier copy for a while, with "Restore earlier version" on the activity page (new UI: mock-up first); (b) merge field by field where the two edits touched different fields (name on one phone, notes on the other), and keep the newer one only where both changed the same field. Recommended: (b), which needs no new UI and covers the common case; (a) later if clashes on one field turn out to matter. Project lead to decide under the autonomous run order; written here because it changes what sync keeps.

## Open 2026-12-02
54. **Reporting to NCMEC (ADR 0034).** Built and off. For the owner and a lawyer: whether an automatic report that nobody viewed, sent when three independent members have reported an item, meets 18 U.S.C. 2258A; whether to report earlier (at the first qualifying report) or later; whether to send more account data (devices, passkey names, email). First technical step after registration: run it against NCMEC's test server, which will also show whether the XML matches their schema (it could not be checked without a login) and whether NCMEC answers 5001 or 5102 for a finished report.
55. **A public CI run of the Rust job failed once with no code change** between it and a passing run (public repository, runs 46824942068 and 46826213557 of 2026-12-02; the kit job failed in the first for a real reason, lost executable bits, fixed). Its log needs a GitHub login to read. The child-safety tests passed eight times in a row on this computer and in two private cloud runs, so the cause is not known; the next run (commit 77dae55) passed every job. If a Rust job fails again with no code change, read the log while signed in and find the test. **Cause found 2026-12-02** (after it failed again): two backup tests in `ops.rs` shared the system temp folder, and a backup clears half-made folders beside its destination, so run together one could delete the other's work (3 failures in 12 runs before the fix). The tests now have a folder each. That the 2026-12-02 failure was this one is likely but not proven (its log was not read).
56. **Storage nodes: who may hold copies (ADR 0035).** The owner asked (2026-12-02) that anyone can host. The 2026-11-13 decision says nodes are approved by the project first, and an independent review found real risks in holding people's data (even locked) on unvetted machines. Chosen for now: anyone can run the program and ask to join; the project approves each node; opening it without approval is a later step with terms for hosts. The owner may overrule this.

57. **The first storage-pool design did not protect anything (found 2026-12-02, fixed the same day).** Version 2 of ADR 0035 put extra copies of each backup on nodes under keys only the server held, with no way to send them back; two reviews checked its protocol and missed that losing the server lost the keys. Replaced by locked copies of the whole backup under the owner's backup key, with `pool recover`. Rule kept in `docs/plan-federation.md`: a protection is tested by losing the data and getting it back. Never merged to main as code that could be switched on for real people (off by default; the live server never ran it).
58. **A backup deletes any hidden `.<something>.partial` folder beside its destination** (`ops::backup`, since 2026-11-25), on the assumption that it made them. True for the backups folder it is meant for; if someone points `waypoint-server backup` into a folder that other programs use, their half-finished folders with such names would go. Narrowing it to day-named folders is a small change; not made yet.
59. **An account the operator suspends by command is told it has "four warnings"** (`app/lib/suspended_page.dart`, found 2026-12-03). The wording fits only a suspension from strikes. Needs wording for the other case and the server saying which it is; not changed yet.
60. **Child-safety material is sent to NCMEC only after three independent members report it** (ADR 0034; one report hides and holds for 30 days, then the copy is deleted). The policy pages said otherwise until 2026-12-03 and now describe the code. Whether acting only on three reports meets the legal duty to report is a question for a lawyer before open sign-up.
61. **A blurred item has no appeal, and its owner is not told** (only hidden items can be appealed). The pages now say so. Whether the law allows it (DSA articles 17 and 20) is a lawyer question; building both is the safer answer.
62. **Older documents disagree with later decisions** (found by a cold read, 2026-12-03): `UI-SPEC.md` and `AGENT-GUARDRAILS.md` still name an orange accent where ADR 0007 chose Moss; `PLAN.md` names `flutter_rust_bridge` where the bridge is one `call(method, json)`; `CLAUDE.md` points to `docs/work-order.md` (2026-11-07) as what to build next, while `docs/ROADMAP.md` is the current list. Follow the ADR, the code and the roadmap. Changing the owner's rule files needs the owner.
63. **A profile cleared after reports cannot be put back** (found 2026-12-03). Moderation deletes its photos, cover and bio (`safety::clear_profile_media`), so a successful appeal clears the strike but restores nothing. The owner of the profile can set them again from their phone. Either keep a sealed copy until the appeal time has passed, or say so in the appeal screen and the terms.

## Open 2026-12-03 (second round of security checks)

Product choices, not changed yet.

68. **The lock screen shows heart rate during a recording and names in notifications.** A product choice; an option to hide them would need a mock-up.
72. **There is no in-app notice when the terms or privacy policy change.** A product question (a new screen needs a mock-up) and, before strangers use it, one for a lawyer. The other half, maps downloading by themselves, is decided: they keep doing so (the owner, 2026-12-03).
