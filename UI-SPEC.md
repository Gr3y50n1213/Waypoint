# WAYPOINT UI SPECIFICATION (v1)

Companion to `PLAN.md` (section 10 and section 7). This file tells the agent exactly what to build, screen by screen, and how it should look and behave. If this file and `PLAN.md` disagree, stop and write the conflict in `docs/open-questions.md`; do not guess.

Everything here is free for every user. There is no paywall, no "locked" badge, no upsell screen, anywhere. Features that mainstream fitness apps charge for are built as ordinary features (see section 3).

---

## 1. Design stance

The target is **current, clean, and familiar, but not trendy and not a copy**.

- **Modern = follows today's platform conventions.** Material 3 Expressive on Android, native Apple design with real Liquid Glass on iPhone (see the fourth bullet below). This is what keeps the app from looking outdated as the operating systems evolve. It does NOT mean glow, gradients, Flutter-drawn glass, or "luxury" styling.
- **Genuine = plain, honest, readable.** Flat surfaces, real borders, solid colors, real numbers, words on buttons. Closer to a well-made field instrument than a lifestyle brand.
- **Familiar to someone coming from another fitness app.** Same mental model: bottom tabs, a feed of activity cards, a big record button, a map with charts underneath. Different execution in the details (palette, type, icons, wording, composition). Follow the "familiar, not copied" rules in `PLAN.md` section 10: design from the task, never trace a competitor's screens, never reuse their names, icons, or copy.
- **One structure, two native design languages.** Android follows **Material 3 Expressive**. iOS follows **Apple's design language with native Liquid Glass**. Screen order, navigation structure, wireframes, content, and wording are identical on both. The design language, controls, materials, shape, and animation style differ so each platform feels native. Never apply Material 3 Expressive on iOS or Apple styling on Android. Implementation rules are in the skill `material-3-expressive-flutter`.

### 1.1 Things the UI must never do
No Flutter-drawn glassmorphism or imitation glass (the only glass allowed is the real, native iOS Liquid Glass in system navigation chrome; see section 7), no decorative gradients, no neon glow, no floating blobs, no purple-to-blue "AI" palettes, no oversized everything-rounded cards, no emoji as interface elements, no stock-illustration empty states, no streak-shaming, no dark patterns, no fake urgency, no engagement-bait notifications, no ads, no upsell.

---

## 2. Design system (build this first, before any screen)

Create the design system as code in `app/lib/design/` with a living gallery screen (`/dev/gallery`, debug builds only) showing every token and component in light and dark, at small and large text sizes, on both platform styles. No screen may use a raw color, font size, or spacing number; everything comes from tokens.

### 2.1 Color tokens
Names are semantic; values are starting points to tune in the gallery. Every text/background pair must meet WCAG AA (4.5:1 body, 3:1 large text and UI boundaries). Run an automated contrast check in CI.

| Token | Light | Dark | Use |
|---|---|---|---|
| `bg` | #F6F3EC (paper) | #0B0D0B | App background |
| `surface` | #FFFFFF | #141714 | Cards, sheets |
| `surfaceAlt` | #EEEADF | #1C201C | Grouped rows, chart backgrounds |
| `border` | #D5CFC0 | #2C322C | 1px dividers and card edges |
| `ink` | #1E2420 | #ECE8DF | Primary text |
| `inkMuted` | #5A625B | #A7AEA6 | Secondary text (must pass AA) |
| `accent` | #C2410C (trail orange) | #F08A4B | Primary buttons, record button, active tab |
| `accentOn` | #FFFFFF | #1A0F08 | Text/icons on accent |
| `positive` | #2F6B4F | #6CC59A | PRs, goals met, success |
| `tertiary` | #A4532B (clay) | #E59A72 | Third colour after accent and green: a third series or share; never actions |
| `warning` | #A16207 | #E3B341 | Data-quality warnings |
| `danger` | #B3261E | #F2877F | Destructive actions, errors |
| `mapContour` | #D8CBB0 | #3B4237 | Decorative map-style backgrounds |
| `trail` | #D4247C (trail flag pink) | #D4247C | The route and all recorded-data lines. One fixed colour, identical in light and dark |

