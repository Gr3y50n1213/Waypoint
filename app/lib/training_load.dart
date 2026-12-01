import 'dart:math' as math;

import 'calories.dart' show BodyInfo;
import 'format.dart' show calendarDays;
import 'models.dart';
import 'sport_def.dart';
import 'weeks.dart';

/// Training load: how much each workout asked of you, and from that your fitness (your usual day),
/// your recent days, and how the two compare, worked out on the phone from your own activities. The model and its sources
/// are in docs/adr/0016-training-load-model.md and docs/metrics.md ("Training load"). It is an
/// estimate built to be conservative (never flattering) and plain to read; a guide, not medical
/// advice.

/// Where a workout's load came from, most reliable first.
enum LoadBasis {
  /// Minutes in three heart-rate zones, weighted 1, 2 and 3 (Lucia's TRIMP).
  heartRate,

  /// Your own rating of how hard it was, 1 to 10, times its minutes (session RPE, Foster).
  effort,

  /// No heart rate and no rating: its minutes times a low typical effort for the sport, adjusted
  /// by its pace against your usual.
  estimate,
}

class ActivityLoad {
  const ActivityLoad(this.value, this.basis, {this.paced = false});
  final double value;
  final LoadBasis basis;

  /// An estimate that used its pace against your usual (there were enough to know it).
  final bool paced;
}

/// The core's heart-rate profile bands (core stats.rs hr_seconds): 5 bpm wide from 60 bpm.
const hrBandStart = 60.0;
const hrBandWidth = 5.0;

/// Where the maximum heart rate came from.
enum MaxHrSource {
  /// Set in Your body.
  yours,

  /// The highest you recorded in the last year (higher than the age estimate, or no age given).
  recorded,

  /// 208 minus 0.7 times your age (Tanaka, Monahan and Seals, 2001).
  age,

  /// Nothing to go on yet: 190.
  standard,
}

/// Your three heart-rate zones (Seiler's three-zone model), placed with the American College of
/// Sports Medicine's intensity bands: from your heart-rate reserve (maximum minus resting,
/// Karvonen) when the resting rate is known, else from the maximum alone.
///
/// - Light, under 40 % of reserve (about 64 % of maximum): everyday movement, not counted.
/// - Easy, 40 to 70 % (64 to 80 %): below the first threshold; most training belongs here.
/// - Moderate, 70 to 85 % (80 to 90 %): between the thresholds.
/// - Hard, 85 % and over (90 % and over): above the second threshold.
///
/// The thresholds differ from person to person; these are the usual approximations.
class HeartZones {
  const HeartZones({required this.maxHr, this.restingHr, required this.source});

  final int maxHr;

  /// Used only when it leaves a reserve of at least 40 bpm (else ignored as a mistake).
  final int? restingHr;
  final MaxHrSource source;

  static const _reserve = [0.40, 0.70, 0.85];
  static const _ofMax = [0.64, 0.80, 0.90];

  bool get usesReserve => restingHr != null;

  @override
  bool operator ==(Object other) =>
      other is HeartZones &&
      other.maxHr == maxHr &&
      other.restingHr == restingHr &&
      other.source == source;

  @override
  int get hashCode => Object.hash(maxHr, restingHr, source);

  int _edge(int i) => restingHr == null
      ? (maxHr * _ofMax[i]).round()
      : (restingHr! + (maxHr - restingHr!) * _reserve[i]).round();

  /// Where easy starts (below it: light), where moderate starts, where hard starts, in bpm.
  int get easyFrom => _edge(0);
  int get moderateFrom => _edge(1);
  int get hardFrom => _edge(2);

  /// The zone of [bpm]: 0 light (not counted), 1 easy, 2 moderate, 3 hard.
  int zoneOf(double bpm) => bpm < easyFrom
      ? 0
      : bpm < moderateFrom
      ? 1
      : bpm < hardFrom
      ? 2
      : 3;

  /// Seconds in light, easy, moderate and hard from a heart-rate profile (each 5 bpm band by its
  /// middle, so a reading is at most 2.5 bpm from where it counts).
  List<double> secondsByZone(List<double> profile) {
    final out = List<double>.filled(4, 0);
    for (var i = 0; i < profile.length; i++) {
      out[zoneOf(hrBandStart + hrBandWidth * i + hrBandWidth / 2)] +=
          profile[i];
    }
    return out;
  }

