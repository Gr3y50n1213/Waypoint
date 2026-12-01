import 'log_weeks.dart' show weekStart;
import 'models.dart';
import 'progress.dart';
import 'weeks.dart';

/// This week so far, worked out from the log for the Record screen's week card: totals, the
/// distance of each day (Monday first), and the weekly distance goal if one is set. Plain
/// arithmetic on the phone, like the rest of Progress.
class WeekSummary {
  const WeekSummary({
    required this.metres,
    required this.seconds,
    required this.count,
    required this.perDayMetres,
    required this.today,
    this.goalMetres,
  });

  final double metres;
  final double seconds;
  final int count;

  /// Distance on each day, Monday first; days still to come are 0.
  final List<double> perDayMetres;

  /// Index of today in [perDayMetres] (0 is the first day of the week, weeks.dart).
  final int today;

  /// The weekly distance goal in metres, or null when there is none.
  final double? goalMetres;

  /// How far toward the goal, 0 to 1, or null with no goal.
  double? get goalFraction =>
      goalMetres == null ? null : (metres / goalMetres!).clamp(0.0, 1.0);

  static WeekSummary of(List<LogItem> items, DateTime now, List<Goal> goals) {
    final start = weekStart(now);
    final end = DateTime(start.year, start.month, start.day + 7);
    final perDay = List<double>.filled(7, 0);
    var metres = 0.0, seconds = 0.0, count = 0;
    for (final i in items) {
      final s = i.summary;
      final at = DateTime.fromMillisecondsSinceEpoch(s.startMs);
      if (at.isBefore(start) || !at.isBefore(end)) continue;
      metres += s.distanceM;
      seconds += activeSeconds(s);
      count++;
      perDay[Weeks.indexOf(at)] += s.distanceM;
    }
    final goal = goals
        .where(
          (g) =>
              !g.paused &&
              g.kind == GoalKind.distance &&
              g.period == GoalPeriod.week,
        )
        .firstOrNull;
    return WeekSummary(
      metres: metres,
      seconds: seconds,
      count: count,
      perDayMetres: perDay,
      today: Weeks.indexOf(now),
      goalMetres: goal?.target,
    );
  }
}
