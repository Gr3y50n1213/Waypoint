import 'dart:async';
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/design/wp_layout.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/components.dart';
import 'package:waypoint_app/design/wp_navigation.dart';
import 'package:waypoint_app/finish_view.dart';
import 'package:waypoint_app/format.dart';
import 'package:waypoint_app/main.dart';
import 'package:waypoint_app/manual_entry_page.dart';
import 'package:waypoint_app/live_fields.dart' show rideLiveFields;
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/record_screen.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

Widget host(Widget child) => MaterialApp(
  theme: buildTheme(WaypointColors.light, Brightness.light),
  home: Scaffold(body: child),
);

void setSize(WidgetTester t, Size s) {
  t.view.physicalSize = s;
  t.view.devicePixelRatio = 1.0;
  addTearDown(() {
    t.view.reset();
    t.view.resetDisplayFeatures();
  });
}

const phone = Size(412, 915);
const fast = Duration(milliseconds: 100);
const moving = LiveStatus(
  state: RunState.moving,
  distanceM: 5230,
  elapsedMs: 1805000,
  movingMs: 1790000,
  points: 900,
  laps: 1,
  lastHr: 148,
);

Future<void> pumpRecord(WidgetTester t, FakeBackend b, {AppDeps? deps}) async {
  await t.pumpWidget(
    host(
      RecordScreen(
        deps: deps ?? AppDeps(backend: b),
        pollEvery: fast,
      ),
    ),
  );
  await t.pumpAndSettle();
}

/// The one big Start (its label names the sport: "Start run").
Finder startButton() =>
    find.bySemanticsLabel(RegExp(r'^(Start|Allow location and start) '));

/// Pauses the recording, then holds Finish, as a person would.
Future<void> holdFinish(WidgetTester t, {bool pauseFirst = true}) async {
  if (pauseFirst) {
    await t.tap(find.bySemanticsLabel('Pause'));
    await t.pumpAndSettle(const Duration(seconds: 1));
  }
  await t.longPress(find.text('Finish'));
  await t.pumpAndSettle(const Duration(seconds: 3));
}