  /// The zones for a person: their maximum ([maxHeartRate]) and resting rate (from Your body,
  /// kept only when it leaves a reserve of 40 bpm or more).
  static HeartZones of(
    BodyInfo body,
    List<ActivitySummary> list,
    DateTime now,
  ) {
    final m = maxHeartRate(body, list, now);
    final rest = body.restingHr;
    return HeartZones(
      maxHr: m.bpm,
      restingHr: rest != null && rest >= 30 && m.bpm - rest >= 40 ? rest : null,
      source: m.source,
    );
  }
}

class MaxHr {
  const MaxHr(this.bpm, this.source);
  final int bpm;
  final MaxHrSource source;
}

/// The maximum heart rate to use: yours if set; otherwise the higher of the age estimate and the
/// highest held for 30 seconds in the last year (a held peak shows the heart can reach it; a
/// single reading can be a strap glitch, metrics audit F09).
MaxHr maxHeartRate(BodyInfo body, List<ActivitySummary> list, DateTime now) {
  final set = body.maxHr;
  if (set != null) return MaxHr(set, MaxHrSource.yours);
  final age = body.ageAt(now);
  final fromAge = age == null ? null : (208 - 0.7 * age).round();
  final yearAgo = DateTime(
    now.year - 1,
    now.month,
    now.day,
  ).millisecondsSinceEpoch;
  int? seen;
  for (final s in list) {
    final m = s.peakHr;
    if (s.manual || m == null || m < 120 || m > 230 || s.startMs < yearAgo) {
      continue;
    }
    if (seen == null || m > seen) seen = m;
  }
  if (seen != null && (fromAge == null || seen >= fromAge)) {
    return MaxHr(seen, MaxHrSource.recorded);
  }
  if (fromAge != null) return MaxHr(fromAge, MaxHrSource.age);
  return const MaxHr(190, MaxHrSource.standard);
}

/// Words for a 1 to 10 rating (Borg CR-10).
String effortWords(int e) => switch (e) {
  1 => 'Very easy',
  2 => 'Easy',
  3 => 'Moderate',
  4 => 'Somewhat hard',
  5 || 6 => 'Hard',
  7 || 8 => 'Very hard',
  9 => 'Extremely hard',
  _ => 'Maximal',
};

/// A rating's weight per minute on the heart-rate zones' scale: 10 (maximal) weighs like the hard
/// zone (3), 3 (moderate) a little under easy (0.9).
double effortWeight(int e) => e.clamp(1, 10) * 0.3;

/// A low typical weight per minute for each sport when nothing was measured: endurance sports as
/// easy (1), the rest lower. Low on purpose, so an estimate never flatters. From the sport table
/// (the launch sports keep their values; new ones are the Compendium MET divided by 8, at most 1).
double sportEffort(String sport) => sportByKey(sport).load;

/// Heart rate counts when it covers at least this share of the moving time (and 2 minutes).
const _hrCover = 0.5;

/// The load of one workout, or null when there is no time. [paceRatio]: its speed against your
/// usual for the sport (1 is usual), for estimates only.
ActivityLoad? activityLoad(
  ActivitySummary s,
  HeartZones zones, {
  double? paceRatio,
}) {
  final moving = s.manual || s.movingS <= 0 ? s.elapsedS : s.movingS;
  if (moving <= 0) return null;
  final withHr = s.hrSeconds.fold(0.0, (a, b) => a + b);
  if (withHr >= 120 && withHr >= _hrCover * moving) {
    final z = zones.secondsByZone(s.hrSeconds);
    var load = (z[1] + 2 * z[2] + 3 * z[3]) / 60;
    // The part of the workout without readings (a strap that dropped out) counts like the rest.
    if (moving > withHr) load *= moving / withHr;
    return ActivityLoad(load, LoadBasis.heartRate);
  }
  final e = s.effort;
  if (e != null && e >= 1 && e <= 10) {
    return ActivityLoad(moving / 60 * effortWeight(e), LoadBasis.effort);
  }
  final pace = (paceRatio ?? 1).clamp(0.75, 1.5);
  return ActivityLoad(
    moving / 60 * sportEffort(s.sport) * pace,
    LoadBasis.estimate,
    paced: paceRatio != null,
  );
}

