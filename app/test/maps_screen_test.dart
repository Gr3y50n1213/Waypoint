import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_map_tiles_pmtiles/vector_map_tiles_pmtiles.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_snap_sheet.dart';
import 'package:waypoint_app/detail.dart';
import 'package:waypoint_app/map_regions.dart';
import 'package:waypoint_app/maps_screen.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/route_page.dart';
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

FakeBackend backendWithRoutes() {
  final b = FakeBackend();
  b.routeItems['short'] = sampleRoute(
    name: 'Lake loop',
    distanceM: 4000,
    ascentM: 10,
    difficulty: Difficulty.easy,
  );
  b.routeItems['hill'] = sampleRoute(
    name: 'Hill climb',
    distanceM: 8000,
    ascentM: 250,
    difficulty: Difficulty.moderate,
    lat: 47.05,
  );
  b.routeItems['ride'] = sampleRoute(
    name: 'Valley ride',
    sport: 'ride',
    distanceM: 40000,
    ascentM: 120,
    difficulty: Difficulty.moderate,
  );
  return b;
}

Future<void> pumpMaps(
  WidgetTester t,
  FakeBackend b, {
  List<MapRegion> regions = const [swiss],
  Size size = const Size(412, 1400),
  AppDeps? deps,
}) async {
  setSize(t, size);
  final d = deps ?? depsWith(b, regions);
  await t.pumpWidget(host(MapsScreen(deps: d)));
  await t.pumpAndSettle();
}

/// Pulls the bottom sheet up so every card is on screen.
Future<void> expandSheet(WidgetTester t) async {
  await t.fling(find.text('Draw a route'), const Offset(0, -700), 3000);
  await t.pumpAndSettle();
}

/// Opens the Filters sheet from the button over the map.
Future<void> openFilters(WidgetTester t, {String label = 'Filters'}) async {
  await t.tap(find.bySemanticsLabel(label));
  await t.pumpAndSettle();
  expect(find.text('Filters'), findsOneWidget, reason: 'the sheet title');
}

