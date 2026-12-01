import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/calories.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_palette.dart';
import 'package:waypoint_app/progress_view.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/training_load.dart';
import 'package:waypoint_app/training_load_view.dart';

import 'support/fake_backend.dart';

final now = DateTime(2026, 11, 8, 18);

/// Eight weeks of runs every other day, the last two with heart rate.
FakeBackend withTraining() {
  final b = FakeBackend();
  for (var d = 0; d < 56; d += 2) {
    final day = DateTime(2026, 9, 14 + d, 7);
    final hr = d >= 52;
    b.items['r$d'] = sampleSummary(
      name: hr ? 'Tempo run' : 'Easy run',
      startMs: day.millisecondsSinceEpoch,
      withHr: hr,
      hrSeconds: hr
          ? [for (var i = 0; i < 32; i++) i == 18 ? 2400.0 : 0.0]
          : const [],
      movingS: 2400,
      elapsedS: 2460,
      maxHr: hr ? 176 : null,
    );
  }
  return b;
}

Future<AppDeps> pump(WidgetTester t, FakeBackend b) async {
  t.view.physicalSize = const Size(412, 2600);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final deps = AppDeps(backend: b);
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: Scaffold(
        body: ProgressView(deps: deps, now: () => now),
      ),
    ),
  );
  await t.pumpAndSettle();
  return deps;
}

/// Progress, then Training load, then How it is worked out.
Future<AppDeps> openMethod(WidgetTester t, FakeBackend b) async {
  final deps = await pump(t, b);
  await t.tap(find.byType(TrainingLoadCard));
  await t.pumpAndSettle();
  await t.tap(find.text('How it is worked out'));
  await t.pumpAndSettle();
  expect(find.byType(LoadMethodPage), findsOneWidget);
  return deps;
}