/// Your usual speed for each sport with distance: the median over the 180 days before [now] of
/// activities over 500 m and 5 minutes, once there are 5 of them.
Map<String, double> usualSpeeds(List<ActivitySummary> list, DateTime now) {
  final since = DateTime(
    now.year,
    now.month,
    now.day - 180,
  ).millisecondsSinceEpoch;
  final by = <String, List<double>>{};
  for (final s in list) {
    if (s.startMs < since || s.distanceM < 500 || s.movingS < 300) continue;
    (by[s.sport] ??= []).add(s.distanceM / s.movingS);
  }
  return {
    for (final e in by.entries)
      if (e.value.length >= 5) e.key: _median(e.value),
  };
}

double _median(List<double> v) {
  final s = [...v]..sort();
  final m = s.length ~/ 2;
  return s.length.isOdd ? s[m] : (s[m - 1] + s[m]) / 2;
}

/// One day: the load done that day, and fitness and fatigue at its end. On screen fatigue is
/// called "Recent": it is your load over about the last week, not how tired you feel.
class LoadDay {
  const LoadDay(this.day, this.load, this.fitness, this.fatigue);
  final DateTime day;
  final double load;

  /// Your usual day: the six-week average (Banister's fitness, the chronic load).
  final double fitness;

  /// Your recent days: the one-week average (Banister's fatigue, the acute load).
  final double fatigue;

  /// What you are used to: your fitness, or [baseLoad] if that is higher. Nobody is warned
  /// about a jump to an amount of exercise this small.
  double get usedTo => math.max(fitness, baseLoad);

  /// Your recent days against what you are used to, in percent: +21 is 21 % more than usual,
  /// -12 is 12 % less. In the research's terms it is (acute to chronic ratio - 1) x 100: +30 %
  /// is a ratio of 1.3, the top of the range linked to fewer injuries.
  double get changePercent => (fatigue / usedTo - 1) * 100;

  /// About 20 a day, 2 1/2 easy hours a week: below this a jump is too small to warn about.
  static const baseLoad = 20.0;

  /// Both fitness and fatigue under [baseLoad]: a light few weeks.
  bool get light => fitness < baseLoad && fatigue < baseLoad;
}

/// A day in a word, from much less than usual to a big jump. The words describe how much you
/// did against your usual, never how you feel: the app cannot know that.
enum LoadState {
  light(
    'Light',
    'Under 2 h 20 a week counts as light. More active time helps.',
  ),
  rested('Rested', 'Good for recovery. Fitness slowly fades if this lasts.'),
  fresh('Fresh', 'A good time for a race or a hard day.'),
  steady('Steady', 'Training and rest in balance.'),
  building('Building', 'This is how fitness grows.'),
  bigJump(
    'Big jump',
    'Jumps this big are linked to more injuries. Easier days help.',
  );

  const LoadState(this.word, this.hint);
  final String word;

  /// What to do about it, in a sentence (for light, the whole explanation).
  final String hint;

  /// The five steps from less to more than usual, in order (light is outside the scale).
  static const scale = [rested, fresh, steady, building, bigJump];

  /// The word for a day: light when both fitness and recent are small, else by the change.
  static LoadState forDay(LoadDay d) => d.light ? light : of(d.changePercent);

  /// From the change in percent: over 20 % less than usual rested, 5 to 20 % less fresh, up to
  /// 5 % less or 10 % more steady, 10 to 30 % more building, over 30 % more a big jump.
  static LoadState of(double change) => change < -20
      ? rested
      : change < -5
      ? fresh
      : change <= 10
      ? steady
      : change <= 30
      ? building
      : bigJump;
}

class TrainingLoad {
  const TrainingLoad({
    required this.days,
    required this.loads,
    required this.zones,
    required this.historyDays,
    this.recentWorkouts = 0,
    this.recentWithHr = 0,
  });

