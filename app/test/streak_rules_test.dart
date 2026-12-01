import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/streak.dart';
import 'package:waypoint_app/weeks.dart';

import 'support/fake_backend.dart';

// Wednesday 4 November 2026; with Monday first, this week began on 2 November.
final now = DateTime(2026, 11, 4, 18);

/// [n] activities in the week [weeksAgo] weeks before this one (Monday first).
List<LogItem> week(int weeksAgo, int n) => [
  for (var i = 0; i < n; i++)
    LogItem(
      'w$weeksAgo-$i',
      sampleSummary(
        startMs: DateTime(
          2026,
          11,
          2 - 7 * weeksAgo + i,
          8,
        ).millisecondsSinceEpoch,
      ),
    ),
];

/// Weeks from oldest to newest, each the number of activities; the last is this week.
StreakInfo streak(List<int> counts, {int target = 3}) {
  final items = <LogItem>[];
  for (var i = 0; i < counts.length; i++) {
    items.addAll(week(counts.length - 1 - i, counts[i]));
  }
  return StreakInfo.of(items, now, target);
}

void main() {
  tearDown(() => Weeks.firstDay = DateTime.monday);

  group('rest weeks', () {
    test('one short week between weeks that count keeps the streak, and does not add to it', () {
      final s = streak([3, 3, 1, 3, 0]);
      expect(s.length, 3);
      expect(s.rests.sublist(s.rests.length - 5), [
        false,
        false,
        true,
        false,
        false,
      ]);
    });

    test('two short weeks in a row end it', () {
      expect(streak([3, 3, 0, 0, 3, 0]).length, 1);
    });

    test('at most one rest in any four weeks', () {
      // Short weeks three apart: the newer one is the rest, the older one ends what came before.
      expect(streak([3, 0, 3, 3, 0, 3, 0]).length, 3);
      // Four apart: both are rests; five weeks counted.
      expect(streak([3, 0, 3, 3, 3, 0, 3, 0]).length, 5);
    });

    test('a short week before the first that counts is not a rest', () {
      final s = streak([0, 3, 3, 0]);
      expect(s.length, 2);
      expect(s.rests.where((r) => r), isEmpty);
    });

    test('last week short, this week under way: resting, and the message says so calmly', () {
      final s = streak([3, 3, 1, 1]);
      expect(s.resting, isTrue);
      expect(s.length, 2);
      expect(s.message, startsWith('Last week was a rest week.'));
      expect(s.message, isNot(contains('lost')));
    });

    test('this week reaching the target ends the rest and counts', () {
      final s = streak([3, 3, 1, 3]);
      expect(s.resting, isFalse);
      expect(s.length, 3);
    });

    test('the best run counts rest weeks the same way', () {
      expect(streak([3, 1, 3, 3, 0, 0, 3, 0]).best, 3);
    });
  });

  group('one week rule', () {
    test('Monday first unless told otherwise', () {
      expect(Weeks.start(now), DateTime(2026, 11, 2));
      expect(Weeks.indexOf(now), 2);
      expect(Weeks.letters, ['M', 'T', 'W', 'T', 'F', 'S', 'S']);
      expect(Weeks.daysLeft(now), 4);
    });

    test('Sunday first moves the week, its letters and the days left', () {
      Weeks.firstDay = DateTime.sunday;
      expect(Weeks.start(now), DateTime(2026, 11, 1));
      expect(Weeks.indexOf(now), 3);
      expect(Weeks.letters, ['S', 'M', 'T', 'W', 'T', 'F', 'S']);
      expect(Weeks.daysLeft(now), 3);
      expect(Weeks.weekdayAt(0), DateTime.sunday);
      // A Sunday activity now belongs to the week it opens.
      final sunday = [
        LogItem(
          's',
          sampleSummary(
            startMs: DateTime(2026, 11, 1, 9).millisecondsSinceEpoch,
          ),
        ),
      ];
      expect(StreakInfo.of(sunday, now, 1).thisWeek, 1);
    });

    test('the phone region picks the first day', () {
      expect(Weeks.ofRegion('US'), DateTime.sunday);
      expect(Weeks.ofRegion('gb'), DateTime.monday);
      expect(Weeks.ofRegion('DE'), DateTime.monday);
      expect(Weeks.ofRegion('EG'), DateTime.saturday);
      expect(Weeks.ofRegion(null), DateTime.monday);
    });
  });
}
