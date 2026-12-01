import 'dart:convert';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' show ChangeNotifier;

import 'backend.dart';
import 'diagnostics.dart';
import 'log_weeks.dart';
import 'models.dart';
import 'weeks.dart';
import 'format.dart' show calendarDays;

/// What the Progress tab works out from your own log (docs/design/wireframes/progress-design.html,
/// "The rules behind the numbers"). Everything here is plain arithmetic on the phone.

/// One week's totals.
class WeekTotal {
  const WeekTotal(
    this.start,
    this.metres,
    this.seconds,
    this.climb,
    this.count,
  );
  final DateTime start;
  final double metres;
  final double seconds;
  final double climb;
  final int count;

  double of(ProgressMetric m) => switch (m) {
    ProgressMetric.distance => metres,
    ProgressMetric.time => seconds,
    ProgressMetric.climb => climb,
  };
}

enum ProgressMetric { distance, time, climb }

/// How a day of this week looks: active (a filled circle with the check cut out), today, a
/// day that passed without activity, or one still to come.
enum DayState { done, today, todayDone, missed, future }

/// The time an activity counts for: moving time, or the whole time for entries typed in and for
/// workouts with no distance (a gym session from Health Connect has no moving time).
double activeSeconds(ActivitySummary s) =>
    s.manual || s.movingS <= 0 ? s.elapsedS : s.movingS;

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);
DateTime _at(int ms) => DateTime.fromMillisecondsSinceEpoch(ms);

class ProgressData {
  ProgressData._({
    required this.weeks,
    required this.allWeeks,
    required this.usual,
    required this.usualWeeks,
    required this.thisWeek,
    required this.days,
    required this.metric,
    required this.streak,
    required this.bestStreak,
    required this.streakSince,
    required this.best,
    required this.heat,
    required this.activeDays,
    required this.today,
    required this.hasAny,
  });

  /// The last 12 weeks, oldest first; the last is this week.
  final List<WeekTotal> weeks;

  /// Every week from your first activity to this one, oldest first.
  final List<WeekTotal> allWeeks;

  /// Your usual week, built day by day (cumulative, Monday to Sunday), or null in your first week.
  final List<double>? usual;

  /// How many complete weeks the usual week is the average of (1 means "last week").
  final int usualWeeks;

  /// This week so far, cumulative, Monday up to today.
  final List<double> thisWeek;
  final List<DayState> days;

  /// What This week counts: distance, or time for sports without distance.
  final ProgressMetric metric;

  /// Weeks in a row with at least one activity (this week keeps it alive until Sunday ends).
  final int streak;
  final int bestStreak;
  final DateTime? streakSince;

  /// Your best week by distance (by time for sports without distance).
  final WeekTotal? best;

  /// 26 weeks of days (oldest week first, Monday first): 0 none, 1 to 3 more, -1 still to come.
  final List<List<int>> heat;
  final int activeDays;
  final int today;
  final bool hasAny;

  double get soFar => thisWeek.isEmpty ? 0 : thisWeek.last;
  double? get usualSoFar => usual?[today];

