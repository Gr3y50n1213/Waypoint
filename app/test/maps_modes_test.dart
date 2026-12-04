import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_map_tiles_pmtiles/vector_map_tiles_pmtiles.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/map_regions.dart';
import 'package:waypoint_app/maps_modes.dart';
import 'package:waypoint_app/maps_screen.dart';
import 'package:waypoint_app/public_routes.dart';
import 'package:waypoint_app/route_follow.dart';
import 'package:waypoint_app/social_service.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/track_map.dart';

import 'support/fake_backend.dart';
import 'support/fake_social.dart';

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

/// A club service that knows shared routes and segments by area, and records the boxes asked.
class _Clubs extends NoClubService {
  _Clubs({this.on = true});
  final bool on;
  final boxes = <(double, double, double, double)>[];
  String? fail;
  var listings = const <PublicRouteListing>[];
  var segs = const <Segment>[];

  @override
  bool get available => on;

  @override
  Future<List<PublicRouteListing>> publicRoutesIn(
    (double, double, double, double) box,
  ) async {
    boxes.add(box);
    final f = fail;
    if (f != null) {
      fail = null;
      throw SocialException(f);
    }
    return listings;
  }

  @override
  Future<List<Segment>> segmentsIn((double, double, double, double) box) async {
    boxes.add(box);
    return segs;
  }

  @override
  Future<PublicRoute> publicRoute(String id) async {
    final l = listings.firstWhere((r) => r.id == id);
    return PublicRoute(l, [
      for (var i = 0; i < 20; i++) (47.0 + i * 0.001, 8.0),
    ]);
  }
}

const lake = PublicRouteListing(
  id: 'p1',
  owner: 'jo',
  name: 'Lake loop',
  sport: 'run',
  distanceM: 6200,
);
const hill = PublicRouteListing(
  id: 'p2',
  owner: 'sam',
  name: 'Hill climb',
  sport: 'run',
  distanceM: 3100,
);
const valley = PublicRouteListing(
  id: 'p3',
  owner: 'kim',
  name: 'Valley ride',
  sport: 'ride',
  distanceM: 40000,
);

