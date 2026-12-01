# ADR 0018: Training load in plain words

Date: 2026-11-08. Status: accepted (the visionary asked for the metrics to be easy to understand
while making sense overall, and left the choices to the project lead: "You choose").

## Context
ADR 0016 made the numbers sound; this one is about reading them. The visionary, after a day with
the new model, asked what the range of "the fatigue and tiredness score" was, what "very tired"
meant and what it was "very tired towards", and what good scores were. Three things in the
screen caused that, not the model:

- "Fatigue" sounds like a feeling. It is your load over the last week or so; the app knows
  nothing about how you feel.
- "Form" ran the wrong way for most readers: minus meant you had done more than usual. A
  plus-or-minus number reads as a score, so minus looked bad and plus good, the reverse of what
  it meant (more training is not bad).
- "Very tired" named a feeling for what is really "far more than you are used to".
- The numbers had no unit and no sense of size, and nothing said what to aim for.

## Decision
- **Names:** Fitness (kept: familiar, and higher is fitter), **Recent** (was Fatigue), **Change**
  (was Form). Code keeps the research names (fitness, fatigue) where they help the formulas.
- **The sign:** Change is recent against your usual, plus for more: (recent / used to - 1) x 100.
  The same thresholds as before, turned round. The widget follows.
- **Words:** Rested, Fresh, Steady, Building, **Big jump** (was Very tired), and Light.
- **A sentence first:** under the word, "Recently you did 21% more than usual." then what to do
  ("This is how fitness grows."). From +100 % it says "2.4 times your usual".
- **A scale:** on the page, the five words in order from less to more than usual, the current one
  marked. Not on the card, which stays short.
- **Size:** "What they mean" says points (an easy minute is 1, moderate 2, hard 3) and turns your
  fitness into easy time a week ("about 1.5 easy hours a week").
- **What to aim for:** fitness of 20 or more, raised slowly; Steady or Building most weeks.
- **Light shows no percentage:** with both numbers under 20 a day the change is a dash. The S20 FE
  read "+25%" next to fitness 13 and recent 15, which nobody could work out.

## Consequences
- The widget's Change is the old Form with its sign turned round; a widget drawn from an older
  snapshot shows a dash until the app next opens (the snapshot keys changed from fatigue and form
  to recent and change).
- A group row's trailing control (a button, a bpm range) now goes under the words at 1.5 times
  text size and above, found while testing this page at double text: it crushed the words into a
  sliver.
- docs/metrics.md, "Training load", has the formulas and words.