void main() {
  group('Record, before you start', () {
    testWidgets(
      'shows the chosen sport large, a row of sports with More, and one Start',
      (t) async {
        setSize(t, phone);
        await pumpRecord(t, FakeBackend());
        expect(startButton(), findsOneWidget);
        expect(
          find.text('Run'),
          findsNWidgets(2),
          reason: 'large and in the row',
        );
        final row = [
          for (final n in ['Ride', 'Walk', 'More']) t.getCenter(find.text(n)),
        ];
        for (final p in row) {
          expect(p.dy, closeTo(row.first.dy, 1), reason: 'one row');
        }
        expect(row.first.dx, lessThan(row.last.dx));
        expect(find.bySemanticsLabel('More sports'), findsOneWidget);
        expect(find.text('Add manually'), findsOneWidget);
        // Options, Start and Sensor share one centre line.
        final start = t.getCenter(startButton()).dy;
        final options = t.getCenter(find.bySemanticsLabel('Run options')).dy;
        expect(options, closeTo(start, 1));
        expect(t.takeException(), isNull);
      },
    );

    testWidgets('the ready check shows GPS, sensor, map and battery', (
      t,
    ) async {
      setSize(t, phone);
      final ok = FakeBackend()..battery = 82;
      await pumpRecord(t, ok);
      expect(find.bySemanticsLabel('GPS, Ready'), findsOneWidget);
      expect(find.bySemanticsLabel('Sensor, None'), findsOneWidget);
      expect(find.bySemanticsLabel('Map, Online'), findsOneWidget);
      expect(find.bySemanticsLabel('Battery, 82%'), findsOneWidget);
      await t.tap(find.bySemanticsLabel('Sensor, None'));
      await t.pumpAndSettle();
      expect(find.text('Find a sensor'), findsOneWidget);
    });

    testWidgets(
      'the ready check shows a connected strap, low battery and missing location',
      (t) async {
        setSize(t, phone);
        final b = FakeBackend(permission: false)
          ..battery = 15
          ..hr = const HrStatus('connected', 'Polar H10', 71);
        await pumpRecord(t, b);
        expect(find.bySemanticsLabel('GPS, Location off'), findsOneWidget);
        expect(find.bySemanticsLabel('Sensor, Polar H10'), findsOneWidget);
        expect(find.bySemanticsLabel('Battery, 15%'), findsOneWidget);
      },
    );

    testWidgets('Start asks for location first and never starts without it', (
      t,
    ) async {
      setSize(t, phone);
      final b = FakeBackend(permission: false);
      await pumpRecord(t, b);
      expect(
        find.bySemanticsLabel('Allow location and start run'),
        findsOneWidget,
      );
      await t.tap(startButton());
      await t.pumpAndSettle();
      expect(b.calls, contains('requestPermissions'));
      expect(b.calls.any((c) => c.startsWith('start')), isFalse);
      expect(find.textContaining('needs location access'), findsOneWidget);
    });

    testWidgets(
      'choosing a sport, then Start, starts it and moves it to the front',
      (t) async {
        setSize(t, phone);
        final b = FakeBackend();
        final deps = AppDeps(backend: b);
        await deps.init();
        await pumpRecord(t, b, deps: deps);
        await t.tap(find.bySemanticsLabel('Ride'));
        await t.pumpAndSettle();
        expect(
          find.text('Ride'),
          findsNWidgets(2),
          reason: 'Ride is now large',
        );
        await t.tap(startButton());
        await t.pumpAndSettle(const Duration(seconds: 1));
        expect(b.calls, contains('start:1'));
        expect(deps.settings.recentSports.take(3).toList(), [1, 0, 2]);
        expect(
          b.prefs['recent'],
          startsWith('1,0,2'),
          reason: 'the order is saved on the phone',
        );
      },
    );

    testWidgets('an error from the phone is shown', (t) async {
      setSize(t, phone);
      final b = FakeBackend();
      await pumpRecord(t, b);
      b.failNext = BackendError('GPS is turned off');
      await t.tap(startButton());
      await t.pumpAndSettle(const Duration(seconds: 1));
      expect(find.text('GPS is turned off'), findsOneWidget);
    });

    testWidgets('glove-friendly mode makes Start bigger', (t) async {
      setSize(t, phone);
      await pumpRecord(t, FakeBackend());
      final normal = t.getSize(startButton()).height;
      final deps = AppDeps(backend: FakeBackend())..settings.gloveMode = true;
      await pumpRecord(t, FakeBackend(), deps: deps);
      expect(t.getSize(startButton()).height, greaterThan(normal + 20));
      expect(t.takeException(), isNull);
    });

    testWidgets('Add manually opens manual entry', (t) async {
      setSize(t, phone);
      await pumpRecord(t, FakeBackend());
      await t.tap(find.text('Add manually'));
      await t.pumpAndSettle();
      expect(find.byType(ManualEntryPage), findsOneWidget);
    });

    // Found on a phone: the options sheet ran off the bottom of a small screen.
    testWidgets(
      'Options opens the chosen sport\'s options, and fits a small phone',
      (t) async {
        setSize(t, const Size(360, 640));
        await pumpRecord(t, FakeBackend());
        await t.tap(find.text('Options').first);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.text('Run options'), findsOneWidget);
        expect(find.text('Auto-pause'), findsOneWidget);
        expect(find.text('Sound cues'), findsOneWidget);
        await t.scrollUntilVisible(
          find.text('Interval workout'),
          100,
          scrollable: find.byType(Scrollable).last,
        );
        expect(find.text('Interval workout'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  });

  group('sport options', () {
    Future<void> openOptions(WidgetTester t) async {
      await t.tap(find.text('Options').first);
      await t.pumpAndSettle();
    }

    testWidgets('options are saved per sport and used when recording starts', (
      t,
    ) async {
      setSize(t, const Size(412, 1100));
      final b = FakeBackend();
      final deps = AppDeps(backend: b);
      await deps.init();
      deps.settings.imperial = true;
      await pumpRecord(t, b, deps: deps);
      await openOptions(t);
      await t.tap(find.text('Auto-pause'));
      await t.pumpAndSettle();
      await t.tap(find.text('Sound cues'));
      await t.pumpAndSettle();
      expect(b.prefs['opt.0'], 'a0;c0;s1');
      expect(find.textContaining('Every mile'), findsOneWidget);
      // Close the sheet and start a run.
      await t.tapAt(const Offset(200, 40));
      await t.pumpAndSettle();
      await t.tap(startButton());
      await t.pump(const Duration(seconds: 1));
      expect(b.calls, contains('start:0'));
      expect(b.startOptions, (autoPause: false, cues: true, imperial: true));
      // Ride keeps its own (default) options, which show speed.
      expect(
        deps.settings.optionsFor(1),
        const SportOptions().copyWith(fields: rideLiveFields),
      );
    });

    testWidgets('a countdown runs before recording and can be cancelled', (
      t,
    ) async {
      setSize(t, const Size(412, 1100));
      final b = FakeBackend();
      final deps = AppDeps(backend: b)
        ..settings.setOptions(0, const SportOptions(countdownS: 3));
      await pumpRecord(t, b, deps: deps);
      await t.tap(startButton());
      await t.pump();
      expect(find.text('Run starts in'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      await t.pump(const Duration(seconds: 1));
      expect(find.text('2'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pump(const Duration(seconds: 3));
      // A moment more: the countdown has faded out (Record's views fade through).
      await t.pump(const Duration(milliseconds: 400));
      expect(b.calls.where((c) => c.startsWith('start:')), isEmpty);
      expect(find.text('Run starts in'), findsNothing);

      // Again, letting it run out: recording starts at zero.
      await t.tap(startButton());
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
      expect(b.calls.where((c) => c.startsWith('start:')), isEmpty);
      await t.pump(const Duration(seconds: 1));
      await t.pump(const Duration(milliseconds: 700));
      expect(b.calls, contains('start:0'));
    });

    test('options survive saving and loading, and bad values fall back', () {
      const o = SportOptions(autoPause: false, countdownS: 5, cues: true);
      expect(SportOptions.decode(o.encode()), o);
      expect(
        SportOptions.decode('a0;c7;sX'),
        const SportOptions(autoPause: false),
      );
      expect(SportOptions.decode(null), const SportOptions());
      final s = Settings()..restore({'opt.2': 'a1;c10;s1', 'opt.99': 'a0'});
      expect(s.optionsFor(2), const SportOptions(countdownS: 10, cues: true));
      expect(s.optionsFor(0), const SportOptions());
    });
  });

  group('background recording', () {
    testWidgets('when Android may stop the app, Record says so and asks', (
      t,
    ) async {
      setSize(t, const Size(412, 1100));
      final b = FakeBackend()..restricted = true;
      await pumpRecord(t, b);
      expect(
        find.text('Android may stop long recordings to save battery.'),
        findsOneWidget,
      );
      await t.tap(find.text('Allow background recording'));
      await t.pumpAndSettle();
      expect(b.calls, contains('requestBatteryExemption'));
    });

    testWidgets('no notice when the app is allowed to run in the background', (
      t,
    ) async {
      setSize(t, const Size(412, 1100));
      await pumpRecord(t, FakeBackend()..restricted = false);
      expect(find.text('Allow background recording'), findsNothing);
    });
  });

  group('Other sports', () {
    Future<void> open(WidgetTester t) async {
      await t.tap(find.bySemanticsLabel('More sports'));
      await t.pumpAndSettle();
    }

    testWidgets('has search, a recent row and groups', (t) async {
      setSize(t, const Size(412, 1400));
      await pumpRecord(t, FakeBackend());
      await open(t);
      expect(find.text('Search 40 sports'), findsOneWidget);
      // Group labels are drawn in capitals.
      for (final g in ['ON FOOT', 'WHEELS', 'WATER', 'SNOW AND ICE']) {
        expect(find.text(g), findsOneWidget, reason: g);
      }
    });

    testWidgets(
      'picking a sport puts it first and does not start a recording',
      (t) async {
        setSize(t, const Size(412, 1400));
        final b = FakeBackend();
        final deps = AppDeps(backend: b);
        await pumpRecord(t, b, deps: deps);
        await open(t);
        await t.tap(find.text('Hike').last);
        await t.pumpAndSettle();
        expect(
          find.text('Search 40 sports'),
          findsNothing,
          reason: 'the sheet closes',
        );
        expect(deps.settings.recentSports.first, 3);
        expect(
          find.text('Hike'),
          findsNWidgets(2),
          reason: 'large and in the row',
        );
        expect(b.calls.any((c) => c.startsWith('start')), isFalse);
        expect(startButton(), findsOneWidget);
      },
    );

    testWidgets('search filters the list and says when nothing matches', (
      t,
    ) async {
      setSize(t, const Size(412, 1400));
      await pumpRecord(t, FakeBackend());
      await open(t);
      await t.enterText(find.byType(TextField), 'yo');
      await t.pumpAndSettle();
      expect(
        find.widgetWithText(WpGroupRow, 'Yoga and mobility'),
        findsOneWidget,
      );
      expect(find.widgetWithText(WpGroupRow, 'Swim'), findsNothing);
      expect(
        find.text('ON FOOT'),
        findsNothing,
        reason: 'groups give way to results',
      );
      await t.enterText(find.byType(TextField), 'zzz');
      await t.pumpAndSettle();
      expect(find.textContaining('Choose Other'), findsOneWidget);
    });

    testWidgets(
      'a pool swim is added, not recorded, and Add opens manual entry',
      (t) async {
        setSize(t, const Size(412, 1400));
        final b = FakeBackend();
        await pumpRecord(t, b);
        await open(t);
        await t.tap(find.text('Swim').last);
        await t.pumpAndSettle();
        // Open water records with GPS; a pool swim is added after (no lap counting).
        expect(startButton(), findsOneWidget);
        await t.tap(find.text('Indoors'));
        await t.pumpAndSettle();
        final add = find.bySemanticsLabel('Add swim');
        expect(add, findsOneWidget);
        expect(
          startButton(),
          findsNothing,
          reason: 'swims are added, not recorded',
        );
        await t.tap(add);
        await t.pumpAndSettle();
        expect(find.byType(ManualEntryPage), findsOneWidget);
        expect(b.calls.any((c) => c.startsWith('start')), isFalse);
      },
    );

    testWidgets(
      'every other sport records live; a gym sport needs no location',
      (t) async {
        setSize(t, const Size(412, 1400));
        final b = FakeBackend();
        await pumpRecord(t, b);
        await open(t);
        await t.tap(find.text('Strength').last);
        await t.pumpAndSettle();
        expect(startButton(), findsOneWidget);
        expect(find.text('Indoors'), findsNothing, reason: 'always indoors');
        expect(
          find.textContaining('it cannot be measured honestly here'),
          findsOneWidget,
        );
        // Start records indoors: no GPS, no distance (found on the tablet, 2026-11-12).
        // Strength opens its routines first (Stage 5); an empty workout starts at once.
        await t.tap(startButton());
        await t.pumpAndSettle();
        await t.tap(find.text('Start an empty workout'));
        await t.pump(const Duration(seconds: 1));
        expect(b.calls, contains('start:5'));
        expect(b.startIndoor, isTrue);
      },
    );
  });

  group('recording', () {
    testWidgets('live numbers, pause and resume, lap', (t) async {
      setSize(t, const Size(412, 1100));
      final b = FakeBackend()..live = moving;
      await pumpRecord(t, b);
      expect(find.text('Recording'), findsOneWidget);
      expect(find.text('30:05'), findsOneWidget);
      expect(find.text('5.23'), findsOneWidget);
      expect(find.text('148'), findsWidgets);
      expect(
        startButton(),
        findsNothing,
        reason: 'the idle screen gives way to the recording view',
      );
      expect(find.text('Finish'), findsNothing, reason: 'pause first');
      // Lap, Pause and Map share one centre line.
      final pauseY = t.getCenter(find.bySemanticsLabel('Pause')).dy;
      final lapC = find
          .ancestor(of: find.text('Lap'), matching: find.byType(Column))
          .first;
      expect(t.getCenter(lapC).dy, closeTo(pauseY, 1));
      expect(pauseY, greaterThan(0));
      await t.tap(find.bySemanticsLabel('Pause'));
      await t.pumpAndSettle(const Duration(seconds: 1));
      expect(b.calls, contains('pause:true'));
      expect(find.text('Paused'), findsWidgets);
      expect(find.text('Finish'), findsOneWidget);
      await t.tap(find.bySemanticsLabel('Resume'));
      await t.pumpAndSettle(const Duration(seconds: 1));
      expect(b.calls, contains('pause:false'));
      await t.tap(find.text('Lap'));
      await t.pumpAndSettle(const Duration(seconds: 1));
      expect(b.calls, contains('lap'));
    });

    testWidgets(
      'Map opens the live map page, Laps the laps page, and Data comes back',
      (t) async {
        setSize(t, phone);
        final b = FakeBackend()..live = moving;
        await pumpRecord(t, b);
        await t.tap(find.text('Map'));
        await t.pumpAndSettle();
        expect(find.text('Laps'), findsOneWidget);
        expect(find.bySemanticsLabel('Following you'), findsWidgets);
        // Moving time: the clock that stops when paused.
        expect(find.text('29:50'), findsWidgets);
        await t.tap(find.text('Laps'));
        await t.pumpAndSettle();
        expect(find.text('Data'), findsOneWidget);
        expect(
          find.text('Lap 2'),
          findsOneWidget,
          reason: 'the lap you are in',
        );
        await t.tap(find.text('Data'));
        await t.pumpAndSettle();
        expect(find.text('Keep the screen on'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );

    testWidgets('the tab bar is hidden while recording and comes back after', (
      t,
    ) async {
      setSize(t, phone);
      final b = FakeBackend()..live = moving;
      await t.pumpWidget(WaypointApp(deps: AppDeps(backend: b)));
      await t.pumpAndSettle(const Duration(seconds: 1));
      expect(find.byType(WpNavigationBar), findsNothing);
      b.live = null;
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      expect(find.byType(WpNavigationBar), findsOneWidget);
    });

    testWidgets(
      'stopped from the notification: it was saved, and the Log is told',
      (t) async {
        setSize(t, phone);
        final b = FakeBackend()..live = moving;
        final deps = AppDeps(backend: b);
        await pumpRecord(t, b, deps: deps);
        b.live = null;
        await t.pump(const Duration(milliseconds: 300));
        await t.pumpAndSettle();
        expect(find.textContaining('Activity saved'), findsOneWidget);
        expect(deps.logRevision.value, 1);
      },
    );
  });

  group('finish and save', () {
    Future<void> finishUp(
      WidgetTester t,
      FakeBackend b, {
      AppDeps? deps,
    }) async {
      await pumpRecord(t, b, deps: deps);
      await holdFinish(t);
    }

    testWidgets('the Finish ring is a true circle', (t) async {
      setSize(t, const Size(412, 1100));
      final b = FakeBackend()..live = moving;
      await pumpRecord(t, b);
      await t.tap(find.bySemanticsLabel('Pause'));
      await t.pumpAndSettle(const Duration(seconds: 1));
      final ring = find.descendant(
        of: find.bySemanticsLabel('Finish, hold to finish'),
        matching: find.byType(CustomPaint),
      );
      final size = t.getSize(ring.first);
      expect(size.width, closeTo(size.height, 0.5), reason: 'not an oval');
      final press = await t.startGesture(t.getCenter(find.text('Finish')));
      await t.pump(const Duration(milliseconds: 250));
      await press.up();
      await t.pumpAndSettle();
    });

    testWidgets('a tap on Finish only says to hold it; nothing changes', (
      t,
    ) async {
      setSize(t, const Size(412, 1100));
      final b = FakeBackend()..live = moving;
      await pumpRecord(t, b);
      await t.tap(find.bySemanticsLabel('Pause'));
      await t.pumpAndSettle(const Duration(seconds: 1));
      await t.tap(find.text('Finish'));
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text('Hold Finish to end the recording.'), findsOneWidget);
      expect(b.calls, isNot(contains('finishRecording')));
      expect(find.text('Paused'), findsWidgets);
    });

    testWidgets('Finish in the notification goes straight to the Save screen', (
      t,
    ) async {
      setSize(t, const Size(412, 1100));
      final b = FakeBackend()..live = moving;
      final deps = AppDeps(backend: b);
      await pumpRecord(t, b, deps: deps);
      deps.finishAsked.value++;
      await t.pumpAndSettle(const Duration(seconds: 3));
      expect(b.calls, contains('finishRecording'));
      expect(find.text('Save activity'), findsOneWidget);
      expect(find.text('An unfinished recording was found'), findsNothing);
      expect(
        b.items,
        isEmpty,
        reason: 'nothing is saved until the person chooses',
      );
    });

    const found = PendingRecovery(
      startMs: 1767254400000,
      points: 600,
      sport: 0,
      droppedBytes: 0,
    );

    testWidgets(
      'carrying on without location access asks for it and says why not',
      (t) async {
        setSize(t, phone);
        final b = FakeBackend(permission: false)..pendingRecovery = found;
        await pumpRecord(t, b);
        await t.tap(find.text('Continue recording'));
        await t.pumpAndSettle(const Duration(seconds: 1));
        expect(b.calls, contains('requestPermissions'));
        expect(b.calls, isNot(contains('recover')));
        expect(find.textContaining('needs location access'), findsOneWidget);
      },
    );

    testWidgets(
      'carrying on indoors without Physical activity access says why not',
      (t) async {
        setSize(t, phone);
        final b = FakeBackend()
          ..stepsAllowed = false
          ..stepsAllowedAfterRequest = false
          ..pendingRecovery = const PendingRecovery(
            startMs: 1767254400000,
            points: 600,
            sport: 0,
            droppedBytes: 0,
            indoor: true,
          );
        await pumpRecord(t, b);
        await t.tap(find.text('Continue recording'));
        await t.pumpAndSettle(const Duration(seconds: 1));
        expect(b.calls, contains('indoorRequestPermission'));
        expect(b.calls, isNot(contains('recover')));
        expect(
          find.textContaining('needs Physical activity access'),
          findsOneWidget,
        );
      },
    );

    testWidgets('a recording that does not carry on is said', (t) async {
      setSize(t, phone);
      final b = FakeBackend()
        ..recoverFails = true
        ..pendingRecovery = found;
      await pumpRecord(t, b);
      await t.tap(find.text('Continue recording'));
      // The screen gives the recording a few seconds to start.
      for (var i = 0; i < 40; i++) {
        await t.pump(const Duration(milliseconds: 150));
      }
      await t.pumpAndSettle(const Duration(seconds: 1));
      expect(b.calls, contains('recover'));
      expect(find.textContaining('could not carry on'), findsOneWidget);
      expect(find.text('Save what was recorded'), findsOneWidget);
    });

    testWidgets('a full phone: the recording is said not to be saved', (
      t,
    ) async {
      setSize(t, phone);
      final b = FakeBackend()
        ..live = const LiveStatus(
          state: RunState.moving,
          distanceM: 5230,
          elapsedMs: 1805000,
          movingMs: 1790000,
          points: 900,
          laps: 1,
          lastHr: 148,
          storageFull: true,
        );
      await pumpRecord(t, b);
      expect(find.textContaining('Storage is full'), findsOneWidget);
      // Room again, the same numbers: the banner goes.
      b.live = moving;
      await t.pump(const Duration(milliseconds: 200));
      await t.pumpAndSettle();
      expect(find.textContaining('Storage is full'), findsNothing);
    });

    test('the phone says when storage is full, and when it was indoors', () {
      final live = <String, dynamic>{
        'state': 'moving',
        'distance_m': 10.0,
        'elapsed_ms': 1000,
        'moving_ms': 1000,
        'points': 1,
        'laps': 0,
      };
      expect(LiveStatus.fromJson(live).storageFull, isFalse);
      expect(
        LiveStatus.fromJson({...live, 'storage_full': true}).storageFull,
        isTrue,
      );
      final saved = <String, dynamic>{
        'start_ms': 1,
        'points': 1,
        'sport': 0,
        'dropped_bytes': 0,
      };
      expect(PendingRecovery.fromJson(saved).indoor, isFalse);
      expect(
        PendingRecovery.fromJson({...saved, 'indoor': true}).indoor,
        isTrue,
      );
    });

    testWidgets(
      'a slow check that began before saving never brings the saved walk back',
      (t) async {
        setSize(t, const Size(412, 1100));
        final b = FakeBackend()
          ..pendingRecovery = PendingRecovery(
            startMs: 1767254400000,
            points: 600,
            sport: 0,
            droppedBytes: 0,
          );
        await pumpRecord(t, b);
        expect(find.text('An unfinished recording was found'), findsOneWidget);
        // A check starts while the walk is still unsaved, and answers late.
        final gate = Completer<void>();
        b.pendingGate = gate.future;
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await t.pump();
        // Saved meanwhile, and a newer check sees that.
        await b.savePending('Afternoon walk');
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await t.pumpAndSettle();
        expect(find.text('An unfinished recording was found'), findsNothing);
        gate.complete();
        await t.pumpAndSettle();
        expect(
          find.text('An unfinished recording was found'),
          findsNothing,
          reason: 'the late answer is older than what the screen shows',
        );
      },
    );

    testWidgets(
      'Finish in the notification with nothing recording does nothing',
      (t) async {
        setSize(t, const Size(412, 1100));
        final b = FakeBackend();
        final deps = AppDeps(backend: b);
        await pumpRecord(t, b, deps: deps);
        deps.finishAsked.value++;
        await t.pumpAndSettle(const Duration(seconds: 1));
        expect(b.calls, isNot(contains('finishRecording')));
        expect(startButton(), findsOneWidget);
      },
    );

    testWidgets('Finish ends the recording but saves nothing yet', (t) async {
      setSize(t, const Size(412, 1100));
      final b = FakeBackend()..live = moving;
      await finishUp(t, b);
      expect(b.calls, contains('finishRecording'));
      expect(find.text('Save activity'), findsOneWidget);
      expect(
        b.items,
        isEmpty,
        reason: 'nothing is saved until the person chooses',
      );
      expect(find.text('An unfinished recording was found'), findsNothing);
    });

    testWidgets(
      'the name starts as the time of day plus the sport, and Save keeps what was typed',
      (t) async {
        setSize(t, const Size(412, 1100));
        final b = FakeBackend()..live = moving;
        final deps = AppDeps(backend: b);
        await finishUp(t, b, deps: deps);
        final field = t.widget<TextField>(find.byType(TextField));
        expect(
          field.controller!.text,
          defaultActivityName(1767254400000, 'Run'),
        );
        await t.enterText(find.byType(TextField), 'Hill repeats');
        await t.tap(find.widgetWithText(FilledButton, 'Save'));
        await t.pumpAndSettle(const Duration(seconds: 1));
        expect(b.calls, contains('savePending:Hill repeats'));
        expect(b.items['recovered-1']!.name, 'Hill repeats');
        expect(deps.logRevision.value, greaterThanOrEqualTo(1));
        expect(find.textContaining('Saved'), findsOneWidget);
        expect(find.text('Save activity'), findsNothing);
      },
    );

    testWidgets(
      'How hard was it? is optional, and saved with the activity when given',
      (t) async {
        setSize(t, const Size(412, 1100));
        final b = FakeBackend()..live = moving;
        await finishUp(t, b);
        final field = find.text('How hard was it? (optional)');
        await t.ensureVisible(field);
        expect(find.text('Not set'), findsOneWidget);
        await t.tap(field);
        await t.pumpAndSettle();
        await t.tap(find.text('6 \u00b7 Hard'));
        await t.pumpAndSettle();
        expect(find.text('6 of 10 \u00b7 Hard'), findsOneWidget);
        await t.tap(find.widgetWithText(FilledButton, 'Save'));
        await t.pumpAndSettle(const Duration(seconds: 1));
        expect(
          b.calls.any(
            (c) =>
                c.startsWith('editActivity:recovered-1:') &&
                c.endsWith(':-:effort6'),
          ),
          isTrue,
          reason: '${b.calls}',
        );
        expect(b.items['recovered-1']!.effort, 6);
      },
    );

    testWidgets('a step after the save that fails says it was saved, and Save again finishes without saving twice', (t) async {
      // Full review 2026-11-17: it said "Could not save" and a second Save could not work.
      setSize(t, const Size(412, 1100));
      final b = FakeBackend()
        ..live = moving
        ..failEdit = BackendError('store busy');
      await finishUp(t, b);
      final field = find.text('How hard was it? (optional)');
      await t.ensureVisible(field);
      await t.tap(field);
      await t.pumpAndSettle();
      await t.tap(find.text('6 \u00b7 Hard'));
      await t.pumpAndSettle();
      final save = find.widgetWithText(FilledButton, 'Save');
      await t.ensureVisible(save);
      await t.tap(save);
      await t.pumpAndSettle(const Duration(seconds: 1));
      expect(find.textContaining('Saved in your Log, but the rest did not finish'), findsOneWidget);
      expect(find.textContaining('Could not save'), findsNothing);
      await t.ensureVisible(save);
      await t.tap(save);
      await t.pumpAndSettle(const Duration(seconds: 1));
      expect(b.calls.where((c) => c.startsWith('savePending')).length, 1, reason: 'saved once');
      expect(b.items['recovered-1']!.effort, 6, reason: 'the second press finished it');
    });

    testWidgets('without a rating, saving does not touch it', (t) async {
      setSize(t, const Size(412, 1100));
      final b = FakeBackend()..live = moving;
      await finishUp(t, b);
      await t.tap(find.widgetWithText(FilledButton, 'Save'));
      await t.pumpAndSettle(const Duration(seconds: 1));
      expect(b.calls.any((c) => c.startsWith('editActivity')), isFalse);
      expect(b.items['recovered-1']!.effort, isNull);
    });

    // On the tablet the Saved message did not show after saving.
    testWidgets('the Saved message shows on a tablet too, and stays', (
      t,
    ) async {
      setSize(t, const Size(1280, 800));
      final b = FakeBackend()..live = moving;
      await finishUp(t, b);
      await t.tap(find.widgetWithText(FilledButton, 'Save'));
      await t.pumpAndSettle(const Duration(seconds: 1));
      expect(find.textContaining('Saved'), findsOneWidget);
      await t.pump(const Duration(seconds: 5));
      expect(find.textContaining('Saved'), findsOneWidget);
    });

    testWidgets(
      'the Log is told to reload only after the activity was written',
      (t) async {
        setSize(t, const Size(412, 1100));
        final b = FakeBackend()..live = moving;
        final deps = AppDeps(backend: b);
        final seen = <int>[];
        deps.logRevision.addListener(() => seen.add(b.items.length));
        await finishUp(t, b, deps: deps);
        await t.tap(find.widgetWithText(FilledButton, 'Save'));
        await t.pumpAndSettle(const Duration(seconds: 1));
        expect(seen, isNotEmpty);
        expect(seen.every((n) => n == 1), isTrue, reason: '$seen');
      },
    );

    testWidgets(
      'an empty name is refused next to the field and nothing is saved',
      (t) async {
        setSize(t, const Size(412, 1100));
        final b = FakeBackend()..live = moving;
        await finishUp(t, b);
        await t.enterText(find.byType(TextField), '   ');
        await t.tap(find.widgetWithText(FilledButton, 'Save'));
        await t.pumpAndSettle();
        expect(find.text('Give it a name.'), findsOneWidget);
        expect(b.calls.any((c) => c.startsWith('savePending')), isFalse);
      },
    );

    testWidgets('changing the sport is saved with the activity', (t) async {
      setSize(t, const Size(412, 1100));
      final b = FakeBackend()..live = moving;
      await finishUp(t, b);
      // The Sport box opens a choice sheet; the box then shows the choice.
      await t.tap(find.text('Sport'));
      await t.pumpAndSettle();
      await t.tap(find.text('Walk').last);
      await t.pumpAndSettle();
      expect(find.text('Walk'), findsOneWidget);
      await t.tap(find.widgetWithText(FilledButton, 'Save'));
      await t.pumpAndSettle(const Duration(seconds: 1));
      expect(
        b.calls.any(
          (c) => c.startsWith('editActivity:recovered-1:') && c.endsWith(':2'),
        ),
        isTrue,
      );
    });

    testWidgets('a VR workout saves the kind of game picked', (t) async {
      setSize(t, const Size(412, 1400));
      final b = FakeBackend()
        ..live = moving
        ..pendingSummary = sampleSummary(name: '', sport: 'vr', indoor: true);
      await finishUp(t, b);
      expect(find.text('KIND OF GAME'), findsOneWidget);
      await t.tap(find.text('Dance or full-body game'));
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(FilledButton, 'Save'));
      await t.pumpAndSettle(const Duration(seconds: 1));
      expect(
        b.calls.any(
          (c) =>
              c.startsWith('editActivity:recovered-1:') &&
              c.endsWith(':variantdance'),
        ),
        isTrue,
        reason: '${b.calls}',
      );
    });

    testWidgets('other sports show no kind choice and send no kind', (t) async {
      setSize(t, const Size(412, 1100));
      final b = FakeBackend()..live = moving;
      await finishUp(t, b);
      expect(find.text('KIND OF GAME'), findsNothing);
      await t.tap(find.widgetWithText(FilledButton, 'Save'));
      await t.pumpAndSettle(const Duration(seconds: 1));
      expect(b.calls.any((c) => c.contains('variant')), isFalse);
    });

    testWidgets('a save that fails is explained and the recording is kept', (
      t,
    ) async {
      setSize(t, const Size(412, 1100));
      final b = FakeBackend()..live = moving;
      await finishUp(t, b);
      b.failNext = BackendError('the database is locked');
      await t.tap(find.widgetWithText(FilledButton, 'Save'));
      await t.pumpAndSettle();
      expect(
        find.text('Could not save. Try again.'),
        findsOneWidget,
      );
      expect(
        find.text('Save activity'),
        findsOneWidget,
        reason: 'still on the finish screen',
      );
      expect(
        b.pendingRecovery,
        isNotNull,
        reason: 'the recording is still on the phone',
      );
    });

    testWidgets('Discard asks first and only then deletes', (t) async {
      setSize(t, const Size(412, 1100));
      final b = FakeBackend()..live = moving;
      await finishUp(t, b);
      await t.ensureVisible(find.text('Discard'));
      await t.tap(find.text('Discard'));
      await t.pumpAndSettle();
      await t.tap(find.text('Keep it'));
      await t.pumpAndSettle();
      expect(b.calls, isNot(contains('discardPending')));
      await t.tap(find.text('Discard'));
      await t.pumpAndSettle();
      await t.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(FilledButton, 'Discard'),
        ),
      );
      await t.pumpAndSettle(const Duration(seconds: 1));
      expect(b.calls, contains('discardPending'));
      expect(find.textContaining('Recording discarded'), findsOneWidget);
    });

    testWidgets('if the recording cannot be read it says so and stays safe', (
      t,
    ) async {
      setSize(t, const Size(412, 1100));
      final b = FakeBackend()
        ..live = moving
        ..analyzeError = BackendError('unreadable');
      await pumpRecord(t, b);
      await holdFinish(t);
      expect(find.byType(FinishView), findsOneWidget);
      expect(
        find.textContaining('Could not read the recording'),
        findsOneWidget,
      );
    });
  });

  group('names', () {
    test('by local hour: morning, afternoon, evening, night', () {
      int at(int h) => DateTime(2026, 11, 2, h, 30).millisecondsSinceEpoch;
      expect(defaultActivityName(at(5), 'Run'), 'Morning run');
      expect(defaultActivityName(at(11), 'Run'), 'Morning run');
      expect(defaultActivityName(at(12), 'Ride'), 'Afternoon ride');
      expect(defaultActivityName(at(16), 'Walk'), 'Afternoon walk');
      expect(defaultActivityName(at(17), 'Hike'), 'Evening hike');
      expect(defaultActivityName(at(20), 'Run'), 'Evening run');
      expect(defaultActivityName(at(21), 'Run'), 'Night run');
      expect(defaultActivityName(at(4), 'Run'), 'Night run');
    });
  });

  group('recent sports', () {
    test(
      'start as Run, Ride, Walk and the rest; the last one used is first',
      () {
        final s = Settings();
        expect(s.recentSports, [0, 1, 2, 3, 4, 5, 6]);
        s.useSport(3);
        expect(s.recentSports, [3, 0, 1, 2, 4, 5, 6]);
        s.useSport(3);
        expect(s.recentSports, [
          3,
          0,
          1,
          2,
          4,
          5,
          6,
        ], reason: 'using the first again changes nothing');
      },
    );

    test('are saved, restored, and bad saved values are repaired', () {
      final saved = <String, String>{};
      final s = Settings()..persist = (k, v) => saved[k] = v;
      s.useSport(5);
      expect(saved['recent'], '5,0,1,2,3,4,6');
      final back = Settings()..restore(saved);
      expect(back.recentSports, [5, 0, 1, 2, 3, 4, 6]);
      final broken = Settings()..restore({'recent': '99,2,2,x,-1,4'});
      expect(broken.recentSports, [
        2,
        4,
        0,
        1,
        3,
        5,
        6,
      ], reason: 'only valid, distinct sports are kept, the rest follow');
    });
  });

  group('large screens and foldables', () {
    testWidgets('on a landscape tablet the map sits beside the numbers', (
      t,
    ) async {
      setSize(t, const Size(1280, 800));
      final b = FakeBackend()..live = moving;
      await pumpRecord(t, b);
      expect(find.byType(MapPlaceholder), findsOneWidget);
      final time = t.getTopLeft(find.text('30:05'));
      final map = t.getTopLeft(find.byType(MapPlaceholder));
      expect(
        map.dx,
        greaterThan(time.dx + 200),
        reason: 'the map is to the right',
      );
    });

    testWidgets('on a phone there is no map behind the recording numbers', (
      t,
    ) async {
      setSize(t, const Size(412, 1100));
      final b = FakeBackend()..live = moving;
      await pumpRecord(t, b);
      expect(find.byType(MapPlaceholder), findsNothing);
    });

    testWidgets(
      'tabletop: numbers and map above the fold, controls below it, nothing on the crease',
      (t) async {
        setSize(t, const Size(1000, 800));
        const crease = Rect.fromLTWH(0, 396, 1000, 8);
        t.view.displayFeatures = [
          const DisplayFeature(
            bounds: crease,
            type: DisplayFeatureType.fold,
            state: DisplayFeatureState.postureHalfOpened,
          ),
        ];
        final b = FakeBackend()..live = moving;
        await pumpRecord(t, b);
        expect(t.getBottomLeft(find.text('30:05')).dy, lessThan(crease.top));
        final controls = [
          find.bySemanticsLabel('Pause'),
          find.text('Lap'),
          find.text('Finish'),
        ];
        for (final c in controls) {
          expect(
            t.getTopLeft(c).dy,
            greaterThanOrEqualTo(crease.bottom),
            reason: 'controls are below the fold',
          );
        }
      },
    );

    testWidgets(
      'upright fold: numbers on the left of the fold, map on the right, no button on the crease',
      (t) async {
        setSize(t, const Size(1000, 800));
        const crease = Rect.fromLTWH(496, 0, 8, 800);
        t.view.displayFeatures = [
          const DisplayFeature(
            bounds: crease,
            type: DisplayFeatureType.fold,
            state: DisplayFeatureState.postureHalfOpened,
          ),
        ];
        final b = FakeBackend()..live = moving;
        await pumpRecord(t, b);
        for (final c in [
          find.bySemanticsLabel('Pause'),
          find.text('Lap'),
          find.text('Finish'),
        ]) {
          final r = t.getRect(
            find.ancestor(of: c, matching: find.byType(Column)).first,
          );
          expect(
            r.overlaps(crease),
            isFalse,
            reason: 'a button sits on the crease',
          );
        }
        expect(
          t.getTopLeft(find.byType(MapPlaceholder)).dx,
          greaterThanOrEqualTo(crease.right),
        );
      },
    );
  });
}
