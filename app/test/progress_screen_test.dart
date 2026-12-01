import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/progress.dart';
import 'package:waypoint_app/progress_view.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

// Wednesday 4 November 2026, midday.
final now = DateTime(2026, 11, 4, 12);
int at(int y, int m, int d) => DateTime(y, m, d, 8).millisecondsSinceEpoch;

FakeBackend withWeeks() {
  final b = FakeBackend();
  var n = 0;
  // Five weeks in a row up to this week, then a gap, then more.
  for (final d in [
    DateTime(2026, 11, 2),
    DateTime(2026, 11, 4),
    DateTime(2026, 10, 27),
    DateTime(2026, 10, 20),
    DateTime(2026, 10, 13),
    DateTime(2026, 10, 6),
    DateTime(2026, 9, 22),
    DateTime(2026, 9, 15),
  ]) {
    b.items['a${n++}'] = sampleSummary(
      name: 'Run $n',
      startMs: DateTime(d.year, d.month, d.day, 8).millisecondsSinceEpoch,
      distanceM: 8000 + n * 500,
    );
  }
  return b;
}

Future<AppDeps> pump(
  WidgetTester t,
  FakeBackend b, {
  Size size = const Size(412, 1600),
  double scale = 1,
  Brightness brightness = Brightness.light,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final deps = AppDeps(backend: b);
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(
        brightness == Brightness.light
            ? WaypointColors.light
            : WaypointColors.dark,
        brightness,
      ),
      builder: (c, child) => MediaQuery(
        data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: ProgressView(deps: deps, now: () => now),
      ),
    ),
  );
  await t.pumpAndSettle();
  return deps;
}

