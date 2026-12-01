# ADR 0016: A conservative three-zone training load

Date: 2026-11-08. Status: accepted (the visionary asked for three zones, for numbers close to
medically sound and reliable for looking after yourself, "not overly generous, but not
unreadable", and approved resting heart rate, pace-aware estimates and a "how hard was it?"
rating). The names, sign and words on screen were changed by ADR 0018 (plain words).

## Context
The first Training load used Edwards' five-zone TRIMP with zones as shares of the maximum, a
sport-based guess when there was no heart rate, and form as an absolute number. Three problems:

- Five zones by share of the maximum ignore resting heart rate, so a fit person with a low resting
  rate and an unfit one get the same zones. Edwards' weights (1 to 5) also make an hour at a
  steady 80 % count four times an easy hour, which flatters hard sessions.
- The no-heart-rate guess weighed a run like the third of five zones: as if every run were a
  tempo run. Most workouts without a strap were counted as harder than they likely were.
- Form as an absolute number (say -18) means different things for someone training 3 hours a
  week and someone training 12; the thresholds could not suit both.
- The activity page's zones were bands of the highest reading in that activity, so a gentle walk
  always showed time in "zone 5".

## Decision
- **Zones:** Seiler's three zones (easy, moderate, hard), with a light band under easy that is
  shown and never counted. Boundaries come from the heart-rate reserve when a resting rate is
  set (40, 70 and 85 %, from the ACSM moderate and vigorous bands and the usual threshold
  equivalents), else from the maximum (64, 80 and 90 %). The activity page, its charts and
  Training load all use the same zones for the same person.
- **Load:** Lucia's TRIMP (1, 2, 3 a minute). It is among the most reliable heart-rate load
  measures in comparison studies, and its weights are modest.
- **Without heart rate:** the person's own rating first (session RPE, 1 to 10, x 0.3 a minute to
  sit on the same scale), else a deliberately low sport weight (a run as easy), adjusted by pace
  against the person's own usual for that sport (0.75 to 1.5 times). Each workout says which
  of the three its load came from.
- **Form:** as a share of fitness, with five words; "very tired" is framed as a big jump over what
  you are used to, which is linked to more injuries, without claiming a safe range (disputed).
- **Honesty about the inputs:** where the maximum came from is always shown; the card and page say
  when the numbers are mostly estimated; nothing is shown as a percentage until there is fitness
  to compare with.

## Consequences
- Loads are about half what the first version gave for the same workouts; fitness, fatigue and
  form scale together, so form words are unaffected by the change of scale.
- Without a resting rate the zones are an approximation; the page invites setting it, and the
  zones card on the activity page says how they were placed.
- Pace-adjusted estimates do not know about hills, wind or surface; they are clamped and only
  used when nothing better is available.
- No medical claims: the text stays "a guide, not medical advice".

## Amendment, 2026-11-08 (same day)
On the S20 FE, a month of Health Connect workouts read fitness 6, fatigue 15: form -150 %, "very
tired", for about a quarter of an hour a day. Two causes, both fixed:
- Fitness and fatigue started at zero, and the six-week average takes months to fill, so any
  short history read as a jump. Both now start at the person's typical day (the average of the
  first four weeks).
- A share of a tiny fitness swings wildly. Form is now measured against what you are used to,
  at least 20 a day (about 2 1/2 easy hours a week), and when both fitness and fatigue are under
  that the word is "Light". The thresholds are unchanged and now stated as the acute to chronic
  ratio: very tired is a ratio over 1.3.

## Sources
See docs/metrics.md, "Training load", Sources.
