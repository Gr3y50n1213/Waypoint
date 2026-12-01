import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/interval_live.dart';
import 'package:waypoint_app/interval_plan.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/record_screen.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

Widget host(Widget child) => MaterialApp(
  theme: buildTheme(WaypointColors.light, Brightness.light),
  home: Scaffold(body: child),
);

void setSize(WidgetTester t, Size s) {
  t.view.physicalSize = s;
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
}

Finder startButton() =>
    find.bySemanticsLabel(RegExp(r'^(Start|Allow location and start) '));

void main() {
  group('the plan', () {
    test('is stored and read back, and bad parts are ignored', () {
      const p = IntervalPlan(
        warmupS: 600,
        repeats: 8,
        work: IntervalStep.time(120),
        rest: IntervalStep.distance(200),
        cooldownS: 300,
      );
      expect(p.encode(), 'w600.r8.kt120.ed200.c300');
      expect(IntervalPlan.decode(p.encode()), p);
      expect(IntervalPlan.decode(null), isNull);
      expect(IntervalPlan.decode(''), isNull);
      // Nonsense keeps the defaults for what it spoils.
      final odd = IntervalPlan.decode('w-5.r999.kx3.e.c300')!;
      expect(odd.warmupS, 0);
      expect(odd.repeats, const IntervalPlan().repeats);
      expect(odd.work, const IntervalPlan().work);
      expect(odd.cooldownS, 300);
    });

    test('lists every step, with no recovery after the last repeat', () {
      const p = IntervalPlan(
        warmupS: 600,
        repeats: 3,
        work: IntervalStep.distance(400),
        rest: IntervalStep.time(90),
        cooldownS: 300,
      );
      final steps = p.steps();
      expect(steps.map((s) => s['name']), [
        'Warm-up',
        'Work 1 of 3',
        'Recovery',
        'Work 2 of 3',
        'Recovery',
        'Work 3 of 3',
        'Cool-down',
      ]);
      expect(steps[1]['kind'], 'distance');
      expect(steps[1]['target'], 400);
      expect(steps[1]['work'], true);
      expect(steps[2]['kind'], 'time');
      expect(steps[1]['say'], 'Interval 1 of 3. Work, 400 metres.');
      expect(steps[2]['say'], 'Recovery, 1 minute 30 seconds.');
      expect(steps.first['say'], 'Warm-up, 10 minutes.');
      // The JSON the recording service reads.
      expect(jsonDecode(p.stepsJson()), hasLength(7));
    });

    test('says what it is in a few words', () {
      expect(const IntervalPlan().summary, '6 × 400 m, 90 s recovery');
      expect(
        const IntervalPlan(
          warmupS: 600,
          work: IntervalStep.distance(1609),
          rest: IntervalStep.time(150),
        ).summary,
        '10 min warm-up, 6 × 1 mi, 2:30 recovery',
      );
      expect(
        const IntervalPlan(work: IntervalStep.time(60)).short,
        '6 × 1 min',
      );
    });

    test('goes with the sport options, kept while it is off', () {
      const o = SportOptions(
        intervalsOn: true,
        intervals: IntervalPlan(repeats: 4),
      );
      expect(o.encode(), 'a1;c0;s0;i1w0.r4.kd400.et90.c0');
      expect(SportOptions.decode(o.encode()), o);
      final off = o.copyWith(intervalsOn: false);
      expect(SportOptions.decode(off.encode()).intervals.repeats, 4);
      expect(SportOptions.decode(off.encode()).intervalsOn, isFalse);
      // Options from before intervals existed read as before.
      expect(
        SportOptions.decode('a1;c3;s1'),
        const SportOptions(countdownS: 3, cues: true),
      );
      expect(const SportOptions().encode(), 'a1;c0;s0');
    });
  });

  test('the recording service\'s report is read', () {
    final s = LiveStatus.fromJson({
      'state': 'moving',
      'distance_m': 1200,
      'elapsed_ms': 400000,
      'moving_ms': 390000,
      'points': 400,
      'laps': 3,
      'interval': {
        'index': 3,
        'count': 11,
        'name': 'Work 2 of 6',
        'kind': 'distance',
        'target': 400,
        'done': 150,
        'work': true,
        'finished': false,
        'next': 'Recovery 90 s',
      },
    });
    final iv = s.interval!;
    expect(iv.name, 'Work 2 of 6');
    expect(iv.byDistance, isTrue);
    expect(iv.left, 250);
    expect(iv.fraction, closeTo(0.375, 1e-9));
    expect(IntervalLine.leftText(iv), '250 m left');
    expect(
      LiveStatus.fromJson({
        'state': 'moving',
        'distance_m': 0,
        'elapsed_ms': 0,
        'moving_ms': 0,
        'points': 0,
        'laps': 0,
      }).interval,
      isNull,
    );
  });

  testWidgets('set up in the options, it is given to the recorder at start', (
    t,
  ) async {
    setSize(t, const Size(412, 1100));
    final b = FakeBackend();
    final deps = AppDeps(backend: b);
    await deps.init();
    await t.pumpWidget(
      host(
        RecordScreen(deps: deps, pollEvery: const Duration(milliseconds: 50)),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('Options').first);
    await t.pumpAndSettle();
    await t.scrollUntilVisible(
      find.text('Interval workout'),
      100,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('Off'), findsWidgets);
    await t.tap(find.text('Interval workout'));
    await t.pumpAndSettle();
    expect(find.text('Use this workout'), findsOneWidget);
    expect(find.text('6 × 400 m, 90 s recovery'), findsOneWidget);
    await t.tap(find.text('Use this workout'));
    await t.pumpAndSettle();
    expect(deps.settings.optionsFor(0).intervalsOn, isTrue);
    // Change the repeats.
    await t.tap(find.text('Repeats'));
    await t.pumpAndSettle();
    await t.tap(find.text('4').last);
    await t.pumpAndSettle();
    expect(deps.settings.optionsFor(0).intervals.repeats, 4);
    expect(b.prefs['opt.0'], contains(';i1w0.r4'));
    // Close both sheets and start.
    await t.tapAt(const Offset(200, 20));
    await t.pumpAndSettle();
    await t.tapAt(const Offset(200, 20));
    await t.pumpAndSettle();
    expect(find.textContaining('Intervals 4 × 400 m'), findsOneWidget);
    await t.tap(startButton());
    await t.pump(const Duration(seconds: 1));
    final steps = jsonDecode(b.startIntervals!) as List;
    expect(steps, hasLength(7), reason: '4 work, 3 recovery');
    expect((steps.first as Map)['name'], 'Work 1 of 4');
  });

  testWidgets('off, nothing is given to the recorder', (t) async {
    setSize(t, const Size(412, 1100));
    final b = FakeBackend();
    final deps = AppDeps(backend: b);
    await deps.init();
    await t.pumpWidget(
      host(
        RecordScreen(deps: deps, pollEvery: const Duration(milliseconds: 50)),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(startButton());
    await t.pump(const Duration(seconds: 1));
    expect(b.calls, contains('start:0'));
    expect(b.startIntervals, isNull);
  });

  testWidgets('the step shows on the live screen, and the end too', (t) async {
    setSize(t, const Size(412, 915));
    final b = FakeBackend();
    final deps = AppDeps(backend: b);
    await deps.init();
    b.live = LiveStatus(
      state: RunState.moving,
      distanceM: 1200,
      elapsedMs: 400000,
      movingMs: 390000,
      points: 400,
      laps: 3,
      interval: LiveInterval.fromJson({
        'index': 3,
        'count': 11,
        'name': 'Work 2 of 6',
        'kind': 'time',
        'target': 120,
        'done': 48,
        'work': true,
        'finished': false,
        'next': 'Recovery 90 s',
      }),
    );
    await t.pumpWidget(
      host(
        RecordScreen(deps: deps, pollEvery: const Duration(milliseconds: 50)),
      ),
    );
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Work 2 of 6'), findsOneWidget);
    expect(find.text('1:12 left'), findsOneWidget);
    expect(find.text('Next: Recovery 90 s'), findsOneWidget);
    expect(t.takeException(), isNull);

    b.live = LiveStatus(
      state: RunState.moving,
      distanceM: 5000,
      elapsedMs: 2400000,
      movingMs: 2300000,
      points: 2400,
      laps: 12,
      interval: LiveInterval.fromJson({
        'index': 11,
        'count': 11,
        'finished': true,
      }),
    );
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Workout done'), findsOneWidget);
    // Stop the poll before the test ends.
    b.live = null;
    await t.pump(const Duration(milliseconds: 300));
  });
}