void main() {
  setUp(() => OfflineMap.loader = (_) => Future.error('no map file in tests'));
  tearDown(() => OfflineMap.loader = PmTilesVectorTileProvider.fromSource);

  Future<({AppDeps d, _Clubs c, FakeBackend b})> open(
    WidgetTester t, {
    bool clubs = true,
  }) async {
    // Wide, so the list is in the side panel and every row is on screen.
    t.view.physicalSize = const Size(1300, 900);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final b = FakeBackend();
    final c = _Clubs(on: clubs)
      ..listings = [lake, hill, valley]
      ..segs = const [
        Segment(
          id: 's1',
          name: 'River sprint',
          sport: 'run',
          points: [(47.0, 8.0), (47.002, 8.0)],
          distanceM: 220,
          createdBy: 'jo',
        ),
      ];
    final d = AppDeps(
      backend: b,
      clubs: c,
      social: FakeSocial(),
      maps: MapRegions(b, scan: (_) async => [swiss], remove: (_) async {}),
    );
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: Scaffold(body: MapsScreen(deps: d)),
      ),
    );
    await t.pumpAndSettle();
    return (d: d, c: c, b: b);
  }

  /// Opens a mode. Choosing it searches the area on the map straight away.
  Future<void> openMode(WidgetTester t, String label) async {
    await t.ensureVisible(find.text(label));
    await t.pumpAndSettle();
    await t.tap(find.text(label));
    await t.pumpAndSettle();
  }

  Future<void> searchExplore(WidgetTester t) => openMode(t, 'Explore');

  testWidgets('without an account there are no modes, only your routes', (
    t,
  ) async {
    await open(t, clubs: false);
    expect(find.text('Explore'), findsNothing);
    expect(find.text('Segments'), findsNothing);
    expect(find.text('Search your routes'), findsOneWidget);
  });

  testWidgets(
    'Explore asks only for the map box and lists this sport, shortest first',
    (t) async {
      final r = await open(t);
      expect(find.text('Explore'), findsOneWidget);
      // Nothing is asked until the person chooses a mode that needs the server.
      expect(r.c.boxes, isEmpty);
      await openMode(t, 'Explore');

      expect(r.c.boxes, hasLength(1));
      final (s, w, n, e) = r.c.boxes.single;
      expect(
        n - s,
        greaterThanOrEqualTo(0.049),
        reason: 'about 5 km across at least',
      );
      expect(e - w, greaterThanOrEqualTo(0.049));
      expect(n - s, lessThanOrEqualTo(2.0));
      // Centred on the map file, not on a person.
      expect((s + n) / 2, closeTo(swiss.centerLat, 1e-6));
      expect((w + e) / 2, closeTo(swiss.centerLon, 1e-6));

      expect(find.text('Shared routes 2'), findsOneWidget, reason: 'run only');
      expect(find.text('Shared by jo'), findsOneWidget);
      expect(find.text('Shared by sam'), findsOneWidget);
      expect(find.text('Valley ride'), findsNothing);
      final hillY = t.getTopLeft(find.text('Hill climb')).dy;
      final lakeY = t.getTopLeft(find.text('Lake loop')).dy;
      expect(hillY, lessThan(lakeY), reason: 'shortest first');

      // Moving the map and searching again asks again, with the new box.
      await t.tap(find.text('Search this area'));
      await t.pumpAndSettle();
      expect(r.c.boxes, hasLength(2));
    },
  );

  testWidgets('Longest puts the long one first', (t) async {
    await open(t);
    await searchExplore(t);
    await t.tap(find.text('Shortest'));
    await t.pumpAndSettle();
    await t.tap(find.text('Longest').last);
    await t.pumpAndSettle();
    expect(
      t.getTopLeft(find.text('Lake loop')).dy,
      lessThan(t.getTopLeft(find.text('Hill climb')).dy),
    );
  });

  testWidgets('choosing a shared route shows Save and Follow; both work', (
    t,
  ) async {
    final r = await open(t);
    await searchExplore(t);
    expect(find.text('Follow this route'), findsNothing);
    await t.tap(find.text('Lake loop'));
    await t.pumpAndSettle();
    expect(find.text('Follow this route'), findsOneWidget);
    expect(find.text('Save to my routes'), findsOneWidget);

    await t.tap(find.text('Save to my routes'));
    await t.pumpAndSettle();
    expect(
      r.b.calls.where((c) => c.startsWith('saveRoute:Lake loop:')),
      hasLength(1),
    );
    expect(r.b.routeItems.values.any((i) => i.name == 'Lake loop'), isTrue);

    await t.tap(find.text('Follow this route'));
    await t.pumpAndSettle();
    final f = r.d.followRoute.value;
    expect(f, isA<FollowedRoute>());
    expect(f!.name, 'Lake loop');
    expect(f.points, hasLength(20));
  });

  testWidgets('a refusal from the server is shown, not a blank list', (
    t,
  ) async {
    final r = await open(t);
    r.c.fail = 'Too many tries. Wait a moment and try again.';
    await searchExplore(t);
    expect(find.textContaining('Too many tries'), findsOneWidget);
    expect(find.text('Shared by jo'), findsNothing);
  });

  testWidgets('an empty area says what to do', (t) async {
    final r = await open(t);
    r.c.listings = const [];
    await searchExplore(t);
    expect(
      find.textContaining('No shared run routes in this area'),
      findsOneWidget,
    );
  });

  testWidgets('Segments lists the segments in the area', (t) async {
    final r = await open(t);
    await openMode(t, 'Segments');
    expect(r.c.boxes, hasLength(1));
    expect(find.text('Segments 1'), findsOneWidget);
    expect(find.text('River sprint'), findsOneWidget);
    expect(find.textContaining('made by jo'), findsOneWidget);
  });

  testWidgets('going back to Routes shows your own list again', (t) async {
    await open(t);
    await openMode(t, 'Explore');
    await openMode(t, 'Routes');
    expect(find.text('Search your routes'), findsOneWidget);
    expect(find.text('Search this area'), findsNothing);
  });

  test('ordering is by length or by name and keeps every route', () {
    final all = [lake, hill, valley];
    expect(orderExplore(all, ExploreOrder.shortest).map((r) => r.id), [
      'p2',
      'p1',
      'p3',
    ]);
    expect(orderExplore(all, ExploreOrder.longest).map((r) => r.id), [
      'p3',
      'p1',
      'p2',
    ]);
    expect(orderExplore(all, ExploreOrder.name).map((r) => r.id), [
      'p2',
      'p1',
      'p3',
    ]);
    expect(all.first.id, 'p1', reason: 'the input is not changed');
  });

  test(
    'Closest orders by the middle of each route, and unknown places go last',
    () {
      const near = PublicRouteListing(
        id: 'n',
        owner: 'a',
        name: 'Near',
        sport: 'run',
        distanceM: 9000,
        bbox: (47.00, 8.00, 47.01, 8.01),
      );
      const far = PublicRouteListing(
        id: 'f',
        owner: 'b',
        name: 'Far',
        sport: 'run',
        distanceM: 1000,
        bbox: (47.20, 8.20, 47.21, 8.21),
      );
      const nowhere = PublicRouteListing(
        id: 'x',
        owner: 'c',
        name: 'Old server',
        sport: 'run',
        distanceM: 500,
      );
      final got = orderExplore(
        [far, nowhere, near],
        ExploreOrder.closest,
        from: (47.0, 8.0),
      ).map((r) => r.id);
      expect(got, ['n', 'f', 'x']);
      expect(canOrderByCloseness([nowhere]), isFalse);
      expect(canOrderByCloseness([nowhere, far]), isTrue);
      expect(
        PublicRouteListing.fromJson({
          'id': 'q',
          'bbox': [1, 2, 3, 4],
        }).middle,
        (2.0, 3.0),
      );
      expect(
        PublicRouteListing.fromJson({'id': 'q', 'bbox': 'bad'}).bbox,
        isNull,
      );
    },
  );

  testWidgets('with places from the server, Closest is the first order', (
    t,
  ) async {
    final r = await open(t);
    r.c.listings = const [
      PublicRouteListing(
        id: 'far',
        owner: 'jo',
        name: 'Far loop',
        sport: 'run',
        distanceM: 2000,
        bbox: (47.10, 8.08, 47.11, 8.09),
      ),
      PublicRouteListing(
        id: 'mid',
        owner: 'sam',
        name: 'Middle loop',
        sport: 'run',
        distanceM: 8000,
        bbox: (47.03, 8.01, 47.04, 8.02),
      ),
    ];
    await searchExplore(t);
    expect(find.text('Closest'), findsOneWidget);
    expect(
      t.getTopLeft(find.text('Middle loop')).dy,
      lessThan(t.getTopLeft(find.text('Far loop')).dy),
      reason: 'the middle of the map is nearer the middle loop',
    );
  });

  testWidgets('without places from the server, Closest is not offered', (
    t,
  ) async {
    await open(t);
    await searchExplore(t);
    expect(find.text('Shortest'), findsOneWidget);
    await t.tap(find.text('Shortest'));
    await t.pumpAndSettle();
    expect(find.text('Closest'), findsNothing);
  });

  testWidgets('a shared route of someone else can be reported', (t) async {
    final r = await open(t);
    await searchExplore(t);
    expect(find.byTooltip('More actions'), findsNothing);
    await t.tap(find.text('Lake loop'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('More actions'));
    await t.pumpAndSettle();
    await t.tap(find.text('Report route'));
    await t.pumpAndSettle();
    expect(find.text('Report this route'), findsOneWidget);
    await t.tap(find.text('Spam or scam'));
    await t.pump();
    await t.ensureVisible(find.text('Send report'));
    await t.pumpAndSettle();
    await t.tap(find.text('Send report'));
    await t.pumpAndSettle();
    expect(
      (r.d.social as FakeSocial).log,
      contains('report route p1 Spam or scam [spam]'),
    );
  });
}
