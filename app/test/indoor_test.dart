import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/edit_page.dart';
import 'package:waypoint_app/live_fields.dart';
import 'package:waypoint_app/live_trail.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/record_cards.dart';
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

const treadmill = LiveStatus(
  state: RunState.moving,
  distanceM: 3000,
  elapsedMs: 1000000,
  movingMs: 1000000,
  points: 1000,
  laps: 0,
  lastHr: 150,
  speedMs: 3.0,
  inclinePct: 2.0,
  lastPower: 240,
  avgPower: 231.4,
  distanceFrom: 'treadmill',
  indoor: true,
);

Future<void> pumpRecord(WidgetTester t, FakeBackend b, AppDeps deps) async {
  await t.pumpWidget(
    host(
      RecordScreen(deps: deps, pollEvery: const Duration(milliseconds: 100)),
    ),
  );
  await t.pumpAndSettle();
}

Finder startButton() =>
    find.bySemanticsLabel(RegExp(r'^(Start|Allow location and start) '));

void main() {
  group('indoors, in the options and the live numbers', () {
    test('Indoors is remembered per sport and survives storing', () {
      const o = SportOptions(indoor: true, autoPause: false);
      final back = SportOptions.decode(o.encode());
      expect(back.indoor, isTrue);
      expect(back, o);
      expect(
        SportOptions.decode(const SportOptions().encode()).indoor,
        isFalse,
      );
      // Older stored options (no indoor part) read as outdoors.
      expect(SportOptions.decode('a1;c3;s0').indoor, isFalse);
    });

    test('the live status carries what the sensors say', () {
      final s = LiveStatus.fromJson({
        'state': 'moving',
        'distance_m': 1200.0,
        'elapsed_ms': 400000,
        'moving_ms': 400000,
        'points': 400,
        'laps': 0,
        'speed_ms': 3.2,
        'incline_pct': 1.5,
        'last_power': 250,
        'avg_power': 244.6,
        'distance_from': 'footpod',
        'indoor': true,
      });
      expect(s.indoor, isTrue);
      expect(s.speedMs, 3.2);
      expect(s.inclinePct, 1.5);
      expect(s.lastPower, 250);
      expect(s.distanceFrom, 'footpod');
      // An older status (outdoors) still reads.
      final old = LiveStatus.fromJson({
        'state': 'moving',
        'distance_m': 0,
        'elapsed_ms': 0,
        'moving_ms': 0,
        'points': 0,
        'laps': 0,
      });
      expect(old.indoor, isFalse);
      expect(old.lastPower, isNull);
    });

    String read(String key, LiveStatus s) => liveFieldReading(
      key,
      status: s,
      hr: 150,
      trail: LiveTrail(),
      imperial: false,
      now: DateTime(2026, 11, 7, 7),
    ).value;

    test('power, average power and incline as the tiles show them', () {
      expect(read('power', treadmill), '240');
      expect(read('avgpower', treadmill), '231');
      expect(read('incline', treadmill), '2.0');
      const outside = LiveStatus(
        state: RunState.moving,
        distanceM: 0,
        elapsedMs: 0,
        movingMs: 0,
        points: 0,
        laps: 0,
      );
      expect(read('power', outside), '--');
      expect(read('incline', outside), '--');
    });

    test('indoors, pace and speed now are the belt\'s, not a guess', () {
      // 3 m/s is 5:33 a kilometre and 10.8 km/h.
      expect(read('pace', treadmill), '5:33');
      expect(read('speed', treadmill), '10.8');
      const stopped = LiveStatus(
        state: RunState.autoPaused,
        distanceM: 3000,
        elapsedMs: 1000000,
        movingMs: 1000000,
        points: 1000,
        laps: 0,
        speedMs: 0,
        indoor: true,
      );
      expect(read('pace', stopped), '--');
    });

    test('every new field can be chosen and is kept', () {
      for (final k in ['power', 'avgpower', 'incline']) {
        expect(liveFieldByKey(k), isNotNull, reason: k);
      }
      final o = SportOptions.decode(
        const SportOptions(fields: ['power', 'incline', 'hr']).encode(),
      );
      expect(o.fields, ['power', 'incline', 'hr']);
    });
  });

  group('Record indoors', () {
    testWidgets('choosing Indoors: no GPS needed, and it starts indoors', (
      t,
    ) async {
      setSize(t, const Size(412, 1400));
      // Location is off: outdoors could not start, indoors can.
      final b = FakeBackend(permission: false)..stepsAllowed = true;
      final deps = AppDeps(backend: b);
      await pumpRecord(t, b, deps);
      expect(find.text('Outdoors'), findsOneWidget);
      await t.tap(find.text('Indoors'));
      await t.pumpAndSettle();
      expect(find.text('Off indoors'), findsOneWidget);
      expect(
        find.textContaining('smart treadmill or a footpod'),
        findsOneWidget,
      );
      expect(deps.settings.optionsFor(0).indoor, isTrue);
      await t.tap(startButton());
      await t.pumpAndSettle(const Duration(seconds: 1));
      expect(b.calls, isNot(contains('requestPermissions')));
      expect(b.calls, contains('start:0'));
      expect(b.startIndoor, isTrue);
    });

    testWidgets(
      'the ready tiles in a row stay the same height when one wraps',
      (t) async {
        // Found on a phone (2026-11-15): the GPS tile wrapped to two lines and stood taller than
        // the Sensor tile beside it.
        setSize(t, const Size(360, 1400));
        t.platformDispatcher.textScaleFactorTestValue = 1.6;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        final b = FakeBackend(permission: false)..stepsAllowed = true;
        final deps = AppDeps(backend: b);
        deps.settings.setOptions(
          0,
          deps.settings.optionsFor(0).copyWith(indoor: true),
        );
        await pumpRecord(t, b, deps);
        await t.pumpAndSettle();
        final tiles = find.byType(ReadyTile);
        expect(tiles, findsNWidgets(4));
        final h = [for (var i = 0; i < 4; i++) t.getSize(tiles.at(i)).height];
        expect(h[0], h[1], reason: 'GPS and Sensor');
        expect(h[2], h[3], reason: 'Map and Battery');
      },
    );

    testWidgets(
      'an indoor start asks for notifications alone, and starts either way',
      (t) async {
        setSize(t, const Size(412, 1400));
        final b = FakeBackend(permission: false)
          ..stepsAllowed = true
          ..notifications = false;
        final deps = AppDeps(backend: b);
        deps.settings.setOptions(0, const SportOptions(indoor: true));
        await pumpRecord(t, b, deps);
        await t.tap(startButton());
        await t.pumpAndSettle(const Duration(seconds: 1));
        expect(b.calls, contains('requestNotifications'));
        expect(b.calls, isNot(contains('requestPermissions')));
        expect(b.calls, contains('start:0'));
      },
    );

    testWidgets(
      'indoors without Physical activity access: says so, does not start',
      (t) async {
        setSize(t, const Size(412, 1400));
        final b = FakeBackend()
          ..stepsAllowed = false
          ..stepsAllowedAfterRequest = false;
        final deps = AppDeps(backend: b);
        deps.settings.setOptions(0, const SportOptions(indoor: true));
        await pumpRecord(t, b, deps);
        await t.tap(startButton());
        await t.pumpAndSettle();
        expect(b.calls, contains('indoorRequestPermission'));
        expect(b.calls.any((c) => c.startsWith('start')), isFalse);
        expect(
          find.textContaining('needs Physical activity access'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'indoors on a tablet without a step counter: access given, it starts',
      (t) async {
        setSize(t, const Size(412, 1400));
        final b = FakeBackend()
          ..stepCounter = false
          ..stepsAllowed = true;
        final deps = AppDeps(backend: b);
        deps.settings.setOptions(
          0,
          const SportOptions(indoor: true, countdownS: 0),
        );
        await pumpRecord(t, b, deps);
        await t.tap(startButton());
        await t.pumpAndSettle();
        expect(b.calls.any((c) => c.startsWith('start')), isTrue);
        expect(
          find.textContaining('needs Physical activity access'),
          findsNothing,
        );
      },
    );

    testWidgets('a ride indoors talks about trainers', (t) async {
      setSize(t, const Size(412, 1400));
      final b = FakeBackend();
      final deps = AppDeps(backend: b);
      deps.settings.useSport(1);
      deps.settings.setOptions(1, const SportOptions(indoor: true));
      await pumpRecord(t, b, deps);
      expect(find.textContaining('smart trainer'), findsOneWidget);
      expect(find.textContaining('Indoors · Auto-pause on'), findsOneWidget);
    });

    testWidgets('recording indoors: numbers and laps, no map', (t) async {
      setSize(t, const Size(412, 915));
      final b = FakeBackend()..live = treadmill;
      await pumpRecord(t, b, AppDeps(backend: b));
      expect(find.text('Map'), findsNothing);
      expect(find.text('Laps'), findsOneWidget);
      await t.tap(find.text('Laps'));
      await t.pumpAndSettle();
      expect(find.text('Data'), findsOneWidget);
      await t.tap(find.text('Data'));
      await t.pumpAndSettle();
      expect(find.text('Keep the screen on'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('on a tablet, the laps take the map\'s place indoors', (
      t,
    ) async {
      setSize(t, const Size(1280, 800));
      final b = FakeBackend()..live = treadmill;
      await pumpRecord(t, b, AppDeps(backend: b));
      expect(find.bySemanticsLabel('Following you'), findsNothing);
      expect(find.text('Lap 1'), findsWidgets);
      expect(t.takeException(), isNull);
    });
  });

  group('setting the distance the treadmill showed', () {
    Future<FakeBackend> pumpEdit(WidgetTester t, {required bool indoor}) async {
      setSize(t, const Size(412, 2400));
      final b = FakeBackend();
      b.items['a1'] = sampleSummary(indoor: indoor, distanceM: 5000);
      await t.pumpWidget(
        host(
          EditActivityPage(
            deps: AppDeps(backend: b),
            id: 'a1',
          ),
        ),
      );
      await t.pumpAndSettle();
      if (indoor) {
        await t.tap(find.text('Correct the distance'));
        await t.pumpAndSettle();
      }
      return b;
    }

    testWidgets('an indoor activity offers it and scales to what was typed', (
      t,
    ) async {
      final b = await pumpEdit(t, indoor: true)
        ..strideLearned = true;
      expect(find.textContaining('Waypoint recorded 5.00 km'), findsOneWidget);
      await t.enterText(find.byType(TextField), '5,2');
      await t.tap(find.text('Set distance'));
      await t.pumpAndSettle();
      expect(b.calls, contains('setIndoorDistance:a1:5200'));
      expect(b.calls, contains('learnStride:1767254400000'));
      expect(find.textContaining('learned your step length'), findsOneWidget);
    });

    testWidgets('nothing typed: asks, changes nothing', (t) async {
      final b = await pumpEdit(t, indoor: true);
      await t.tap(find.text('Set distance'));
      await t.pumpAndSettle();
      expect(b.calls.any((c) => c.startsWith('setIndoorDistance')), isFalse);
      expect(find.textContaining('Type the distance'), findsOneWidget);
      // Still on the tool, to try again.
      expect(find.text('Set distance'), findsOneWidget);
    });

    testWidgets('an outdoor activity does not offer it', (t) async {
      await pumpEdit(t, indoor: false);
      expect(find.text('Correct the distance'), findsNothing);
    });
  });
}