- **Where the accent goes (official, 2026-11-02):** only the primary action, the active tab, the record button and the current selection. **Recorded data uses one colour, `trail`** (decided 2026-11-02, replacing the earlier green and ink split): the route on every map, thumbnail, share picture and chart, and the heart-rate, pace, power and elevation lines. It is the same in light and dark, is never changed by the user and is never used for buttons or selection. A thin halo in the background colour keeps the line clear on busy maps. It has at least 3.1 to 1 contrast on paper, white, light and dark map land and the dark background. Route start dots are `ink`, end dots are `trail`. Zone bars, calendar days and summary bars use `positive`. Difficulty is green, `warning` and `danger` with words. Text links are `ink` with an underline.
- The light values of `accent` and `warning` were darkened to pass AA (accent #B83A08, warning #8F5A06); the table shows the first spec values. `app/lib/theme.dart` is the source of truth for the exact values.
- Android offers an **optional** "Match system colors" theme (Material dynamic color). Default is the Waypoint palette so the identity stays consistent.
- Sports share the one accent color (the visionary, 2026-11-05); every sport is shown with a text label and a distinct icon. Where several sports appear as parts of a whole, they take primary, secondary and tertiary (accent, moss green, clay) by size, then muted ink. Color is never the only carrier of meaning.
- **Chart palette:** colorblind-safe, validated against deuteranopia, protanopia, and tritanopia. Series are also distinguished by line style or direct labels, not color alone.

### 2.2 Typography
- System fonts: SF Pro on iOS, Roboto/Google Sans system font on Android. No custom font download.
- **Tabular (monospaced-digit) numerals** for every stat, timer, pace, table, and chart axis so columns align and live numbers do not jitter.
- Scale (all support Dynamic Type / system font scaling up to at least 200% without clipping; layouts reflow, never truncate key numbers):
  - `statHero` 56/60 semibold (record screen, activity header numbers)
  - `statLarge` 32/36 semibold
  - `title1` 24/30, `title2` 20/26, `headline` 17/22 semibold
  - `body` 16/22, `bodySmall` 14/20, `caption` 12/16 (never below 12)
  - `label` 14/18 medium (buttons, tabs)

### 2.3 Spacing, shape, depth
- 4-point grid. Spacing tokens: 4, 8, 12, 16, 24, 32, 48. Screen side gutter 16 (24 on tablets).
- Corner radii come from the approved prototype (ADR 0007; tokens `Rad` in `app/lib/theme.dart`): marks 4, inner tiles 16, fields 21, menus 29, cards 31, sheets 36, pills fully round; a photo or video inside a card 23, the card's corner less its 8 dp inset, so nested curves run parallel. On Android, Material 3 Expressive shape morphing is used only where it tells something (ADR 0014, rules 7 to 10): the Record control (a rounded square while recording, a circle when paused), selected choices in a connected button group, the loading indicator, pressed buttons (corners tighten), and celebration moments (a personal record, a finished goal, a new streak week); never on ordinary cards, rows or tables.
- Depth: 1px border and a flat fill. At most one subtle shadow for floating elements (record button, bottom sheets). No layered shadow stacks.
- Minimum touch target 48x48 dp / 44x44 pt. On the Record screen and during activity, controls are at least 64 dp and spaced apart for use with sweaty or gloved hands.

### 2.4 Iconography
- One icon family, outline style, consistent 2px stroke, drawn or licensed under a compatible open license (record in `docs/dependencies.md`). Do not copy any other app's icons.
- Icons support text; they do not replace it. Tab bar and primary buttons always carry text labels.

### 2.5 Motion and haptics
- Short, functional motion only, for a change of state (ADR 0014: expressive where you touch and move things, calm where you read numbers, fast everywhere). On Android, springs from the motion tokens (`WpMotion`): spatial springs, which may overshoot a little, for navigation, sheets, selection, presses and shape changes; effects springs, which never overshoot, for colour and opacity. Unrelated views fade through (Record: the countdown and the Save screen). Starting and stopping a recording do not change screens: the Record dock stays, Start morphs into Pause, Options and Sensor become Lap and Map, and the tray glides onto the bottom edge as the tab bar tucks away, calm and without overshoot (ADR 0024). Live numbers on Record never bounce or jitter; charts draw in once, then stay still. Sliders follow the finger, show their value while dragging and tick at each step. On iOS, the system's own springs. Honor "reduce motion": movement becomes an instant change or a fade, and the loading indicator holds still.
- Haptics: confirmation on start/pause/finish/lap, a light tick when a choice changes, a slider passes a step, or a drag reaches the point where letting go acts (swipe to delete, pull to refresh), a success buzz for a personal record or a streak badge, an error buzz on failed actions. Never on every tap. Respect the system and the app's own haptic settings.

### 2.6 Core components (each with all states: default, pressed, disabled, loading, error; light/dark; large text)
Buttons (primary, secondary, tertiary, destructive, icon-with-label), segmented control, tabs, chips and filters, list rows (with value, with toggle, with navigation), cards (activity card, summary card, club card, challenge card, route card, segment card), stat tile and stat row, sparkline, charts (line/area/bar/histogram/zone bars, all with scrub-to-inspect and screen-reader summaries), map view wrapper, elevation profile, splits table, avatar (initials fallback; no required photo), badge, toast/snackbar, banner (offline, data-quality, backup warning), dialog, bottom sheet, date/time/number pickers (use native pickers per OS), search field, empty state (text + one action), skeleton loaders, progress indicator, privacy-audience pill ("Only you", "Followers", "Club: name", "Anyone with link").

Platform-adaptive widgets: dialogs, action sheets, switches, pickers, back-swipe navigation, and scroll physics use native look and behavior per OS (Material 3 Expressive on Android; real native Apple controls on iOS, through platform views or a thin native layer, because Flutter's Cupertino widgets do not draw Liquid Glass). Screens use only our shared wrapper components in `app/lib/design/`, never a platform styling package directly. Our tokens style them; we do not draw fake native widgets or fake glass.

### 2.7 Layers (decided 2026-11-02)
Every main screen is built in the same three layers so people learn it once and never need instructions.
1. **Content:** the map, numbers and charts. Flat and solid. Never glass.
2. **Controls:** buttons and bars that float above the content. On Android, tonal rounded surfaces. On iPhone, real native Liquid Glass (tab bar, Back, Share, More). Primary actions inside content, such as Start, stay solid.
3. **Sheet:** slides up over the content (More sports, activity details, filters). Android modal sheet; iPhone native sheet with set heights.

Wireframes: `docs/design/wireframes/option-2-record-and-detail.html`.

---

## 3. Features that are normally paid: all built free

Every row is a normal, always-on feature. Names are our own plain descriptive names.

| Typical paid feature | Waypoint feature and where it lives |
|---|---|
| Full segment leaderboards with filters | **Segments** (Maps tab, Activity detail). All ranks, filters by time period, age and weight class (opt-in profile fields), sport |
| Route planning and creation | **Route builder** (Maps tab). Tap-to-draw, snap to roads/trails, elevation, round-trip suggestions, import GPX, export GPX/FIT/TCX, turn cues, offline |
| Personal and global heatmaps | **Heatmap** (Maps tab). Personal heatmap on device; community heatmap from opt-in aggregates |
| Training load / fitness-fatigue tracking | **Training Load** (Log tab). Fitness, fatigue, form with documented formulas |
| Per-activity effort score | **Effort score** on each activity, labeled as an estimate with a "how this is calculated" link |
| Training plans | **Plans** (Log tab). Local templates, on-device |
| Goals and progress | **Goals** (Log tab). Distance/time/elevation per week/month/year, plus custom |
| Advanced analysis: pace/HR/power zones, best efforts, fitness curve | **Analysis** tab inside Activity detail, and Log > Best efforts |
| Matched activities / compare on same route | **Same route history** on Activity detail with comparison chart |
| Live safety sharing | **Live Share** (Record screen and You > Safety) |
| Year-end recap | **Year recap** (Log tab, available from December 1 and any time for the past year), computed on device |
| Stat overlays on photos and video | **Share studio** (Share sheet) |
| Weekly/monthly/yearly summaries | **Log tab**, no gating |
| Custom map styles, 3D/terrain | **Map style picker** (standard, terrain/contours, satellite only if a license-clean source exists) |
| Gear tracking | **Gear** (You > Gear, auto-suggest per activity) |
| Athlete insights/trends | **Trends** (Log tab) computed on device. No cloud AI |

---

## 4. Navigation and information architecture

Bottom navigation, five items, always text-labeled, same order on both platforms:

1. **Feed**
2. **Maps**
3. **Record** (center, emphasized with the accent color)
4. **Log**
5. **You**

Platform behavior: iOS uses the native tab bar and swipe-back; Android uses Material 3 navigation bar, predictive back gesture, and edge-to-edge. Tablets and landscape use a navigation rail (Android) or sidebar (iPad) with the same five destinations.

Top-level structure:
- **Feed:** segmented control at top: *Following*, *Clubs*, *Challenges*. Top-right: Search, Notifications.
- **Maps:** *Explore* (default), *Routes*, *Segments*, *Heatmap*, *Offline maps* (segmented/chips).
- **Record:** sport picker, start, live recording (full-screen takeover with its own navigation).
- **Log:** *Activities* (calendar and list), *Training* (load, zones, plans), *Records* (best efforts), *Goals*, *Recap*.
- **You:** profile, followers/following, clubs, gear, devices and connections, privacy center, backup health, settings.

Every screen answers three questions visibly: where am I (title), what can I do (primary action), how do I go back (native back). Maximum depth of three levels from a tab root; deeper needs a justification in an ADR.

---

## 5. Screen specifications

For each screen: purpose, contents (top to bottom), actions, states. Every screen must define **loading, empty, error, offline, and large-text** behavior. Empty states are one honest sentence plus one action, never an illustration.

### 5.1 First launch and account
1. **Welcome:** product name, one-sentence promise ("Your activities, private by default. Free."), buttons *Create account* and *Log in*, link *What the server can see*.
2. **Create account:** username (or email), password with strength meter and show/hide, optional email, optional phone (explained as optional, for finding friends only). No server choice shown; *Advanced* link allows choosing one.
3. **Recovery key:** plain-language explanation ("Nobody, including us, can reset your password and read your data. Save this key."), options: copy, save to files, print, passkey, trusted contacts (later). Must confirm by re-entering 3 words or ticking "I saved it". Cannot be silently skipped; skipping needs an explicit "I understand my data will be lost if I forget my password" confirmation.
4. **Connect your data (all skippable):** Health Connect / Apple Health, watch/device brand grid, import file, import an archive from another app.
5. **Permissions, one at a time with a reason shown first:** location (precise, always/while-using for recording), motion, Bluetooth, notifications, health. Each has a "why" line and an explicit "Not now".
6. **Privacy defaults:** default audience for new activities (default *Only me*), privacy zone setup (set home/work), findable-by-contacts (default off).

### 5.2 Feed
- Header: segmented *Following / Clubs / Challenges*, Search, Notifications.
- **Activity card** (the core component): avatar, name, audience pill, relative time, sport icon + sport label; activity title; 3 headline stats in a row (distance, time, pace or speed; swap by sport); route thumbnail (OSM-based, privacy zone applied) or photo carousel; PRs/segment badges as text chips ("5K best", "3 segment PRs"); footer with *Cheer* (count), *Comment* (count), *Share*. Long-press or overflow: mute, hide, report.
- Feed is chronological. No ranking algorithm. Pull to refresh, infinite scroll, "new activities" pill when scrolled.
- *Clubs* view: club posts and club activities, club picker at top.
- *Challenges* view: active, upcoming, completed; join button; progress bar with number and unit.
- Empty: "Nobody to show yet. Find people to follow." with *Find people* (search, contacts, QR, invite link).
- Own pending uploads show a banner with progress and a retry; offline queue is visible, never silent.

### 5.3 Activity detail (the most important screen; build with Phase 1)
Scrollable page with a sticky header (title, audience pill, overflow menu: edit, share, export, delete, report). Tabs under the summary: **Overview, Analysis, Splits, Segments, Compare** (tabs collapse to a scrollable list on small screens).
- **Summary block:** sport, title (editable), date/time, location name (respecting privacy), description, gear used, training-partner tags, photos.
- **Hero stats:** distance, moving time, pace/speed (sport-aware), elevation gain; secondary row: elapsed time, average and max HR, power, cadence, calories (labeled *estimate*), effort score (labeled *estimate*).
- **Map:** full-width, pannable, style picker, privacy-zone trims shown subtly, km/mile markers, laps, start/finish, photos pinned. A **scrubber** link: touching a chart moves a dot on the map and vice versa.
- **Charts** (Overview): elevation profile with pace/speed overlay; HR; power; cadence; each toggleable, synchronized scrubbing, tap a point to see exact values, long-press a range to see average for the range, pinch to zoom.
- **Analysis tab:** HR/power/pace zone distribution (bar), best efforts in this activity (1k/5k/10k/etc. or power durations), grade-adjusted pace, power curve for rides, intensity breakdown, weather if recorded or entered, data-quality flag explanations.
- **Splits tab:** table (km/mi, laps, or auto per 1 km/1 mile) with pace, elevation, HR, power; best split highlighted by text ("fastest") and weight, not color alone.
- **Segments tab:** segments matched in this activity, with time, rank (only if the user opted in to public efforts), personal best comparison. Toggle *Share my times on public leaderboards* (plain-language note: "Servers can see your time on this segment, not your route").
- **Compare tab:** same-route history list; select one or more past efforts to overlay on the charts.
- **Data quality banner** if GPS gaps/jumps or missing sensor data; plain wording and a link to what it means.
- **Footer actions:** Cheer, Comment, Share. Comment list with composer; mentions; authenticity via signatures (invisible to users).
- Edit mode: title, sport, description, gear, privacy audience, hide map/pace/HR/power individually, trim start/end, merge/split, delete (confirmation).

### 5.4 Record
**Pre-record screen:**
- **Sport cards (decided 2026-11-02):** the three most recently used sports, each as its own card with its own *Start* button and an *Options* control for that sport's settings (auto-pause, sound, data fields, route to follow). Below them an *Other sports* button opens a tall sheet with search, a *Recent* row and a grouped list (on foot, on wheels, in water, strength and mobility). Choosing a sport there puts it first on Record and closes the sheet; it never starts a recording. The last sport used is always first; starting a different one moves it to the top and the third drops out. First launch shows Run, Ride, Walk. Sports not built yet are marked *Soon*, hand-entry sports *Manual*. No instruction text.
- Status as small chips with a green dot when ready (no sentences): GPS signal quality with text ("Strong / Weak / Searching"), sensors connected (HR strap, power meter, etc., with battery), offline map region available, battery level.
- Options: audio cues on/off, auto-pause on/off, countdown, route to follow (pick a saved route), interval workout (pick/build), live share toggle with recipients.
- Big **Start** button (accent, labeled, ≥64 dp), disabled until sport chosen; for GPS sports, can start before lock with a clear "waiting for GPS" note.

**Live recording screen (full-screen takeover):**
- 4 to 6 configurable data fields in a grid (default by sport). `statHero` size for the primary field. High-contrast, readable at arm's length in sunlight; optional glove-friendly mode (bigger targets, no tiny text).
- Swipeable pages: *Data* (fields), *Map* (live position, route-to-follow), *Laps/Intervals*, *Charts* (live HR/elevation).
- Bottom controls (always visible): **Pause/Resume** (large), **Lap**, and on pause: **Resume** and **Finish** (long-press or confirm to avoid accidental stop).
- Banners: GPS lost, sensor disconnected, low battery (offers battery-saver mode), storage low.
- Screen-always-on option; lock-screen controls and ongoing notification (Android foreground service) / Live Activity and Dynamic Island (iOS); Wear OS/watch later.
- Crash safety: on relaunch after a kill, a prominent "Resume your activity" or "Save what was recorded" prompt.

**Finish / Save screen:** summary map and stats, title (suggested), sport, description, gear, photos, audience, hide options, perceived effort slider (optional), *Save*, *Save and share*, *Discard* (confirmation). Shows upload/encryption status honestly ("Saved on this phone. Syncing...").

Strength and Yoga/mobility use a **logger** instead of a map: exercise picker, sets/reps/weight rows with quick add and copy-last, rest timer, templates, volume load, estimated 1RM (labeled estimate), timer and optional HR strap. Treadmill and indoor trainer modes show source of distance/power.

### 5.5 Maps
- **Explore:** full-screen map, search field on top, filter chips (sport, difficulty, distance, surface), layers button (style, heatmap, segments, routes, my activities), locate-me. Bottom sheet lists nearby routes and segments, drag to expand. Offline banner when tiles are not available with *Download this area*.
- **Route builder:** tap to add points, drag to adjust, snap toggle (roads/trails/straight), sport-specific routing, live distance and elevation profile, surface and difficulty hints, undo/redo, round-trip generator ("about X km"), save, export, send to device, follow in Record. Works offline for downloaded regions where on-device routing allows.
- **Route detail:** map, stats, elevation, surface breakdown, who has completed it (public routes), save, download offline, start.
- **Segments:** nearby list and map; segment detail with map, stats, leaderboard (filters: all-time, this year, age, weight class, following, clubs), your efforts, star. Create segment: select start/end on a route you ran, name, sport, check for conflicts.
- **Heatmap:** personal (default) with sport filter; community layer if the user opted in; color scale legend with text.
- **Offline maps:** list of downloaded regions with size and date, add region by drawing a box, auto-update toggle, storage used.
- The map follows the app's light or dark setting, on every screen that shows one, with the route in the single `trail` colour.
- Map attribution ("OpenStreetMap contributors") always visible but compact. No third-party map request leaks identity (see `PLAN.md` section 2).

### 5.6 Log
- **Activities:** calendar month view (dots by sport with text legend) toggling to list; filters (sport, date range, distance, gear, tag); search by title.
- **Summary headers:** week/month/year/all-time totals with comparison to previous period; sport breakdown; charts for distance, time, elevation, load.
- **Training:** Training Load chart (fitness, fatigue, form) with plain explanation and "how this is calculated"; weekly intensity distribution; zone settings (HR, power, pace; auto-estimate and manual); Plans (templates, on-device; calendar of planned sessions; mark done; adapt to missed days).
- **Records:** best efforts by distance and duration, per sport, with date and link to activity; PR history.
- **Goals:** create (period, metric, sport), progress bars with exact numbers, history. Streaks shown neutrally, never guilt-based.
- **Recap:** yearly and custom-period recap (pages of totals, longest, biggest climb, favorite routes, new PRs), shareable as image, computed on device.

### 5.7 You (profile and hub)
- Profile header: avatar, name, location (optional), follower/following counts, bio, sport badges, *Edit profile*. Weekly summary strip and recent activities. Public profile fields (age/weight class) are explicit opt-ins.
- Rows: Clubs, Challenges, Events, Gear, Saved routes, Starred segments, Devices and connections, Backup health, Privacy center, Notifications, Units and display, Accessibility, Data export/import, Help, About and server info.
- **Other user's profile:** same layout with *Follow* / *Requested* / *Following*, mute, block, report. Private profiles show a plain locked state and request button.

### 5.8 Clubs, Challenges, Events
- **Clubs list:** joined and discover (search, nearby, sport). **Club page:** header, join/leave, tabs *Posts, Members, Leaderboard, Events, About*. Private clubs show a lock and members-only note. Admin tools: edit, member requests, moderation, move anchor (advanced, hidden by default).
- **Challenges:** list, detail with rules, dates, qualifying sports, progress, leaderboard (opt-in public), join.
- **Events:** date, place, route attached, RSVP, attendee list (members only if private), add to calendar.

### 5.9 Search and discovery
One search screen with scopes: *People, Clubs, Segments, Routes*. **Find people:** username@server, QR code scan and show-my-QR, invite link, nearby, and *Find from contacts* (opt-in prompt explaining privacy, per `PLAN.md` section 4.6). Results show a follow/request button.

### 5.10 Notifications
Grouped list: follows and requests, cheers, comments and mentions, club and challenge updates, segment PR alerts (if enabled), sync/backup warnings. Settings per type, quiet hours, and channel controls (Android). Push content is an opaque ping; the app loads the details after fetching and decrypting.

### 5.11 Share studio
Opened from any activity *Share* button. Tabs: **Card, Photo/Video, Link, Export file**.
- **Card:** preview large, layout picker, light/dark, size (square, story), toggles for map, stats list, each stat, privacy zone note. Share button opens the system share sheet; Save to photos.
- **Photo/Video:** pick or capture media; overlay position/size; static or animated; timeline offset slider; export size (720p/1080p), cancellable progress; location metadata stripped by default.
- **Link:** create read-only link, expiry choice, revoke, copy; plain note that anyone with the link can view that activity.
- **Export file:** GPX, FIT, TCX.

### 5.12 Settings and Privacy center
- **Privacy center (top of settings):** one screen with: default audience, privacy zones (map editor), who can follow me, findable by contacts, hide from search, delayed sharing, live share contacts, blocked users, "What can the server see?" (plain-language page), active sessions and devices, app lock (PIN/biometric).
- **Devices and connections:** health platform status, connected brands with status ("Connected", "Needs sign-in", "Not available: vendor does not allow third-party access"), sensors, import/export, the public connector status list.
- **Backup health:** three rows with plain status: *On this phone*, *On your server*, *Across the network* (pool status), with last sync time and a *Fix* action when anything is not healthy. Never red-alarm language for minor issues.
- **Account:** username, email/phone (optional), password change, recovery key view/replace, passkeys, trusted contacts, export all data, delete account (strong confirmation with explanation).
- **Server info:** current entry node, its transparency card (jurisdiction, logging, retention), switch/migrate server.
- **Units and display:** metric/imperial (separate for distance, elevation, pace/speed, weight), theme (system/light/dark), map style default, first day of week, data field layouts per sport.
- **Accessibility:** larger text preview, reduced motion, high-contrast mode, haptics, screen-reader hints, audio cue verbosity.
- **About:** version, licenses, AGPL source link, donation link, report a problem (exports a sanitized log with no activity data).

---

## 6. States and edge cases (required for every screen)

- **Loading:** skeleton placeholders matching the final layout, never a lone spinner for content screens.
- **Empty:** one sentence + one action.
- **Offline:** banner at top, local content fully usable, actions that need the network are queued with visible status.
- **Error:** says what happened and what to do, in plain words, with retry; never exposes raw error codes except under *Details*.
- **Permission denied:** explains what stops working and links to system settings.
- **Syncing/conflict:** visible, non-blocking. Local data is never overwritten silently.
- **Server unreachable:** the app keeps working; reassign-entry-node offer after a grace period.
- **Large text, small screens, tablets, foldables, landscape, RTL languages, right-to-left mirroring** all tested.
- **Very long names, very large numbers, zero data, one data point, 12-hour activities, 100k-point tracks** all tested.

---

## 7. Platform adaptation rules

| Area | Android (Material 3) | iOS (native conventions) |
|---|---|---|
| Design language | Material 3 Expressive: spring motion, shape morphing, emphasized type, expressive components | Apple design language: native Liquid Glass in the navigation layer (tab bar, nav bar, toolbars, sheets, menus), flat calm content, system springs |
| Glass rule | None. No glass effects on Android | Glass only in the navigation layer, only via real native components, never on content, lists, cards, charts, or the live-recording numbers; never faked in Flutter |
| Navigation | Navigation bar, predictive back, edge-to-edge | Tab bar, swipe-back, large titles where standard |
| Dialogs and sheets | Material dialogs, modal bottom sheets | Alerts, action sheets, system sheet detents |
| Pickers/switches | Material pickers and switches | Native pickers and switches |
| Haptics | Android haptic constants | UIKit feedback generators |
| Recording surfaces | Foreground service notification, home widget | Live Activity, Dynamic Island, lock-screen controls, widgets |
| Theming | Waypoint palette by default, optional system dynamic color | Waypoint palette, follows system light/dark |
| Text | System font scaling | Dynamic Type |
| Permissions | Runtime flow with rationale | Staged prompts with pre-explanation |

Support the latest two major versions of each OS at minimum; re-run a design review on every new OS major release. Do not hard-code system bar heights, corner insets, or safe areas.

---

## 8. Accessibility requirements (acceptance gates)
- WCAG AA contrast for all text and UI boundaries, light and dark.
- Every control has a text label or accessibility label; charts have a text summary and data-table alternative; maps expose key stats as text.
- Full operation by screen reader (TalkBack, VoiceOver) and keyboard/switch control where the platform supports it.
- Works at 200% font scale; no information lost.
- No information conveyed by color alone; no flashing content.
- Record screen usable one-handed, with glove-friendly mode.

---

## 9. Content and wording rules
- Plain, specific, calm. No hype, no emoji in UI strings, no exclamation marks except truly celebratory (a PR) and sparingly. Labels are one or two words: "Add manually", not "Add an activity by hand instead"; the button that shares is "Share", not "Share card". The way a screen works must be obvious from its layers and layout, not from instruction text.
- One word per concept everywhere. Glossary in `docs/ui-glossary.md`: Activity, Route, Segment, Club, Challenge, Cheer, Follow, Audience, Privacy zone, Effort score, Training Load, Share (the button; the picture it makes is the share picture).
- Any estimate is labeled *estimate* with a link to how it is calculated (`docs/metrics.md`).
- Every sharing control states in one sentence who can see what.
- Strings externalized from day one for later localization.

---

## 10. Build order for the agent

1. **Design system + gallery** (tokens, typography, components, both platform styles, light/dark, large text). Review with the visionary before moving on.
2. **Low-fidelity wireframes** for: Feed, Activity detail, Record (pre/live/finish), Maps explore, Log, You, Share studio, Privacy center. Put in `docs/design/wireframes/`. Visionary approves.
3. **Record, Activity detail, Log, Share** (Phase 1, works with no server).
4. **Account, Feed, Profile, Notifications, Search** (Phases 2 and 3).
5. **Maps: Explore, Routes, Segments, Heatmap, Offline** (Phase 4, with offline maps starting in Phase 1).
6. **Clubs, Challenges, Events** (Phases 3 to 5).
7. **Share studio: link and video** (after Phase 3).
8. **Training plans, zones, recap, goals polish** (Phase 6).

After each step: screenshots on a small Android phone, a large Android phone, a tablet, an iPhone, in light and dark, at normal and 200% text. Attach to the phase report in `docs/design/reviews/`.

---

## 11. Definition of done for any screen
- Matches this spec and uses only tokens and shared components.
- Has loading, empty, error, offline, and large-text states.
- Passes accessibility checks (contrast, labels, screen-reader walkthrough).
- Looks right in light and dark, on both platform styles, at phone and tablet sizes.
- Has widget/golden tests for key states and an integration test for its main action.
- No competitor names, icons, copy, or screen traces anywhere.
- Reviewed by the visionary from screenshots before it is called finished.
