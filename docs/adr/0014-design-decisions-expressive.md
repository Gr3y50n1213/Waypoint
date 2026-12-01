# ADR 0014: Open design questions decided, and the Material 3 Expressive motion and shape rules

- Status: accepted
- Date: 2026-11-07

## Context
The visionary handed the open design questions (open-questions 19 to 29, 41 to 46) to the project
lead: "whatever feels the most Google Material 3 Expressive-like", not whatever is easiest, what
feels right to everyday users, with animations, responses, sliders and button presses worked out,
and shape morphing where it belongs without overdoing it. This is Android first; iOS follows its own
design later (ADR 0005, skill `material-3-expressive-flutter`).

What people say (reader polls and coverage of the Android 16 rollout): the reaction to Material 3
Expressive was mostly positive; people like the springy, natural motion and the fluid shape
morphing. The criticisms are about excess and inconsistency: garish colour, over-the-top animation,
screens that do not match, and slowness on weaker phones. Sources: Android Authority reader poll
and results (androidauthority.com, "material-3-expressive-poll-results"), 9to5Google's Android 16
redesign coverage, Tech Advisor's critique. Google's own guidance (m3.material.io) separates
spatial springs (may overshoot) from effects springs (never overshoot), and an expressive scheme from
a standard one.

## Decision
**The rule: expressive where you touch and move things, calm where you read numbers, fast
everywhere.**

Motion
1. Spring physics everywhere motion is spatial: navigation, sheets, menus, selection, button
   presses. The expressive scheme (slight overshoot) for touch and navigation; the standard scheme
   (no overshoot) for scrolling lists and data screens; effects (colour, opacity) never overshoot.
2. Live numbers on Record never bounce or jitter; charts draw in once, smoothly, then stay still.
3. Every press answers within one frame: a pressed state (slight squish and corner change), with a
   light haptic tick on meaningful actions (start, pause, lap, cheer, save), never on every tap.
4. Sliders and switches: thumb follows the finger without lag, snaps with a spring to steps, a tick
   haptic per step on stepped sliders, value shown while dragging.
5. Reduce motion (system setting) turns springs into short fades.
6. Performance gate: 60 fps on the Galaxy A13; an effect that drops frames there is removed.

Shape (morphing used sparingly, only where it tells something)
7. The Record button morphs circle to rounded square when recording starts and back when it ends.
8. Selected pills and segmented buttons morph their corners when chosen.
9. The loading indicator is the Expressive morphing shape (flat progress when motion is reduced).
10. A personal record or finished goal gets one short shape celebration. So does a longer streak
    (asked for by the visionary, 2026-11-07): the streak flame sits on a cookie that gains a point
    and a little size at every badge (3 to 52 weeks). It is drawn the same way everywhere the
    streak appears (Record, You, Progress, the streak sheet and its picture). A new week is marked
    once, calmly, by the first of them on screen (StreakMoment, 1.25 s after a 0.35 s pause): the
    cookie gathers into a circle and blooms out with its points on the expressive spring, the flame
    lifts back in a beat later, one soft ring fades outward, only the number in the title rolls
    (no overshoot: it is text), and this week's dot fills; a light buzz as it blooms. A badge week
    springs a little further, with a slightly wider ring and a success buzz. No confetti, nothing
    repeats. With reduce motion the new state simply appears. Nothing else morphs: no cards, rows
    or charts.

The open questions
- 19 Glass: none on Android (Material 3 Expressive has none); real native glass on iOS later.
- 20 Motion and 21 Shape: as above.
- 22 and 23: UI-SPEC wording is updated to say Material 3 Expressive on Android and native
  controls on iOS.
- 24 Card radius: keep the approved prototype's larger radii (Expressive uses large corners).
- 25 ADR 0005: superseded in practice by ADR 0007 (the built design system); kept for iOS.
- 26 Wireframes: done for the phone; the watch gets its own (work order stage 6).
- 27 iOS: when the Apple blockers go away (work order).
- 28 Accent on data lines: chart lines no; heart rate keeps its own metric colour, as Google's
  fitness apps do. The route is the exception (changed by the visionary, 2026-11-07): it follows
  the accent chosen in Appearance, as a vivid version that keeps 3 to 1 against the map land, the
  page and its white casing (wp_palette.dart; tests in palette_test and widget_test). It may share
  the buttons' hue; the white casing keeps it apart on maps.
- 29 and 44 Darker accent and warning values: kept, for readable contrast.
- 41 Streak weeks: a week starts on the phone's own first day of the week (Sunday in the US,
  Monday in most of Europe), changeable in settings; an activity counts on its local date where it
  was recorded; a rest week can be taken (at most one in any four) so a holiday or illness does not
  break a streak, never as pressure.
- 43 Route casing: the white casing goes on every map (Record, Maps, activity page), for people
  who cannot tell pink from green.
- 45 Activity map on top: kept, the visionary's choice.
- Photos and videos in a card (2026-11-07, the visionary): inset 8 dp with 23 dp corners, the
  card's 31 less the inset, so the curves run parallel (Rad.media). Nothing in a card is square.
- Lists you can remove from (chats first): swipe toward the start over a red band whose icon
  grows and ticks at the point of no return, then a 5-second Undo; the same action from a long
  press, after a plain question, and as a screen-reader action (WpSwipeToDelete).
- Choice sheets: an option that needs two facts shows them as a name with a second line (the
  weekly target: "Committed" over "4 activities a week"), so every row is the same height.
- Share pictures (2026-11-07): four layouts, Classic (numbers in a row), Stacked (numbers one under
  another, the usual sticker), Framed (the photo or route in a rounded window of a card, facts
  beneath, like a print) and Minimal (route and one big number), each on its own colour, over a
  photo, or as a see-through sticker to lay over a photo or video in another app; picked from a
  row of live mini drawings. A video is not made here: the sticker goes over it in the app that
  shares it.
- 46 Own profile cover: it comes back as a slim header on the You tab when you have set one, so you
  see your profile as others do.

## Consequences
- A Material 3 Expressive pass (work order stage 3) builds the shared motion tokens, press feedback,
  haptics, sliders and the four morphs into the design wrappers, so every later screen gets them
  for free; then the streak, casing and cover changes.
- Each later screen is checked against these rules and the A13 frame-rate gate.
