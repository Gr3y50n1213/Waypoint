import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/feed_screen.dart' show WeekCard;
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/week_view.dart';
import 'package:waypoint_app/your_week.dart';

import 'support/fake_backend.dart';

// Tuesday 10 November 2026, evening; weeks start on Monday.
final now = DateTime(2026, 11, 10, 19);

LogItem item(String id, DateTime at, {double m = 5000, String sport = 'run'}) =>
    LogItem(
      id,
      sampleSummary(
        name: id,
        sport: sport,
        distanceM: m,
        startMs: at.millisecondsSinceEpoch,
        movingS: 1800,
        elapsedS: 1850,
      ),
    );

/// This week: a run on Monday and a ride today. Last week: two runs. The two weeks before: one
/// run each.
List<LogItem> log() => [
  item('Monday run', DateTime(2026, 11, 9, 7), m: 6000),
  item('Tuesday ride', DateTime(2026, 11, 10, 17), m: 20000, sport: 'ride'),
  item('Long run', DateTime(2026, 11, 1, 8), m: 12000),
  item('Short run', DateTime(2026, 11, 4, 7), m: 4000),
  item('Older run', DateTime(2026, 10, 28, 7), m: 8000),
  item('Oldest run', DateTime(2026, 10, 20, 7), m: 8000),
];

Future<AppDeps> pump(WidgetTester t, {double text = 1}) async {
  t.view.physicalSize = const Size(412, 2400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final b = FakeBackend();
  for (final i in log()) {
    b.items[i.id] = i.summary;
  }
  final deps = AppDeps(backend: b);
  await t.pumpWidget(
    MediaQuery(
      data: MediaQueryData(
        size: const Size(412, 2400),
        textScaler: TextScaler.linear(text),
      ),
      child: MaterialApp(
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: YourWeekPage(deps: deps, now: () => now),
      ),
    ),
  );
  await t.pumpAndSettle();
  return deps;
}

void main() {
  test(
    'a week: totals, days in order, by sport, last week and your usual week',
    () {
      final w = WeekStats.of(log(), now);
      expect(w.start, DateTime(2026, 11, 9));
      expect(w.current, isTrue);
      expect(w.today, 1);
      expect(w.count, 2);
      expect(w.distanceM, 26000);
      expect(w.days[0], 6000);
      expect(w.days[1], 20000);
      expect(w.on(1).single.id, 'Tuesday ride');
      expect(w.bySport.first.$1, 'ride');
      // Last week (Nov 2 to 8): 4 km; the Sunday 1 November run is the week before.
      expect(w.lastM, 4000);
      // The four weeks before: 4, 20 (12 + 8), 8 and 0 km.
      expect(w.usualM, (4000 + 20000 + 8000 + 0) / 4);
      expect(w.items.first.id, 'Tuesday ride', reason: 'newest first');

      final before = WeekStats.of(log(), now, weeksAgo: 1);
      expect(before.start, DateTime(2026, 11, 2));
      expect(before.current, isFalse);
      expect(before.today, -1);
      expect(before.count, 1);
      expect(before.lastM, 20000);
    },
  );

  test('the sentence says how the week stands against your usual week', () {
    expect(
      weekSentence(WeekStats.of(log(), now), false),
      '18.0 km more than your usual week. Two activities so far.',
    );
    expect(
      weekSentence(WeekStats.of(log(), now, weeksAgo: 1), false),
      '3.0 km less than your usual week, with one activity.',
    );
    expect(weekRange(DateTime(2026, 10, 26)), 'Oct 26 to Nov 1');
    expect(weekRange(DateTime(2026, 11, 9)), 'Nov 9 to 15');
    expect(weekLabel(1, DateTime(2026, 11, 2)), 'Last week');
  });

  testWidgets('the page: the ring, the totals, tap a day, step back a week', (
    t,
  ) async {
    await pump(t);
    expect(find.text('This week'), findsOneWidget);
    expect(find.text('Nov 9 to 15'), findsOneWidget);
    expect(find.text('26.0'), findsOneWidget);
    expect(find.text('Day by day'.toUpperCase()), findsWidgets);
    // Today is picked: the ride.
    expect(find.text('Tuesday, today'), findsOneWidget);
    expect(find.text('Tuesday ride'), findsNWidgets(2));
    // Monday instead.
    await t.tap(find.bySemanticsLabel(RegExp('^Monday, 6.0 km')));
    await t.pumpAndSettle();
    expect(find.text('Monday'), findsOneWidget);
    expect(find.text('Monday run'), findsNWidgets(2));
    // A day still to come cannot be picked.
    await t.tap(find.bySemanticsLabel(RegExp('^Friday')));
    await t.pumpAndSettle();
    expect(find.text('Friday'), findsNothing);
    // No week after this one; one back is last week.
    final after = t.widget<IconButton>(
      find.ancestor(
        of: find.byTooltip('Week after'),
        matching: find.byType(IconButton),
      ),
    );
    expect(after.onPressed, isNull);
    await t.tap(find.byTooltip('Week before'));
    await t.pumpAndSettle();
    expect(find.text('Last week'), findsWidgets);
    expect(find.text('Nov 2 to 8'), findsOneWidget);
    expect(find.text('Short run'), findsNWidgets(2));
    expect(find.text('By sport'.toUpperCase()), findsWidgets);
    expect(find.text('1 of 3 activities'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('steps back only as far as the first week', (t) async {
    await pump(t);
    for (var i = 0; i < 6; i++) {
      final b = find.ancestor(
        of: find.byTooltip('Week before'),
        matching: find.byType(IconButton),
      );
      if (t.widget<IconButton>(b).onPressed == null) break;
      await t.tap(b);
      await t.pumpAndSettle();
    }
    // The first activity was in the week of 19 October.
    expect(find.text('Oct 19 to 25'), findsOneWidget);
    expect(find.text('Oldest run'), findsWidgets);
  });

  testWidgets('at double text size nothing spills over', (t) async {
    await pump(t, text: 2);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'the This week card opens Your week, the ring flying into place',
    (t) async {
      t.view.physicalSize = const Size(412, 1200);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final b = FakeBackend();
      for (final i in log()) {
        b.items[i.id] = i.summary;
      }
      final deps = AppDeps(backend: b);
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: Builder(
            builder: (context) => Scaffold(
              body: WeekCard(
                weekView(log(), now),
                imperial: false,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => YourWeekPage(deps: deps, now: () => now),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.byType(Hero), findsOneWidget);
      await t.tap(find.text('This week'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 150));
      expect(t.takeException(), isNull);
      await t.pumpAndSettle();
      expect(find.byType(YourWeekPage), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
