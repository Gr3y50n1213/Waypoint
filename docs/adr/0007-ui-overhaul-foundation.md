# ADR 0007: UI overhaul foundation (Slate, Moss, Android Material 3 Expressive)

- Status: accepted by the visionary on 2026-11-06 ("It's better, go ahead and begin building it")
- Date: 2026-11-06
- Builds on: ADR 0005 (platform design languages). Supersedes the colour and shape parts of `UI-SPEC.md` section 2 where they differ.

## Context
The visionary reviewed eight revisions of an interactive prototype (private page "Waypoint UI Prototype", revision 8) and approved building it. The prototype is the reference: the built app must look the same before it is tried on the phones and tablets.

## Re-verification of Flutter support (2026-11-06, pub.dev pages and changelog read)
- `material_ui` 1.10.0 (flutter.dev). Its changelog mentions Expressive three times only: 1.2.0 adds the `StyleVariant` enum, 1.5.0 adds Expressive support for `IconButton`, 1.8.0 adds shape morphing (`MaterialShapeBorder`) and an Expressive IconButton example. No button groups, split buttons, wavy progress, loading indicator or expressive navigation.
- `cupertino_ui` 1.1.6. Its page lists standard Cupertino widgets and says nothing about Liquid Glass or iOS 26.
- `m3e_core` 1.1.5, MIT, verified individual publisher, 33 likes, about 2,800 downloads, needs Flutter 3.47 or newer. Unchanged since ADR 0005.
- Conclusion: nothing official covers Expressive or Liquid Glass yet.

## Decision
1. **Android: our own Material 3 Expressive wrappers on `material_ui`** (option A in the skill). No community UI package is added. `m3e_core` stays a reference only.
2. **iOS: native Apple design, structure only for now.** No Mac and no iPhone are available, so nothing for iOS is built or claimed. The wrapper layer keeps the seam (a platform switch inside each `Wp` wrapper), so the native shell can be added later without touching screens.
3. **Look: Slate, in a professional register, with the Expressive makeover on Android.** Default colour Moss (hue 154, saturation 40). The person may pick another accent in Settings (eight offered). Colours come from one engine (`app/lib/design/wp_palette.dart`) that builds every token from the hue and saturation for light and dark, and guards every text pair to WCAG AA. Surfaces are tinted slightly toward the accent. The route and recorded-data line stay one fixed pink (light D4247C, dark FF6BB3), never user-changed.
4. **Shapes (Android):** buttons and chips full round, fields 16, cards 24, sheets and dialogs 28, menus 22. Circles only for the Record button, avatars and scalloped badges. Pressing a button makes it squarer.
5. **Motion:** one calm curve for everything. Only celebrations (cheer, best-effort badge, streak milestone) may overshoot. The Record screen and charts never bounce. Reduce Motion replaces movement with an instant change.
6. **Progress waves:** used only for the weekly goal (still) and work really in progress such as uploads (moving). Everything else is a flat bar.
7. **Numbers:** one stat pattern everywhere: label on top, big value, small unit beside it. Tabular digits.
8. **Sport icons:** equipment ("gear") icons by default, figure icons as a Settings choice.
9. **Large screens:** under 600 dp bottom bar, one pane, portrait only; 600 to 839 dp rail; 840 dp and wider rail with list and detail; only tablets and unfolded foldables rotate. Half-open foldables: book posture = one pane each side of the hinge, tabletop = look above, touch below. Nothing is drawn or tapped across a hinge.
10. **Streaks (visionary request):** weeks in a row that reach a weekly activity target (default 3, choices 2 to 5, any sport). The wording never scolds. This knowingly departs from banned pattern 14 in `AGENT-GUARDRAILS.md` ("gamified pressure"): the visionary asked for it in a motivating form. Recorded in `docs/open-questions.md`.

## Build order
Foundation (palette engine, tokens, shape, motion, theme, restyled wrappers, gallery) then Record (ready screen, recording numbers, map, laps, save). Chat, Feed, Maps, Log, You and the tablet pass follow. Each stage: tests, then a side-by-side check against the prototype, then the phone and tablet.

## Gate
Before any screen goes on a phone or tablet it is rendered in Flutter and compared with the prototype for the same screen. Differences are fixed or written down.

## Consequences
- More code to own than a package, but no supply-chain risk and no surprise breaking changes.
- Look tests are rewritten for the new look; behaviour tests are kept.
- The streak week rule (week start, time zone, rest weeks) is not decided; the prototype uses Sunday. Needs the visionary's answer before the streak is built for real.
