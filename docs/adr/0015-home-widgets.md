# ADR 0015: Home-screen widgets with Jetpack Glance

Date: 2026-11-07. Status: accepted (the visionary asked for at least three polished, resizable
widgets and left the choice to us; Quick start is their favourite).

## Context
The first widgets were pictures painted on a canvas and stretched into place. They looked basic,
did not reflow when resized (a Start button off centre, text squashed), and their text was part
of a picture, so it ignored the phone's text size and screen readers saw one blob.

The Material 3 Expressive skill says Android widgets use the official libraries (Glance).
Glance 1.2.0 is the current stable release (androidx.glance, Apache-2.0, Google). It needs the
Compose compiler plugin (org.jetbrains.kotlin.plugin.compose, the same version as Kotlin, 2.4.0).

## Decision
Four widgets (five since Training load), written with Glance, each with a layout per size (one cell, a row, two rows, two
rows and wide; WidgetModel.kt, unit-tested):

| Widget | Sizes | Shows |
|---|---|---|
| Quick start | 1x1 to 4x2 | A centred Start for the current sport (one tap starts it); larger sizes add your other two sports. While recording: a clock that ticks by itself, how far, Pause or Resume, Lap, and Finish once paused. |
| This week | 2x1 to 4x2 | The week's total and the goal ring; wide adds a bar per day in the person's week order, and the streak. |
| Last activity | 2x1 to 4x2 | The sport's icon, the name, when, the distance, time and pace. |
| Streak | 1x1 to 2x2 | The flame (lit once this week counts), weeks in a row, the best. |
| Training load (added 2026-11-08, stage 4.1) | 1x1 to 4x2 | Form in a word (or "Still settling"), fitness, fatigue and form (a share of fitness, "+4%"; a dash while settling), and six weeks of fitness (support green) and fatigue (muted ink) on one scale. Opens the Training load page. |

The Goal widget is folded into This week (its ring). Text is real text (follows the phone's
size; read by screen readers, each widget with a one-line description). Colours are the person's
accent, light and dark with the phone. Icons are the app's own (Phosphor, gear or figures as
chosen), drawn white and tinted. Buttons are round or pill shapes with Material 3 press feedback.
The receivers keep their class names, so widgets already on a home screen carry over; a placed
Goal widget goes away.

## Sizes (revised 2026-11-08)
The visionary found that resizing mostly added empty space. Each widget is now drawn at the
exact size the home screen gives it (SizeMode.Exact), with a layout per shape (one cell, a narrow
column, a row, two rows, two rows wide; shapes from measured cells: about 95 x 117 dp on Samsung,
76 x 95 on a Pixel, 140 x 140 on a tablet) and every part sized from that space (WidgetMetrics.kt).
A unit test (WidgetMetricsTest) draws each widget at every size it can be set to on all three and
fails when the content would spill over or leave more than a small margin (it must fill at least
70 % of the height in two-row layouts, 60 % in a row or a narrow column). The provider files stop
resizing where no layout fits: Quick start 1x1 to 4x2, This week and Last activity 2x1 to 4x2,
Streak 1x1 to 2x2. Text follows the phone's text size up to 15 % larger than designed.
Glance rows and columns hold at most ten children; layouts stay under that.

## Privacy
Unchanged: the widgets show totals, names and times only, never a place or a route
(widget_snapshot.dart). Nothing new is stored or sent.

## Consequences
- One new dependency (glance-appwidget 1.2.0, which brings the Compose runtime) and the Compose
  compiler plugin; listed in docs/dependencies.md.
- Glance cannot use the app's own typeface; widgets use the phone's, as Google's own widgets do.
- Checked on devices by placing each widget and resizing it through every size.