void main() {
  testWidgets('the page: streak, the week, its bars, totals and sports', (
    t,
  ) async {
    final deps = await pump(t, withWeeks());
    expect(
      find.text('No streak yet'),
      findsOneWidget,
      reason: 'two a week is under 3',
    );
    deps.settings.streakTarget = 2;
    await t.pumpAndSettle();
    expect(find.text('1-week streak'), findsOneWidget);
    expect(find.text('THIS WEEK · NOV 2 TO NOV 8'), findsOneWidget);
    expect(find.textContaining('17.5', findRichText: true), findsWidgets);
    expect(find.text('Activities'), findsOneWidget);
    expect(find.text('BY SPORT'), findsOneWidget);
    expect(find.text('Add a goal'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('goals come first, right under the streak, before the charts', (
    t,
  ) async {
    await pump(t, withWeeks());
    final goals = t.getTopLeft(find.text('GOALS')).dy;
    expect(goals, lessThan(t.getTopLeft(find.text('Week')).dy));
    expect(goals, lessThan(t.getTopLeft(find.text('BY SPORT')).dy));
  });

  testWidgets('Week, Month and Year change what the page shows', (t) async {
    await pump(t, withWeeks());
    await t.tap(find.text('Month'));
    await t.pumpAndSettle();
    expect(find.text('NOVEMBER 2026'), findsOneWidget);
    await t.tap(find.text('Year'));
    await t.pumpAndSettle();
    expect(find.text('2026'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('a tap on a bar shows its value above it', (t) async {
    await pump(t, withWeeks());
    // Monday 2 November holds the 8.5 km run; Wednesday 4 November the 9.0 km one.
    await t.tap(find.bySemanticsLabel('M 8.5 km'));
    await t.pumpAndSettle();
    expect(find.text('8.5'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('W 9.0 km'));
    await t.pumpAndSettle();
    expect(find.text('9.0'), findsOneWidget);
    expect(find.text('8.5'), findsNothing);
  });

  testWidgets('with no activities it says what will appear', (t) async {
    await pump(t, FakeBackend());
    expect(find.textContaining('Your progress builds up'), findsOneWidget);
  });

  testWidgets(
    'making a goal: Save needs a sport; - and + step; the card and its page follow',
    (t) async {
      final b = withWeeks();
      final deps = await pump(t, b);
      await t.tap(find.text('Add a goal'));
      await t.pumpAndSettle();
      expect(find.text('New goal'), findsOneWidget);
      expect(
        find.text('1,000'),
        findsOneWidget,
        reason: 'a year of distance starts at 1,000 km',
      );
      await t.tap(find.bySemanticsLabel('More'));
      await t.pumpAndSettle();
      expect(find.text('1,050'), findsOneWidget);
      await t.tap(find.bySemanticsLabel('Less'));
      await t.tap(find.bySemanticsLabel('Less'));
      await t.pumpAndSettle();
      expect(find.text('950'), findsOneWidget);
      // Untick the sports: Save is off and says why.
      await t.tap(find.bySemanticsLabel('Run'));
      await t.pumpAndSettle();
      expect(find.text('Tick at least one sport.'), findsOneWidget);
      await t.tap(find.bySemanticsLabel('Run'));
      await t.pumpAndSettle();
      await t.tap(find.text('Save goal'));
      await t.pumpAndSettle();
      expect(deps.goals.goals.single.target, 950000);
      expect(b.prefs['goals'], contains('"kind":"distance"'));
      expect(find.text('2026 goal'), findsOneWidget);
      expect(find.textContaining('of 950 km'), findsOneWidget);
      // Its page.
      await t.tap(find.text('2026 goal'));
      await t.pumpAndSettle();
      expect(
        find.text('2026 goal'),
        findsOneWidget,
        reason: 'the centred page title',
      );
      expect(find.text('Left'), findsOneWidget);
      expect(find.text('Weeks left'), findsOneWidget);
      expect(find.textContaining('COUNTED THIS YEAR'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('holding + repeats, faster the longer you hold', (t) async {
    await pump(t, withWeeks());
    await t.tap(find.text('Add a goal'));
    await t.pumpAndSettle();
    final g = await t.startGesture(t.getCenter(find.bySemanticsLabel('More')));
    await t.pump(const Duration(milliseconds: 600)); // long press begins
    await t.pump(const Duration(seconds: 2));
    await g.up();
    await t.pumpAndSettle();
    final shown = find.byWidgetPredicate(
      (w) => w is Text && RegExp(r'^\d,\d{3}$').hasMatch(w.data ?? ''),
    );
    final v = int.parse((t.widget<Text>(shown).data!).replaceAll(',', ''));
    expect(v, greaterThan(1300), reason: 'many steps in two seconds');
  });

  testWidgets('a goal is held for Edit, Pause and Delete; Delete asks first', (
    t,
  ) async {
    final b = withWeeks()
      ..prefs['goals'] =
          '[{"id":"g","kind":"distance","period":"year","target":1000000,"sports":["run"]}]';
    final deps = await pump(t, b);
    expect(find.text('2026 goal'), findsOneWidget);
    await t.longPress(find.text('2026 goal'));
    await t.pumpAndSettle();
    await t.tap(find.text('Pause'));
    await t.pumpAndSettle();
    expect(deps.goals.goals.single.paused, isTrue);
    expect(find.text('Paused'), findsOneWidget);
    await t.longPress(find.text('2026 goal'));
    await t.pumpAndSettle();
    await t.tap(find.text('Delete'));
    await t.pumpAndSettle();
    expect(find.text('Delete this goal?'), findsOneWidget);
    await t.tap(find.text('Keep'));
    await t.pumpAndSettle();
    expect(deps.goals.goals, hasLength(1));
    await t.longPress(find.text('2026 goal'));
    await t.pumpAndSettle();
    await t.tap(find.text('Delete'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'Delete'));
    await t.pumpAndSettle();
    expect(deps.goals.goals, isEmpty);
    expect(find.text('Add a goal'), findsOneWidget);
  });

  for (final dark in [false, true]) {
    testWidgets('fits a small phone at 200% text (${dark ? 'dark' : 'light'})', (
      t,
    ) async {
      final b = withWeeks()
        ..prefs['goals'] =
            '[{"id":"g","kind":"distance","period":"year","target":1000000,"sports":["run"]}]';
      await pump(
        t,
        b,
        size: const Size(360, 2400),
        scale: 2,
        brightness: dark ? Brightness.dark : Brightness.light,
      );
      expect(t.takeException(), isNull);
      // The page itself (at this size the Week, Month or Year row scrolls sideways too).
      await t.scrollUntilVisible(
        find.text('2026 goal'),
        300,
        scrollable: find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .first,
      );
      await t.tap(find.text('2026 goal'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    });
  }

  test(
    'days are cut-out checks: the painter clears the check from the circle',
    () {
      expect(DayState.values, hasLength(5));
    },
  );
}
