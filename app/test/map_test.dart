import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/detail.dart';
import 'package:waypoint_app/map_regions.dart';
import 'package:vector_map_tiles_pmtiles/vector_map_tiles_pmtiles.dart';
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

Widget host(Widget child) => MaterialApp(
  theme: buildTheme(WaypointColors.light, Brightness.light),
  home: Scaffold(body: child),
);

void setSize(WidgetTester t, Size s) {
  t.view.physicalSize = s;
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
}

AppDeps depsWith(
  FakeBackend b,
  List<MapRegion> regions, {
  List<String>? removed,
}) => AppDeps(
  backend: b,
  maps: MapRegions(
    b,
    scan: (_) async => regions,
    remove: (p) async => removed?.add(p),
  ),
);

void main() {
  setUp(
    () => OfflineMap.loader = (_) => Future.error('map file missing in tests'),
  );
  tearDown(() => OfflineMap.loader = PmTilesVectorTileProvider.fromSource);

  group('region logic', () {
    test('coversAll needs every point inside the bounds', () {
      expect(swiss.coversAll([(47.0, 8.0), (47.05, 8.05)]), isTrue);
      expect(
        swiss.coversAll([(47.0, 8.0), (48.0, 8.0)]),
        isFalse,
        reason: 'one point outside',
      );
      expect(swiss.coversAll(const []), isFalse);
    });

    test('regionFor picks the first covering region, or null', () {
      const other = MapRegion(
        name: 'other.pmtiles',
        path: '/o',
        minLat: 10,
        minLon: 10,
        maxLat: 11,
        maxLon: 11,
        minZoom: 0,
        maxZoom: 14,
        bytes: 1,
      );
      expect(regionFor([other, swiss], [(47.0, 8.0)]), swiss);
      expect(regionFor([other], [(47.0, 8.0)]), isNull);
      expect(regionFor(const [], [(47.0, 8.0)]), isNull);
    });

    test('label is readable', () {
      expect(swiss.label, 'swiss test');
    });
  });

  group('Activity detail map fallback', () {
    // sampleSummary() draws its route near 47.0, 8.0.
    testWidgets(
      'no maps installed: route shape plus a pointer to the Maps tab',
      (t) async {
        setSize(t, const Size(412, 2400));
        final b = FakeBackend()..items['a'] = sampleSummary();
        final deps = depsWith(b, const []);
        await deps.maps.refresh();
        await t.pumpWidget(
          host(ActivityDetail(deps: deps, id: 'a', onDeleted: () {})),
        );
        await t.pumpAndSettle();
        expect(
          find.textContaining('Add an offline map in the Maps tab'),
          findsOneWidget,
        );
      },
    );

    testWidgets('maps installed but none covers the route: says so', (t) async {
      setSize(t, const Size(412, 2400));
      const faraway = MapRegion(
        name: 'faraway.pmtiles',
        path: '/f',
        minLat: 10,
        minLon: 10,
        maxLat: 11,
        maxLon: 11,
        minZoom: 0,
        maxZoom: 14,
        bytes: 1000000,
      );
      final b = FakeBackend()..items['a'] = sampleSummary();
      final deps = depsWith(b, [faraway]);
      await deps.maps.refresh();
      await t.pumpWidget(
        host(ActivityDetail(deps: deps, id: 'a', onDeleted: () {})),
      );
      await t.pumpAndSettle();
      expect(
        find.textContaining('None of your offline maps covers this route'),
        findsOneWidget,
      );
    });

    testWidgets('a covering map is used and named', (t) async {
      setSize(t, const Size(412, 2400));
      final b = FakeBackend()..items['a'] = sampleSummary();
      final deps = depsWith(b, [swiss]);
      await deps.maps.refresh();
      await t.pumpWidget(
        host(ActivityDetail(deps: deps, id: 'a', onDeleted: () {})),
      );
      await t.pumpAndSettle();
      expect(find.text('Offline map: swiss test'), findsOneWidget);
      expect(find.textContaining('Route shape only'), findsNothing);
    });
  });
}