  static ProgressData compute(
    List<LogItem> items,
    DateTime now, {
    String? sport,
  }) {
    final list = [
      for (final i in items)
        if (sport == null || i.summary.sport == sport) i.summary,
    ];
    final thisStart = weekStart(now);
    final today = Weeks.indexOf(now);
    final first = list.isEmpty
        ? null
        : list.map((s) => s.startMs).reduce(math.min);
    final firstWeek = first == null ? thisStart : weekStart(_at(first));
    final useTime =
        list.every((s) => s.distanceM <= 0) &&
        list.any((s) => activeSeconds(s) > 0);
    final metric = useTime ? ProgressMetric.time : ProgressMetric.distance;
    double amount(ActivitySummary s) =>
        useTime ? activeSeconds(s) : s.distanceM;

    // Week totals, and each day's amount by week.
    final byWeek = <DateTime, List<ActivitySummary>>{};
    final perDay = <DateTime, double>{};
    final perDaySecs = <DateTime, double>{};
    final activeDayset = <DateTime>{};
    for (final s in list) {
      final d = _at(s.startMs);
      (byWeek[weekStart(d)] ??= []).add(s);
      perDay[_day(d)] = (perDay[_day(d)] ?? 0) + amount(s);
      perDaySecs[_day(d)] =
          (perDaySecs[_day(d)] ?? 0) + math.max(activeSeconds(s), 1);
      activeDayset.add(_day(d));
    }
    WeekTotal total(DateTime start) {
      final w = byWeek[start] ?? const <ActivitySummary>[];
      return WeekTotal(
        start,
        w.fold(0.0, (a, s) => a + s.distanceM),
        w.fold(0.0, (a, s) => a + activeSeconds(s)),
        w.fold(0.0, (a, s) => a + s.elevationGainM),
        w.length,
      );
    }

    DateTime back(int weeks) =>
        DateTime(thisStart.year, thisStart.month, thisStart.day - 7 * weeks);
    final weeks = [for (var k = 11; k >= 0; k--) total(back(k))];
    final allWeeks = <WeekTotal>[];
    for (
      var w = firstWeek;
      !w.isAfter(thisStart);
      w = DateTime(w.year, w.month, w.day + 7)
    ) {
      allWeeks.add(total(w));
    }

    // Your usual week: complete weeks among the last 12, from the week of your first activity.
    final complete = [
      for (var k = 1; k <= 12; k++)
        if (!back(k).isBefore(firstWeek)) back(k),
    ];
    List<double> cumulative(DateTime start) {
      var run = 0.0;
      return [
        for (var d = 0; d < 7; d++)
          run += perDay[DateTime(start.year, start.month, start.day + d)] ?? 0,
      ];
    }

    List<double>? usual;
    if (first != null && complete.isNotEmpty) {
      final curves = complete.map(cumulative).toList();
      usual = [
        for (var d = 0; d < 7; d++)
          curves.fold(0.0, (a, c) => a + c[d]) / curves.length,
      ];
    }
    final mine = cumulative(thisStart).sublist(0, today + 1);
    final days = [
      for (var d = 0; d < 7; d++)
        () {
          final has = activeDayset.contains(
            DateTime(thisStart.year, thisStart.month, thisStart.day + d),
          );
          if (d == today) return has ? DayState.todayDone : DayState.today;
          if (d > today) return DayState.future;
          return has ? DayState.done : DayState.missed;
        }(),
    ];

    // Streaks, over every week.
    var streak = 0;
    DateTime? since;
    for (var i = allWeeks.length - 1; i >= 0; i--) {
      final w = allWeeks[i];
      if (w.count > 0) {
        streak++;
        since = w.start;
      } else if (i == allWeeks.length - 1) {
        continue; // This week can still keep it.
      } else {
        break;
      }
    }
    var bestStreak = 0, run = 0;
    for (final w in allWeeks) {
      run = w.count > 0 ? run + 1 : 0;
      bestStreak = math.max(bestStreak, run);
    }
    WeekTotal? best;
    for (final w in allWeeks) {
      final v = useTime ? w.seconds : w.metres;
      if (v > 0 &&
          (best == null || v > (useTime ? best.seconds : best.metres))) {
        best = w;
      }
    }

    // Active days: 26 weeks, four shades from your own busiest day.
    final heatStart = back(25);
    var busiest = 0.0;
    for (final e in perDaySecs.entries) {
      if (!e.key.isBefore(heatStart)) busiest = math.max(busiest, e.value);
    }
    var activeDays = 0;
    final heat = [
      for (var w = 0; w < 26; w++)
        [
          for (var d = 0; d < 7; d++)
            () {
              final day = DateTime(
                heatStart.year,
                heatStart.month,
                heatStart.day + 7 * w + d,
              );
              if (day.isAfter(_day(now))) return -1;
              final secs = perDaySecs[day] ?? 0;
              if (secs <= 0) return 0;
              activeDays++;
              return (3 * secs / busiest).ceil().clamp(1, 3);
            }(),
        ],
    ];

    return ProgressData._(
      weeks: weeks,
      allWeeks: allWeeks,
      usual: usual,
      usualWeeks: complete.length,
      thisWeek: mine,
      days: days,
      metric: metric,
      streak: streak,
      bestStreak: bestStreak,
      streakSince: since,
      best: best,
      heat: heat,
      activeDays: activeDays,
      today: today,
      hasAny: list.isNotEmpty,
    );
  }

  /// "11.5 km more than usual", "about usual", or null when there is nothing to compare with.
  /// [fmt] words an amount with its unit.
  String? comparison(String Function(double) fmt) {
    final u = usualSoFar;
    if (u == null) return null;
    final than = usualWeeks == 1 ? 'last week' : 'usual';
    final diff = soFar - u;
    if (u == 0 && soFar == 0) return 'about $than';
    if (diff.abs() <= 0.05 * math.max(u, soFar)) return 'about $than';
    return '${fmt(diff.abs())} ${diff > 0 ? 'more' : 'less'} than $than';
  }
}

// ---------------------------------------------------------------------------------------------
// Goals
// ---------------------------------------------------------------------------------------------

enum GoalKind { distance, time, climb, days }

enum GoalPeriod { week, month, year }

class Goal {
  const Goal({
    required this.id,
    required this.kind,
    required this.period,
    required this.target,
    required this.sports,
    this.paused = false,
  });

  final String id;
  final GoalKind kind;
  final GoalPeriod period;

  /// Metres (distance, climb), seconds (time) or days.
  final double target;
  final List<String> sports;
  final bool paused;

  Goal copyWith({
    GoalKind? kind,
    GoalPeriod? period,
    double? target,
    List<String>? sports,
    bool? paused,
  }) => Goal(
    id: id,
    kind: kind ?? this.kind,
    period: period ?? this.period,
    target: target ?? this.target,
    sports: sports ?? this.sports,
    paused: paused ?? this.paused,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind.name,
    'period': period.name,
    'target': target,
    'sports': sports,
    'paused': paused,
  };

