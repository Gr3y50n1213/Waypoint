# ADR 0020: A placeholder brand, the Staggered start mark

Date: 2026-11-09. Status: accepted. The visionary chose it after eight rounds of logo work and
called it a placeholder: a running track may be too specific for an app that is also for riding
and walking, so a final logo is still open.

## Context
- The app still had Flutter's default icons. Notifications used the launcher icon as their small
  icon, which Android draws as a grey blob.
- People choose their own accent colour in the app (ADR 0007), so the logo cannot depend on
  particular colours.

## Decision
- **Mark:** two lanes of a leaning running track with a staggered start: the outer lane's start
  line sits further round the bend, the way real races start. The idea: everyone in their own
  lane, at their own pace, together. It is one colour only: ink, white, or the chosen accent. The
  geometry is in `docs/brand/` (see docs/brand.md).
- **Name:** "waypoint" in lowercase, set in Archivo Bold Italic at 112.5% width with -1% letter
  spacing. The mark leans at the same 10 degrees as the italic.
- **App icon:** black on white by default. "App icon in your colour" (Settings, Appearance; off
  by default) switches it to the white mark on the chosen accent. The visionary asked for both:
  colour optional, light the default.
- **Android:**
  - Adaptive icons, each with a monochrome layer for Android 13+ themed icons.
  - The manifest has one launcher alias per icon: `IconDefault` plus one per accent, all aimed at
    MainActivity. Exactly one is enabled at a time; `AppIcon.kt` switches them with
    `DONT_KILL_APP`, new one first, and does nothing when the right one is already on.
  - The app asks for a switch when the setting or the accent changes (deps.dart).
  - The old PNG mipmaps are removed. minSdk is 26, so every device uses the adaptive icon.
  - Notifications use `ic_stat_waypoint`, the one-lane small-size mark in white.
- **iOS:** one 1024 px icon (Xcode 14+ makes the other sizes): black on white, with dark-mode
  (white on ink) and tinted variants (Xcode 16+). The accent option is not on iPhone yet: it
  needs alternate icons and Swift code, and there is no iPhone build to test them.

## Consequences
- Some launchers move the icon off the home screen into the app list when the alias changes.
  The switch's subtitle says so.
- MainActivity no longer has the launcher filter itself. Starting it directly still works (it is
  exported), but anything that looks for "the launcher activity" now finds an alias.
- On iPhone, alternate icons would show a system notice each time the icon changes.
- `app/web` still has Flutter's default favicon and icons. The web build is not shipped.
- Archivo is under the SIL Open Font License. It is not bundled in the app; the app's own text
  uses the phone's font.
- The full brand board (lockups, clear space, sizes, colour, type, uses, don'ts) is on the
  design canvas linked from docs/brand.md.
