import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/live_trail.dart';
import 'package:waypoint_app/models.dart';

LiveStatus at(double m, int ms, {int laps = 0}) => LiveStatus(
  state: RunState.moving,
  distanceM: m,
  elapsedMs: ms,
  movingMs: ms,
  points: 1,
  laps: laps,
);

void main() {
  test('splits come out per whole unit at a steady pace', () {
    final t = LiveTrail();
    // 4 m/s for 2,600 m, an update each 40 m.
    for (var m = 40.0; m <= 2600; m += 40) {
      t.add(at(m, (m / 4 * 1000).round()));
    }
    final s = t.splits(1000);
    expect(s.length, 2);
    for (final ms in s) {
      expect((ms - 250000).abs(), lessThan(1500));
    }
  });

  test('a faster second kilometre shows as a shorter split', () {
    final t = LiveTrail();
    var ms = 0;
    for (var m = 20.0; m <= 2000; m += 20) {
      ms += m <= 1000 ? 5000 : 4000;
      t.add(at(m, ms));
    }
    final s = t.splits(1000);
    expect(s.length, 2);
    expect(s[0], greaterThan(s[1]));
  });

  test('no whole unit yet means no splits, and a zero unit gives none', () {
    final t = LiveTrail();
    t.add(at(500, 150000));
    expect(t.splits(1000), isEmpty);
    expect(t.splits(0), isEmpty);
  });

  test('Lap marks a lap with its own time and distance', () {
    final t = LiveTrail();
    t.add(at(1000, 300000));
    t.add(at(1200, 360000, laps: 1));
    t.add(at(2000, 560000, laps: 1));
    t.add(at(2400, 640000, laps: 2));
    expect(t.laps.length, 2);
    expect(t.laps[0].number, 1);
    expect(t.laps[0].movingMs, 360000);
    expect(t.laps[0].distanceM, 1200);
    expect(t.laps[1].number, 2);
    expect(t.laps[1].movingMs, 280000);
    expect(t.lapStartM, 2400);
  });

  test('reset forgets everything', () {
    final t = LiveTrail();
    t.add(at(1500, 400000, laps: 1));
    t.reset();
    expect(t.laps, isEmpty);
    expect(t.splits(1000), isEmpty);
    expect(t.lapStartM, 0);
  });
}
