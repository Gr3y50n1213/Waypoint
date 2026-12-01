import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/format.dart';
import 'package:waypoint_app/widget_snapshot.dart';

import 'support/fake_backend.dart';

import 'package:waypoint_app/models.dart';

/// Days counted on the calendar, so days with a clock change (23 or 25 hours) still count as one.
/// On a computer with daylight saving (like the one these are written on) the old way, hours
/// divided into days, gave one day too few across the spring change.
void main() {
  test('one day is one day, clock change or not', () {
    // 8 March 2026: the clocks go forward in much of North America (a 23-hour day).
    expect(calendarDays(DateTime(2026, 3, 8), DateTime(2026, 3, 9)), 1);
    expect(
      calendarDays(DateTime(2026, 3, 8, 23, 30), DateTime(2026, 3, 9, 0, 10)),
      1,
    );
    // 1 November 2026: they go back (a 25-hour day).
    expect(calendarDays(DateTime(2026, 11, 1), DateTime(2026, 11, 8)), 7);
    expect(
      calendarDays(DateTime(2026, 11, 7), DateTime(2026, 11, 7, 23, 59)),
      0,
    );
    expect(calendarDays(DateTime(2026, 11, 8), DateTime(2026, 11, 7)), -1);
  });

  test('March has 31 days and a year 365, whatever the clocks do', () {
    expect(calendarDays(DateTime(2026, 3), DateTime(2026, 4)), 31);
    expect(calendarDays(DateTime(2026), DateTime(2027)), 365);
    expect(calendarDays(DateTime(2028), DateTime(2029)), 366);
  });

  test(
    'the widgets get when the last activity began, to say "Yesterday" tomorrow',
    () {
      final start = DateTime(2026, 11, 5, 16).millisecondsSinceEpoch;
      final s = widgetSnapshot(
        items: [LogItem('a1', sampleSummary(sport: 'walk', startMs: start))],
        goals: const [],
        imperial: false,
        recentSports: const [2],
        now: DateTime(2026, 11, 7, 23, 30),
      );
      final last = s['last']! as Map<String, Object?>;
      expect(last['start_ms'], start);
      expect(last['when'], '2 days ago');
    },
  );
}
