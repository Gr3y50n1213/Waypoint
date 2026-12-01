# ADR 0022: Training load as your weeks, in easy time; Your week

Date: 2026-11-10. Status: accepted (polish pass, docs/plan-polish-pass.md 1.4 and 1.9; the
visionary approved the mock-ups on 2026-11-09: "It looks much better").

## Context
After ADR 0018 the words were right but the page was still abstract: two unlabelled lines with
no scale and no touch, and three bare numbers. The chart's gap did not even match the verdict
(the verdict counts your usual as at least 20 a day, the lines did not). People think in weeks
and hours, not in points a day. Separately, the Feed's This week card could not be tapped.

## Decision
The model (ADR 0016) and the words and their thresholds (ADR 0018) stay. Only the presentation
changes.
- **Time, not points.** One point is one easy minute, so every amount is shown as easy time:
  "About 4 h 10 of effort in the last 7 days. Your usual week is 3 h 50, so this is 9% more."
  Last 7 days is recent (the one-week average) times seven; your usual week is fitness times
  seven. Rounded to five minutes.
- **Your weeks.** The main chart is 12 calendar weeks (by the app's week rule) as bars of easy
  hours with hour lines. Behind each bar a band, "Your usual range", is the Steady range (5%
  under to 10% over) of what you were used to when that week began, counted from at least 20 a
  day like the verdict, so the band and the word always agree. Bars above or below it say "More"
  or "Less" in words. Tapping a week shows it: its title, its word, a sentence, and its workouts
  with their effort in easy time, each opening the activity. This week so far has no word (a part
  week is not compared with a whole one).
- **The scale** stays, with "You are here: 9% more than usual".
- **Plain names on the card:** Last 7 days, Your usual week, vs usual; the card shows six small
  weekly bars with the band instead of the bare lines.
- **For Strava's Fitness & Freshness people:** a folded "Fitness and fatigue lines" section with
  point lines and numbers, the lines named at their ends, and drag to read any day. There, and
  only there, the research names Fitness and Fatigue are used, because that is what those
  readers know; it says what each one is.
- **How it is worked out** (heart rate, maximum and resting, your zones, what to aim for) moves
  to its own page from the foot of the page. "What to aim for" now says it in time: a usual week
  of 2 h 30 or more.
- **Each activity** shows its own load on its page: "Load 64, about 1 easy hour", and where it
  came from, opening Training load.
- **Your week** (plan 1.9): tapping the Feed's This week card opens Your week, the ring growing
  into place (a Hero). It shows distance against your usual week, time, climb and count, a bar
  per day (tap a day for its activities), by sport, last week, your usual week, the streak and
  the weekly goal, and the week's activities, with arrows to step back to the first week. The
  same page opens from Progress (Week) and from the This week widget (launch target `week`).

## Consequences
- Everything is still worked out on the phone; nothing new is stored or sent.
- The widget snapshot is unchanged (numbers only).
- Tests: training_load_view_test (words, weeks, band, the folded lines, the method page),
  your_week_test (totals, days, stepping back, opening from the Feed).
