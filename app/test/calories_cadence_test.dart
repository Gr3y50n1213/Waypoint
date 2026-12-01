import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/body_sheet.dart';
import 'package:waypoint_app/calories.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/format.dart';
import 'package:waypoint_app/live_fields.dart';
import 'package:waypoint_app/live_fields_sheets.dart';
import 'package:waypoint_app/live_trail.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

const maleRunner = BodyInfo(weightKg: 70, birthYear: 1991, sex: BodySex.male);
final when = DateTime(2026, 11, 6);

void main() {
  group('the calorie estimate', () {
    test('needs a weight, and says nothing without one', () {
      expect(
        estimateCalories(
          sport: 'run',
          distanceM: 10000,
          climbM: 0,
          movingS: 3000,
          body: const BodyInfo(),
          when: when,
        ),
        isNull,
      );
    });

    test('with heart rate it follows Keytel 2005', () {
      // 70 kg, 35 years, 150 bpm: (-55.0969 + 0.6309*150 + 0.1988*70 + 0.2017*35) / 4.184
      // = 14.46 kcal a minute; 50 minutes = 723 kcal.
      final e = estimateCalories(
        sport: 'run',
        distanceM: 10000,
        climbM: 0,
        movingS: 3000,
        avgHr: 150,
        body: maleRunner,
        when: when,
      )!;
      expect(e.basis, CalorieBasis.heartRate);
      expect(e.kcal, closeTo(723, 2));
      // A woman of the same weight and age at the same heart rate spends less.
      final f = estimateCalories(
        sport: 'run',
        distanceM: 10000,
        climbM: 0,
        movingS: 3000,
        avgHr: 150,
        body: const BodyInfo(
          weightKg: 70,
          birthYear: 1991,
          sex: BodySex.female,
        ),
        when: when,
      )!;
      expect(f.kcal, closeTo(483.1, 1));
      // Not given: the middle of the two.
      final n = estimateCalories(
        sport: 'run',
        distanceM: 10000,
        climbM: 0,
        movingS: 3000,
        avgHr: 150,
        body: const BodyInfo(weightKg: 70, birthYear: 1991),
        when: when,
      )!;
      expect(n.kcal, closeTo((e.kcal + f.kcal) / 2, 0.01));
    });

    test('a resting heart rate never counts less than resting', () {
      final e = estimateCalories(
        sport: 'yoga',
        distanceM: 0,
        climbM: 0,
        movingS: 3600,
        avgHr: 92,
        body: const BodyInfo(
          weightKg: 60,
          birthYear: 2000,
          sex: BodySex.female,
        ),
        when: when,
      )!;
      expect(
        e.kcal,
        greaterThanOrEqualTo(60),
        reason: '1 kcal per kg per hour',
      );
    });

    test('without heart rate, running uses the ACSM running equation', () {
      // 70 kg, 10 km flat in 50 min: (0.2*10000 + 3.5*50) ml/kg = 2175 ml/kg,
      // * 70 kg = 152 L of oxygen, * 5 kcal = 761 kcal.
      final flat = estimateCalories(
        sport: 'run',
        distanceM: 10000,
        climbM: 0,
        movingS: 3000,
        body: maleRunner,
        when: when,
      )!;
      expect(flat.basis, CalorieBasis.movement);
      expect(flat.kcal, closeTo(761.25, 0.01));
      // 100 m of climb adds 0.9 * 100 * 70 * 5 / 1000 = 31.5 kcal.
      final hilly = estimateCalories(
        sport: 'run',
        distanceM: 10000,
        climbM: 100,
        movingS: 3000,
        body: maleRunner,
        when: when,
      )!;
      expect(hilly.kcal - flat.kcal, closeTo(31.5, 0.01));
    });

    test('walking and hiking use the walking equation', () {
      // 5 km in an hour, 70 kg: (0.1*5000 + 3.5*60) * 70 * 5 / 1000 = 248.5 kcal.
      final walk = estimateCalories(
        sport: 'walk',
        distanceM: 5000,
        climbM: 0,
        movingS: 3600,
        body: maleRunner,
        when: when,
      )!;
      expect(walk.kcal, closeTo(248.5, 0.01));
    });

    test('riding goes by speed, and the climb is added', () {
      // 25 km in an hour is 15.5 mph, the Compendium's 14 to 16 mph band: 10 MET * 70 = 700 kcal
      // (metrics audit F11; the old bands gave 12 MET).
      final flat = estimateCalories(
        sport: 'ride',
        distanceM: 25000,
        climbM: 0,
        movingS: 3600,
        body: maleRunner,
        when: when,
      )!;
      expect(flat.kcal, closeTo(700, 0.01));
      // 31 km/h is 19.3 mph, the 16 to 20 mph band: 12 MET.
      final fast = estimateCalories(
        sport: 'ride',
        distanceM: 31000,
        climbM: 0,
        movingS: 3600,
        body: maleRunner,
        when: when,
      )!;
      expect(fast.kcal, closeTo(840, 0.01));
      final up = estimateCalories(
        sport: 'ride',
        distanceM: 25000,
        climbM: 500,
        movingS: 3600,
        body: maleRunner,
        when: when,
      )!;
      // (70 + 10) kg * 9.81 * 500 m / 0.24 / 4184 = 390.8 kcal more.
      expect(up.kcal - flat.kcal, closeTo(390.8, 0.5));
    });

    test('strength and yoga go by time', () {
      final s = estimateCalories(
        sport: 'strength',
        distanceM: 0,
        climbM: 0,
        movingS: 3600,
        body: maleRunner,
        when: when,
      )!;
      // Compendium 2024, 02054: 3.5 MET for an hour at 70 kg.
      expect(s.kcal, closeTo(245, 0.01));
      expect(s.basis, CalorieBasis.activity);
    });

    test(
      'heart rate is not used where the formula overstates (lifting, yoga)',
      () {
        final withStrap = estimateCalories(
          sport: 'strength',
          distanceM: 0,
          climbM: 0,
          movingS: 3600,
          avgHr: 150,
          body: maleRunner,
          when: when,
        )!;
        expect(withStrap.basis, CalorieBasis.activity);
        expect(withStrap.kcal, closeTo(245, 0.01));
        final yoga = estimateCalories(
          sport: 'yoga',
          distanceM: 0,
          climbM: 0,
          movingS: 3600,
          avgHr: 120,
          body: maleRunner,
          when: when,
        )!;
        expect(yoga.kcal, closeTo(2.3 * 70, 0.01));
      },
    );

    test('Other without heart rate has no estimate; with it, the heart-rate formula', () {
      expect(
        estimateCalories(
          sport: 'other',
          distanceM: 3000,
          climbM: 0,
          movingS: 3600,
          body: maleRunner,
          when: when,
        ),
        isNull,
      );
      expect(
        estimateCalories(
          sport: 'other',
          distanceM: 0,
          climbM: 0,
          movingS: 3600,
          avgHr: 130,
          body: maleRunner,
          when: when,
        )!.basis,
        CalorieBasis.heartRate,
      );
    });

    test(
      'new sports use their Compendium values, by speed where it gives bands',
      () {
        double kcal(String sport, double km, {String variant = ''}) =>
            estimateCalories(
              sport: sport,
              distanceM: km * 1000,
              climbM: 0,
              movingS: 3600,
              body: maleRunner,
              when: when,
              variant: variant,
            )!.kcal;
        // Tennis 15675: 6.8 MET; distance on a court is not used.
        expect(kcal('tennis', 0), closeTo(6.8 * 70, 0.01));
        // Inline skating at 18 km/h: 15592, 9.8 MET.
        expect(kcal('inline_skate', 18), closeTo(9.8 * 70, 0.01));
        // Wheelchair at 4 km/h: 90156, 3.8; indoors without distance: 2.9.
        expect(kcal('wheelchair', 4), closeTo(3.8 * 70, 0.01));
        expect(kcal('wheelchair', 0), closeTo(2.9 * 70, 0.01));
        // Golf with a cart: 15290, 3.5.
        expect(kcal('golf', 4, variant: 'cart'), closeTo(3.5 * 70, 0.01));
        // Pool swim at 2.5 km/h (about 42 m a minute): 18290, 8.0.
        expect(kcal('swim', 2.5), closeTo(8.0 * 70, 0.01));
      },
    );

    test('wheelchair and downhill skiing never take heart-rate calories', () {
      for (final sport in ['wheelchair', 'ski_alpine', 'climbing']) {
        final e = estimateCalories(
          sport: sport,
          distanceM: 5000,
          climbM: 0,
          movingS: 3600,
          avgHr: 140,
          body: maleRunner,
          when: when,
        )!;
        expect(e.basis, isNot(CalorieBasis.heartRate), reason: sport);
      }
    });

    test('cadence on foot is shown in steps, on a bike as stored', () {
      expect(cadenceShown('run', 85), 170);
      expect(cadenceUnit('walk'), 'spm');
      expect(cadenceShown('ride', 88), 88);
      expect(cadenceUnit('ride'), 'rpm');
    });
  });

  group('the live numbers', () {
    LiveStatus s({int? cadence = 86}) => LiveStatus(
      state: RunState.moving,
      distanceM: 5000,
      elapsedMs: 1560000,
      movingMs: 1500000,
      points: 1500,
      laps: 0,
      elevationGainM: 20,
      avgHr: 148,
      lastCadence: cadence,
      avgCadence: 85,
    );

    ({String value, String label}) read(
      String key,
      LiveStatus st, {
      BodyInfo body = maleRunner,
      String sport = 'run',
    }) => liveFieldReading(
      key,
      status: st,
      hr: 150,
      trail: LiveTrail(),
      imperial: false,
      now: when,
      body: body,
      sport: sport,
    );

    test('Calories uses the same estimate as the saved activity', () {
      final r = read('calories', s());
      final want = estimateCalories(
        sport: 'run',
        distanceM: 5000,
        climbM: 20,
        movingS: 1500,
        avgHr: 148,
        body: maleRunner,
        when: when,
      )!;
      expect(r, (value: want.kcal.round().toString(), label: 'Calories kcal'));
      expect(read('calories', s(), body: const BodyInfo()), (
        value: '--',
        label: 'Calories: add your weight',
      ));
    });

    test(
      'Cadence shows steps a minute, and a dash before the first reading',
      () {
        expect(read('cadence', s()), (value: '172', label: 'Cadence spm'));
        expect(read('cadence', s(cadence: null)).value, '--');
        expect(read('cadence', s(cadence: 0)).value, '0', reason: 'standing');
      },
    );

    test('the status from the recorder carries the averages', () {
      final st = LiveStatus.fromJson({
        'state': 'moving',
        'distance_m': 0,
        'elapsed_ms': 0,
        'moving_ms': 0,
        'points': 0,
        'laps': 0,
        'avg_hr': 151.5,
        'last_cadence': 84,
        'avg_cadence': 83.9,
      });
      expect(st.avgHr, 151.5);
      expect(st.lastCadence, 84);
      expect(st.avgCadence, 83.9);
    });
  });

  group('your body', () {
    test('is kept in settings and read back, and nonsense is dropped', () {
      final saved = <String, String>{};
      final st = Settings()..persist = (k, v) => saved[k] = v;
      st.body = maleRunner;
      expect(saved['body.weight'], '70.0');
      expect(saved['body.born'], '1991');
      expect(saved['body.sex'], 'male');
      final back = Settings()..restore(saved);
      expect(back.body.weightKg, 70);
      expect(back.body.birthYear, 1991);
      expect(back.body.sex, BodySex.male);
      final odd = Settings()
        ..restore({
          'body.weight': '5000',
          'body.born': '3000',
          'body.sex': 'x',
        });
      expect(odd.body.weightKg, isNull);
      expect(odd.body.birthYear, isNull);
      expect(odd.body.sex, isNull);
    });

    test('the summary line is short', () {
      expect(bodySummary(const BodyInfo(), false), 'Not set');
      expect(bodySummary(maleRunner, false), '70.0 kg, born 1991, male');
      expect(bodySummary(maleRunner, true), '154 lb, born 1991, male');
    });

    testWidgets('the sheet saves pounds as kilograms and checks the numbers', (
      t,
    ) async {
      t.view.physicalSize = const Size(412, 1200);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      final st = Settings()..imperial = true;
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (c) => Center(
                child: TextButton(
                  onPressed: () => showBodySheet(c, st),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(find.text('Weight (lb)'), findsOneWidget);
      await t.enterText(find.byType(TextField).first, '9999');
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(find.textContaining('between 45 and 660 lb'), findsOneWidget);
      expect(st.body.weightKg, isNull);
      await t.enterText(find.byType(TextField).first, '154');
      await t.enterText(
        find.widgetWithText(TextField, 'Year of birth (optional)'),
        '1991',
      );
      await t.tap(find.text('Female'));
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(st.body.weightKg, closeTo(69.85, 0.01));
      expect(st.body.birthYear, 1991);
      expect(st.body.sex, BodySex.female);
    });
  });

  group('choosing the numbers', () {
    Future<(AppDeps, FakeBackend)> open(WidgetTester t) async {
      t.view.physicalSize = const Size(412, 2400);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      final b = FakeBackend();
      final d = AppDeps(backend: b);
      await d.init();
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: const Scaffold(body: SizedBox.expand()),
        ),
      );
      unawaited(
        showFieldChooser(
          t.element(find.byType(Scaffold)),
          d.settings,
          0,
          4,
          askSteps: b.stepsRequestPermission,
        ),
      );
      await t.pumpAndSettle();
      return (d, b);
    }

    testWidgets('Cadence asks for the step counter first', (t) async {
      final (d, b) = await open(t);
      await t.scrollUntilVisible(
        find.text('Cadence'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await t.tap(find.text('Cadence'));
      await t.pumpAndSettle();
      expect(b.calls, contains('stepsRequestPermission'));
      expect(d.settings.optionsFor(0).fields.last, 'cadence');
    });

    testWidgets('Calories asks for your weight when it is not set', (t) async {
      final (d, _) = await open(t);
      await t.scrollUntilVisible(
        find.text('Calories'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await t.tap(find.text('Calories'));
      await t.pumpAndSettle();
      expect(find.text('Your body'), findsOneWidget);
      await t.enterText(find.byType(TextField).first, '64');
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(d.settings.body.weightKg, 64);
      expect(d.settings.optionsFor(0).fields.last, 'calories');
    });
  });
}
