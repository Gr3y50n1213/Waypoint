import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/log_screen.dart';
import 'package:waypoint_app/log_weeks.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

int at(int y, int m, int d, [int h = 8]) =>
    DateTime(y, m, d, h).millisecondsSinceEpoch;

void main() {
  group('weeks', () {
    test('activities are grouped by week from Monday, newest first', () {
      final items = [
        LogItem('a', sampleSummary(startMs: at(2026, 11, 3))), // Tue
        LogItem('b', sampleSummary(startMs: at(2026, 11, 2))), // Mon
        LogItem(
          'c',
          sampleSummary(startMs: at(2026, 11, 1)),
        ), // Sun, the week before
      ];
      final weeks = byWeek(items);
      expect(weeks.length, 2);
      expect(weeks.first.$1, DateTime(2026, 11, 2));
      expect(weeks.first.$2.map((i) => i.id), ['a', 'b']);
      expect(weeks.last.$1, DateTime(2026, 10, 26));
    });

    test('weeks are named in words near now, by dates further back', () {
      final now = DateTime(2026, 11, 4, 12);
      expect(weekLabel(DateTime(2026, 11, 2), now), 'This week');
      expect(weekLabel(DateTime(2026, 10, 26), now), 'Last week');
      expect(weekLabel(DateTime(2026, 10, 19), now), '19 Oct – 25 Oct');
      expect(hoursMinutes(2 * 3600 + 4 * 60), '2:04');
    });
  });

  group('Log list', () {
    Future<FakeBackend> pump(WidgetTester t) async {
      t.view.physicalSize = const Size(412, 1400);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      final b = FakeBackend()
        ..items['r1'] = sampleSummary(
          name: 'Hill repeats',
          startMs: at(2026, 10, 20),
        )
        ..items['r2'] = sampleSummary(
          name: 'Easy run',
          startMs: at(2026, 9, 14),
        )
        ..items['b1'] = sampleSummary(
          name: 'Bridge loop',
          sport: 'ride',
          distanceM: 24000,
          startMs: at(2026, 10, 21),
        );
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: Scaffold(
            body: LogScreen(
              deps: AppDeps(backend: b),
              clock: () => DateTime(2026, 11, 20, 12),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      // The Log opens on the month calendar; these tests are about the list.
      await t.tap(find.bySemanticsLabel('List'));
      await t.pumpAndSettle();
      return b;
    }

    testWidgets('a week card has its totals; months are divided', (t) async {
      await pump(t);
      expect(find.text('OCT 19 TO 25'), findsOneWidget);
      expect(
        find.textContaining('2 activities'),
        findsOneWidget,
        reason: 'two activities that week, with their distance',
      );
      expect(
        find.textContaining('SEP '),
        findsWidgets,
        reason: 'September weeks',
      );
      expect(t.takeException(), isNull);
    });

    testWidgets(
      'the sport chips filter the list, and All brings everything back',
      (t) async {
        await pump(t);
        await t.ensureVisible(find.text('Ride'));
        await t.pumpAndSettle();
        await t.tap(find.text('Ride'));
        await t.pumpAndSettle();
        expect(find.text('Bridge loop'), findsOneWidget);
        expect(find.text('Hill repeats'), findsNothing);
        await t.tap(find.text('All sports'));
        await t.pumpAndSettle();
        expect(find.text('Hill repeats'), findsOneWidget);
      },
    );

    testWidgets('search finds an activity by its name', (t) async {
      await pump(t);
      await t.tap(find.byTooltip('Search'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'easy');
      await t.pumpAndSettle();
      expect(find.text('Easy run'), findsOneWidget);
      expect(find.text('Bridge loop'), findsNothing);
      await t.tap(find.byTooltip('Close search'));
      await t.pumpAndSettle();
      expect(find.text('Bridge loop'), findsOneWidget);
    });
  });
}
