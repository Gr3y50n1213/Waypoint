# For AI coding agents

Before changing anything, read `PLAN.md`, `UI-SPEC.md`, `AGENT-GUARDRAILS.md` and
`docs/state.md`. `AGENT-GUARDRAILS.md` applies in full.

- UI work follows `UI-SPEC.md` and `docs/adr/0005-platform-design-languages.md`: Material 3
  Expressive on Android, native Liquid Glass on iOS, the same structure on both. Screens use only
  the wrappers in `app/lib/design/`.
- Security and privacy come first on every change. Run `docs/security-checklist.md` before a
  release.
- Never write a real location into the repository. Tests and screenshots use made-up places.
- No emojis anywhere.
- Build and test commands are in `BUILDING.md`.
- The iPhone app has its own brief: `docs/apple/APPLE-AGENT-PROMPT.md`.
