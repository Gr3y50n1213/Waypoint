# Design

The rules are `UI-SPEC.md` and section 3 of `AGENT-GUARDRAILS.md`. Platform design languages:
`docs/adr/0005-platform-design-languages.md`. A new screen needs a mock-up the owner approves
before it is built.

| File | What it holds | Last changed |
|---|---|---|
| `style-guide.md` | Colour, type and spacing values; the code is `app/lib/theme.dart` | 2026-11-05 |
| `ui-spec-status.md` | How far the app was from `UI-SPEC.md`. Old: check the app and `docs/state.md` | 2026-11-08 |
| `lessons.md` | Design lessons in words | |
| `wireframes/` | Mock-ups as web pages, open in a browser. Later ones override earlier ones | |
| `overhaul-plan.md`, `auto-laps.md` | Earlier plans | 2026-11-02 |
| `../brand.md` | Placeholder name style and logo (ADR 0020) | 2026-12-01 |
| `../ui-glossary.md` | One word for each thing, in the code and on screen | 2026-11-08 |

Shared wrappers that every screen uses are in `app/lib/design/`.
