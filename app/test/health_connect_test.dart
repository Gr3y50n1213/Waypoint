import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_controls.dart';
import 'package:waypoint_app/health_connect_page.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

final now = DateTime(2026, 11, 7, 18);

HealthWorkout workout(
  String id,
  int day, {
  String title = '',
  String app = 'Samsung Health',
  String sport = 'run',
  String route = 'none',
}) => HealthWorkout(
  route: route,
  id: id,
  startMs: DateTime(2026, 11, day, 7).millisecondsSinceEpoch,
  endMs: DateTime(2026, 11, day, 7, 32).millisecondsSinceEpoch,
  sport: sport,
  title: title,
  app: app,
);

Future<AppDeps> show(WidgetTester t, FakeBackend b) async {
  t.view.physicalSize = const Size(412, 1400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final d = AppDeps(backend: b);
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: HealthConnectPage(deps: d, now: () => now),
    ),
  );
  await t.pumpAndSettle();
  return d;
}

void main() {
  testWidgets(
    'not on the phone: says it is a separate app, where to get it, and what happens next',
    (t) async {
      final b = FakeBackend()..health = 'missing';
      await show(t, b);
      expect(find.textContaining('a separate app from Google'), findsOneWidget);
      expect(
        find.textContaining('Install it from Google Play'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Waypoint looks again when you come back'),
        findsOneWidget,
      );
      await t.tap(find.text('Get Health Connect on Google Play'));
      expect(b.calls, contains('healthInstall'));
    },
  );

  testWidgets('installed but too old: asks for an update, not an install', (
    t,
  ) async {
    final b = FakeBackend()..health = 'update';
    await show(t, b);
    expect(
      find.textContaining('needs an update from Google Play'),
      findsOneWidget,
    );
    expect(find.text('Update on Google Play'), findsOneWidget);
  });

  testWidgets('Google Play does not open: says what to do instead', (t) async {
    final b = FakeBackend()
      ..health = 'missing'
      ..hcInstallOpens = false;
    await show(t, b);
    await t.tap(find.text('Get Health Connect on Google Play'));
    await t.pumpAndSettle();
    expect(find.textContaining('Google Play did not open'), findsOneWidget);
    // The rest of the page stays.
    expect(find.text('Get Health Connect on Google Play'), findsOneWidget);
  });

  testWidgets('this phone cannot have it: says why', (t) async {
    final b = FakeBackend()..health = 'none';
    await show(t, b);
    expect(find.textContaining('needs Android 9 or newer'), findsOneWidget);
  });

  testWidgets(
    'the question did not open: a plain message above the page, which stays, and a way out',
    (t) async {
      final b = FakeBackend()
        ..failNext = BackendError(
          'No Activity found to handle Intent { act=androidx.activity.result.contract.action.REQUEST_PERMISSIONS (has extras) }',
        );
      await show(t, b);
      await t.tap(find.text('Connect Health Connect'));
      await t.pumpAndSettle();
      expect(find.textContaining('No Activity'), findsNothing);
      expect(find.textContaining('question did not open'), findsOneWidget);
      // The page is still there under it.
      expect(find.text('Connect Health Connect'), findsOneWidget);
      // Coming back to the app does not wipe it before it is read.
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(find.textContaining('question did not open'), findsOneWidget);
    },
  );

  testWidgets(
    'Health Connect allows nothing (or never asks): says so, and opens Health Connect',
    (t) async {
      final b = FakeBackend()..healthAllowOnRequest = const [];
      await show(t, b);
      await t.tap(find.text('Connect Health Connect'));
      await t.pumpAndSettle();
      expect(
        find.textContaining('Android stops asking after two refusals'),
        findsOneWidget,
      );
      await t.tap(find.text('Open Health Connect'));
      await t.pumpAndSettle();
      expect(b.calls, contains('healthManage'));
    },
  );

  testWidgets(
    'where Health Connect cannot share routes, no Allow routes button that would do nothing',
    (t) async {
      final b = FakeBackend()
        ..healthAllowed = const [HealthConnectPage.exercise]
        ..healthList = [workout('w1', 6, route: 'blocked')]
        ..hcRoutesPossible = false;
      await show(t, b);
      expect(
        find.textContaining(
          'shares a route only with the app that recorded it',
        ),
        findsOneWidget,
      );
      expect(find.text('Allow routes'), findsNothing);
      // A fresh page: Health Connect updated.
      b.hcRoutesPossible = true;
      await t.pumpWidget(const SizedBox());
      await show(t, b);
      expect(find.text('Allow routes'), findsOneWidget);
    },
  );

  testWidgets('Waypoint in Health Connect opens its page there', (t) async {
    final b = FakeBackend();
    await show(t, b);
    final open = find.widgetWithText(WpButton, 'Open');
    await t.ensureVisible(open);
    await t.tap(open);
    await t.pumpAndSettle();
    expect(b.calls, contains('healthManage'));
    b.hcManageOpens = false;
    await t.tap(open);
    await t.pumpAndSettle();
    expect(find.textContaining('Health Connect did not open'), findsOneWidget);
  });

  testWidgets(
    'before connecting: what it reads and that it stays here, then Connect',
    (t) async {
      final b = FakeBackend()
        ..healthList = [workout('w1', 6)]
        ..healthAllowOnRequest = const [
          HealthConnectPage.exercise,
          HealthConnectPage.routes,
        ];
      await show(t, b);
      expect(find.textContaining('stays on this phone'), findsOneWidget);
      expect(
        find.textContaining('Nothing is written to Health Connect'),
        findsOneWidget,
      );
      await t.tap(find.text('Connect Health Connect'));
      await t.pumpAndSettle();
      expect(b.calls, contains('healthRequest'));
      expect(find.text('Run from Samsung Health'), findsOneWidget);
    },
  );

  testWidgets(
    'connected: new workouts chosen, imported ones marked, and they come in once',
    (t) async {
      final b = FakeBackend()
        ..healthAllowed = const [
          HealthConnectPage.exercise,
          HealthConnectPage.routes,
        ]
        ..healthList = [
          workout('w2', 7, title: 'Evening ride', app: 'Fitbit', sport: 'ride'),
          workout('w1', 6),
        ]
        ..imported.add('hc:w1');
      final d = await show(t, b);
      final before = d.logRevision.value;
      expect(find.text('Evening ride'), findsOneWidget);
      expect(find.text('In your Log'), findsOneWidget);
      await t.tap(find.text('Add 1 workout to your Log'));
      await t.pumpAndSettle();
      expect(b.calls.where((c) => c.startsWith('healthImport:')), [
        'healthImport:w2',
      ]);
      expect(find.text('Added 1 to your Log.'), findsOneWidget);
      expect(find.text('In your Log'), findsNWidgets(2));
      expect(
        d.logRevision.value,
        greaterThan(before),
        reason: 'the Log shows it',
      );
    },
  );

  testWidgets('a workout can be left out', (t) async {
    final b = FakeBackend()
      ..healthAllowed = const [
        HealthConnectPage.exercise,
        HealthConnectPage.routes,
      ]
      ..healthList = [workout('w2', 7), workout('w1', 6)];
    await show(t, b);
    expect(find.text('Add 2 workouts to your Log'), findsOneWidget);
    await t.tap(find.text('Run from Samsung Health').first);
    await t.pump();
    expect(find.text('Add 1 workout to your Log'), findsOneWidget);
  });

  testWidgets(
    'workouts whose route is not shared: says how many, and offers Allow routes',
    (t) async {
      final b = FakeBackend()
        ..healthAllowed = const [HealthConnectPage.exercise]
        ..healthList = [
          workout('w1', 6, route: 'blocked'),
          workout('w2', 5, route: 'blocked'),
          workout('w3', 4, route: 'yes'),
        ];
      await show(t, b);
      expect(
        find.textContaining(
          '2 workouts have a route that Health Connect does not share',
        ),
        findsOneWidget,
      );
      expect(find.text('Allow routes'), findsOneWidget);
      // The one whose route comes with it says so.
      expect(find.textContaining('with route'), findsOneWidget);
    },
  );

  testWidgets(
    'workouts recorded without a route (a band, say): nothing to fix, no note',
    (t) async {
      final b = FakeBackend()
        ..healthAllowed = const [HealthConnectPage.exercise]
        ..healthList = [workout('w1', 6), workout('w2', 5)];
      await show(t, b);
      expect(find.textContaining('without their map'), findsNothing);
      expect(find.textContaining('does not share'), findsNothing);
      expect(find.text('Allow routes'), findsNothing);
    },
  );

  testWidgets('nothing synced yet: says where workouts come from', (t) async {
    final b = FakeBackend()
      ..healthAllowed = const [
        HealthConnectPage.exercise,
        HealthConnectPage.routes,
      ];
    await show(t, b);
    expect(find.textContaining('No workouts from other apps'), findsOneWidget);
  });

  group('saving to Health Connect', () {
    Future<FakeBackend> showSaving(WidgetTester t, {FakeBackend? fake}) async {
      final b = fake ?? FakeBackend();
      await show(t, b);
      t.view.physicalSize = const Size(412, 2400);
      await t.pumpAndSettle();
      return b;
    }

    bool switchOn(WidgetTester t, String label) => t
        .widget<Switch>(
          find.descendant(
            of: find.ancestor(
              of: find.text(label),
              matching: find.byType(MergeSemantics),
            ),
            matching: find.byType(Switch),
          ),
        )
        .value;

    testWidgets('off unless turned on, and the route is a separate choice', (
      t,
    ) async {
      final b = await showSaving(t);
      expect(
        find.textContaining(
          RegExp('save to health connect', caseSensitive: false),
        ),
        findsOneWidget,
      );
      expect(switchOn(t, 'Save your recordings there'), isFalse);
      expect(switchOn(t, 'Include the route'), isFalse);
      // The route cannot be chosen while saving is off.
      await t.tap(find.text('Include the route'));
      await t.pumpAndSettle();
      expect(b.calls.any((c) => c.startsWith('healthWrite')), isFalse);
    });

    testWidgets('turning it on asks Health Connect first, without the route', (
      t,
    ) async {
      final b = await showSaving(t);
      await t.tap(find.text('Save your recordings there'));
      await t.pumpAndSettle();
      expect(b.calls, contains('healthWriteRequest:false'));
      expect(b.calls, contains('healthWriteSet:true:false'));
      expect(switchOn(t, 'Save your recordings there'), isTrue);
      expect(switchOn(t, 'Include the route'), isFalse);
    });

    testWidgets('Health Connect says no: saving stays off and says why', (
      t,
    ) async {
      final b = await showSaving(
        t,
        fake: FakeBackend()..healthWriteAllowOnRequest = false,
      );
      await t.tap(find.text('Save your recordings there'));
      await t.pumpAndSettle();
      expect(b.calls, contains('healthWriteSet:false:false'));
      expect(switchOn(t, 'Save your recordings there'), isFalse);
      expect(find.textContaining('did not allow saving'), findsOneWidget);
    });

    testWidgets(
      'the route asks for its own permission; refused, saving goes on without it',
      (t) async {
        final b = await showSaving(
          t,
          fake: FakeBackend()..healthRouteAllowOnRequest = false,
        );
        await t.tap(find.text('Save your recordings there'));
        await t.pumpAndSettle();
        await t.tap(find.text('Include the route'));
        await t.pumpAndSettle();
        expect(b.calls, contains('healthWriteRequest:true'));
        expect(switchOn(t, 'Save your recordings there'), isTrue);
        expect(switchOn(t, 'Include the route'), isFalse);
        expect(find.textContaining('without the route'), findsOneWidget);
      },
    );

    testWidgets('turning it off stops it at once', (t) async {
      final b = await showSaving(
        t,
        fake: FakeBackend()
          ..healthWrite = const HealthWrite(
            on: true,
            route: true,
            allowed: true,
            routeAllowed: true,
          ),
      );
      expect(switchOn(t, 'Include the route'), isTrue);
      await t.tap(find.text('Save your recordings there'));
      await t.pumpAndSettle();
      expect(b.calls, contains('healthWriteSet:false:false'));
      expect(b.calls.any((c) => c.startsWith('healthWriteRequest')), isFalse);
      expect(switchOn(t, 'Include the route'), isFalse);
    });
  });
}
