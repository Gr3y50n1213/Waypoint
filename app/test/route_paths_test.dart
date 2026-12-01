import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_map_tiles_pmtiles/vector_map_tiles_pmtiles.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/map_regions.dart';
import 'package:waypoint_app/maps_screen.dart';
import 'package:waypoint_app/route_draft.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/track_map.dart';

import 'support/fake_backend.dart';

const swiss = MapRegion(
  name: 'swiss_test.pmtiles',
  path: '/nonexistent/swiss_test.pmtiles',
  minLat: 46.95,
  minLon: 7.93,
  maxLat: 47.12,
  maxLon: 8.10,
  minZoom: 0,
  maxZoom: 15,
  bytes: 7900000,
);

void main() {
  setUp(() => OfflineMap.loader = (_) => Future.error('no map file in tests'));
  tearDown(() => OfflineMap.loader = PmTilesVectorTileProvider.fromSource);

  group('the path data squares', () {
    test('are named as BRouter names them, by the south-west corner', () {
      expect(routingTileOf(47.3, 8.5), 'E5_N45');
      expect(routingTileOf(48.7, 2.4), 'E0_N45');
      expect(routingTileOf(-33.9, 151.2), 'E150_S35');
      expect(routingTileOf(0.0, 0.0), 'E0_N0');
      expect(routingTileOf(-0.1, -0.1), 'W5_S5');
    });
  });

  group('the draft', () {
    test('a routed leg keeps every point; undo takes the whole leg away', () {
      final d = RouteDraft();
      d.add(47.0, 8.0);
      d.addRouted(47.01, 8.0, const [
        (47.0, 8.0),
        (47.004, 8.002),
        (47.01, 8.0),
      ]);
      expect(d.taps, hasLength(2));
      expect(d.points, [(47.0, 8.0), (47.004, 8.002), (47.01, 8.0)]);
      expect(d.routedLegs, 1);
      d.add(47.02, 8.0);
      expect(d.points.last, (47.02, 8.0));
      d.undo();
      expect(d.points, hasLength(3));
      d.undo();
      expect(d.points, [(47.0, 8.0)]);
      expect(d.routedLegs, 0);
    });

    test('heights go with the route only when every leg follows paths', () {
      final d = RouteDraft()..add(47.0, 8.0);
      d.addRouted(
        47.01,
        8.0,
        const [(47.0, 8.0), (47.005, 8.0), (47.01, 8.0)],
        heights: const [400, 410, 420],
      );
      expect(d.elevations, [400, 410, 420]);
      expect(d.elevations, hasLength(d.points.length));
      d.add(47.02, 8.0);
      expect(
        d.elevations,
        isNull,
        reason: 'a straight leg: the climb stays unknown',
      );
      d.undo();
      expect(d.elevations, [400, 410, 420]);
    });

    test('the router ending short of the tap still ends at the tap', () {
      final d = RouteDraft()..add(47.0, 8.0);
      d.addRouted(47.01, 8.0, const [(47.0, 8.0), (47.009, 8.0)]);
      expect(d.points.last, (47.01, 8.0));
    });
  });

  group('drawing', () {
    Future<(MapsScreenState, FakeBackend)> open(WidgetTester t) async {
      t.view.physicalSize = const Size(412, 1400);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      final b = FakeBackend();
      final d = AppDeps(
        backend: b,
        maps: MapRegions(b, scan: (_) async => [swiss], remove: (_) async {}),
      );
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: Scaffold(body: MapsScreen(deps: d)),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Draw a route'));
      await t.pumpAndSettle();
      return (t.state<MapsScreenState>(find.byType(MapsScreen)), b);
    }

    testWidgets('taps follow paths, worked out on the phone for the sport', (
      t,
    ) async {
      final (s, b) = await open(t);
      expect(find.text('Follow paths'), findsOneWidget);
      expect(find.textContaining('follows paths and roads'), findsOneWidget);
      await s.tapWhileDrawing(47.0, 8.0);
      await s.tapWhileDrawing(47.02, 8.0);
      await t.pumpAndSettle();
      expect(b.calls, contains('routeOnPaths:0'), reason: 'Run');
      expect(b.lastRoute, [(47.0, 8.0), (47.02, 8.0)]);
      expect(find.textContaining('2 points'), findsOneWidget);
    });

    testWidgets('without the area data it draws straight and says why', (
      t,
    ) async {
      final (s, b) = await open(t);
      b.routingMissing = {'E5_N45'};
      await s.tapWhileDrawing(47.0, 8.0);
      await s.tapWhileDrawing(47.02, 8.0);
      await t.pumpAndSettle();
      expect(
        find.textContaining('path data for this area is not on this phone'),
        findsOneWidget,
      );
      expect(find.textContaining('2 points'), findsOneWidget);
    });

    testWidgets('Follow paths off draws straight lines and asks nothing', (
      t,
    ) async {
      final (s, b) = await open(t);
      await t.tap(find.text('Follow paths'));
      await t.pumpAndSettle();
      expect(find.textContaining('straight lines'), findsOneWidget);
      await s.tapWhileDrawing(47.0, 8.0);
      await s.tapWhileDrawing(47.02, 8.0);
      await t.pumpAndSettle();
      expect(b.calls.where((c) => c.startsWith('routeOnPaths')), isEmpty);
    });
  });

  group('suggested loops', () {
    Future<(MapsScreenState, FakeBackend)> openDrawing(WidgetTester t) async {
      t.view.physicalSize = const Size(412, 1400);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      final b = FakeBackend();
      final d = AppDeps(
        backend: b,
        maps: MapRegions(b, scan: (_) async => [swiss], remove: (_) async {}),
      );
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: Scaffold(body: MapsScreen(deps: d)),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Draw a route'));
      await t.pumpAndSettle();
      return (t.state<MapsScreenState>(find.byType(MapsScreen)), b);
    }

    test('lengths suit the sport', () {
      expect(MapsScreenState.loopLengthsKm(0), contains(10));
      expect(MapsScreenState.loopLengthsKm(1).first, greaterThanOrEqualTo(20));
    });

    testWidgets('a loop starts at the first point and comes back to it', (
      t,
    ) async {
      final (s, b) = await openDrawing(t);
      await s.tapWhileDrawing(47.03, 8.01);
      await t.pumpAndSettle();
      await s.suggestLoop(10);
      await t.pumpAndSettle();
      expect(b.lastLoop!.$1, 47.03);
      expect(b.lastLoop!.$3, 10000);
      expect(
        b.lastLoop!.$5,
        isNull,
        reason: 'the first heading is left to the paths',
      );
      expect(find.text('Try another'), findsOneWidget);
      expect(find.text('Other length'), findsOneWidget);
      // Try another turns the way it heads out.
      await t.tap(find.text('Try another'));
      await t.pumpAndSettle();
      expect(b.lastLoop!.$5, 90);
      expect(b.calls.where((c) => c == 'loopFrom:10000:0'), hasLength(2));
    });

    testWidgets('without the area data it says so and draws nothing', (
      t,
    ) async {
      final (s, b) = await openDrawing(t);
      b.routingMissing = {'E5_N45'};
      await s.tapWhileDrawing(47.03, 8.01);
      await s.suggestLoop(5);
      await t.pumpAndSettle();
      expect(find.textContaining('not on this phone'), findsOneWidget);
      expect(find.textContaining('1 points'), findsOneWidget);
    });
  });
}
