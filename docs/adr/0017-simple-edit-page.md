# ADR 0017: A simple Edit page, with the repair tools on their own screens

Date: 2026-11-08. Status: accepted (the visionary found Edit activity "too advanced and
complicated for most users" and chose this layout from three offered).

## Context
Edit activity showed everything at once on one long page: name, notes, seven sport chips, how
hard it was, Save details, then Trim (a two-handle slider, Preview and Trim buttons), Split
(another slider and a button) and Merge, plus the indoor distance when there was one. Most people
open Edit to fix a name or a sport; the sliders and three destructive actions made that look
like a technical tool.

## Decision
- The page holds only the everyday details: Name, Notes, Sport (a picker, as on the Save screen),
  How hard was it?, and one Save button.
- Below, "Fix the recording": plain rows with an icon and a one-line reason, each opening its own
  screen: Correct the distance (indoors only), Cut the start or end, Split into two, Join with
  another. Words people use ("cut", "join") replace "trim" and "merge".
- Each tool screen has one explanation, one control, what will happen, and one action. Cutting
  works out the result when the finger lets go (no separate Preview button) and is offered only
  once something is actually cut and ten seconds or more are kept. Anything that cannot be undone
  still asks first, as before.
- A split or join replaces the activity, so its screens close back to where Edit was opened; a cut
  or a corrected distance returns to the Edit page, which looks again.
- Typed-in activities show one line instead of the list: there is no recording to fix.

## Consequences
- The page fits a phone screen without scrolling past tools most people never use.
- The same backend calls and confirmations as before; only the layout and words changed.
- Tests: phase1_test (edit page group) and indoor_test cover each tool through its row.
