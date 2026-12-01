import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_map_tiles_pmtiles/vector_map_tiles_pmtiles.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/detail.dart';
import 'package:waypoint_app/map_regions.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/track_map.dart';

import 'support/fake_backend.dart';

const swiss = MapRegion(
  name: 'swiss.pmtiles',
  path: '/s',
  minLat: 46.95,
  minLon: 7.93,
  maxLat: 47.12,
  maxLon: 8.10,
  minZoom: 0,
  maxZoom: 15,
  bytes: 1000000,
);
const paris = MapRegion(
  name: 'elsewhere.pmtiles',
  path: '/e',
  minLat: 48.0,
  minLon: 1.0,
  maxLat: 49.0,
  maxLon: 2.0,
  minZoom: 0,
  maxZoom: 15,
  bytes: 1000000,
);

List<(double, double)> route({required int inside, required int outside}) => [
  for (var i = 0; i < inside; i++) (47.0 + i * 1e-4, 8.0),
  for (var i = 0; i < outside; i++) (48.5 + i * 1e-4, 1.5 - 100.0 * 0),
];

void main() {
  setUp(() => OfflineMap.loader = (_) => Future.error('no file in tests'));
  tearDown(() => OfflineMap.loader = PmTilesVectorTileProvider.fromSource);

  test('coverage is the share of points inside the region', () {
    expect(swiss.coverage(route(inside: 3, outside: 1)), closeTo(0.75, 1e-9));
    expect(swiss.coverage(const []), 0);
  });

  test('regionFor chooses the region covering the largest share', () {
    final t = route(inside: 3, outside: 7); // 30% Swiss, 70% Paris
    expect(regionFor([swiss, paris], t), paris);
    expect(regionFor([paris, swiss], t), paris);
  });

  test('a route barely touching a map gets no map (under half covered)', () {
    expect(regionFor([swiss], route(inside: 2, outside: 8)), isNull);
  });

  test('a route half or more inside still gets the map', () {
    expect(regionFor([swiss], route(inside: 6, outside: 4)), swiss);
  });

  testWidgets(
    'partly covered route: map used, and the user is told part is not drawn',
    (tester) async {
      tester.view.physicalSize = const Size(412, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final base = sampleSummary();
      final s = ActivitySummary(
        name: base.name,
        sport: base.sport,
        startMs: base.startMs,
        pointCount: base.pointCount,
        distanceM: base.distanceM,
        elapsedS: base.elapsedS,
        movingS: base.movingS,
        elevationGainM: base.elevationGainM,
        elevationLossM: base.elevationLossM,
        avgHr: base.avgHr,
        maxHr: base.maxHr,
        avgPower: base.avgPower,
        distanceSource: base.distanceSource,
        splitsKm: base.splitsKm,
        records: base.records,
        quality: base.quality,
        track: route(inside: 7, outside: 3),
        charts: base.charts,
      );
      final b = FakeBackend()..items['a'] = s;
      final deps = AppDeps(
        backend: b,
        maps: MapRegions(b, scan: (_) async => [swiss]),
      );
      await deps.maps.refresh();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: Scaffold(
            body: ActivityDetail(deps: deps, id: 'a', onDeleted: () {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Part of this route is outside the map'),
        findsOneWidget,
      );
    },
  );
}
