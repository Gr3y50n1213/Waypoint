import 'models.dart';
import 'weeks.dart';
import 'streak.dart';

/// What the Feed's "This week" card shows, worked out from the logbook on the phone.
class WeekView {
  const WeekView({
    required this.distanceM,
    required this.movingS,
    required this.ascentM,
    required this.count,
    required this.usualM,
    required this.streak,
    required this.days,
    required this.today,
  });

  final double distanceM;
  final double movingS;
  final double ascentM;
  final int count;

  /// Your usual week: the average distance of the four weeks before this one, counting weeks
  /// with no activity as zero. Null when those weeks were all empty (nothing to compare with).
  final double? usualM;

  /// Weeks in a row with at least one activity, ending this week. A week that has just begun
  /// with nothing in it yet does not break the streak; it only stops counting at its end.
  final int streak;

  /// Distance per day, Monday first.
  final List<double> days;

  /// Today's index in [days] (0 is Monday).
  final int today;

  /// How far this week is toward [usualM], 0 when there is nothing to compare with.
  double get progress {
    final u = usualM;
    return u == null || u <= 0 ? 0 : distanceM / u;
  }
}

/// Builds the week from [items] (activities) as seen at local time [now], by the app's one
/// week rule (weeks.dart). The streak is the same one as on Record and Progress: weeks that
/// reached [target] activities, rest weeks allowed (streak.dart).
WeekView weekView(List<LogItem> items, DateTime now, {int target = 3}) {
  final today = DateTime(now.year, now.month, now.day);
  final start = Weeks.start(today);
  DateTime weeksBack(int n) =>
      DateTime(start.year, start.month, start.day - 7 * n);
  final next = DateTime(start.year, start.month, start.day + 7);

  var distance = 0.0, moving = 0.0, ascent = 0.0, count = 0;
  final days = List<double>.filled(7, 0);
  // Distance in each of the four weeks before this one.
  final before = List<double>.filled(4, 0);
  final from = weeksBack(4);
  for (final it in items) {
    final s = it.summary;
    final t = DateTime.fromMillisecondsSinceEpoch(s.startMs);
    if (t.isBefore(from) || !t.isBefore(next)) continue;
    if (!t.isBefore(start)) {
      distance += s.distanceM;
      moving += s.movingS;
      ascent += s.elevationGainM;
      count++;
      days[Weeks.indexOf(t)] += s.distanceM;
    } else {
      for (var n = 1; n <= 4; n++) {
        if (!t.isBefore(weeksBack(n))) {
          before[n - 1] += s.distanceM;
          break;
        }
      }
    }
  }
  final sum = before.fold(0.0, (a, b) => a + b);
  final usual = sum > 0 ? sum / 4 : null;
  final streak = StreakInfo.of(items, now, target).length;

  return WeekView(
    distanceM: distance,
    movingS: moving,
    ascentM: ascent,
    count: count,
    usualM: usual,
    streak: streak,
    days: days,
    today: Weeks.indexOf(today),
  );
}
