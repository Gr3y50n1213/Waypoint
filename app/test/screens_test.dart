import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/components.dart';
import 'package:waypoint_app/detail.dart';
import 'package:waypoint_app/log_screen.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/record_screen.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/you_screen.dart';

import 'support/fake_backend.dart';

Widget host(Widget child) => MaterialApp(
  theme: buildTheme(WaypointColors.light, Brightness.light),
  home: Scaffold(body: child),
);

void setSize(WidgetTester t, Size s) {
  t.view.physicalSize = s;
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
}

const fast = Duration(milliseconds: 100);

void main() {
  group('Record screen', () {
    testWidgets('auto-pause is explained in plain words', (t) async {
      setSize(t, const Size(412, 915));
      final b = FakeBackend()
        ..live = const LiveStatus(
          state: RunState.autoPaused,
          distanceM: 100,
          elapsedMs: 60000,
          movingMs: 30000,
          points: 30,
          laps: 0,
        );
      await t.pumpWidget(
        host(
          RecordScreen(
            deps: AppDeps(backend: b),
            pollEvery: fast,
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.textContaining('Auto-paused'), findsOneWidget);
    });

    testWidgets(
      'unfinished recording offers continue, save, or discard (with confirmation)',
      (t) async {
        setSize(t, const Size(412, 915));
        final b = FakeBackend()
          ..pendingRecovery = const PendingRecovery(
            startMs: 1767254400000,
            points: 1234,
            sport: 0,
            droppedBytes: 7,
          );
        await t.pumpWidget(
          host(
            RecordScreen(
              deps: AppDeps(backend: b),
              pollEvery: fast,
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(find.text('An unfinished recording was found'), findsOneWidget);
        expect(find.textContaining('1234 saved points'), findsOneWidget);
        expect(find.textContaining('skipped'), findsOneWidget);

        await t.tap(find.text('Discard'));
        await t.pumpAndSettle();
        await t.tap(find.text('Keep it'));
        await t.pumpAndSettle();
        expect(b.calls, isNot(contains('discardPending')));

        await t.tap(find.text('Save what was recorded'));
        await t.pumpAndSettle(const Duration(seconds: 1));
        expect(b.calls, contains('savePending:-'));
        expect(b.items.values.single.name, 'Run (recovered)');
        expect(find.text('An unfinished recording was found'), findsNothing);
      },
    );

    testWidgets('discard really discards after confirmation', (t) async {
      setSize(t, const Size(412, 915));
      final b = FakeBackend()
        ..pendingRecovery = const PendingRecovery(
          startMs: 1767254400000,
          points: 5,
          sport: 0,
          droppedBytes: 0,
        );
      await t.pumpWidget(
        host(
          RecordScreen(
            deps: AppDeps(backend: b),
            pollEvery: fast,
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Discard'));
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(FilledButton, 'Discard'));
      await t.pumpAndSettle(const Duration(seconds: 1));
      expect(b.calls, contains('discardPending'));
      expect(find.text('An unfinished recording was found'), findsNothing);
    });

    testWidgets('continue recording resumes the session', (t) async {
      setSize(t, const Size(412, 915));
      final b = FakeBackend()
        ..pendingRecovery = const PendingRecovery(
          startMs: 1767254400000,
          points: 600,
          sport: 1,
          droppedBytes: 0,
        );
      await t.pumpWidget(
        host(
          RecordScreen(
            deps: AppDeps(backend: b),
            pollEvery: fast,
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Continue recording'));
      await t.pumpAndSettle(const Duration(seconds: 1));
      expect(b.calls, contains('recover'));
      expect(find.text('Recording'), findsOneWidget);
    });
  });

  group('Log and detail', () {
    testWidgets('empty state tells you what to do', (t) async {
      setSize(t, const Size(412, 915));
      await t.pumpWidget(
        host(LogScreen(deps: AppDeps(backend: FakeBackend()))),
      );
      await t.pumpAndSettle();
      expect(find.textContaining('Nothing here yet'), findsOneWidget);
      await t.tap(find.byTooltip('Add an activity'));
      await t.pumpAndSettle();
      expect(find.text('Import a GPX, TCX or FIT file'), findsOneWidget);
    });

    testWidgets(
      'lists activities with data warnings; opens detail on a phone',
      (t) async {
        setSize(t, const Size(412, 915));
        final b = FakeBackend();
        b.items['a'] = sampleSummary();
        b.items['b'] = sampleSummary(
          name: 'Suspicious ride',
          sport: 'ride',
          quality: ['gps_jump'],
          records: const [],
        );
        await t.pumpWidget(host(LogScreen(deps: AppDeps(backend: b))));
        await t.pumpAndSettle();
        await t.tap(find.bySemanticsLabel('List'));
        await t.pumpAndSettle();
        await t.scrollUntilVisible(
          find.text('Morning run'),
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        expect(find.bySemanticsLabel(RegExp('Data warning')), findsOneWidget);
        await t.tap(find.text('Morning run'));
        await t.pumpAndSettle();
        expect(find.text('Back'), findsOneWidget);
        expect(find.text('10.20 km'), findsOneWidget, reason: 'on the map');
        expect(find.text('Elapsed'), findsOneWidget);
        await t.scrollUntilVisible(
          find.text('Distance from GPS'),
          200,
          scrollable: find.byType(Scrollable).last,
        );
        expect(find.text('Distance from GPS'), findsOneWidget);
      },
    );

    testWidgets('flagged data shows a warning in words and no records', (
      t,
    ) async {
      setSize(t, const Size(412, 1400));
      final b = FakeBackend();
      b.items['b'] = sampleSummary(
        sport: 'ride',
        quality: ['gps_jump'],
        records: const [],
      );
      await t.pumpWidget(
        host(
          ActivityDetail(
            deps: AppDeps(backend: b),
            id: 'b',
            onDeleted: () {},
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(
        find.textContaining('Data warning: The track jumps'),
        findsOneWidget,
      );
      // A small note that can be dismissed, and stays dismissed for this activity.
      await t.tap(find.byTooltip('Dismiss'));
      await t.pumpAndSettle();
      expect(find.textContaining('Data warning'), findsNothing);
      expect(b.prefs['warn.hide.b'], '1');
      expect(find.textContaining('best effort'), findsNothing);
      expect(find.textContaining('km/h'), findsWidgets);
      await t.tap(find.text('Charts'));
      await t.pumpAndSettle();
      expect(
        find.text('Speed'),
        findsOneWidget,
        reason: 'rides show speed, not pace',
      );
      expect(find.text('Pace'), findsNothing);
    });

    testWidgets('units switch between metric and imperial', (t) async {
      setSize(t, const Size(412, 1400));
      final b = FakeBackend()..items['a'] = sampleSummary();
      final deps = AppDeps(backend: b);
      await t.pumpWidget(
        host(ActivityDetail(deps: deps, id: 'a', onDeleted: () {})),
      );
      await t.pumpAndSettle();
      expect(find.text('10.20 km'), findsOneWidget);
      expect(find.textContaining('85', findRichText: true), findsWidgets);
      deps.settings.imperial = true;
      await t.pumpAndSettle();
      expect(find.text('6.34 mi'), findsOneWidget);
      expect(find.textContaining('279', findRichText: true), findsWidgets);
    });

    testWidgets('split table, charts and records are present', (t) async {
      setSize(t, const Size(412, 2400));
      // Half an hour at 150 to 155 bpm: moderate for the standard maximum of 190.
      final b = FakeBackend()
        ..items['a'] = sampleSummary(
          hrSeconds: [for (var i = 0; i < 32; i++) i == 18 ? 1800.0 : 0.0],
        );
      await t.pumpWidget(
        host(
          ActivityDetail(
            deps: AppDeps(backend: b),
            id: 'a',
            onDeleted: () {},
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.textContaining('best effort'), findsOneWidget);
      expect(find.text('10 km'), findsOneWidget);
      await t.tap(find.text('Charts'));
      await t.pumpAndSettle();
      expect(find.text('Elevation'), findsOneWidget);
      expect(find.text('Heart rate'), findsWidgets);
      expect(find.bySemanticsLabel(RegExp('Elevation chart')), findsOneWidget);
      expect(find.text('Heart-rate zones'), findsOneWidget);
      expect(find.textContaining('30:00'), findsWidgets);
      expect(
        find.textContaining('a standard maximum of 190 bpm'),
        findsOneWidget,
      );
      await t.tap(find.text('Splits'));
      await t.pumpAndSettle();
      expect(find.text('Fastest'), findsOneWidget);
    });

    testWidgets(
      'export buttons call share; delete asks first and updates the log',
      (t) async {
        setSize(t, const Size(412, 2400));
        final b = FakeBackend()..items['a'] = sampleSummary();
        final deps = AppDeps(backend: b);
        var deleted = false;
        await t.pumpWidget(
          host(
            ActivityDetail(
              deps: deps,
              id: 'a',
              onDeleted: () => deleted = true,
            ),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.byTooltip('More actions'));
        await t.pumpAndSettle();
        await t.tap(find.text('Export FIT file'));
        await t.pumpAndSettle();
        // The share sheet opens (ADR 0025); Share to an app makes the file and hands it on.
        await t.tap(find.text('Share to an app'));
        await t.pumpAndSettle();
        expect(b.calls, contains('prepareActivityFile:a:fit'));
        expect(
          b.calls.where(
            (c) => c.startsWith('deliver:') && c.endsWith(':share'),
          ),
          isNotEmpty,
        );
        expect(find.text('Share to an app'), findsNothing, reason: 'closed');

        await t.tap(find.byTooltip('More actions'));
        await t.pumpAndSettle();
        await t.tap(find.text('Delete'));
        await t.pumpAndSettle();
        await t.tap(find.text('Keep'));
        await t.pumpAndSettle();
        expect(b.items, isNotEmpty);
        await t.tap(find.byTooltip('More actions'));
        await t.pumpAndSettle();
        await t.tap(find.text('Delete'));
        await t.pumpAndSettle();
        await t.tap(find.widgetWithText(FilledButton, 'Delete'));
        await t.pumpAndSettle();
        expect(b.items, isEmpty);
        expect(deleted, isTrue);
        expect(deps.logRevision.value, 1);
      },
    );

    testWidgets('import: cancel does nothing, success adds the activity', (
      t,
    ) async {
      setSize(t, const Size(412, 915));
      final b = FakeBackend();
      await t.pumpWidget(host(LogScreen(deps: AppDeps(backend: b))));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Add an activity'));
      await t.pumpAndSettle();
      await t.tap(find.text('Import a GPX, TCX or FIT file'));
      await t.pumpAndSettle();
      expect(find.textContaining('Nothing here yet'), findsOneWidget);

      b.importResult = 'imp-1';
      await t.tap(find.byTooltip('Add an activity'));
      await t.pumpAndSettle();
      await t.tap(find.text('Import a GPX, TCX or FIT file'));
      await t.pumpAndSettle();
      await t.tap(find.bySemanticsLabel('List'));
      await t.pumpAndSettle();
      expect(find.text('Imported ride'), findsOneWidget);
    });

    testWidgets('import failure is explained', (t) async {
      setSize(t, const Size(412, 915));
      final b = FakeBackend();
      await t.pumpWidget(host(LogScreen(deps: AppDeps(backend: b))));
      await t.pumpAndSettle();
      b.failNext = BackendError(
        'unsupported file type (use .gpx, .tcx or .fit)',
      );
      await t.tap(find.byTooltip('Add an activity'));
      await t.pumpAndSettle();
      await t.tap(find.text('Import a GPX, TCX or FIT file'));
      await t.pumpAndSettle();
      expect(
        find.textContaining('Import failed: unsupported file type'),
        findsOneWidget,
      );
    });

    testWidgets('tablet landscape shows list and detail side by side', (
      t,
    ) async {
      setSize(t, const Size(1280, 800));
      final b = FakeBackend()
        ..items['a'] = sampleSummary()
        ..items['b'] = sampleSummary(
          name: 'Older ride',
          sport: 'ride',
        ); // listed second
      await t.pumpWidget(host(LogScreen(deps: AppDeps(backend: b))));
      await t.pumpAndSettle();
      await t.tap(find.bySemanticsLabel('List'));
      await t.pumpAndSettle();
      // The detail pane opens on the newest activity instead of staying empty: its name is
      // on the list card and again in the detail beside it.
      expect(find.text('Overview'), findsOneWidget);
      expect(find.text('Morning run'), findsNWidgets(2));
      expect(find.text('Older ride'), findsOneWidget);
      // Choosing the other one shows it instead.
      await t.tap(find.text('Older ride'));
      await t.pumpAndSettle();
      expect(find.text('Older ride'), findsNWidgets(2));
      expect(find.text('Morning run'), findsOneWidget);
    });

    testWidgets(
      'tablet landscape: the activity pane starts under the Log header, so its Share works',
      (t) async {
        setSize(t, const Size(1280, 800));
        final b = FakeBackend()..items['a'] = sampleSummary();
        await t.pumpWidget(host(LogScreen(deps: AppDeps(backend: b))));
        await t.pumpAndSettle();
        await t.tap(find.bySemanticsLabel('List'));
        await t.pumpAndSettle();
        final share = find.widgetWithText(FloatingAction, 'Share');
        expect(share, findsOneWidget);
        // Below the Log switcher, not behind Search and Add at the top.
        final switcher = t.getRect(find.text('Activities').first);
        expect(t.getRect(share).top, greaterThan(switcher.bottom));
        expect(share.hitTestable(), findsOneWidget);
        await t.tap(share);
        await t.pumpAndSettle();
        expect(find.text('Picture'), findsOneWidget, reason: 'the share page');
      },
    );
  });

  group('You', () {
    testWidgets('unit toggle and honest storage text', (t) async {
      setSize(t, const Size(412, 915));
      final deps = AppDeps(backend: FakeBackend());
      await t.pumpWidget(host(YouScreen(deps: deps)));
      await t.pumpAndSettle();
      expect(find.textContaining('no account yet'), findsOneWidget);
      // Settings are behind the gear.
      expect(find.text('Units'), findsNothing);
      await t.tap(find.byTooltip('Settings'));
      await t.pumpAndSettle();
      await t.tap(find.text('Units'));
      await t.pumpAndSettle();
      await t.tap(find.textContaining('Imperial'));
      await t.pumpAndSettle();
      expect(deps.settings.imperial, isTrue);
      expect(
        find.text('Imperial'),
        findsOneWidget,
        reason: 'the row shows the choice',
      );
      await t.scrollUntilVisible(
        find.text('Backup'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Backup'));
      await t.pumpAndSettle();
      expect(
        find.textContaining('you uninstall the app or clear its data'),
        findsOneWidget,
      );
      await t.tap(find.byTooltip('Back'));
      await t.pumpAndSettle();
      await t.scrollUntilVisible(
        find.text('Privacy center'),
        -200,
        scrollable: find.byType(Scrollable).last,
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Privacy center'));
      await t.pumpAndSettle();
      expect(find.text('Only you'), findsOneWidget);
      await t.ensureVisible(find.text('What can the server see?'));
      await t.pumpAndSettle();
      await t.tap(find.text('What can the server see?'));
      await t.pumpAndSettle();
      expect(
        find.textContaining('locked on this phone before they are sent'),
        findsOneWidget,
      );
    });
  });
}