void main() {
  const zones = HeartZones(maxHr: 190, source: MaxHrSource.yours);
  TrainingLoad at(double fitness, double fatigue, {int history = 60}) =>
      TrainingLoad(
        days: [LoadDay(DateTime(2026, 11, 8), 0, fitness, fatigue)],
        loads: const {},
        zones: zones,
        historyDays: history,
      );

  test('the change reads as a percent (plus is more), capped past +200, a dash while settling or light', () {
    expect(changeText(at(50, 48)), '−4%');
    expect(changeText(at(50, 50)), '0%');
    expect(changeText(at(50, 56)), '+12%');
    expect(changeText(at(30, 60)), '+100%');
    expect(changeText(at(30, 100)), '>+200%');
    expect(changeText(at(50, 40, history: 10)), '–');
    // Light (both under 20 a day): no percentage, the word says it.
    expect(changeText(at(13, 15)), '–');
    // Fitness under the base but recent over it: measured against 20.
    expect(changeText(at(10, 25)), '+25%');
  });

  test('the sentence says it in easy time, against your usual week, then what to do', () {
    expect(
      loadLine(at(50, 56)),
      'About 6 h 30 of effort in the last 7 days. Your usual week is 5 h 50, so this is 12% more. This is how fitness grows.',
    );
    expect(
      loadLine(at(50, 48)),
      'About 5 h 35 of effort in the last 7 days. Your usual week is 5 h 50, so this is 4% less. Training and rest in balance.',
    );
    expect(loadLine(at(50, 50)), contains('so this is about the same.'));
    expect(
      loadLine(at(30, 72)),
      'About 8 h 25 of effort in the last 7 days. Your usual week is 3 h 30, so this is 2.4 times as much. Jumps this big are linked to more injuries. Easier days help.',
    );
    expect(
      loadLine(at(13, 15)),
      'About 1 h 45 of effort in the last 7 days. ${LoadState.light.hint}',
    );
    // Under the base, the change is said against 2 h 20, what it is measured from, and the
    // smaller usual week is not put next to it.
    expect(
      loadLine(at(10, 25)),
      contains(
        'About 2 h 55 of effort in the last 7 days. That is 25% more than 2 h 20, the least a usual week counts as.',
      ),
    );
    expect(loadLine(at(10, 25)), isNot(contains('1 h 10')));
    expect(loadLine(at(50, 40, history: 10)), contains('four weeks'));
  });

  test('points read as easy time', () {
    expect(easyTime(0), '0 m');
    expect(easyTime(34), '35 m');
    expect(easyTime(60), '1 h');
    expect(easyTime(250), '4 h 10');
    expect(easyTime(357), '5 h 55');
    expect(weeklyWords(13), 'about 1.5 easy hours a week');
    expect(weeklyWords(20), 'about 2.5 easy hours a week');
    expect(weeklyWords(8.6), 'about 1 easy hour a week');
    expect(weeklyWords(5), 'about 35 easy minutes a week');
    expect(weeklyWords(0), 'no time a week');
    expect(
      activityLoadWords(const ActivityLoad(64, LoadBasis.heartRate)),
      'Load 64, about 1 easy hour',
    );
    expect(
      activityLoadWords(const ActivityLoad(22, LoadBasis.estimate)),
      'Load 22, about 20 easy minutes',
    );
  });

  test('weeks: calendar weeks, this week last and never judged, the band from what you were used to', () {
    // 21 days ending Sunday 8 November (weeks start on Monday): 40 points a day, then 80 a day
    // in the last full week.
    final days = <LoadDay>[];
    for (var i = 0; i < 21; i++) {
      final d = DateTime(2026, 10, 19 + i);
      final load = i >= 7 && i < 14 ? 80.0 : 40.0;
      days.add(LoadDay(d, load, 40, 40));
    }
    final load = TrainingLoad(
      days: days,
      loads: const {},
      zones: zones,
      historyDays: 60,
    );
    final weeks = loadWeeks(load);
    expect(weeks, hasLength(3));
    expect(weeks.map((w) => w.start), [
      DateTime(2026, 10, 19),
      DateTime(2026, 10, 26),
      DateTime(2026, 11, 2),
    ]);
    expect(weeks.last.current, isTrue);
    expect(weeks.last.state, isNull, reason: 'a part week is not compared');
    expect(weeks[0].load, 280);
    expect(weeks[0].state, LoadState.steady);
    expect(weeks[1].load, 560);
    expect(weeks[1].state, LoadState.bigJump);
    expect(weeks[1].above, isTrue);
    // The band is the Steady range of a usual week of 40 a day.
    expect(weeks[0].bandLow, closeTo(266, 0.01));
    expect(weeks[0].bandHigh, closeTo(308, 0.01));
    expect(
      loadWeekLine(weeks[1]),
      '9 h 20 of easy effort, 100% more than your usual 4 h 40.',
    );
    expect(loadWeekTitle(weeks[1], now), 'Last week');
    expect(loadWeekTitle(weeks[0], now), 'Week of Oct 19');
    expect(loadWeekTitle(weeks[2], now), 'This week so far');
    // A small usual week is counted from at least 20 a day, like the word on top.
    final small = LoadWeek(start: DateTime(2026, 11, 2), load: 70, fitness: 5);
    expect(small.state, LoadState.light);
    expect(small.bandLow, closeTo(133, 0.01));
    // Weeks before the first activity are left out, not shown as Less.
    final young = TrainingLoad(
      days: days,
      loads: const {},
      zones: zones,
      historyDays: 10,
    );
    expect(loadWeeks(young).map((w) => w.start), [
      DateTime(2026, 10, 26),
      DateTime(2026, 11, 2),
    ]);
  });

  testWidgets(
    'the scale shows the five words in order and marks the current one',
    (t) async {
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: const Scaffold(
            body: Padding(
              padding: EdgeInsets.all(16),
              child: LoadScale(state: LoadState.building),
            ),
          ),
        ),
      );
      final words = [for (final s in LoadState.scale) s.word];
      expect(words, ['Rested', 'Fresh', 'Steady', 'Building', 'Big jump']);
      var lastX = -1.0;
      for (final w in words) {
        final x = t.getTopLeft(find.text(w)).dx;
        expect(x, greaterThan(lastX), reason: w);
        lastX = x;
      }
      final on = t.widget<Text>(find.text('Building'));
      final off = t.widget<Text>(find.text('Steady'));
      expect(on.style!.fontWeight, FontWeight.w700);
      expect(off.style!.fontWeight, FontWeight.w500);
      expect(find.text('Less than usual'), findsOneWidget);
      expect(find.text('More than usual'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Progress shows training load: the word, six weeks of bars, and three numbers in time',
    (t) async {
      await pump(t, withTraining());
      expect(find.text('Training load'.toUpperCase()), findsWidgets);
      expect(find.byType(TrainingLoadCard), findsOneWidget);
      final card = find.byType(TrainingLoadCard);
      for (final w in ['Last 7 days', 'Usual week', 'vs usual']) {
        expect(
          find.descendant(of: card, matching: find.text(w)),
          findsOneWidget,
          reason: w,
        );
      }
      final bars = t.widget<LoadWeekBars>(
        find.descendant(of: card, matching: find.byType(LoadWeekBars)),
      );
      expect(bars.weeks, hasLength(6));
      expect(bars.onSelect, isNull);
      // No bare lines on the card any more.
      expect(
        find.descendant(of: card, matching: find.byType(LoadChart)),
        findsNothing,
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'the page: your weeks, tap a week to see it, the lines folded away',
    (t) async {
      await pump(t, withTraining());
      await t.tap(find.byType(TrainingLoadCard));
      await t.pumpAndSettle();
      expect(find.byType(TrainingLoadPage), findsOneWidget);
      expect(find.text('Your weeks'.toUpperCase()), findsOneWidget);
      // The usual week is named at the end of its line, and every week has a date or is
      // counted back from This week.
      expect(find.text('Usual'), findsOneWidget);
      expect(find.text('This week'), findsOneWidget);
      expect(find.textContaining('You are here:'), findsOneWidget);
      // This week is picked first: the two runs with heart rate.
      expect(find.text('This week so far'), findsOneWidget);
      expect(find.text('Tempo run'), findsNWidgets(2));
      expect(find.textContaining('from heart rate'), findsNWidgets(2));
      // Tap last week's bar: its words and its runs.
      await t.tap(find.bySemanticsLabel(RegExp('^Last week')));
      await t.pumpAndSettle();
      expect(find.text('Last week'), findsOneWidget);
      expect(find.textContaining('of easy effort, '), findsOneWidget);
      expect(find.text('Easy run'), findsWidgets);
      // The lines are folded away until asked for.
      expect(find.byType(LoadChart), findsNothing);
      expect(find.text('Fitness and fatigue lines'), findsOneWidget);
      await t.tap(find.text('Fitness and fatigue lines'));
      await t.pumpAndSettle();
      expect(find.byType(LoadChart), findsOneWidget);
      expect(find.textContaining('Today · Fitness'), findsOneWidget);
      // Dragging reads a day.
      await t.drag(find.byType(LoadChart), const Offset(-120, 0));
      await t.pump();
      expect(find.textContaining('Your usual week: '), findsOneWidget);
      // The words are in a sheet, not spread over the page.
      await t.scrollUntilVisible(find.text('What the words mean'), 200);
      await t.tap(find.text('What the words mean'));
      await t.pumpAndSettle();
      for (final w in [
        'Rested',
        'Fresh',
        'Steady',
        'Building',
        'Big jump',
        'Light',
      ]) {
        expect(find.text(w), findsWidgets, reason: w);
      }
      expect(find.text('You now'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'how it is worked out: the heart rate used, the maximum, and what to aim for',
    (t) async {
      final deps = await openMethod(t, withTraining());
      // Two of the 21 workouts in six weeks had heart rate: said plainly.
      expect(find.text('2 of 21 workouts had heart rate'), findsOneWidget);
      expect(
        find.textContaining('Mostly estimated, so a rough guide'),
        findsOneWidget,
      );
      expect(find.text('What to aim for'.toUpperCase()), findsWidgets);
      expect(find.text('A usual week of 2 h 30 or more'), findsOneWidget);
      // No age given: the highest recorded this year.
      expect(find.text('Maximum 176 bpm'), findsOneWidget);
      expect(find.text('The highest you recorded this year'), findsOneWidget);
      // Setting your own maximum changes it at once.
      deps.settings.body = const BodyInfo(maxHr: 195);
      await t.pumpAndSettle();
      expect(find.text('Maximum 195 bpm'), findsOneWidget);
      expect(find.text('Set by you'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('Your body takes a maximum heart rate and refuses a wrong one', (
    t,
  ) async {
    final deps = await openMethod(t, withTraining());
    // The maximum's button comes first; the resting rate's second.
    await t.tap(find.text('Set it').first);
    await t.pumpAndSettle();
    final field = find.widgetWithText(
      TextField,
      'Maximum heart rate, bpm (optional)',
    );
    await t.enterText(field, '300');
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(find.textContaining('between 120 and 230'), findsOneWidget);
    expect(deps.settings.body.maxHr, isNull);
    await t.enterText(field, '188');
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(deps.settings.body.maxHr, 188);
    expect(find.text('Maximum 188 bpm'), findsOneWidget);
  });

  testWidgets(
    'your zones in bpm, from the maximum, then from the reserve once resting is set',
    (t) async {
      final deps = await openMethod(t, withTraining());
      deps.settings.body = const BodyInfo(maxHr: 190);
      await t.pumpAndSettle();
      expect(find.text('Your zones'.toUpperCase()), findsWidgets);
      expect(find.text('122–151 bpm'), findsOneWidget);
      expect(find.text('152–170 bpm'), findsOneWidget);
      expect(find.text('171+ bpm'), findsOneWidget);
      expect(
        find.text('Below 122 bpm is light activity and is not counted.'),
        findsOneWidget,
      );
      expect(find.text('Resting heart rate not set'), findsOneWidget);
      // Resting 50: reserve 140, so 106, 148 and 169.
      deps.settings.body = const BodyInfo(maxHr: 190, restingHr: 50);
      await t.pumpAndSettle();
      expect(find.text('Resting 50 bpm'), findsOneWidget);
      expect(find.text('106–147 bpm'), findsOneWidget);
      expect(find.text('148–168 bpm'), findsOneWidget);
      expect(find.text('169+ bpm'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('Your body takes a resting heart rate and refuses a wrong one', (
    t,
  ) async {
    final deps = await openMethod(t, withTraining());
    await t.tap(find.text('Set it').last);
    await t.pumpAndSettle();
    final max = find.widgetWithText(
      TextField,
      'Maximum heart rate, bpm (optional)',
    );
    final rest = find.widgetWithText(
      TextField,
      'Resting heart rate, bpm (optional)',
    );
    await t.enterText(rest, '20');
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(find.textContaining('between 30 and 110'), findsOneWidget);
    // Too close to the maximum: refused.
    await t.enterText(max, '130');
    await t.enterText(rest, '100');
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(find.textContaining('at least 40 bpm under'), findsOneWidget);
    expect(deps.settings.body.restingHr, isNull);
    await t.enterText(max, '');
    await t.enterText(rest, '52');
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(deps.settings.body.restingHr, 52);
    expect(find.text('Resting 52 bpm'), findsOneWidget);
  });

  testWidgets('a new account says it is still settling', (t) async {
    final b = FakeBackend();
    b.items['one'] = sampleSummary(
      startMs: DateTime(2026, 11, 7, 7).millisecondsSinceEpoch,
    );
    await pump(t, b);
    expect(find.text('Still settling'), findsOneWidget);
  });

  testWidgets('at double text size nothing spills over', (t) async {
    t.view.physicalSize = const Size(360, 3200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final deps = AppDeps(backend: withTraining());
    await t.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(360, 3200),
          textScaler: TextScaler.linear(2),
        ),
        child: MaterialApp(
          theme: buildTheme(WaypointColors.dark, Brightness.dark),
          home: Scaffold(
            body: ProgressView(deps: deps, now: () => now),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    // The whole card on screen (at double text it is tall), then open the page for real.
    await t.scrollUntilVisible(
      find.byType(TrainingLoadCard),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await t.ensureVisible(find.byType(TrainingLoadCard));
    await t.pumpAndSettle();
    await t.tap(find.byType(TrainingLoadCard));
    await t.pumpAndSettle();
    expect(find.byType(TrainingLoadPage), findsOneWidget);
    // Eight weeks of history and over 20 a day: the scale is on the page too.
    expect(find.byType(LoadScale), findsOneWidget);
    expect(t.takeException(), isNull);
    final page = find
        .descendant(
          of: find.byType(TrainingLoadPage),
          matching: find.byType(Scrollable),
        )
        .first;
    await t.scrollUntilVisible(
      find.text('Fitness and fatigue lines'),
      400,
      scrollable: page,
    );
    await t.tap(find.text('Fitness and fatigue lines'));
    await t.pumpAndSettle();
    // Every part of the page laid out at double text: the bars, the groups, the lines, the end.
    await t.scrollUntilVisible(
      find.textContaining('not medical advice'),
      400,
      scrollable: page,
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    await t.tap(find.text('How it is worked out'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  testWidgets('the week bars use the chosen accent, not the fixed green', (
    t,
  ) async {
    final b = withTraining();
    final colours = WaypointColors.of(WpAccent.all.last, Brightness.light);
    t.view.physicalSize = const Size(412, 2600);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(colours, Brightness.light),
        home: Scaffold(
          body: ProgressView(
            deps: AppDeps(backend: b),
            now: () => now,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final bars = t
        .widgetList<Container>(find.byType(Container))
        .map((c) => c.decoration)
        .whereType<BoxDecoration>()
        .where((d) => d.color == colours.primary)
        .toList();
    expect(bars, isNotEmpty);
    expect(colours.primary, isNot(colours.secondary));
  });
}
