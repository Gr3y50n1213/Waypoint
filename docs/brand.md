# Waypoint brand (placeholder)

Decision: ADR 0020. Brand board and all the logo rounds:
kept privately by the owner.

## The mark
- **Files:**
  - `brand/waypoint-mark.svg`: two lanes, for 40 px and up.
  - `brand/waypoint-mark-small.svg`: one lane and one start line, for 32 px and below.
  - Both are drawn on a 100-unit grid and use `currentColor`.
- **Script:** `brand/make_mark.py` redraws both. Change the numbers at its top to adjust:

  | Setting | Value |
  |---|---|
  | Lean | 10 degrees (tan 0.175), the slant of Archivo Italic |
  | Lane width | 6.7 |
  | Gap | 2.9 |
  | Corner rounding | 1.7 |

- **Construction:**
  - Two even lanes round two bend centres.
  - The outer lane's start line is 32 degrees round the bend; the inner one is on the straight.
  - Start lines are parallel-sided slots with soft corners.
  - The mark is slanted, not rotated, so the straights stay level.
- **Fit:** it reaches at most 34.6 units from the centre of the 100-unit icon. That is inside the
  circle Android never crops (45.8).
- **One colour only:** ink #121212, white, or the accent someone picks (Moss #327659 by default).
  No gradients, shadows, outlines or second colours.

## The name
- "waypoint", always lowercase, in Archivo Bold Italic at 112.5% width with -1% letter spacing.
  Archivo is a free Google Font.
- **Horizontal lockup**, with F as the font size:
  - The mark is 2.2 F square; its lanes then match the letters' stroke weight.
  - Move the mark down by 0.07 F so it centres on the lowercase letters.
  - Start the name 0.134 F inside the mark's box.
- **Clear space:** the x-height of the name on every side.
- **Smallest size:** the lockup at 96 px wide.

## Colour and type
- **Colours:** Ink #121212, White #FFFFFF, Paper #F5F5F2, and the eight app accents as their light
  theme draws them:

  | Accent | Hex |
  |---|---|
  | Moss | #327659 |
  | Blue | #2466B2 |
  | Trail orange | #B9410E |
  | Teal | #1C7875 |
  | Clay | #A73F2F |
  | Gold | #856314 |
  | Plum | #864790 |
  | Slate | #5C6B7A |

- **Type:** Archivo Bold Italic for the name and display numbers on share pictures and marketing.
  Inside the app, the phone's own font (Roboto, SF Pro).

## In the app
- **Default icon:** black on white. "App icon in your colour" (Settings, Appearance, off by
  default) makes it the white mark on the chosen accent. Android only for now.
- **Android:**
  - `res/mipmap-anydpi-v26/ic_launcher.xml` is the default: `drawable/ic_launcher_foreground_ink`
    on white.
  - `ic_launcher_<accent>.xml` are the accent versions: `drawable/ic_launcher_foreground`, in
    white, on `@color/ic_launcher_<accent>`.
  - The white foreground is also the monochrome layer for themed icons.
  - The launcher aliases are in AndroidManifest.xml; `AppIcon.kt` switches them.
  - Notifications use `drawable/ic_stat_waypoint`.
- **iOS:** `Assets.xcassets/AppIcon.appiconset` holds three 1024 px images, all without
  transparency:
  - black on white (default)
  - white on ink (dark mode)
  - white on black (tinted mode)