  static Goal? fromJson(Object? j) {
    if (j is! Map) return null;
    final kind = GoalKind.values.where((k) => k.name == j['kind']).firstOrNull;
    final period = GoalPeriod.values
        .where((p) => p.name == j['period'])
        .firstOrNull;
    final target = (j['target'] as num?)?.toDouble();
    final sports = (j['sports'] as List?)?.whereType<String>().toList();
    if (kind == null ||
        period == null ||
        target == null ||
        target <= 0 ||
        sports == null ||
        sports.isEmpty) {
      return null;
    }
    return Goal(
      id: j['id'] as String? ?? '${DateTime.now().microsecondsSinceEpoch}',
      kind: kind,
      period: period,
      target: target,
      sports: sports,
      paused: j['paused'] == true,
    );
  }
}

/// The period a goal covers, around [now].
(DateTime, DateTime) goalRange(GoalPeriod p, DateTime now) => switch (p) {
  GoalPeriod.week => (
    weekStart(now),
    DateTime(weekStart(now).year, weekStart(now).month, weekStart(now).day + 7),
  ),
  GoalPeriod.month => (
    DateTime(now.year, now.month),
    DateTime(now.year, now.month + 1),
  ),
  GoalPeriod.year => (DateTime(now.year), DateTime(now.year + 1)),
};

/// How much of [kind] these activities add up to.
double goalAmount(GoalKind kind, Iterable<ActivitySummary> acts) =>
    switch (kind) {
      GoalKind.distance => acts.fold(0.0, (a, s) => a + s.distanceM),
      GoalKind.time => acts.fold(0.0, (a, s) => a + activeSeconds(s)),
      GoalKind.climb => acts.fold(0.0, (a, s) => a + s.elevationGainM),
      GoalKind.days => {
        for (final s in acts) _day(_at(s.startMs)),
      }.length.toDouble(),
    };

class GoalStatus {
  const GoalStatus({
    required this.done,
    required this.pace,
    required this.left,
    required this.weeksLeft,
    required this.daysLeft,
    required this.perWeek,
    required this.perDay,
    required this.counted,
    required this.start,
    required this.end,
    required this.fraction,
  });
  final double done;

  /// Where a steady pace would be today.
  final double pace;
  final double left;
  final int weeksLeft;
  final int daysLeft;
  final double perWeek;
  final double perDay;

  /// The activities that count, newest first.
  final List<LogItem> counted;
  final DateTime start;
  final DateTime end;

  /// How much of the period has passed, 0 to 1.
  final double fraction;

  double get ahead => done - pace;
  bool get complete => left <= 0;
}

GoalStatus goalStatus(Goal g, List<LogItem> items, DateTime now) {
  final (start, end) = goalRange(g.period, now);
  final counted = [
    for (final i in items)
      if (g.sports.contains(i.summary.sport) &&
          !_at(i.summary.startMs).isBefore(start) &&
          _at(i.summary.startMs).isBefore(end))
        i,
  ]..sort((a, b) => b.summary.startMs.compareTo(a.summary.startMs));
  final done = goalAmount(g.kind, counted.map((i) => i.summary));
  final total = end.difference(start).inSeconds;
  final fraction = (now.difference(start).inSeconds / total).clamp(0.0, 1.0);
  final pace = g.target * fraction;
  final left = math.max(0.0, g.target - done);
  final daysLeft = math.max(1, calendarDays(_day(now), end));
  final weeksLeft = math.max(1, (daysLeft / 7).ceil());
  return GoalStatus(
    done: done,
    pace: pace,
    left: left,
    weeksLeft: weeksLeft,
    daysLeft: daysLeft,
    perWeek: left / weeksLeft,
    perDay: left / daysLeft,
    counted: counted,
    start: start,
    end: end,
    fraction: fraction,
  );
}

/// Your goals (up to three), kept on the phone with the other preferences.
class GoalStore extends ChangeNotifier {
  GoalStore(this._backend);
  final Backend _backend;
  static const max = 3;
  static const _key = 'goals';

  List<Goal> _goals = const [];
  bool _loaded = false;
  List<Goal> get goals => _goals;
  bool get loaded => _loaded;
  bool get full => _goals.length >= max;

  Future<void> load() async {
    try {
      final raw = (await _backend.prefsGet())[_key];
      final list = raw == null ? const [] : jsonDecode(raw);
      _goals = [
        if (list is List)
          for (final j in list) ?Goal.fromJson(j),
      ];
    } on Object catch (e) {
      // A damaged list is dropped rather than stopping the Log from opening.
      AppLog.add('goals load', e);
      _goals = const [];
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> _save(List<Goal> next) async {
    _goals = List.unmodifiable(next);
    notifyListeners();
    await _backend.prefsSet(
      _key,
      jsonEncode([for (final g in next) g.toJson()]),
    );
  }

  Future<void> put(Goal g) async {
    final i = _goals.indexWhere((x) => x.id == g.id);
    if (i < 0 && full) return;
    await _save(
      i < 0 ? [..._goals, g] : [for (final x in _goals) x.id == g.id ? g : x],
    );
  }

  Future<void> remove(String id) => _save([
    for (final x in _goals)
      if (x.id != id) x,
  ]);
}
