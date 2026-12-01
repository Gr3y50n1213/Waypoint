# Accessibility pass (2026-11-17)

Launch plan, phase I, item 1: the app has to work with TalkBack, at 200% text, with big enough
touch targets and readable contrast. This is the record of that pass. It was done on branch
`a11y`. Nothing here changes how the app looks at normal text size. Anything that would change
the look is written below as a proposal for the owner to approve first.

## What was checked

- Every tab (Feed, Maps, Record, Log, You) and the main pages under them: an activity, Your
  week, New post, Search people, Notifications, Messages, Clubs, Challenges, Add manually, the
  Record options, Activities, Progress, Records, the Log's add sheet and search, Edit profile,
  Add a goal, Settings and nine of its pages, and the sign-out question.
- On each one, with the test fakes: Flutter's Android touch-size check (48 by 48 dp), the check
  that everything you can tap has a name, Flutter's text contrast check, and our own check that
  every button can really be pressed by a screen reader. Each screen is checked at the top and
  three times further down.
- The five tabs again in dark mode.
- Every one of those screens at 200% text, with the app's real fonts, looking for anything that
  overflows.
- Recording: that the controls used during an activity (Pause, Resume, Lap, Map, Finish) are at
  least 64 dp, that a screen reader can press them, and that it hears when recording pauses.
- Colour contrast of the colour pairs the screens use beyond the palette's own approved list, in
  all eight accents, light and dark, by calculation.
- By reading the code: icon buttons without a name, pictures without a name, charts without a
  spoken summary, animations that ignore "reduce motion", and text fields without a name.

The checks live in `app/test/accessibility_test.dart`. The palette's own pairs were already
checked in `app/test/palette_test.dart`, and every tab at 100, 150 and 200% text on five screen
sizes in `app/test/layout_sweep_test.dart`. Both still stand.

## What was fixed

### The big one: buttons a screen reader could not press

About forty custom buttons gave a screen reader their name and the word "button", but not the
press itself. That included the five tabs in the bottom bar, the Week, Month and Year choice,
Calendar and List, Cheer, Comment and Share under a post, the Record dock (Start, Pause, Lap, the
side buttons), the sport picker, the calendar days, the map modes, the share layouts, and more.
The cause was one pattern: a name was put on the button with its insides hidden from the
screen reader, and the tap was one of the hidden insides. TalkBack can sometimes still fake a
tap in the middle of the item, but Switch Access, Voice Access and a keyboard cannot. Each of
these now carries the tap (and the hold, where there is one) on the named item itself.

The files: `design/wp_navigation.dart`, `design/wp_connected.dart`, `appearance_page.dart`,
`detail.dart`, `feed_screen.dart`, `feed_side.dart`, `live_share_screens.dart`,
`log_calendar.dart`, `log_rows.dart`, `log_screen.dart`, `log_weeks.dart`, `maps_modes.dart`,
`maps_screen.dart`, `media_widgets.dart`, `profile_screens.dart`, `progress_screen.dart`,
`progress_view.dart`, `record_cards.dart`, `record_dock.dart`, `record_idle.dart`,
`record_live_pages.dart`, `route_follow.dart`, `route_show_page.dart`, `share_card.dart`,
`social_screens.dart`, `sport_picker.dart`, `training_load_view.dart` and `your_week.dart`.

Finish, during a recording, is a hold. A screen reader now offers it as "double tap and hold",
which finishes the recording at once; a plain double tap still only plays the "hold it" buzz.

### Smaller fixes

- Tappable cards, grouped rows (Settings and the like), the boxes that open a choice (Sport, How
  hard was it?) and the last-activity card on Record are now announced as buttons. Before, a
  screen reader read them but did not say they could be pressed. Files: `design/components.dart`,
  `design/wp_layout.dart`, `record_cards.dart`. Five lists that already said "button" themselves
  had the duplicate removed, because two "button" marks on one item split it in two for the
  screen reader (`challenge_screens.dart`, `club_screens.dart`, `live_share_screens.dart`,
  `messages_screens.dart`, `social_screens.dart`, `design/wp_overlays.dart`).
- The pull-up sheet on an activity: its title had become a second, nameless button next to the
  sheet's own handle. It is one item again (`design/wp_snap_sheet.dart`).
- New post: "Who sees this" was read together with your profile picture as one item. It is its
  own button now, read once (`compose_page.dart`).
- Calendar days and Your week days still to come are now said to be unavailable, instead of
  being buttons that do nothing (`log_calendar.dart`, `your_week.dart`).
- Recording, Paused and Auto-paused are now announced when they change, so someone who cannot
  see the screen knows the recording stopped or started again. The running numbers are not
  announced, which would be constant noise (`record_live_pages.dart`).
- The goal chart on a goal's page now has a spoken summary: your total so far, the target, and
  where an even schedule would be today (`progress_screen.dart`). The other charts already had
  one.
- The number box in the strength set sheet now says what it is (for example "Weight"), not just
  "edit box" (`workout_logger.dart`).
- The map pin's small lift now honours "reduce motion" (`track_map.dart`). Everything else that
  moves already did.
- Touch size without a change in look: the filter chips (Run, Ride, Walk, Hike on Maps and
  elsewhere) are drawn 47 dp high; the place to touch is now 48. The floating Back and Share
  pills (on an activity, a profile, a club and the map) are drawn 44 dp high; a thin band above
  and below now takes the touch too, so the place to touch is 48. The pills look the same; on a
  page where a pill sits alone in its row, the row is 4 dp taller (`design/wp_controls.dart`,
  `design/components.dart`). The month name at the top of the Log calendar, which opens the
  month picker, was 43 dp high to touch; it is 48 now, inside a row that was already 48, so it
  does not move (`log_calendar.dart`).
