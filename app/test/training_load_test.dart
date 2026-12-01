import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/calories.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/training_load.dart';

import 'support/fake_backend.dart';

/// [minutes] at [bpm], as the core's heart-rate profile (5 bpm bands from 60).
List<double> profile(int bpm, double minutes) {
  final out = List<double>.filled(32, 0);
  out[((bpm - 60) / 5).floor()] = minutes * 60;
  return out;
}

/// A workout; its distance follows its time (3 m/s) unless [metresPerSecond] says otherwise, so
/// the pace adjustment stays out of the way unless a test wants it.
ActivitySummary run({
  int bpm = 150,
  double hrMinutes = 60,
  double movingMin = 60,
  String sport = 'run',
  int? maxHr,
  int? peakHr,
  DateTime? at,
  bool manual = false,
  int? effort,
  double metresPerSecond = 3,
}) {
  final s = sampleSummary(
    sport: sport,
    hrSeconds: hrMinutes > 0 ? profile(bpm, hrMinutes) : const [],
    movingS: movingMin * 60,
    elapsedS: movingMin * 60 + 60,
    distanceM: movingMin * 60 * metresPerSecond,
    maxHr: maxHr,
    peakHr: peakHr,
    withHr: hrMinutes > 0,
    startMs: (at ?? DateTime(2026, 11, 2, 7)).millisecondsSinceEpoch,
    manual: manual,
  );
  return effort == null ? s : s.copyWith(effort: effort);
}

/// Maximum 190, resting not known: easy from 122, moderate from 152, hard from 171.
const max190 = HeartZones(maxHr: 190, source: MaxHrSource.yours);

