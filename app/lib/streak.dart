import 'log_weeks.dart' show weekStart;
import 'models.dart';
import 'weeks.dart';

/// Streaks: weeks in a row in which you reached your weekly target, in any sport (ADR 0007,
/// the visionary's request). The wording never scolds: a missed week simply ends the run, and a
/// new one can start any Monday. Plain arithmetic on the phone.
///
/// Weeks start on Monday, as everywhere else in the app (the week start is an open question
/// for the visionary, docs/open-questions.md).
class StreakInfo {
  const StreakInfo({
    required this.target,
    required this.thisWeek,
    required this.previous,
    required this.best,
    required this.recent,
    required this.daysLeft,
    this.rests = const [],
    this.resting = false,
  });

  /// Activities that make a week count (2 to 5, three by default).
  final int target;

  /// Activities so far this week.
  final int thisWeek;

  /// Complete weeks in a row before this one.
  final int previous;

  /// The longest run you have had, counting this week if it already counts.
  final int best;

  /// The last eight weeks, oldest first: did each reach the target? The last is this week.
  final List<bool> recent;

  /// Days after today in this week.
  final int daysLeft;

  /// Beside [recent]: which of those weeks were rest weeks (fell short, but kept the streak).
  final List<bool> rests;

  /// Last week was a rest week and this one has not reached the target yet.
  final bool resting;

  /// Whether week [i] of [recent] was a rest week.
  bool restAt(int i) => i < rests.length && rests[i];

  /// This week already counts.
  bool get hit => thisWeek >= target;

  /// Weeks in the streak, this one included once it counts.
  int get length => previous + (hit ? 1 : 0);

  /// Activities still needed this week.
  int get left => (target - thisWeek).clamp(0, target);

  /// The next badge: 3, 5, 8, 10, 15, 20, 26 or 52 weeks; null past the last.
  int? get nextBadge {
    for (final m in milestones) {
      if (m > length) return m;
    }
    return null;
  }

  static const milestones = [3, 5, 8, 10, 15, 20, 26, 52];

  String get title => length > 0 ? '$length-week streak' : 'No streak yet';

  /// One encouraging sentence about where you are.
  String get message {
    if (hit) {
      final next = nextBadge;
      if (next == null) return 'Week complete. Your streak is safe.';
      final more = next - length;
      return 'Week complete. $more more ${more == 1 ? 'week' : 'weeks'} to your $next-week badge.';
    }
    if (length == 0 && thisWeek == 0) {
      return 'Start a streak: log $target activities this week.';
    }
    if (resting) {
      final days = daysLeft == 0
          ? 'Today is the last day.'
          : '$daysLeft ${daysLeft == 1 ? 'day' : 'days'} left.';
      return 'Last week was a rest week. $left more ${left == 1 ? 'activity' : 'activities'} this week keeps your streak going. $days';
    }
    final days = daysLeft == 0
        ? 'Today is the last day.'
        : '$daysLeft ${daysLeft == 1 ? 'day' : 'days'} left.';
    return '$left more ${left == 1 ? 'activity' : 'activities'} this week keeps it growing. $days';
  }

  /// A week that falls short of the target is a rest week, so a holiday or a sick week does not
  /// end a streak (ADR 0014, decision 41): at most one in any four weeks, only between weeks that
  /// count (or just before the week still under way), and it does not add to the length. Two short
  /// weeks in a row, or two within four, end the streak. Weeks start on Weeks.firstDay.
  static StreakInfo of(
    List<LogItem> items,
    DateTime now,
    int target, {
    int recentWeeks = 8,
  }) {
    final counts = <DateTime, int>{};
    DateTime? first;
    for (final i in items) {
      final w = weekStart(
        DateTime.fromMillisecondsSinceEpoch(i.summary.startMs),
      );
      counts[w] = (counts[w] ?? 0) + 1;
      if (first == null || w.isBefore(first)) first = w;
    }
    final thisStart = weekStart(now);
    // Every week from the first activity to this one, oldest first: reached the target or not.
    final hits = <bool>[];
    if (first != null && !first.isAfter(thisStart)) {
      for (var w = first; !w.isAfter(thisStart);) {
        hits.add((counts[w] ?? 0) >= target);
        w = DateTime(w.year, w.month, w.day + 7);
      }
    }
    final rested = List<bool>.filled(hits.length, false);
    var run = 0, best = 0, lastRest = -99;
    for (var i = 0; i < hits.length; i++) {
      if (hits[i]) {
        run++;
        if (run > best) best = run;
        continue;
      }
      // This week is still under way: not short yet.
      if (i == hits.length - 1) continue;
      final nextCounts = hits[i + 1] || i + 1 == hits.length - 1;
      if (run == 0 || !nextCounts) {
        run = 0;
        lastRest = -99;
        continue;
      }
      if (i - lastRest >= 4) {
        rested[i] = true;
        lastRest = i;
        continue;
      }
      // A second short week within four: the newer one is the rest, and the older one ends what
      // came before it, so the streak runs from just after the older one.
      rested[lastRest] = false;
      run = i - lastRest - 1;
      if (run == 0) {
        lastRest = -99;
        continue;
      }
      rested[i] = true;
      lastRest = i;
    }
    final hit = hits.isNotEmpty && hits.last;
    bool markAt(List<bool> list, int weeksAgo) {
      final i = list.length - 1 - weeksAgo;
      return i >= 0 && list[i];
    }

    return StreakInfo(
      target: target,
      thisWeek: counts[thisStart] ?? 0,
      previous: run - (hit ? 1 : 0),
      best: best,
      recent: [for (var k = recentWeeks - 1; k >= 0; k--) markAt(hits, k)],
      rests: [for (var k = recentWeeks - 1; k >= 0; k--) markAt(rested, k)],
      resting: !hit && run > 0 && markAt(rested, 1),
      daysLeft: Weeks.daysLeft(now),
    );
  }
}

/// What each weekly target is called, in the target pickers.
const streakTargetNames = {
  2: 'Light',
  3: 'Steady',
  4: 'Committed',
  5: 'Dedicated',
};
