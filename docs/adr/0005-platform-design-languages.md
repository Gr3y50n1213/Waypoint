# ADR 0005: Platform design languages (Material 3 Expressive on Android, native Liquid Glass on iOS)

Status: **Direction decided by the visionary (2026-11-02): Android uses Material 3 Expressive only, iOS uses native Apple design with real Liquid Glass only, same structure on both, screens use only our wrapper components, no faked glass. Still open: the package choices below (item 25 in `docs/open-questions.md`). No UI package may be added and no screen built until those are approved.**
Date: 2026-11-02
Governing documents: `UI-SPEC.md`, `AGENT-GUARDRAILS.md`, skill `material-3-expressive-flutter`.

## What was verified today (Step 0 of the skill)

Sources read on 2026-11-02:
- Flutter blog, "Material and Cupertino decoupling are here": https://flutter.dev/blog/decoupling-material-cupertino
- Search results on pub.dev packages (pages summarised by the search tool, not read in full).

Findings:
1. **The decoupling has shipped.** In August 2026 the Flutter team froze changes to the Material and Cupertino libraries inside the framework and published exact copies as `material_ui` 1.0.0 and `cupertino_ui` 1.0.0 on pub.dev. Both accept outside contributions since 2026-08-13, ship on their own schedule and use semantic versioning. The in-framework libraries will be deprecated and later removed, with no date given. The suggested migration is `dart fix`, described as drop-in.
2. **Material 3 Expressive and Liquid Glass are not released in those packages.** The post says official implementations are "underway" and gives no dates. This replaces the older statement (2025) that Expressive was not being developed.
3. **Community packages exist** for both, none yet vetted by us:
   - Android: `m3e_core` and `material_3_expressive`. `m3e_core` states it needs Flutter 3.47.0 or newer and builds on `material_ui`.
   - iOS (real native controls through platform views): `cupertino_native_ui` 0.2.0 (the most complete in the results: glass effects, tab bars, toolbars, sheets, menus; some features need iOS 27 and Xcode 27), `cupertino_native_plus` 0.0.1, `liquid_glass_ios_widgets` 0.3.1 (unverified publisher, about 600 downloads), `glassy_ui_ios` 0.3.1 (minimum iOS 17, needs Xcode 26).
4. The app builds today on Flutter 3.47.9 and still imports `package:flutter/material.dart` from the SDK.

Not verified: licences, maintenance, publishers, source behaviour (network calls, native code) and performance of any community package. None may be added until that is done (skill section 3). We have no Mac and no iPhone, so nothing on iOS has been built or seen.

## Where the code stands against the skill (honest gap list)

- **Wrapper layer:** `app/lib/design/components.dart` holds shared widgets (cards, pills, stat tiles, banners) but there is no per-platform split. Screens still call Flutter Material widgets directly (`FilledButton`, `SegmentedButton`, `NavigationBar`, dialogs, switches). The skill forbids this.
- **Android:** the look is Material 3 baseline with Waypoint tokens. It is not Material 3 Expressive: no spring motion tokens, no shape morphing, no button groups or split buttons, no wavy progress, no flexible app bars.
- **iOS:** does not exist. Needs a Mac build service, the Xcode that carries the Liquid Glass SDK, and either vetted native-control packages or our own platform views.
- **Guardrail conflict to confirm:** guardrails section 3.3 bans glassmorphism. The skill permits real system Liquid Glass in iOS navigation chrome only. This ADR assumes the skill's reading (real native glass in navigation yes; Flutter-drawn imitation never).

## Proposed decision (for the visionary to approve)

1. **Move imports to the standalone packages** (`material_ui`, `cupertino_ui`) with `dart fix`, as its own small change with the full test suite, before any other design work. This removes the deprecation risk and is what the Expressive packages build on.
2. **One wrapper layer** in `app/lib/design/` (`WpButton`, `WpSegmented`, `WpTabBar`, `WpSheet`, `WpMenu`, `WpProgress` and so on) that picks the Android or iOS implementation. Screens use wrappers only. Migrate screen by screen, in the order Record, Log, detail, Feed, You, Maps.
3. **Android:** our own wrappers implementing Expressive behaviour on `material_ui` (option A in the skill). Evaluate `m3e_core` only after vetting; if used, it stays behind the wrappers.
4. **iOS:** real native controls through platform views (our own thin Swift layer, or a vetted package such as `cupertino_native_ui`). Never imitate glass in Flutter. Record and other data-dense screens keep solid, high-contrast surfaces on both platforms.
5. **Gate:** screenshots of every screen on both platforms, the banned-pattern review, and a structure parity check per screen. If no iPhone is available, say so in each report.

## Risks

- Platform views cost performance and complicate gestures over the map; measure before committing.
- Young packages may be abandoned; wrappers keep them replaceable.
- Expressive and Liquid Glass may land officially in `material_ui` and `cupertino_ui` soon, which could make parts of the custom work unnecessary. Check again before starting the Android motion and shape work.

## Not decided here

Whether to spend effort on Expressive now or wait for the official packages, and when iOS work starts (needs a macOS build service and a decision on an Apple developer account). Recorded in `docs/open-questions.md`.

## Own wrappers versus community packages (checked 2026-11-02 on pub.dev)

Two candidates were read on their pub.dev pages. Source was not read.

| | `m3e_core` (Android, Material 3 Expressive) | `cupertino_native_ui` (iOS, real Liquid Glass) |
|---|---|---|
| Version | 1.1.5, published 3 days before the check | 0.2.0, published about 26 days before |
| Licence | MIT | BSD-3-Clause |
| Publisher | verified, single individual | verified, single individual |
| Use | 33 likes, about 2,300 downloads | 0 likes, about 600 downloads |
| Needs | Flutter 3.47 or newer and `material_ui`; also `motor`, `path_drawing` and others | iOS only; some features need iOS 27 and Xcode 27 |
| Known cost | Components were deprecated and renamed within weeks (card lists replaced by segmented lists); earlier breaking changes | Each page body runs in its own Flutter engine, so state cannot be shared and Flutter widgets cannot be mixed into the native body; several setup caveats in its README |

Reading: both are young, single-maintainer and still changing their APIs. `m3e_core` is the more mature. `cupertino_native_ui` solves a hard problem (real glass) but constrains how screens are built.

Own wrappers: full control, no supply-chain risk, no surprise breaking changes, and the same wrapper layer is needed anyway. Cost: more work, and on iOS our own Swift cannot be compiled or seen without a Mac build service, so iteration there is slow.

Recommendation: Android, build our own Expressive wrappers on `material_ui` and use `m3e_core` only as a reference, switching to the official package when it ships. iOS, defer until there is a Mac build service; then trial `cupertino_native_ui` behind our wrappers on a small screen to see whether its per-page engine limit is acceptable, and fall back to our own thin Swift layer if it is not.

## Re-checked 2026-12-03 (before a wording change on the sign-up screen; no package added)
- `material_ui` is at 1.12.0 on pub.dev; its changelog now adds Material 3 Expressive support in
  pieces (for example 1.11.0, "Adds Material 3 Expressive support and selectable states for
  ElevatedButton"). It does not announce the full set. The app asks for `^1.9.0`.
- `cupertino_ui` is at 1.1.7; no release note mentions iOS 26 or Liquid Glass.
- The decision above stands. When the wrappers are next worked on, compare them with what
  `material_ui` now ships. Sources: https://pub.dev/packages/material_ui/changelog and
  https://pub.dev/packages/cupertino_ui/changelog