void main() {
  group('your three zones', () {
    test('from the maximum alone: 64, 80 and 90 percent of it', () {
      expect(max190.easyFrom, 122);
      expect(max190.moderateFrom, 152);
      expect(max190.hardFrom, 171);
      expect(max190.zoneOf(121), 0);
      expect(max190.zoneOf(122), 1);
      expect(max190.zoneOf(151.9), 1);
      expect(max190.zoneOf(152), 2);
      expect(max190.zoneOf(171), 3);
      expect(max190.usesReserve, isFalse);
    });

    test(
      'with a resting rate: 40, 70 and 85 percent of the reserve (Karvonen)',
      () {
        // Reserve 190 - 50 = 140: 50 + 56, 50 + 98, 50 + 119.
        const z = HeartZones(
          maxHr: 190,
          restingHr: 50,
          source: MaxHrSource.yours,
        );
        expect((z.easyFrom, z.moderateFrom, z.hardFrom), (106, 148, 169));
        expect(z.usesReserve, isTrue);
      },
    );

    test('a resting rate that leaves under 40 bpm of reserve is ignored as a mistake', () {
      final now = DateTime(2026, 11, 8);
      final bad = HeartZones.of(
        const BodyInfo(maxHr: 150, restingHr: 120),
        const [],
        now,
      );
      expect(bad.usesReserve, isFalse);
      final good = HeartZones.of(
        const BodyInfo(maxHr: 190, restingHr: 55),
        const [],
        now,
      );
      expect(good.restingHr, 55);
    });

    test('a profile splits into light, easy, moderate and hard by each band\'s middle', () {
      final p = List<double>.filled(32, 0)
        ..[(100 - 60) ~/ 5] = 60
        ..[(130 - 60) ~/ 5] = 120
        ..[(155 - 60) ~/ 5] = 180
        ..[(175 - 60) ~/ 5] = 240;
      expect(max190.secondsByZone(p), [60, 120, 180, 240]);
    });
  });

  group('one workout', () {
    test(
      'minutes in each zone count 1, 2 and 3 (Lucia); light counts nothing',
      () {
        // 150 to 155 bpm: middle 152.5, moderate for a maximum of 190.
        final l = activityLoad(run(), max190)!;
        expect(l.basis, LoadBasis.heartRate);
        expect(l.value, closeTo(120, 0.001));
        expect(activityLoad(run(bpm: 130), max190)!.value, closeTo(60, 0.001));
        expect(activityLoad(run(bpm: 175), max190)!.value, closeTo(180, 0.001));
        // A walk at 100 bpm is light: no load, and no guess put in its place.
        final light = activityLoad(run(bpm: 100, sport: 'walk'), max190)!;
        expect((light.basis, light.value), (LoadBasis.heartRate, 0.0));
        // The same hour for someone whose maximum is 210 is easier: easy, not moderate.
        const max210 = HeartZones(maxHr: 210, source: MaxHrSource.yours);
        expect(activityLoad(run(), max210)!.value, closeTo(60, 0.001));
      },
    );

    test('a strap that dropped out: the rest of the time counts like what was recorded', () {
      final l = activityLoad(run(hrMinutes: 40), max190)!;
      expect(l.basis, LoadBasis.heartRate);
      expect(l.value, closeTo(40 * 2 * 1.5, 0.001));
    });

    test(
      'no heart rate but a rating: minutes times 0.3 a point (session RPE)',
      () {
        final l = activityLoad(run(hrMinutes: 0, effort: 5), max190)!;
        expect(l.basis, LoadBasis.effort);
        expect(l.value, closeTo(60 * 1.5, 0.001));
        expect(effortWeight(10), closeTo(3, 1e-9)); // maximal weighs like hard
        expect(effortWeight(3), closeTo(0.9, 1e-9));
        // Heart rate, when there is enough, comes first.
        expect(
          activityLoad(run(effort: 9), max190)!.basis,
          LoadBasis.heartRate,
        );
      },
    );

    test('nothing measured or rated: a low estimate from time and sport', () {
      final few = activityLoad(run(hrMinutes: 20), max190)!;
      expect(few.basis, LoadBasis.estimate);
      expect(few.value, closeTo(60, 0.001)); // a run counts as easy
      expect(
        activityLoad(run(hrMinutes: 0, sport: 'walk'), max190)!.value,
        closeTo(30, 0.001),
      );
      expect(
        activityLoad(run(hrMinutes: 0, sport: 'yoga'), max190)!.value,
        closeTo(18, 0.001),
      );
      // Typed in by hand: its whole time.
      final hand = activityLoad(run(hrMinutes: 0, manual: true), max190)!;
      expect(hand.value, closeTo(61, 0.001));
    });

    test('faster than your usual raises an estimate, slower lowers it, both within limits', () {
      double at(double ratio) =>
          activityLoad(run(hrMinutes: 0), max190, paceRatio: ratio)!.value;
      expect(at(1.2), closeTo(72, 0.001));
      // The label says whether pace was used.
      expect(activityLoad(run(hrMinutes: 0), max190)!.paced, isFalse);
      expect(
        activityLoad(run(hrMinutes: 0), max190, paceRatio: 1.2)!.paced,
        isTrue,
      );
      expect(at(3), closeTo(90, 0.001)); // at most 1.5 times
      expect(at(0.5), closeTo(45, 0.001)); // at least 0.75 times
      // Pace never changes a load from heart rate.
      expect(
        activityLoad(run(), max190, paceRatio: 1.5)!.value,
        closeTo(120, 0.001),
      );
    });

    test(
      'your usual speed: the median of the last 180 days, once there are five',
      () {
        final now = DateTime(2026, 11, 8);
        final four = [
          for (var d = 1; d <= 4; d++) run(at: DateTime(2026, 11, d, 7)),
        ];
        expect(usualSpeeds(four, now), isEmpty);
        final five = [
          ...four,
          run(at: DateTime(2026, 11, 5, 7), metresPerSecond: 9),
        ];
        expect(usualSpeeds(five, now)['run'], closeTo(3, 0.001));
        final old = [
          for (var d = 1; d <= 5; d++) run(at: DateTime(2026, 3, d, 7)),
        ];
        expect(usualSpeeds(old, now), isEmpty);
      },
    );

    test('words for each rating', () {
      expect(effortWords(1), 'Very easy');
      expect(effortWords(3), 'Moderate');
      expect(effortWords(6), 'Hard');
      expect(effortWords(10), 'Maximal');
    });
  });

  group('the maximum heart rate used', () {
    final now = DateTime(2026, 11, 8);

    test('yours, when you set it', () {
      final m = maxHeartRate(const BodyInfo(maxHr: 201), [
        run(maxHr: 185),
      ], now);
      expect((m.bpm, m.source), (201, MaxHrSource.yours));
    });

    test('the higher of your age estimate and what you recorded this year', () {
      // Born 1990: 36, so 208 - 25.2 = 183.
      const body = BodyInfo(birthYear: 1990);
      final low = maxHeartRate(body, [run(maxHr: 170)], now);
      expect((low.bpm, low.source), (183, MaxHrSource.age));
      final high = maxHeartRate(body, [run(maxHr: 191)], now);
      expect((high.bpm, high.source), (191, MaxHrSource.recorded));
    });

    test(
      'old, odd or typed-in peaks do not count; nothing to go on gives 190',
      () {
        final old = run(maxHr: 199, at: DateTime(2025, 6, 1));
        final odd = run(maxHr: 240);
        final m = maxHeartRate(const BodyInfo(), [old, odd], now);
        expect((m.bpm, m.source), (190, MaxHrSource.standard));
      },
    );

    test('one glitch reading does not raise it (metrics audit F09)', () {
      // A strap read 225 once; the most held for 30 s was 172. Born 1990: 183 from age.
      const body = BodyInfo(birthYear: 1990);
      final m = maxHeartRate(body, [run(maxHr: 225, peakHr: 172)], now);
      expect((m.bpm, m.source), (183, MaxHrSource.age));
    });
  });

  group('fitness, recent and the change', () {
    List<LogItem> daily(DateTime from, int days, {int skipLast = 0}) => [
      for (var d = 0; d < days - skipLast; d++)
        LogItem(
          'a$d',
          run(
            at: DateTime(from.year, from.month, from.day + d, 7),
            hrMinutes: 0,
            movingMin: 100, // 100 a day (estimate, run)
          ),
        ),
    ];

    test('the change reads as recent against usual (plus is more), with five plain words', () {
      expect(LoadState.of(-25), LoadState.rested);
      expect(LoadState.of(-20), LoadState.fresh);
      expect(LoadState.of(-6), LoadState.fresh);
      expect(LoadState.of(-5), LoadState.steady);
      expect(LoadState.of(10), LoadState.steady);
      expect(LoadState.of(11), LoadState.building);
      expect(LoadState.of(30), LoadState.building);
      expect(LoadState.of(31), LoadState.bigJump);
      // The scale runs from less to more, light outside it.
      expect(LoadState.scale, [
        LoadState.rested,
        LoadState.fresh,
        LoadState.steady,
        LoadState.building,
        LoadState.bigJump,
      ]);
      // Past the base, against fitness: 40 usual, 50 lately is 25 % more.
      expect(
        LoadDay(DateTime(2026), 0, 40, 50).changePercent,
        closeTo(25, 1e-9),
      );
      // The research's ratio: +30 % is 1.3 times what you are used to.
      expect(
        LoadDay(DateTime(2026), 0, 100, 130).changePercent,
        closeTo(30, 1e-9),
      );
      // No word talks about how you feel.
      for (final w in LoadState.values) {
        expect(w.word.toLowerCase(), isNot(contains('tired')));
      }
    });

    test('small amounts are measured against a base of 20 a day, and read as light', () {
      // The S20 FE: fitness 6, recent 15. Against 6 that is +150 % (a big jump) for a quarter
      // of an hour a day; against the base of 20 it is 25 % less, and both are light.
      final d = LoadDay(DateTime(2026), 0, 6, 15);
      expect(d.usedTo, LoadDay.baseLoad);
      expect(d.changePercent, closeTo(-25, 1e-9));
      expect(d.light, isTrue);
      expect(LoadState.forDay(d), LoadState.light);
      // A real jump from a small base is still a jump: 10 used to, 40 lately.
      final jump = LoadDay(DateTime(2026), 0, 10, 40);
      expect(jump.light, isFalse);
      expect(LoadState.forDay(jump), LoadState.bigJump);
      // Past the base nothing changes.
      expect(
        LoadDay(DateTime(2026), 0, 50, 56).changePercent,
        closeTo(12, 1e-9),
      );
    });

    test('a month of steady training reads as steady, not as a jump (starts from your typical day)', () {
      final now = DateTime(2026, 11, 8, 20);
      // Thirty days in a row at 40 a day (40 easy minutes), as a Health Connect import gives.
      final t = TrainingLoad.of(
        [
          for (var d = 0; d < 30; d++)
            LogItem(
              'm$d',
              run(
                at: DateTime(2026, 10, 10 + d, 7),
                hrMinutes: 0,
                movingMin: 40,
              ),
            ),
        ],
        now,
        const BodyInfo(),
      );
      expect(t.learning, isFalse);
      expect(t.today.fitness, closeTo(40, 1));
      expect(t.today.fatigue, closeTo(40, 1));
      expect(LoadState.forDay(t.today), LoadState.steady);
    });

    test('steady training: fitness climbs towards the daily load, fatigue gets there first', () {
      final now = DateTime(2026, 11, 8, 20);
      final t = TrainingLoad.of(
        daily(DateTime(2026, 6, 1), 161),
        now,
        const BodyInfo(),
      );
      expect(t.today.load, closeTo(100, 0.01));
      expect(t.today.fatigue, closeTo(100, 1));
      expect(t.today.fitness, closeTo(100, 1));
      expect(LoadState.forDay(t.today), LoadState.steady);
      expect(t.days.length, 90);
      expect(t.learning, isFalse);
    });

    test('a rest week: recent falls faster than fitness, so the change turns to less than usual', () {
      final now = DateTime(2026, 11, 8, 20);
      final t = TrainingLoad.of(
        daily(DateTime(2026, 6, 1), 161, skipLast: 7),
        now,
        const BodyInfo(),
      );
      expect(t.today.load, 0);
      expect(t.today.fitness, greaterThan(t.today.fatigue));
      expect(t.today.changePercent, lessThan(-5));
      expect(
        LoadState.forDay(t.today),
        anyOf(LoadState.fresh, LoadState.rested),
      );
    });

    test('a hard week after a quiet spell reads as a big jump', () {
      final now = DateTime(2026, 11, 8, 20);
      final quiet = daily(DateTime(2026, 7, 1), 100);
      final hard = [
        for (var d = 0; d < 7; d++)
          LogItem(
            'h$d',
            run(at: DateTime(2026, 11, 2 + d, 7), hrMinutes: 0, movingMin: 360),
          ),
      ];
      final t = TrainingLoad.of([...quiet, ...hard], now, const BodyInfo());
      expect(t.today.changePercent, greaterThan(30));
      expect(t.changeShown, greaterThan(30));
      expect(LoadState.forDay(t.today), LoadState.bigJump);
    });

    test(
      'a few days in, it says it is still learning; with nothing, all zero',
      () {
        final now = DateTime(2026, 11, 8, 20);
        final t = TrainingLoad.of(
          daily(DateTime(2026, 11, 4), 5),
          now,
          const BodyInfo(),
        );
        expect(t.learning, isTrue);
        expect(t.historyDays, 5);
        final none = TrainingLoad.of(const [], now, const BodyInfo());
        expect(none.today.fitness, 0);
        expect(none.changeShown, isNull);
        expect(none.learning, isTrue);
        expect(none.settlingHint, contains('four weeks'));
        expect(none.days.length, 90);
      },
    );

    test('each workout keeps its own load, by id; zones follow your body details', () {
      final now = DateTime(2026, 11, 8, 20);
      final items = [LogItem('x', run(at: DateTime(2026, 11, 7, 7)))];
      final t = TrainingLoad.of(items, now, const BodyInfo(maxHr: 190));
      expect(t.loads['x']!.value, closeTo(120, 0.01));
      expect(t.days.last.load, 0);
      expect(t.days[t.days.length - 2].load, closeTo(120, 0.01));
      expect(t.zones.maxHr, 190);
      // Resting 60: moderate from 151, hard from 171; 152.5 bpm stays moderate.
      final rested = TrainingLoad.of(
        items,
        now,
        const BodyInfo(maxHr: 190, restingHr: 60),
      );
      expect(rested.zones.usesReserve, isTrue);
      expect(rested.loads['x']!.value, closeTo(120, 0.01));
    });
  });

  test(
    'how much rests on heart rate: workouts in six weeks, and how many had it',
    () {
      final now = DateTime(2026, 11, 8, 20);
      final items = [
        LogItem('hr1', run(at: DateTime(2026, 11, 7, 7))),
        LogItem('hr2', run(at: DateTime(2026, 11, 5, 7))),
        LogItem('e1', run(at: DateTime(2026, 11, 4, 7), hrMinutes: 0)),
        // Older than six weeks: not counted.
        LogItem('old', run(at: DateTime(2026, 9, 1, 7), hrMinutes: 0)),
      ];
      final t = TrainingLoad.of(items, now, const BodyInfo(maxHr: 190));
      expect(t.recentWorkouts, 3);
      expect(t.recentWithHr, 2);
      expect(t.mostlyEstimated, isFalse);
      final est = TrainingLoad.of(
        [
          for (var d = 1; d <= 5; d++)
            LogItem('e$d', run(at: DateTime(2026, 11, d, 7), hrMinutes: 0)),
        ],
        now,
        const BodyInfo(),
      );
      expect(est.mostlyEstimated, isTrue);
      expect(
        TrainingLoad.of(const [], now, const BodyInfo()).mostlyEstimated,
        isFalse,
      );
    },
  );
}
