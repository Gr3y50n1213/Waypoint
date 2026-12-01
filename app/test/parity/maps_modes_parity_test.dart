import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_map_tiles_pmtiles/vector_map_tiles_pmtiles.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/map_regions.dart';
import 'package:waypoint_app/maps_screen.dart';
import 'package:waypoint_app/public_routes.dart';
import 'package:waypoint_app/social_service.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/track_map.dart';

import '../support/fake_backend.dart';
import 'parity.dart';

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

class _Clubs extends NoClubService {
  @override
  bool get available => true;

  @override
  Future<List<PublicRouteListing>> publicRoutesIn(
    (double, double, double, double) box,
  ) async => const [
    PublicRouteListing(
      id: 'p1',
      owner: 'jo',
      name: 'Lake loop',
      sport: 'run',
      distanceM: 6200,
    ),
    PublicRouteListing(
      id: 'p2',
      owner: 'sam',
      name: 'Hill climb with a rather long name',
      sport: 'run',
      distanceM: 3100,
    ),
  ];

  @override
  Future<PublicRoute> publicRoute(String id) async => PublicRoute(
    (await publicRoutesIn((0, 0, 0, 0))).firstWhere((r) => r.id == id),
    [for (var i = 0; i < 20; i++) (47.0 + i * 0.001, 8.0 + (i % 3) * 0.001)],
  );
}

void main() {
  if (parityOut == null) return;
  setUpAll(loadParityFonts);
  setUp(() => OfflineMap.loader = (_) => Future.error('no map file in tests'));
  tearDown(() => OfflineMap.loader = PmTilesVectorTileProvider.fromSource);

  testWidgets('Maps, Explore', (t) async {
    parityView(t);
    final b = FakeBackend();
    final d = AppDeps(
      backend: b,
      clubs: _Clubs(),
      maps: MapRegions(b, scan: (_) async => [swiss], remove: (_) async {}),
    );
    final key = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: Scaffold(body: MapsScreen(deps: d)),
        ),
      ),
    );
    await t.pumpAndSettle();
    await parityShot(t, key, 'maps_routes_mode');
    await t.tap(find.text('Explore'));
    await t.pumpAndSettle();
    await parityShot(t, key, 'maps_explore_mode');
    await t.fling(find.text('Shared routes 2'), const Offset(0, -700), 3000);
    await t.pumpAndSettle();
    await t.tap(find.text('Lake loop'));
    await t.pumpAndSettle();
    await parityShot(t, key, 'maps_explore_chosen');
  });
}
