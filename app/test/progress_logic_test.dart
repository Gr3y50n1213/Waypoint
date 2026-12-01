import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/progress.dart';

import 'support/fake_backend.dart';

int at(int y, int m, int d, [int h = 8]) =>
    DateTime(y, m, d, h).millisecondsSinceEpoch;
LogItem run(String id, int ms, {double km = 5, String sport = 'run'}) =>
    LogItem(id, sampleSummary(startMs: ms, distanceM: km * 1000, sport: sport));

void main() {
  // Wednesday 4 November 2026.
  final now = DateTime(2026, 11, 4, 12);

  group('this week against your usual week', () {
    test('the usual week is the day-by-day average of complete weeks', () {
      final items = [
        run('a', at(2026, 10, 26), km: 10), // Mon, last week
        run('b', at(2026, 10, 28), km: 4), // Wed, last week
        run('c', at(2026, 10, 19), km: 6), // Mon, two weeks ago
        run('d', at(2026, 11, 2), km: 7), // Mon, this week
        run('e', at(2026, 11, 4), km: 5), // Wed, this week
      ];
      final p = ProgressData.compute(items, now);
      expect(p.usualWeeks, 2);
      // Mon: (10 + 6) / 2 = 8; by Wed: (14 + 6) / 2 = 10.
      expect(p.usual![0], 8000);
      expect(p.usual![2], 10000);
      expect(p.thisWeek, [7000, 7000, 12000]);
      expect(p.soFar, 12000);
      expect(p.comparison((m) => '${m ~/ 1000} km'), '2 km more than usual');
      expect(p.days, [
        DayState.done,
        DayState.missed,
        DayState.todayDone,
        DayState.future,
        DayState.future,
        DayState.future,
        DayState.future,
      ]);
    });

    test('weeks before your first activity do not count; with one week it says last week', () {
      final items = [
        run('a', at(2026, 10, 27), km: 10),
        run('b', at(2026, 11, 3), km: 9.8),
      ];
      final p = ProgressData.compute(items, now);
      expect(p.usualWeeks, 1);
      expect(p.comparison((m) => '$m'), 'about last week');
    });

    test('in your first week there is nothing to compare with', () {
      final p = ProgressData.compute([run('a', at(2026, 11, 3))], now);
      expect(p.usual, isNull);
      expect(p.comparison((m) => '$m'), isNull);
    });

    test('the sport filter applies to everything', () {
      final items = [
        run('a', at(2026, 11, 3)),
        run('b', at(2026, 11, 2), sport: 'ride', km: 30),
      ];
      final p = ProgressData.compute(items, now, sport: 'ride');
      expect(p.soFar, 30000);
      expect(p.weeks.last.count, 1);
    });
  });

  group('streaks and best week', () {
    test('this week keeps the streak alive until Sunday; a gap ends it', () {
      final items = [
        run('a', at(2026, 10, 27)), // last week
        run('b', at(2026, 10, 20)), // two weeks ago
        // three weeks ago: nothing
        run('c', at(2026, 10, 6)),
        run('d', at(2026, 9, 29)),
        run('e', at(2026, 9, 22)),
      ];
      final p = ProgressData.compute(items, now);
      expect(
        p.streak,
        2,
        reason: 'no activity yet this week, but the week is not over',
      );
      expect(p.bestStreak, 3);
      expect(p.streakSince, DateTime(2026, 10, 19));
    });

    test('the best week is the one with the most distance', () {
      final items = [
        run('a', at(2026, 10, 27), km: 35),
        run('b', at(2026, 10, 20), km: 12),
      ];
      final p = ProgressData.compute(items, now);
      expect(p.best!.start, DateTime(2026, 10, 26));
    });
  });

  group('active days', () {
    test(
      'shades come from your own busiest day, and days to come are blank',
      () {
        final p = ProgressData.compute([run('a', at(2026, 11, 2))], now);
        expect(p.heat.length, 26);
        expect(
          p.heat.last[0],
          3,
          reason: 'Monday this week is the busiest day',
        );
        expect(p.heat.last[1], 0);
        expect(p.heat.last[3], -1, reason: 'Thursday has not happened');
        expect(p.activeDays, 1);
      },
    );
  });

  group('goals', () {
    const goal = Goal(
      id: 'g',
      kind: GoalKind.distance,
      period: GoalPeriod.year,
      target: 1000000,
      sports: ['run', 'walk'],
    );

    test('pace, ahead, what is left and what a week needs', () {
      final items = [
        run('a', at(2026, 3, 1), km: 862),
        run(
          'b',
          at(2026, 4, 1),
          km: 100,
          sport: 'ride',
        ), // not one of the goal's sports
        run('c', at(2025, 12, 30), km: 50), // last year
      ];
      final s = goalStatus(goal, items, now);
      expect(s.done, 862000);
      expect(s.fraction, closeTo(0.843, 0.002));
      expect(s.pace, closeTo(843000, 2000));
      expect(s.ahead, greaterThan(0));
      expect(s.left, 138000);
      expect(s.weeksLeft, 9);
      expect(s.counted.map((i) => i.id), ['a']);
    });

    test('active days count each day once', () {
      const days = Goal(
        id: 'd',
        kind: GoalKind.days,
        period: GoalPeriod.week,
        target: 4,
        sports: ['run'],
      );
      final items = [
        run('a', at(2026, 11, 2, 7)),
        run('b', at(2026, 11, 2, 18)),
        run('c', at(2026, 11, 3)),
      ];
      expect(goalStatus(days, items, now).done, 2);
    });

    test(
      'goals are saved, changed and removed; bad saved values are dropped',
      () async {
        final b = FakeBackend();
        final store = GoalStore(b);
        await store.load();
        await store.put(goal);
        await store.put(goal.copyWith(target: 1200000));
        expect(store.goals.single.target, 1200000);
        final again = GoalStore(b);
        await again.load();
        expect(again.goals.single.sports, ['run', 'walk']);
        await again.remove('g');
        expect(again.goals, isEmpty);
        b.prefs['goals'] = '[{"kind":"nope"}, 5, {"kind":"time","period":"week","target":3600,"sports":["run"]}]';
        await again.load();
        expect(again.goals.single.kind, GoalKind.time);
        b.prefs['goals'] = 'not json';
        await again.load();
        expect(again.goals, isEmpty);
      },
    );

    test('no more than three goals', () async {
      final store = GoalStore(FakeBackend());
      await store.load();
      for (var i = 0; i < 4; i++) {
        await store.put(goal.copyWith().copyWithId('g$i'));
      }
      expect(store.goals.length, 3);
    });
  });

  test(
    'a workout with no distance counts its whole time (metrics audit F08)',
    () {
      expect(activeSeconds(sampleSummary(movingS: 3000, elapsedS: 3300)), 3000);
      expect(activeSeconds(sampleSummary(movingS: 0, elapsedS: 2700)), 2700);
      expect(
        activeSeconds(
          sampleSummary(manual: true, movingS: 100, elapsedS: 1800),
        ),
        1800,
      );
    },
  );
}

extension on Goal {
  Goal copyWithId(String id) => Goal(
    id: id,
    kind: kind,
    period: period,
    target: target,
    sports: sports,
    paused: paused,
  );
}
