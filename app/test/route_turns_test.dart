import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/route_turns.dart';

// Made-up routes near 0°, 0° (open sea): x metres east, y metres north.
const _m = 111195.0;
(double, double) at(double x, double y) => (y / _m, x / _m);

void main() {
  // North 300 m, right (east) 300 m, then left (north) 200 m.
  final zigzag = [at(0, 0), at(0, 300), at(300, 300), at(300, 500)];

  test('finds each turn, which way it goes and where', () {
    final g = RouteGuide(zigzag);
    expect(g.lengthM, closeTo(800, 1));
    expect(g.turns.length, 2);
    expect(g.turns[0].kind, TurnKind.right);
    expect(g.turns[0].atM, closeTo(300, 15));
    expect(g.turns[1].kind, TurnKind.left);
    expect(g.turns[1].atM, closeTo(600, 15));
  });

  test('a gentle wobble is not a turn', () {
    final g = RouteGuide([
      at(0, 0),
      at(5, 100),
      at(-5, 200),
      at(5, 300),
      at(0, 400),
    ]);
    expect(g.turns, isEmpty);
  });

  test('calls a turn once early and once at it, in plain words', () {
    final g = RouteGuide(zigzag);
    final said = <String>[];
    for (var y = 0.0; y <= 300; y += 5) {
      final s = g.update(
        at(0, y).$1,
        at(0, y).$2,
        earlyM: 150,
        nowM: 20,
        imperial: false,
      );
      if (s != null) said.add(s);
    }
    expect(said, ['Right in 150 metres.', 'Turn right now.']);
  });

  test('nothing is said while off the route', () {
    final g = RouteGuide(zigzag);
    expect(
      g.update(
        at(200, 200).$1,
        at(200, 200).$2,
        earlyM: 150,
        nowM: 20,
        imperial: false,
      ),
      isNull,
    );
  });

  test('out and back: the way back is not taken for the way out', () {
    // North 400 m and back the same way.
    final g = RouteGuide([at(0, 0), at(0, 400), at(0.5, 0)]);
    expect(g.turns.single.kind, TurnKind.uTurn);
    for (var y = 0.0; y <= 400; y += 10) {
      g.update(
        at(0, y).$1,
        at(0, y).$2,
        earlyM: 150,
        nowM: 20,
        imperial: false,
      );
    }
    // Walking back south past 300 m north: progress keeps counting up (about 500 m in).
    for (var y = 390.0; y >= 300; y -= 10) {
      g.update(
        at(0.4, y).$1,
        at(0.4, y).$2,
        earlyM: 150,
        nowM: 20,
        imperial: false,
      );
    }
    expect(g.progressM, greaterThan(450));
  });

  test('distances are rounded the way people say them', () {
    expect(spokenDistance(143, false), '140 metres');
    expect(spokenDistance(260, false), '250 metres');
    expect(spokenDistance(1530, false), '1.5 kilometres');
    expect(spokenDistance(60, true), '200 feet');
    expect(spokenDistance(300, true), '1000 feet');
    expect(shortDistance(300, true), '1000 ft');
    expect(shortDistance(8, false), '10 m');
  });
}
