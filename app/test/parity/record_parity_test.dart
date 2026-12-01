import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/main.dart';
import 'package:waypoint_app/models.dart';

import '../support/fake_backend.dart';
import 'parity.dart';
import 'seed.dart';

void main() {
  if (parityOut == null) return;
  setUpAll(loadParityFonts);

  Future<GlobalKey> openRecord(WidgetTester t, AppDeps deps) async {
    parityView(t);
    final key = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: WaypointApp(deps: deps),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('Record').last);
    await t.pumpAndSettle();
    return key;
  }

  testWidgets('Record, ready', (t) async {
    final deps = await seededDeps();
    final key = await openRecord(t, deps);
    await parityShot(t, key, 'rec_01_ready');
  });

  testWidgets('Record, ready, scrolled to the end', (t) async {
    final deps = await seededDeps();
    final key = await openRecord(t, deps);
    await t.drag(
      find.byType(SingleChildScrollView).first,
      const Offset(0, -2000),
    );
    await t.pumpAndSettle();
    await parityShot(t, key, 'rec_01b_ready_end');
  });

  LiveStatus st({
    RunState state = RunState.moving,
    double metres = 4570,
    int ms = 1421000,
    int laps = 0,
    int? hr = 148,
  }) => LiveStatus(
    state: state,
    distanceM: metres,
    elapsedMs: ms,
    movingMs: ms,
    points: 40,
    laps: laps,
    lastHr: hr,
  );

  /// Opens Record with a recording under way; [steps] are polled one second apart.
  Future<GlobalKey> openLive(WidgetTester t, List<LiveStatus> steps) async {
    final b = FakeBackend()
      ..live = steps.first
      ..prefs['imperial'] = '1';
    final deps = AppDeps(backend: b);
    deps.settings.imperial = true;
    parityView(t);
    final key = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: WaypointApp(deps: deps),
      ),
    );
    await t.pumpAndSettle();
    await t.pump(const Duration(milliseconds: 1100));
    for (final s in steps) {
      b.live = s;
      await t.pump(const Duration(milliseconds: 1100));
    }
    await t.pumpAndSettle(const Duration(milliseconds: 300));
    return key;
  }

  testWidgets('Recording, numbers', (t) async {
    final key = await openLive(t, [st()]);
    await parityShot(t, key, 'rec_06_numbers');
  });

  testWidgets('Recording, paused', (t) async {
    final key = await openLive(t, [st(state: RunState.paused, hr: 96)]);
    await parityShot(t, key, 'rec_10_paused');
  });

  testWidgets('Recording, map', (t) async {
    final key = await openLive(t, [st()]);
    await t.tap(find.text('Map').last);
    await t.pumpAndSettle(const Duration(milliseconds: 300));
    await parityShot(t, key, 'rec_08_map');
  });

  testWidgets('Recording, laps', (t) async {
    final key = await openLive(t, [
      st(metres: 40, ms: 12000),
      st(metres: 1609.344, ms: 513000),
      st(metres: 2200, ms: 780000, laps: 1),
      st(metres: 3218.7, ms: 1010000, laps: 1),
      st(metres: 4570, ms: 1421000, laps: 1),
    ]);
    await t.tap(find.text('Map').last);
    await t.pumpAndSettle(const Duration(milliseconds: 300));
    await t.tap(find.text('Laps').last);
    await t.pumpAndSettle(const Duration(milliseconds: 300));
    await parityShot(t, key, 'rec_09_laps');
  });

  testWidgets('Record, ready, dark', (t) async {
    final deps = await seededDeps();
    (deps.backend as FakeBackend).prefs['theme'] = 'dark';
    final key = await openRecord(t, deps);
    await parityShot(t, key, 'rec_dark_01_ready');
  });

  testWidgets('Recording, numbers, dark', (t) async {
    final b = FakeBackend()
      ..live = st()
      ..prefs['imperial'] = '1'
      ..prefs['theme'] = 'dark';
    final deps = AppDeps(backend: b);
    parityView(t);
    final key = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: WaypointApp(deps: deps),
      ),
    );
    await t.pump(const Duration(milliseconds: 1100));
    await t.pumpAndSettle(const Duration(milliseconds: 300));
    await parityShot(t, key, 'rec_dark_06_numbers');
  });

  testWidgets('Run options sheet', (t) async {
    final deps = await seededDeps();
    final key = await openRecord(t, deps);
    await t.tap(find.text('Options'));
    await t.pumpAndSettle();
    await parityShot(t, key, 'rec_options');
  });

  testWidgets('Other sports sheet', (t) async {
    final deps = await seededDeps();
    final key = await openRecord(t, deps);
    await t.tap(find.text('More'));
    await t.pumpAndSettle();
    await parityShot(t, key, 'rec_more');
  });

  testWidgets('Countdown', (t) async {
    final b = FakeBackend()..prefs['sportopts.0'] = 'a1;c3;s0';
    final deps = AppDeps(backend: b);
    parityView(t);
    final key = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: WaypointApp(deps: deps),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('Record').last);
    await t.pumpAndSettle();
    deps.settings.setOptions(0, const SportOptions(countdownS: 3));
    await t.pump();
    await t.tap(find.bySemanticsLabel('Start run'));
    await t.pump(const Duration(milliseconds: 200));
    await parityShot(t, key, 'rec_05_countdown');
    await t.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('Save activity', (t) async {
    final b = FakeBackend()
      ..live = st(state: RunState.paused)
      ..prefs['imperial'] = '1';
    final deps = AppDeps(backend: b);
    parityView(t);
    final key = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: WaypointApp(deps: deps),
      ),
    );
    await t.pump(const Duration(milliseconds: 1100));
    await t.pumpAndSettle(const Duration(milliseconds: 300));
    await t.longPress(find.text('Finish'));
    await t.pumpAndSettle(const Duration(seconds: 2));
    await parityShot(t, key, 'rec_11_save');
  });

  testWidgets('Unfinished recording', (t) async {
    final b = FakeBackend()
      ..pendingRecovery = PendingRecovery(
        startMs: DateTime.now().millisecondsSinceEpoch - 3600000,
        points: 1820,
        sport: 0,
        droppedBytes: 0,
      )
      ..prefs['imperial'] = '1';
    final deps = AppDeps(backend: b);
    parityView(t);
    final key = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: WaypointApp(deps: deps),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('Record').last);
    await t.pumpAndSettle();
    await parityShot(t, key, 'rec_12_recover');
  });
}
