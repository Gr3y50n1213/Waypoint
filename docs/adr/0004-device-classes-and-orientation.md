# ADR 0004: Device classes, tablets and orientation

- Status: accepted (visionary decision, 2026-11-02)

## Context
Test devices are a Galaxy Tab S11+ (tablet), Galaxy S20 FE and Galaxy A13 4G (phones), plus an iPhone and an iPad (via cloud builds). The visionary requires an explicitly tablet- and iPad-friendly UI, with landscape supported on tablets only.

## Decision
- **Device class** is decided at run time from the window's shortest side in logical pixels: 600 dp or more is a tablet, less is a phone. This is the Material breakpoint and handles split-screen and foldables, because it follows the window, not the hardware.
- **Orientation:** phones are locked to portrait. Tablets and iPads rotate freely (portrait and landscape). Enforced in Dart (`app/lib/adaptive.dart`) and, for iPhone, in `Info.plist`; iPad's plist allows all four orientations.
- **Navigation:** windows 720 dp wide or more (tablets in either orientation, wide desktop windows) use a side navigation rail with text labels always visible; narrower windows use the bottom bar. Same five tabs, same words (docs/ui-glossary.md).
- **Layout rule for all future screens:** every screen must be designed and tested at three sizes: phone portrait (360x800), tablet portrait (800x1280) and tablet landscape (1280x800). Wide layouts use two panes where it helps (for example Log: list on the left, activity detail on the right; Feed: feed plus detail) rather than stretching single-column content. Record screen keeps huge numerals on every size.
- Tablets get no features phones lack; only layout differs.

## Consequences
- Widget tests cover classification, rail vs bar, and the orientation request for each device class.
- Real-device checks on the Tab S11+ (and iPad via TestFlight) are part of every UI milestone.
- Phone landscape is intentionally unsupported; revisit only if the visionary asks (e.g. for car or bike mounts).