- At 200% text, the sheet of quick actions (for example "Add an activity" on the Log) ran off
  the bottom of the screen. It now scrolls. At normal size it fits and nothing moves
  (`design/wp_overlays.dart`).

## Proposals (all four adopted 2026-11-17)

The owner left these decisions to us on 2026-11-17. All four are built as suggested below, and
the accessibility test no longer allows any of them as an exception.

### Proposal 1: bigger touch targets in three places

What: three things are drawn smaller than 48 dp:
- the three chips under an activity's title ("Who can see this", "Add photos", "Route and
  map"), 36 dp high;
- the "Who sees this" chip beside your picture on New post, about 34 dp high;
- the four goal type tiles on Add a goal (Distance, Time, Climb, Active days), 46 dp high.

Why: a small target is hard to hit with a shaking hand, a glove or a big thumb.
Rule: Android's 48 by 48 dp touch target guidance. They all pass WCAG 2.2 criterion 2.5.8
(Target Size, Minimum), which asks for 24 dp, so this is about Android's own standard.
Suggested change: make each 48 dp high, with the same corners and words. The rows under an
activity's title get 12 dp taller, the New post chip 14 dp, the goal tiles 2 dp.

### Proposal 2: the selected colour a little darker in dark mode

What: in dark mode, grey words inside a selected row (for example the date under a selected
activity in the Log list on a tablet) reach only 4.0 to 1 against the selected colour with the
Gold accent, 4.22 with Moss and 4.34 with Trail orange.
Why: grey text that faint is hard to read for people with low vision, outdoors, or on a dim
screen.
Rule: WCAG 2.2 criterion 1.4.3 (Contrast, Minimum), 4.5 to 1 for normal text.
Suggested change: in `design/wp_palette.dart`, dark `selected` from lightness 27 to 24. Every
accent then passes (worst 4.59 to 1), and the words in the selected colour get stronger too (7.66
to 1 at worst). For Moss that is #365452 becoming about #314C4A.

### Proposal 3: the accent pill's tint a touch lighter

What: the small accent pill (club roles such as "Owner" and "Admin") reaches 4.49 to 1 with Moss
and 4.46 with Trail orange in light mode, just under the line.
Rule: WCAG 2.2 criterion 1.4.3, 4.5 to 1.
Suggested change: in `design/components.dart`, the pill's tint at 12% of its colour instead of
14%. All accents then reach at least 4.6 to 1. The pill looks a shade paler.

### Proposal 4: the empty part of a slider, and the page dots, easier to see

What: the empty part of a slider's track, and the dots for pages you are not on, use the third
surface colour. Against the page that is only 1.1 to 1.6 to 1.
Why: to see where a slider is between its ends, both parts of the track need to be visible.
Rule: WCAG 2.2 criterion 1.4.11 (Non-text Contrast), 3 to 1 for the parts of a control you need
to see to use it.
Suggested change: the empty track and the other dots in the outline colour, which is at least
3.75 to 1 on the page and on cards in every accent. They would look a little darker.

### Not a proposal, for the record

Card edges and the step between the page and a card are soft on purpose (about 1.4 to 1). WCAG
does not ask for 3 to 1 there, because the words on a card already say what it is. Nothing to
do unless the owner wants stronger edges.

## What still needs a person with TalkBack on a real phone

The tests check the screen reader's view of the app, but not how TalkBack actually sounds and
feels. Please try this on a phone when there is time. It takes about twenty minutes.

1. Turn on TalkBack (Settings, Accessibility, TalkBack). Swipe right to move to the next item,
   left to go back, double tap to press, double tap and hold to hold.
2. Open Waypoint. Swipe through the bottom bar. Each tab should say its name, "tab" or "button",
   and "selected" for the open one. Double tap Maps, then Log, then You. Each should open.
3. On the Log, double tap Week, Month and Year on Progress, and Calendar and List. Each should
   switch.
4. On the Feed, find one of your activities. Swipe to its Share button and double tap. The share
   page should open, not the activity.
5. On Record, swipe to Start and double tap. A recording should begin. You should hear
   "Recording". Swipe to Pause and double tap. You should hear "Paused". Swipe to Finish. It
   should say "Finish, hold to finish". Double tap and hold it. The finish screen should open.
6. In Settings, swipe through the rows. Each should say its name, then "button". Open
   Appearance and choose another accent with a double tap.
7. Turn TalkBack off. Set the phone's font size and display size to the largest. Open each tab
   and the pages from step 1 to 6 again. Look for words cut off, words one letter per line, or
   buttons pushed off the screen. Write down where.
8. Turn on "Remove animations" (Settings, Accessibility). Open a sheet, switch tabs and start a
   recording. Nothing should slide or bounce; it should just change.

## Test results

- `app/test/accessibility_test.dart`: 75 tests, all pass. That is 33 screens checked for the
  screen reader and touch size, the five tabs in the dark, three tests of pressing things the
  way a screen reader does (the bottom bar, Share under a post, and Pause and Finish while
  recording), the same 33 screens at 200% text, and the colour pairs.
- The test files of the screens that were changed, 36 files with 552 tests, all pass.
- The places where a check fails only because of a proposal above are listed in the test, each
  with its proposal number, so any new problem still fails the test.
- Before the fixes, a first run of these checks on the old code showed the five bottom bar tabs
  with no tap for a screen reader, the cards and rows without the "button" role, and the sheet
  that overflowed at 200%. The other buttons without a tap were found by reading the code.
