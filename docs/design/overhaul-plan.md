# UI overhaul plan

Started 2026-11-02 after the visionary said "I give you permission to build it all and test now". Follows `CLAUDE.md`, `UI-SPEC.md`, `AGENT-GUARDRAILS.md`, the skill `material-3-expressive-flutter` and `docs/adr/0005-platform-design-languages.md`.

## Approvals taken from the visionary's replies

- Direction in ADR 0005: Android is Material 3 Expressive, iOS is native Apple design with real Liquid Glass, same structure, screens use only our wrapper components, no faked glass.
- Wireframes in `docs/design/wireframes/` (option 2 and all screens) are the design to build from.
- Accent colour: ink blue (#1D4E89 light, #7DB2EE dark). Trail colour #D4247C for all recorded data. Dark theme near-black.
- Record: three recent sports as cards, each with Start; Other sports sheet with search; map behind with a solid sheet on Android (no blur, as the spec says).
- Large screens: width decides layout (compact, medium, expanded), phones portrait only, foldable crease and tabletop rules.
- Package choices: our own wrappers on Flutter's standalone `material_ui`; no community UI package; iOS later, when the visionary sorts out the Mac build.

## What cannot be done now

- iOS: no Mac, no iPhone. The wrapper layer is built so an iOS implementation can be added; nothing iOS is built or checked.
- Real Material 3 Expressive widgets from the framework do not exist yet. Expressive behaviour (spring motion, selection shape change) is built by us inside the wrappers.

## Stages (each ends with tests passing, a commit and a device check)

1. Tokens and theme: ink blue, trail colour, contrast tests, replace orange and the green or ink data colours in code.
2. Move to the standalone `material_ui` package.
3. Wrapper layer in `app/lib/design/`, then every screen uses only wrappers. A test fails if a screen outside `design/` uses a raw Material control.
4. Screens to the wireframes: Record, recording, finish and save, Activity detail, Share, Feed, Log, You, Maps.
5. Large screens: size classes, rail, two panes, foldable crease and tabletop.
6. Verify on the Tab S11+ (and a new phone once its USB prompt is accepted), screenshots, docs, honest report.

The A13 is in use by the visionary and is not touched.

## Added 2026-11-02: tracking accuracy stage

The visionary's walk showed about 8% too much distance (1.57 miles against a Fitbit's 1.45; first reported as 2 times, a units mix-up). A tracking accuracy stage is added after the UI stages: noisy-walk simulation tests, filtering and smoothing in the Rust core, then a measured-route walk on real phones. The visionary's walk track can be used if exported as GPX.
