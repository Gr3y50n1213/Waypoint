import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_map_tiles_pmtiles/vector_map_tiles_pmtiles.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/map_regions.dart';
import 'package:waypoint_app/maps_screen.dart';
import 'package:waypoint_app/social_service.dart';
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

class _SignedIn extends NoClubService {
  @override
  bool get available => true;
}

void main() {
  setUp(() => OfflineMap.loader = (_) => Future.error('no map file in tests'));
  tearDown(() => OfflineMap.loader = PmTilesVectorTileProvider.fromSource);

  Future<(AppDeps, FakeBackend)> open(
    WidgetTester t, {
    Map<String, String> prefs = const {},
    bool signedIn = false,
  }) async {
    t.view.physicalSize = const Size(1300, 1000);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final b = FakeBackend()
      ..items['a'] = sampleSummary(name: 'Morning run')
      ..items['b'] = sampleSummary(name: 'Evening run');
    b.prefs.addAll(prefs);
    final d = AppDeps(
      backend: b,
      clubs: signedIn ? _SignedIn() : null,
      maps: MapRegions(b, scan: (_) async => [swiss], remove: (_) async {}),
    );
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: Scaffold(body: MapsScreen(deps: d)),
      ),
    );
    await t.pumpAndSettle();
    return (d, b);
  }

  List<MapRoute> lines(WidgetTester t) =>
      t.widget<OfflineMap>(find.byType(OfflineMap)).overlays;

  Future<void> openLayers(WidgetTester t) async {
    await t.tap(find.byTooltip('Map layers and offline maps'));
    await t.pumpAndSettle();
  }

  testWidgets('My activities draws your own tracks, and stays on', (t) async {
    final (_, b) = await open(t);
    expect(lines(t).where((l) => l.style == MapLineStyle.mine), isEmpty);
    final listsBefore = b.listCalls;
    await openLayers(t);
    expect(find.text('Soon'), findsNothing, reason: 'every layer is built');
    await t.tap(find.text('My activities'));
    await t.pumpAndSettle();
    expect(b.prefs['maps.mine'], '1');
    expect(b.listCalls, greaterThan(listsBefore));
    final mine = lines(t).where((l) => l.style == MapLineStyle.mine).toList();
    expect(mine, hasLength(2));
    expect(
      mine.every((l) => l.points.length <= 121),
      isTrue,
      reason: 'thinned so hundreds still draw smoothly',
    );
  });

  testWidgets('the heatmap and My activities come back after a restart', (
    t,
  ) async {
    await open(t, prefs: {'maps.heat': '1', 'maps.mine': '0'});
    final heat = lines(t).where((l) => l.style == MapLineStyle.heat);
    expect(heat, hasLength(2));
    expect(lines(t).where((l) => l.style == MapLineStyle.mine), isEmpty);
  });

  testWidgets('turning the heatmap off takes its lines away', (t) async {
    final (_, b) = await open(t, prefs: {'maps.heat': '1'});
    await openLayers(t);
    await t.tap(find.text('Heatmap'));
    await t.pumpAndSettle();
    expect(b.prefs['maps.heat'], '0');
    expect(lines(t).where((l) => l.style == MapLineStyle.heat), isEmpty);
  });

  testWidgets('a new activity shows on the layer without reopening Maps', (
    t,
  ) async {
    final (d, b) = await open(t, prefs: {'maps.mine': '1'});
    expect(lines(t).where((l) => l.style == MapLineStyle.mine), hasLength(2));
    b.items['c'] = sampleSummary(name: 'Lunch run');
    d.logRevision.value++;
    await t.pumpAndSettle();
    expect(lines(t).where((l) => l.style == MapLineStyle.mine), hasLength(3));
  });

  testWidgets('Segments in the layers opens the Segments view when signed in', (
    t,
  ) async {
    await open(t, signedIn: true);
    await openLayers(t);
    await t.tap(find.text('Segments').last);
    await t.pumpAndSettle();
    expect(find.text('Search segments'), findsOneWidget);
  });

  testWidgets('signed out, Segments says it needs an account', (t) async {
    await open(t);
    await openLayers(t);
    expect(find.text('Needs an account'), findsOneWidget);
  });
}