  /// The last days, oldest first, ending today.
  final List<LoadDay> days;

  /// Each activity's load, by its id.
  final Map<String, ActivityLoad> loads;
  final HeartZones zones;

  /// The maximum heart rate used, and where it came from.
  MaxHr get maxHr => MaxHr(zones.maxHr, zones.source);

  /// Days from the first activity to today: under [learningDays], the numbers are still settling.
  final int historyDays;

  /// Workouts in the last six weeks ([fitnessDays]), and how many had heart rate: how far the
  /// numbers rest on measurement rather than on estimates.
  final int recentWorkouts;
  final int recentWithHr;

  /// Fitness's averaging time (days) and fatigue's (Banister's model, as most tools use).
  static const fitnessDays = 42;
  static const fatigueDays = 7;

  /// Fewer days than this since the first activity: fitness has not settled yet.
  static const learningDays = 28;

  /// How far back the averages start (they forget older days anyway).
  static const _lookBack = 400;

  LoadDay get today => days.last;

  bool get learning => historyDays < learningDays;

  /// The change to show, in percent: none while it is still settling, or while both numbers are
  /// light (a share of a small amount says nothing).
  double? get changeShown =>
      learning || today.light ? null : today.changePercent;

  /// Why there is no reading yet, in a sentence.
  String get settlingHint =>
      'It takes about four weeks of activities to read well.';

  /// Most of the last six weeks was estimated: the numbers are a rough guide.
  bool get mostlyEstimated =>
      recentWorkouts > 0 && recentWithHr * 2 < recentWorkouts;

  static TrainingLoad of(
    List<LogItem> items,
    DateTime now,
    BodyInfo body, {
    int keep = 90,
  }) {
    final summaries = [for (final i in items) i.summary];
    final zones = HeartZones.of(body, summaries, now);
    final usual = usualSpeeds(summaries, now);
    final loads = <String, ActivityLoad>{};
    final byDay = <int, double>{};
    final today = DateTime(now.year, now.month, now.day);
    final sixWeeksAgo = DateTime(
      today.year,
      today.month,
      today.day - fitnessDays,
    ).millisecondsSinceEpoch;
    var recent = 0;
    var recentHr = 0;
    DateTime? first;
    for (final i in items) {
      final s = i.summary;
      final u = usual[s.sport];
      final ratio = u == null || s.movingS <= 0 || s.distanceM <= 0
          ? null
          : (s.distanceM / s.movingS) / u;
      final l = activityLoad(s, zones, paceRatio: ratio);
      if (l == null) continue;
      loads[i.id] = l;
      if (s.startMs >= sixWeeksAgo) {
        recent++;
        if (l.basis == LoadBasis.heartRate) recentHr++;
      }
      final at = DateTime.fromMillisecondsSinceEpoch(s.startMs);
      final day = DateTime(at.year, at.month, at.day);
      if (day.isAfter(today)) continue;
      final k = calendarDays(today, day);
      byDay[k] = (byDay[k] ?? 0) + l.value;
      if (first == null || day.isBefore(first)) first = day;
    }
    final kFit = 1 - math.exp(-1 / fitnessDays);
    final kTired = 1 - math.exp(-1 / fatigueDays);
    final span = first == null
        ? keep
        : math.min(_lookBack, math.max(keep, -calendarDays(today, first) + 1));
    // Start from your typical day, not from zero: the average of your first four weeks (or of
    // the days so far). From zero, a month of steady training reads as far more than you are
    // used to, because the six-week average takes months to fill.
    final firstK = first == null ? null : calendarDays(today, first);
    var seed = 0.0;
    if (firstK != null) {
      final end = math.min(firstK + learningDays - 1, 0);
      var sum = 0.0;
      for (var k = firstK; k <= end; k++) {
        sum += byDay[k] ?? 0;
      }
      seed = sum / (end - firstK + 1);
    }
    var fitness = 0.0;
    var fatigue = 0.0;
    final out = <LoadDay>[];
    for (var k = -(span - 1); k <= 0; k++) {
      if (k == firstK) {
        fitness = seed;
        fatigue = seed;
      }
      final load = byDay[k] ?? 0;
      fitness += (load - fitness) * kFit;
      fatigue += (load - fatigue) * kTired;
      if (k > -keep) {
        out.add(
          LoadDay(
            DateTime(today.year, today.month, today.day + k),
            load,
            fitness,
            fatigue,
          ),
        );
      }
    }
    return TrainingLoad(
      days: out,
      loads: loads,
      zones: zones,
      historyDays: first == null ? 0 : calendarDays(first, today) + 1,
      recentWorkouts: recent,
      recentWithHr: recentHr,
    );
  }
}

