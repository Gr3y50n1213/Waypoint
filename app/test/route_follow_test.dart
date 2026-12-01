import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/route_follow.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

void main() {
  group('distance to a route', () {
    // A path running north for about 1.1 km along one meridian.
    final line = [for (var i = 0; i <= 10; i++) (47.0 + i * 0.001, 8.0)];

    test('on the line is zero, beside it is the sideways distance', () {
      expect(distanceToRoute(line, 47.0045, 8.0)!, closeTo(0, 0.5));
      // 0.0001 degrees of longitude at 47 degrees north is about 7.6 m.
      expect(distanceToRoute(line, 47.0045, 8.0001)!, closeTo(7.6, 0.5));
    });

    test('past either end it is the distance to that end, not to the line', () {
      // 0.001 degrees south of the start: about 111 m.
      expect(distanceToRoute(line, 46.999, 8.0)!, closeTo(111, 1));
      expect(distanceToRoute(line, 47.011, 8.0)!, closeTo(111, 1));
    });

    test('a path of fewer than two points has no distance', () {
      expect(distanceToRoute(const [], 47, 8), isNull);
      expect(distanceToRoute(const [(47.0, 8.0)], 47, 8), isNull);
    });

    test('an out-and-back route measures to whichever leg is nearer', () {
      final back = [
        (47.0, 8.0),
        (47.002, 8.0),
        (47.002, 8.0005),
        (47.0, 8.0005),
      ];
      expect(distanceToRoute(back, 47.001, 8.0005)!, closeTo(0, 0.5));
      expect(distanceToRoute(back, 47.001, 8.00025)!, closeTo(19, 1));
    });
  });

  group('what the map chip says', () {
    test('on the route, off it, and before a position is known', () {
      expect(
        routeChipText('Cedar Hill loop', 12, false).text,
        'On route: Cedar Hill loop',
      );
      expect(routeChipText('Cedar Hill loop', 12, false).ok, isTrue);
      final off = routeChipText('Cedar Hill loop', 120, false);
      expect(off.text, 'Off route: 120 m');
      expect(off.ok, isFalse);
      expect(
        routeChipText('Cedar Hill loop', 120, true).text,
        'Off route: 394 ft',
      );
      expect(
        routeChipText('Cedar Hill loop', null, false).text,
        'Route: Cedar Hill loop',
      );
    });

    test('30 metres is still on the route, 31 is not', () {
      expect(routeChipText('x', 30, false).ok, isTrue);
      expect(routeChipText('x', 31, false).ok, isFalse);
    });
  });

  group('choosing a route', () {
    test('only routes for the sport, newest first', () {
      final a = sampleRoute(name: 'Old', createdMs: 1);
      final b = sampleRoute(name: 'New', createdMs: 5);
      final c = sampleRoute(name: 'Ride', sport: 'ride', createdMs: 9);
      final out = routesForSport([
        RouteItem('a', a),
        RouteItem('b', b),
        RouteItem('c', c),
      ], 'run');
      expect([for (final r in out) r.summary.name], ['New', 'Old']);
    });

    Future<AppDeps> open(WidgetTester t, FakeBackend b) async {
      t.view.physicalSize = const Size(412, 915);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      final deps = AppDeps(backend: b);
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: RouteToFollowCard(deps: deps, sport: 0),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      return deps;
    }

    testWidgets('a free recording until a route is picked, then back again', (
      t,
    ) async {
      final b = FakeBackend()
        ..routeItems['r1'] = sampleRoute(name: 'Lake loop')
        ..routeItems['r2'] = sampleRoute(name: 'Bike path', sport: 'ride');
      final deps = await open(t, b);
      expect(find.text('Free recording'), findsOneWidget);
      expect(find.text('Choose a route to follow'), findsOneWidget);

      await t.tap(find.text('Free recording'));
      await t.pumpAndSettle();
      expect(find.text('Route to follow'), findsOneWidget);
      expect(find.text('Lake loop'), findsOneWidget);
      expect(find.text('Bike path'), findsNothing, reason: 'a ride, not a run');

      await t.tap(find.text('Lake loop'));
      await t.pumpAndSettle();
      expect(deps.followRoute.value?.name, 'Lake loop');
      expect(deps.followRoute.value!.points, isNotEmpty);
      expect(find.text('Following this route'), findsOneWidget);

      // Picking Free recording puts it back.
      await t.tap(find.text('Lake loop'));
      await t.pumpAndSettle();
      await t.tap(find.text('Free recording').last);
      await t.pumpAndSettle();
      expect(deps.followRoute.value, isNull);
      expect(find.text('Choose a route to follow'), findsOneWidget);
    });

    testWidgets('with no saved routes it says where to get one', (t) async {
      await open(t, FakeBackend());
      await t.tap(find.text('Free recording'));
      await t.pumpAndSettle();
      expect(find.textContaining('No saved run routes yet'), findsOneWidget);
    });
  });
}
