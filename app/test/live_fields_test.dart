import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/live_fields.dart';
import 'package:waypoint_app/live_fields_sheets.dart';
import 'package:waypoint_app/live_trail.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/record_live_pages.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

LiveStatus status({
  double distanceM = 1000,
  int movingMs = 360000,
  int laps = 0,
  int? hr = 150,
}) => LiveStatus(
  state: RunState.moving,
  distanceM: distanceM,
  elapsedMs: movingMs + 20000,
  movingMs: movingMs,
  points: 50,
  laps: laps,
  lastHr: hr,
);

void main() {
  group('the options remember which numbers to show', () {
    test('the standard four are not written out', () {
      expect(const SportOptions().encode(), 'a1;c0;s0');
      expect(const SportOptions().fields, defaultLiveFields);
    });

    test('a changed set round-trips', () {
      final o = const SportOptions().copyWith(fields: ['pace', 'hr', 'clock']);
      expect(o.encode(), 'a1;c0;s0;fpace,hr,clock');
      expect(SportOptions.decode(o.encode()), o);
      expect(SportOptions.decode(o.encode()).fields, ['pace', 'hr', 'clock']);
    });

    test('unknown, repeated or too few numbers fall back safely', () {
      expect(SportOptions.decode('a1;c0;s0;fpace,nonsense,pace,hr').fields, [
        'pace',
        'hr',
      ]);
      expect(
        SportOptions.decode('a1;c0;s0;fpace').fields,
        defaultLiveFields,
        reason: 'one number is too few: keep the standard four',
      );
      expect(
        SportOptions.decode(
          'a1;c0;s0;fpace,speed,hr,moving,clock,lapdist,laptime',
        ).fields,
        hasLength(6),
        reason: 'six at most',
      );
      // Older saved options, written before this existed, still read.
      expect(SportOptions.decode('a0;c5;s1').fields, defaultLiveFields);
    });
  });

  group('what each number reads', () {
    final trail = LiveTrail();
    String read(String key, LiveStatus s, {int? hr = 150}) => liveFieldReading(
      key,
      status: s,
      hr: hr,
      trail: trail,
      imperial: false,
      now: DateTime(2026, 11, 6, 7, 5),
    ).value;

    test('pace and speed over the last 100 metres need that much distance', () {
      final t = LiveTrail()..add(status(distanceM: 0, movingMs: 0));
      for (var m = 20; m <= 400; m += 20) {
        // 3 m/s for a while.
        t.add(
          status(distanceM: m.toDouble(), movingMs: (m / 3 * 1000).round()),
        );
      }
      final s = status(distanceM: 400, movingMs: 133333);
      final v = liveFieldReading(
        'pace',
        status: s,
        hr: null,
        trail: t,
        imperial: false,
        now: DateTime(2026),
      );
      expect(v.value, '5:33'); // 3 m/s is 5:33 a kilometre
      final early = status(distanceM: 50, movingMs: 17000);
      expect(
        liveFieldReading(
          'pace',
          status: early,
          hr: null,
          trail: LiveTrail(),
          imperial: false,
          now: DateTime(2026),
        ).value,
        '--',
      );
    });

    test('lap numbers count from the lap start', () {
      final s = status(distanceM: 2500, movingMs: 700000, laps: 1);
      // No lap marked in this trail, so the lap began at the start.
      expect(read('laptime', s), '11:40');
      expect(read('lapdist', s), '2.50');
      expect(read('hr', s), '150');
      expect(read('hr', s, hr: null), '--');
      expect(read('clock', s), '7:05');
      expect(read('moving', s), '11:40');
      expect(read('avgspeed', s), '12.9');
    });

    test('every field in the list has a name and a reading', () {
      final s = status();
      for (final f in liveFields) {
        expect(f.name, isNotEmpty);
        expect(read(f.key, s), isNotEmpty, reason: f.key);
      }
    });
  });

  group('the recording page and its sheets', () {
    Future<(AppDeps, int)> open(
      WidgetTester t, {
      List<String>? fields,
      List<int>? held,
    }) async {
      t.view.physicalSize = const Size(412, 1100);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      final deps = AppDeps(backend: FakeBackend());
      final sport = deps.settings.recentSports.first;
      if (fields != null) {
        deps.settings.setOptions(
          sport,
          deps.settings.optionsFor(sport).copyWith(fields: fields),
        );
      }
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (c) => LiveNumbersBound(
                deps: deps,
                status: status(),
                strap: HrStatus.none,
                imperial: false,
                trail: LiveTrail(),
                awake: false,
                onAwake: (_) {},
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      return (deps, sport);
    }

    testWidgets('shows the chosen numbers, an odd count too', (t) async {
      await open(t, fields: ['pace', 'hr', 'clock']);
      expect(find.text('Pace /km'), findsOneWidget);
      expect(find.text('Heart rate bpm'), findsOneWidget);
      expect(find.text('Time of day'), findsOneWidget);
      expect(find.text('Moving time'), findsNothing);
      expect(find.text('Hold a number to swap it'), findsOneWidget);
    });

    testWidgets('holding a number offers the others, and choosing swaps it', (
      t,
    ) async {
      final (deps, sport) = await open(t);
      await t.longPress(find.bySemanticsLabel(RegExp('^Heart rate bpm')));
      await t.pumpAndSettle();
      expect(find.text('Choose a number'), findsOneWidget);
      expect(
        find.text('Replaces number 3 on the recording screen.'),
        findsOneWidget,
      );
      // Total time is shown already; choosing it swaps the two.
      await t.tap(find.text('Total time').last);
      await t.pumpAndSettle();
      expect(deps.settings.optionsFor(sport).fields, [
        'avgpace',
        'lappace',
        'elapsed',
        'hr',
      ]);
      expect(find.text('Choose a number'), findsNothing);
    });

    testWidgets('a number can be removed down to two', (t) async {
      final (deps, sport) = await open(t, fields: ['avgpace', 'hr', 'clock']);
      await t.longPress(find.bySemanticsLabel(RegExp('^Time of day')));
      await t.pumpAndSettle();
      // Below the list of numbers, which is longer than the screen.
      await t.scrollUntilVisible(
        find.text('Remove this number'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Remove this number'));
      await t.pumpAndSettle();
      expect(deps.settings.optionsFor(sport).fields, ['avgpace', 'hr']);
      await t.longPress(find.bySemanticsLabel(RegExp('^Heart rate bpm')));
      await t.pumpAndSettle();
      expect(
        find.text('Remove this number'),
        findsNothing,
        reason: 'two is the fewest',
      );
    });

    testWidgets(
      'Data fields adds up to six and can go back to the standard four',
      (t) async {
        final (deps, sport) = await open(t);
        unawaited(
          showDataFields(
            t.element(find.byType(Scaffold)),
            deps.settings,
            sport,
          ),
        );
        await t.pumpAndSettle();
        expect(find.text('Data fields'), findsOneWidget);
        await t.tap(find.text('Add a number'));
        await t.pumpAndSettle();
        expect(
          find.text('Adds a number to the recording screen.'),
          findsOneWidget,
        );
        await t.tap(find.text('Speed now'));
        await t.pumpAndSettle();
        expect(deps.settings.optionsFor(sport).fields.last, 'speed');
        expect(deps.settings.optionsFor(sport).fields, hasLength(5));
        await t.tap(find.text('Add a number'));
        await t.pumpAndSettle();
        await t.tap(find.text('Time of day'));
        await t.pumpAndSettle();
        expect(deps.settings.optionsFor(sport).fields, hasLength(6));
        expect(find.text('Add a number'), findsNothing, reason: 'six at most');
        await t.tap(find.text('Use the standard four'));
        await t.pumpAndSettle();
        expect(deps.settings.optionsFor(sport).fields, defaultLiveFields);
      },
    );
  });

  test('Climb reads the climb from the recorder in metres or feet', () {
    const s = LiveStatus(
      state: RunState.moving,
      distanceM: 3000,
      elapsedMs: 900000,
      movingMs: 880000,
      points: 900,
      laps: 0,
      elevationGainM: 123.4,
    );
    ({String value, String label}) read(bool imperial) => liveFieldReading(
      'climb',
      status: s,
      hr: null,
      trail: LiveTrail(),
      imperial: imperial,
      now: DateTime(2026),
    );
    expect(read(false), (value: '123', label: 'Climb m'));
    expect(read(true), (value: '405', label: 'Climb ft'));
    expect(
      LiveStatus.fromJson({
        'state': 'moving',
        'distance_m': 0,
        'elapsed_ms': 0,
        'moving_ms': 0,
        'points': 0,
        'laps': 0,
        'elevation_gain_m': 12.5,
      }).elevationGainM,
      12.5,
    );
    expect(SportOptions.decode('a1;c0;s0;favgpace,climb').fields, [
      'avgpace',
      'climb',
    ]);
  });
}