void main() {
  setUp(() => OfflineMap.loader = (_) => Future.error('no map file in tests'));
  tearDown(() => OfflineMap.loader = PmTilesVectorTileProvider.fromSource);

  group('with an offline map (phone)', () {
    testWidgets(
      'shows search, one Filters button (no chip row over the map) and the route sheet',
      (t) async {
        await pumpMaps(t, backendWithRoutes());
        expect(find.text('Search your routes'), findsOneWidget);
        expect(find.bySemanticsLabel('Filters'), findsOneWidget);
        for (final c in [
          'Any distance',
          'Any climb',
          'Surface',
          'Difficulty',
        ]) {
          expect(
            find.text(c),
            findsNothing,
            reason: '$c is in the Filters sheet now',
          );
        }
        expect(find.text('YOUR RUN ROUTES (2)'), findsOneWidget);
        expect(find.text('Draw a route'), findsOneWidget);
        expect(find.byTooltip('Map layers and offline maps'), findsOneWidget);
        expect(find.byTooltip('Show my location'), findsOneWidget);
      },
    );

    testWidgets(
      'route cards show badge, distance, climb and a time estimate in words',
      (t) async {
        await pumpMaps(t, backendWithRoutes());
        await expandSheet(t);
        expect(find.text('Lake loop'), findsOneWidget);
        expect(find.text('Easy'), findsOneWidget);
        expect(find.textContaining('4.00 km'), findsOneWidget);
        expect(find.textContaining('10 m climb'), findsOneWidget);
        expect(find.textContaining('About 24 min'), findsOneWidget);
        expect(find.text('Drawn by you'), findsWidgets);
      },
    );

    testWidgets('switching sport in Filters changes the list', (t) async {
      await pumpMaps(t, backendWithRoutes());
      await openFilters(t);
      await t.tap(find.text('Sport'));
      await t.pumpAndSettle();
      await t.tap(find.text('Ride').last);
      await t.pumpAndSettle();
      expect(find.text('Show 1 route'), findsOneWidget);
      await t.tap(find.text('Show 1 route'));
      await t.pumpAndSettle();
      expect(find.text('YOUR RIDE ROUTES (1)'), findsOneWidget);
      await expandSheet(t);
      expect(find.text('Valley ride'), findsOneWidget);
      expect(find.text('Lake loop'), findsNothing);
    });

    testWidgets('search by name', (t) async {
      await pumpMaps(t, backendWithRoutes());
      await t.enterText(find.byType(TextField), 'hill');
      await t.pumpAndSettle();
      expect(find.text('YOUR RUN ROUTES (1)'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'nothing like this');
      await t.pumpAndSettle();
      expect(
        find.text('No routes match. Change the sport or the filters.'),
        findsOneWidget,
      );
      expect(find.text('Clear filters'), findsOneWidget);
      await t.tap(find.text('Clear filters'));
      await t.pumpAndSettle();
      expect(find.text('YOUR RUN ROUTES (2)'), findsOneWidget);
    });

    testWidgets(
      'distance, climb and difficulty filter from the sheet; the button counts them',
      (t) async {
        await pumpMaps(t, backendWithRoutes());
        await openFilters(t);
        await t.tap(find.text('Distance'));
        await t.pumpAndSettle();
        await t.tap(find.text('Under 5 km').last);
        await t.pumpAndSettle();
        expect(
          find.text('Under 5 km'),
          findsOneWidget,
          reason: 'the row shows it',
        );
        expect(find.text('Show 1 route'), findsOneWidget);
        await t.tap(find.text('Show 1 route'));
        await t.pumpAndSettle();
        expect(find.text('YOUR RUN ROUTES (1)'), findsOneWidget);
        expect(find.bySemanticsLabel('Filters, 1 on'), findsOneWidget);

        await openFilters(t, label: 'Filters, 1 on');
        await t.tap(find.text('Reset'));
        await t.pumpAndSettle();
        expect(find.text('Show 2 routes'), findsOneWidget);

        await t.tap(find.text('Climb'));
        await t.pumpAndSettle();
        await t.tap(find.text('Hilly (over 200 m)'));
        await t.pumpAndSettle();
        expect(find.text('Show 1 route'), findsOneWidget);
        await t.tap(find.text('Reset'));
        await t.pumpAndSettle();

        await t.tap(find.text('Difficulty'));
        await t.pumpAndSettle();
        await t.tap(
          find
              .descendant(
                of: find.byType(BottomSheet),
                matching: find.text('Easy'),
              )
              .last,
        );
        await t.pumpAndSettle();
        await t.tap(find.text('Show 1 route'));
        await t.pumpAndSettle();
        expect(find.text('YOUR RUN ROUTES (1)'), findsOneWidget);
      },
    );

    testWidgets('Surface says honestly that it cannot filter yet', (t) async {
      await pumpMaps(t, backendWithRoutes());
      await openFilters(t);
      expect(find.text('Surface'), findsOneWidget);
      expect(find.text('Later'), findsOneWidget);
      expect(find.textContaining('needs surface data'), findsOneWidget);
    });

    testWidgets(
      'selecting a card shows Route details, which opens the route page',
      (t) async {
        final b = backendWithRoutes();
        await pumpMaps(t, b);
        await expandSheet(t);
        expect(find.text('Route details'), findsNothing);
        await t.tap(find.text('Hill climb'));
        await t.pumpAndSettle();
        await t.tap(find.text('Route details'));
        await t.pumpAndSettle();
        expect(find.text('Route'), findsOneWidget); // page title
        expect(find.text('Hill climb'), findsOneWidget);
        expect(
          find.text('How difficulty and time are estimated'),
          findsOneWidget,
        );
        expect(find.text('Moderate'), findsOneWidget);
        expect(find.text('estimate'), findsOneWidget);
      },
    );

    testWidgets(
      'import a route file: cancel does nothing, success adds a card, failure is explained',
      (t) async {
        final b = backendWithRoutes();
        await pumpMaps(t, b);
        await t.tap(find.text('Import route file'));
        await t.pumpAndSettle();
        expect(find.text('YOUR RUN ROUTES (2)'), findsOneWidget);

        b.importRouteResult = 'imp-1';
        await t.tap(find.text('Import route file'));
        await t.pumpAndSettle();
        expect(find.text('Route added.'), findsOneWidget);
        expect(find.text('YOUR RUN ROUTES (3)'), findsOneWidget);

        b.failNext = BackendError('routes can be imported from .gpx files');
        await t.tap(find.text('Import route file'));
        await t.pumpAndSettle();
        expect(
          find.textContaining(
            'Import failed: routes can be imported from .gpx files',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets('empty states tell you what to do', (t) async {
      await pumpMaps(t, FakeBackend());
      expect(
        find.textContaining('No routes yet. Draw one on the map'),
        findsOneWidget,
      );
      expect(find.textContaining('Save as route'), findsOneWidget);
    });
  });

  group('drawing a route', () {
    testWidgets('draw, undo, clear, cancel', (t) async {
      final b = backendWithRoutes();
      await pumpMaps(t, b);
      await t.tap(find.text('Draw a route'));
      await t.pumpAndSettle();
      expect(find.text('Draw a run route'), findsOneWidget);
      expect(find.textContaining('follows paths and roads'), findsOneWidget);
      expect(find.text('0 points, 0.00 km'), findsOneWidget);
      expect(
        t
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Save route'),
            )
            .onPressed,
        isNull,
      );

      final s = t.state<MapsScreenState>(find.byType(MapsScreen));
      s.addDraftPoint(47.0, 8.0);
      s.addDraftPoint(47.0 + 1000 / 111195, 8.0);
      await t.pumpAndSettle();
      expect(find.text('2 points, 1.00 km'), findsOneWidget);
      s.addDraftPoint(47.0 + 2000 / 111195, 8.0);
      await t.pumpAndSettle();
      expect(find.text('3 points, 2.00 km'), findsOneWidget);
      await t.tap(find.text('Undo'));
      await t.pumpAndSettle();
      expect(find.text('2 points, 1.00 km'), findsOneWidget);
      // Clear asks first.
      await t.tap(find.text('Clear'));
      await t.pumpAndSettle();
      expect(find.text('Clear the route?'), findsOneWidget);
      await t.tap(find.widgetWithText(FilledButton, 'Clear'));
      await t.pumpAndSettle();
      expect(find.text('0 points, 0.00 km'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(find.text('YOUR RUN ROUTES (2)'), findsOneWidget);
      expect(b.calls.any((c) => c.startsWith('saveRoute')), isFalse);
    });

    testWidgets(
      'saving asks for a name, stores the points, and lists the new route',
      (t) async {
        final b = backendWithRoutes();
        final deps = depsWith(b, const [swiss]);
        await pumpMaps(t, b, deps: deps);
        await t.tap(find.text('Draw a route'));
        await t.pumpAndSettle();
        final s = t.state<MapsScreenState>(find.byType(MapsScreen));
        s.addDraftPoint(47.0, 8.0);
        s.addDraftPoint(47.01, 8.0);
        s.addDraftPoint(47.01, 8.01);
        await t.pumpAndSettle();
        await t.tap(find.widgetWithText(FilledButton, 'Save route'));
        await t.pumpAndSettle();
        expect(find.text('Save route'), findsWidgets);
        await t.enterText(find.byType(TextField).last, '   ');
        await t.tap(find.widgetWithText(FilledButton, 'Save'));
        await t.pumpAndSettle();
        expect(
          find.text('Give it a name.'),
          findsOneWidget,
          reason: 'validation is shown inside the dialog',
        );
        expect(b.calls.any((c) => c.startsWith('saveRoute')), isFalse);
        await t.enterText(find.byType(TextField).last, 'Morning loop');
        await t.tap(find.widgetWithText(FilledButton, 'Save'));
        await t.pumpAndSettle();
        expect(b.calls, contains('saveRoute:Morning loop:0:3'));
        expect(find.text('Route saved.'), findsOneWidget);
        expect(find.text('YOUR RUN ROUTES (3)'), findsOneWidget);
      },
    );

    testWidgets('a save error is shown and the drawing is kept', (t) async {
      final b = backendWithRoutes();
      await pumpMaps(t, b);
      await t.tap(find.text('Draw a route'));
      await t.pumpAndSettle();
      final s = t.state<MapsScreenState>(find.byType(MapsScreen));
      s.addDraftPoint(47.0, 8.0);
      s.addDraftPoint(47.01, 8.0);
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(FilledButton, 'Save route'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).last, 'x');
      b.failNext = BackendError('disk full');
      await t.tap(find.widgetWithText(FilledButton, 'Save'));
      await t.pumpAndSettle();
      expect(
        find.textContaining('Could not save the route: disk full'),
        findsOneWidget,
      );
      expect(find.text('2 points, 1.11 km'), findsOneWidget);
    });
  });

  group('layers, location and maps', () {
    testWidgets(
      'the layers sheet lists styles honestly and the installed map',
      (t) async {
        await pumpMaps(t, backendWithRoutes());
        await t.tap(find.byTooltip('Map layers and offline maps'));
        await t.pumpAndSettle();
        expect(find.text('Standard'), findsOneWidget);
        expect(
          find.textContaining('Standard follows light and dark'),
          findsOneWidget,
        );
        expect(find.text('Terrain'), findsOneWidget);
        expect(find.text('Satellite'), findsOneWidget);
        // No maps from a server here: the extra maps say what they need.
        expect(
          find.textContaining(
            'The whole world, Terrain and Satellite come from your server',
          ),
          findsOneWidget,
        );
        expect(find.text('swiss test'), findsOneWidget);
        expect(find.text('Routes'), findsOneWidget);
        expect(find.text('Add map file'), findsOneWidget);
      },
    );

    testWidgets('removing a map asks first and deletes the file', (t) async {
      final removed = <String>[];
      final b = backendWithRoutes();
      await pumpMaps(t, b, deps: depsWith(b, const [swiss], removed: removed));
      await t.tap(find.byTooltip('Map layers and offline maps'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Remove swiss test'));
      await t.pumpAndSettle();
      await t.tap(find.text('Keep'));
      await t.pumpAndSettle();
      expect(removed, isEmpty);
      await t.tap(find.byTooltip('Map layers and offline maps'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Remove swiss test'));
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(FilledButton, 'Remove'));
      await t.pumpAndSettle();
      expect(removed, [swiss.path]);
    });

    testWidgets('locate: no recent location is explained', (t) async {
      final b = backendWithRoutes();
      await pumpMaps(t, b);
      await t.tap(find.byTooltip('Show my location'));
      await t.pumpAndSettle();
      // No last place and no fresh fix either: said plainly.
      expect(
        find.textContaining('Could not find where you are'),
        findsOneWidget,
      );
    });

    testWidgets('locate: outside the map area is explained', (t) async {
      final b = backendWithRoutes()
        ..location = const PhoneLocation(48.5, 1.8, 30);
      await pumpMaps(t, b);
      await t.tap(find.byTooltip('Show my location'));
      await t.pumpAndSettle();
      expect(
        find.text('You are outside the area of this offline map.'),
        findsOneWidget,
      );
    });

    testWidgets('locate: permission off asks for it, and says so if refused', (
      t,
    ) async {
      final b = backendWithRoutes()
        ..permission = false
        ..locationError = BackendError('Location access is off for Waypoint');
      await pumpMaps(t, b);
      await t.tap(find.byTooltip('Show my location'));
      await t.pumpAndSettle();
      expect(b.calls, contains('requestPermissions'));
      expect(
        find.textContaining('Location access is off for Waypoint. Turn it on'),
        findsOneWidget,
      );
    });

    testWidgets('locate: inside the area works without a message', (t) async {
      final b = backendWithRoutes()
        ..location = const PhoneLocation(47.0, 8.0, 5);
      await pumpMaps(t, b);
      await t.tap(find.byTooltip('Show my location'));
      await t.pumpAndSettle();
      expect(find.textContaining('outside'), findsNothing);
      expect(find.textContaining('no recent location'), findsNothing);
    });
  });

  group('without an offline map', () {
    testWidgets('explains maps, still lists routes, and offers the next step', (
      t,
    ) async {
      final b = backendWithRoutes();
      await pumpMaps(t, b, regions: const []);
      expect(find.text('No offline map yet'), findsOneWidget);
      expect(find.text('Add map file'), findsOneWidget);
      expect(find.text('Lake loop'), findsOneWidget);
      expect(
        find.text('Draw a route'),
        findsNothing,
        reason: 'drawing needs a map',
      );
      expect(
        find.textContaining('nothing about where you go is sent anywhere'),
        findsOneWidget,
      );
    });

    testWidgets('adding a map file: success refreshes, error is shown', (
      t,
    ) async {
      final b = backendWithRoutes();
      var installed = <MapRegion>[];
      final deps = AppDeps(
        backend: b,
        maps: MapRegions(b, scan: (_) async => installed),
      );
      await pumpMaps(t, b, deps: deps);
      b.failNext = BackendError('That file is not a PMTiles map');
      await t.tap(find.text('Add map file'));
      await t.pumpAndSettle();
      expect(find.text('That file is not a PMTiles map'), findsOneWidget);
      installed = [swiss];
      b.importMapResult = 'swiss_test.pmtiles';
      await t.tap(find.text('Add map file'));
      await t.pumpAndSettle();
      // The screen switches to the full map layout once a map exists.
      expect(find.text('Search your routes'), findsOneWidget);
      expect(find.text('Draw a route'), findsOneWidget);
    });
  });

  group('tablet', () {
    testWidgets(
      'landscape: route list is a side panel beside the map, no bottom sheet',
      (t) async {
        await pumpMaps(t, backendWithRoutes(), size: const Size(1280, 800));
        expect(find.byType(WpSnapSheet), findsNothing);
        expect(find.text('YOUR RUN ROUTES (2)'), findsOneWidget);
        expect(find.text('Lake loop'), findsOneWidget);
        expect(find.text('Search your routes'), findsOneWidget);
      },
    );

    testWidgets('phone uses the bottom sheet', (t) async {
      await pumpMaps(t, backendWithRoutes());
      expect(find.byType(WpSnapSheet), findsOneWidget);
    });
  });

  group('route list sheet (three snaps)', () {
    // A 412 x 1400 window with no bottom inset: the sheet's top is at 140 (big, 0.9), 952
    // (medium, 0.32, where it opens) or 1204 (small, 0.14).
    double sheetTop(WidgetTester t) =>
        t.getTopLeft(find.byType(WpSnapSheet)).dy;

    testWidgets('opens at medium, with the three sizes it always had', (
      t,
    ) async {
      await pumpMaps(t, backendWithRoutes());
      expect(sheetTop(t), closeTo(952, 1));
      await t.dragFrom(Offset(206, sheetTop(t) + 12), const Offset(0, -1200));
      await t.pumpAndSettle();
      expect(sheetTop(t), closeTo(140, 1));
      await t.dragFrom(Offset(206, sheetTop(t) + 12), const Offset(0, 2000));
      await t.pumpAndSettle();
      expect(sheetTop(t), closeTo(1204, 1));
    });

    testWidgets('tapping the grab bar steps through the sizes', (t) async {
      await pumpMaps(t, backendWithRoutes());
      final tops = <double>[];
      for (var i = 0; i < 4; i++) {
        await t.tapAt(Offset(206, sheetTop(t) + 12));
        await t.pumpAndSettle();
        tops.add(sheetTop(t));
      }
      expect(tops[0], closeTo(140, 1), reason: 'medium to big');
      expect(tops[1], closeTo(952, 1), reason: 'back to medium');
      expect(tops[2], closeTo(1204, 1), reason: 'then small');
      expect(tops[3], closeTo(952, 1), reason: 'and medium again');
    });

    testWidgets('dragging the list itself moves the sheet until it is big', (
      t,
    ) async {
      await pumpMaps(t, backendWithRoutes());
      expect(find.text('Lake loop'), findsOneWidget);
      await t.dragFrom(const Offset(300, 1100), const Offset(0, -1200));
      await t.pumpAndSettle();
      expect(sheetTop(t), closeTo(140, 1));
    });

    testWidgets(
      'at big, pulling down on the list top hands the pull to the sheet',
      (t) async {
        await pumpMaps(t, backendWithRoutes());
        await t.tapAt(Offset(206, sheetTop(t) + 12));
        await t.pumpAndSettle();
        expect(sheetTop(t), closeTo(140, 1));
        await t.dragFrom(const Offset(300, 700), const Offset(0, 900));
        await t.pumpAndSettle();
        expect(
          sheetTop(t),
          greaterThan(900),
          reason: 'down to medium or small',
        );
      },
    );

    testWidgets(
      'with a bottom inset the sizes count only the part above the bar',
      (t) async {
        setSize(t, const Size(412, 1000));
        final deps = depsWith(backendWithRoutes(), const [swiss]);
        await t.pumpWidget(
          MaterialApp(
            theme: buildTheme(WaypointColors.light, Brightness.light),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                padding: const EdgeInsets.only(bottom: 100),
                viewPadding: const EdgeInsets.only(bottom: 100),
              ),
              child: child!,
            ),
            home: Scaffold(body: MapsScreen(deps: deps)),
          ),
        );
        await t.pumpAndSettle();
        // Medium = 100 + 0.32 * 900 of the height from the bottom: top at 1000 - 388.
        expect(sheetTop(t), closeTo(1000 - 388, 1));
      },
    );
  });

  group('Save as route from an activity', () {
    testWidgets('asks for a name and makes the route', (t) async {
      setSize(t, const Size(412, 3000));
      final b = FakeBackend()..items['a'] = sampleSummary();
      final deps = depsWith(b, const []);
      await t.pumpWidget(
        host(ActivityDetail(deps: deps, id: 'a', onDeleted: () {})),
      );
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('More actions'));
      await t.pumpAndSettle();
      await t.tap(find.text('Save as route'));
      await t.pumpAndSettle();
      expect(
        find.textContaining('The activity itself is not changed'),
        findsOneWidget,
      );
      await t.tap(find.widgetWithText(FilledButton, 'Save route'));
      await t.pumpAndSettle();
      expect(b.calls, contains('routeFromActivity:a:Morning run'));
      expect(
        find.text('Route saved. Find it in the Maps tab.'),
        findsOneWidget,
      );
      expect(deps.routesRevision.value, 1);
    });

    testWidgets('a failure is explained', (t) async {
      setSize(t, const Size(412, 3000));
      final b = FakeBackend()..items['a'] = sampleSummary();
      await t.pumpWidget(
        host(
          ActivityDetail(
            deps: depsWith(b, const []),
            id: 'a',
            onDeleted: () {},
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('More actions'));
      await t.pumpAndSettle();
      await t.tap(find.text('Save as route'));
      await t.pumpAndSettle();
      b.failNext = BackendError(
        'this activity has no GPS track to make a route from',
      );
      await t.tap(find.widgetWithText(FilledButton, 'Save route'));
      await t.pumpAndSettle();
      expect(
        find.text('this activity has no GPS track to make a route from'),
        findsOneWidget,
      );
    });
  });

  group('Route page', () {
    testWidgets(
      'shows numbers, explains unknown climb, shares and deletes with confirmation',
      (t) async {
        setSize(t, const Size(412, 2200));
        final b = FakeBackend();
        b.routeItems['r'] = sampleRoute(
          name: 'Flat drawn route',
          ascentM: null,
        );
        final deps = depsWith(b, const []);
        await t.pumpWidget(
          MaterialApp(
            theme: buildTheme(WaypointColors.light, Brightness.light),
            home: RoutePage(deps: deps, id: 'r'),
          ),
        );
        await t.pumpAndSettle();
        expect(find.text('Flat drawn route'), findsOneWidget);
        expect(find.text('Unknown'), findsOneWidget);
        expect(find.textContaining('no elevation data'), findsOneWidget);
        expect(find.textContaining('Route shape only'), findsOneWidget);

        await t.ensureVisible(find.text('Share GPX file'));
        await t.tap(find.text('Share GPX file'));
        await t.pumpAndSettle();
        expect(find.text('Share to an app'), findsOneWidget);
        await t.tap(find.text('Share to an app'));
        await t.pumpAndSettle();
        expect(b.calls, contains('prepareRouteFile:r'));
        expect(b.calls, contains('deliver:Route r.gpx:share'));

        await t.ensureVisible(find.text('Delete route'));
        await t.tap(find.text('Delete route'));
        await t.pumpAndSettle();
        await t.tap(find.text('Keep'));
        await t.pumpAndSettle();
        expect(b.routeItems, isNotEmpty);
        await t.tap(find.text('Delete route'));
        await t.pumpAndSettle();
        await t.tap(find.widgetWithText(FilledButton, 'Delete'));
        await t.pumpAndSettle();
        expect(b.routeItems, isEmpty);
        expect(deps.routesRevision.value, 1);
      },
    );
  });
}
