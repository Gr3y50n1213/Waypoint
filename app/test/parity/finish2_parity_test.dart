import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vector_map_tiles_pmtiles/vector_map_tiles_pmtiles.dart';
import 'package:waypoint_app/body_sheet.dart';
import 'package:waypoint_app/calories.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/detail.dart';
import 'package:waypoint_app/live_fields_sheets.dart';
import 'package:waypoint_app/main.dart';
import 'package:waypoint_app/map_regions.dart';
import 'package:waypoint_app/maps_screen.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/public_routes.dart';
import 'package:waypoint_app/social_service.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/track_map.dart';

import '../support/fake_backend.dart';
import 'parity.dart';
import 'seed.dart';

const _region = MapRegion(
  name: 'test.pmtiles',
  path: '/nonexistent/test.pmtiles',
  minLat: 46.95,
  minLon: 7.93,
  maxLat: 47.12,
  maxLon: 8.10,
  minZoom: 0,
  maxZoom: 15,
  bytes: 1,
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
      name: 'Riverside 10k',
      sport: 'run',
      distanceM: 10100,
      bbox: (47.02, 8.00, 47.05, 8.03),
    ),
    PublicRouteListing(
      id: 'p2',
      owner: 'sam',
      name: 'Hill reps loop',
      sport: 'run',
      distanceM: 4200,
      bbox: (47.08, 8.06, 47.09, 8.08),
    ),
    PublicRouteListing(
      id: 'p3',
      owner: 'kim',
      name: 'Old town 5k',
      sport: 'run',
      distanceM: 5000,
      bbox: (47.03, 8.01, 47.04, 8.02),
    ),
  ];
}

/// More pictures of what changed in the finish pass, for the visionary.
void main() {
  if (parityOut == null) return;
  setUpAll(loadParityFonts);
  setUp(() => OfflineMap.loader = (_) => Future.error('no map file in tests'));
  tearDown(() => OfflineMap.loader = PmTilesVectorTileProvider.fromSource);

  Widget frame(GlobalKey key, Widget child) => RepaintBoundary(
    key: key,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: child,
    ),
  );

  testWidgets('Live numbers with Climb, Calories and Cadence', (t) async {
    final deps = await seededDeps();
    // Saved, so the app finds them when it reads its settings at start.
    (deps.backend as FakeBackend).prefs
      ..['opt.0'] = 'a1;c0;s0;favgpace,cadence,calories,climb'
      ..['body.weight'] = '72.0'
      ..['body.born'] = '1990'
      ..['body.sex'] = 'male';
    deps.settings.body = const BodyInfo(
      weightKg: 72,
      birthYear: 1990,
      sex: BodySex.male,
    );
    deps.settings.setOptions(
      0,
      deps.settings
          .optionsFor(0)
          .copyWith(fields: ['avgpace', 'cadence', 'calories', 'climb']),
    );
    parityView(t);
    final key = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: WaypointApp(deps: deps),
      ),
    );
    await t.pumpAndSettle();
    final b = deps.backend as FakeBackend;
    b.live = const LiveStatus(
      state: RunState.moving,
      distanceM: 6420,
      elapsedMs: 2040000,
      movingMs: 1980000,
      points: 1980,
      laps: 0,
      lastHr: 152,
      avgHr: 149,
      lastCadence: 86,
      avgCadence: 85,
      elevationGainM: 64,
    );
    await t.pump(const Duration(seconds: 2));
    await t.pump(const Duration(milliseconds: 500));
    await parityShot(t, key, 'finish2_live_numbers');
    b.live = null;
    await t.pump(const Duration(seconds: 2));
  });

  testWidgets('Choose a number', (t) async {
    final d = AppDeps(backend: FakeBackend());
    parityView(t);
    final key = GlobalKey();
    await t.pumpWidget(frame(key, const Scaffold(body: SizedBox.expand())));
    unawaited(
      showFieldChooser(t.element(find.byType(Scaffold)), d.settings, 0, 4),
    );
    await t.pumpAndSettle();
    await t.scrollUntilVisible(
      find.text('Cadence'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await t.pumpAndSettle();
    await parityShot(t, key, 'finish2_choose_number');
  });

  testWidgets('Your body', (t) async {
    final d = AppDeps(backend: FakeBackend());
    d.settings.body = const BodyInfo(
      weightKg: 72,
      birthYear: 1990,
      sex: BodySex.male,
    );
    parityView(t);
    final key = GlobalKey();
    await t.pumpWidget(frame(key, const Scaffold(body: SizedBox.expand())));
    unawaited(showBodySheet(t.element(find.byType(Scaffold)), d.settings));
    await t.pumpAndSettle();
    await parityShot(t, key, 'finish2_your_body');
  });

  testWidgets('Activity page with Calories and Cadence', (t) async {
    final b = FakeBackend();
    b.items['a1'] = sampleSummary(name: 'Thursday tempo', avgCadence: 86);
    final d = AppDeps(backend: b);
    d.settings.body = const BodyInfo(
      weightKg: 72,
      birthYear: 1990,
      sex: BodySex.male,
    );
    parityView(t);
    final key = GlobalKey();
    await t.pumpWidget(frame(key, DetailPage(deps: d, id: 'a1')));
    await t.pumpAndSettle();
    final cal = find.text('Calories');
    if (cal.evaluate().isNotEmpty) {
      await t.scrollUntilVisible(
        cal,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await t.pumpAndSettle();
    }
    await parityShot(t, key, 'finish2_activity_page');
  });

  testWidgets('Map layers and Explore by Closest', (t) async {
    final b = FakeBackend();
    for (var i = 0; i < 6; i++) {
      b.items['a$i'] = sampleSummary(name: 'Run $i');
    }
    final d = AppDeps(
      backend: b,
      clubs: _Clubs(),
      maps: MapRegions(b, scan: (_) async => [_region], remove: (_) async {}),
    );
    b.prefs['maps.heat'] = '1';
    parityView(t);
    final key = GlobalKey();
    await t.pumpWidget(frame(key, Scaffold(body: MapsScreen(deps: d))));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Map layers and offline maps'));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(
      find.text('Heatmap'),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await t.pumpAndSettle();
    await parityShot(t, key, 'finish2_map_layers');
    Navigator.of(t.element(find.text('Heatmap'))).pop();
    await t.pumpAndSettle();
    await t.tap(find.text('Explore'));
    await t.pumpAndSettle();
    await t.fling(
      find.textContaining('Shared routes'),
      const Offset(0, -700),
      3000,
    );
    await t.pumpAndSettle();
    await parityShot(t, key, 'finish2_explore_closest');
  });
}