/// One calendar week of training load, for "Your weeks" (ADR 0022): the points done in it, and
/// the usual week it is measured against, both shown in easy time (one point is one easy minute).
class LoadWeek {
  const LoadWeek({
    required this.start,
    required this.load,
    required this.fitness,
    this.current = false,
  });

  /// The week's first day (by the app's week rule, weeks.dart).
  final DateTime start;

  /// Points done in the week (so far, for this week).
  final double load;

  /// Your usual day when the week began (the six-week average at the end of the day before).
  final double fitness;

  /// This week, still under way (even on its last day).
  final bool current;

  /// What you were used to, as a week: your usual day times seven, at least [LoadDay.baseLoad]
  /// a day, the same floor the word on top uses.
  double get usedTo => math.max(fitness, LoadDay.baseLoad) * 7;

  /// Your usual week in points, without the floor (what "Your usual week" says).
  double get usual => fitness * 7;

  /// The week against what you were used to, in percent. Null for this week so far.
  double? get changePercent => current ? null : (load / usedTo - 1) * 100;

  /// The band drawn behind the bars, in points: the Steady range, 5 % under to 10 % over.
  double get bandLow => usedTo * 0.95;
  double get bandHigh => usedTo * 1.10;

  /// The week in a word, by the same rule as the word on top; light when both the week and your
  /// usual are small; none for this week so far.
  LoadState? get state {
    final c = changePercent;
    if (c == null) return null;
    if (fitness < LoadDay.baseLoad && load / 7 < LoadDay.baseLoad) {
      return LoadState.light;
    }
    return LoadState.of(c);
  }

  /// Above or below the usual range, for the bar's label.
  bool get above => !current && load > bandHigh;
  bool get below => !current && load < bandLow;
}

/// The last [count] calendar weeks of [load], oldest first, this week last. Points are summed
/// from [TrainingLoad.days], so they match the days the word on top is worked out from.
List<LoadWeek> loadWeeks(TrainingLoad load, {int count = 12}) {
  final days = load.days;
  if (days.isEmpty) return const [];
  final today = days.last.day;
  final thisStart = Weeks.start(today);
  // Weeks before the first activity are left out: there is nothing to compare them with.
  final first = load.historyDays <= 0
      ? today
      : DateTime(today.year, today.month, today.day - load.historyDays + 1);
  final out = <LoadWeek>[];
  for (var n = count - 1; n >= 0; n--) {
    final start = DateTime(
      thisStart.year,
      thisStart.month,
      thisStart.day - 7 * n,
    );
    final end = DateTime(start.year, start.month, start.day + 7);
    var sum = 0.0;
    var counted = 0;
    double? before;
    for (var i = 0; i < days.length; i++) {
      final d = days[i].day;
      if (d.isBefore(start)) {
        before = days[i].fitness;
        continue;
      }
      if (!d.isBefore(end)) break;
      sum += days[i].load;
      counted++;
    }
    // Weeks older than the days kept, or before the first activity, are left out.
    if (counted == 0 || !end.isAfter(first)) continue;
    out.add(
      LoadWeek(
        start: start,
        load: sum,
        // This week is measured against your usual today, as the word on top is.
        fitness: n == 0 ? days.last.fitness : (before ?? days.first.fitness),
        current: n == 0,
      ),
    );
  }
  return out;
}

/// Points as easy time, rounded to five minutes: "4 h 10", "35 m", "0 m".
String easyTime(double points) {
  final m = (points / 5).round() * 5;
  if (m < 60) return '$m m';
  final h = m ~/ 60, r = m % 60;
  return r == 0 ? '$h h' : '$h h ${r.toString().padLeft(2, '0')}';
}
