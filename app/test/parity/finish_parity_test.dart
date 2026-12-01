import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/interval_plan.dart';
import 'package:waypoint_app/main.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/share_card.dart';
import 'package:waypoint_app/theme.dart';

import '../support/fake_backend.dart';
import 'parity.dart';
import 'seed.dart';

/// Pictures of the screens built in the finish pass, for the visionary to review: the interval
/// workout sheet, the live step while recording, and the share picture's backgrounds.
void main() {
  if (parityOut == null) return;
  setUpAll(loadParityFonts);

  Future<(AppDeps, GlobalKey)> app(WidgetTester t) async {
    final deps = await seededDeps();
    parityView(t);
    final key = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: WaypointApp(deps: deps),
      ),
    );
    await t.pumpAndSettle();
    return (deps, key);
  }

  testWidgets('Interval workout sheet', (t) async {
    final (deps, key) = await app(t);
    deps.settings.setOptions(
      0,
      deps.settings
          .optionsFor(0)
          .copyWith(
            intervalsOn: true,
            intervals: const IntervalPlan(warmupS: 600, cooldownS: 300),
          ),
    );
    await t.pumpAndSettle();
    await parityShot(t, key, 'finish_record_ready_intervals');
    await t.tap(find.text('Options').first);
    await t.pumpAndSettle();
    await t.scrollUntilVisible(
      find.text('Interval workout'),
      100,
      scrollable: find.byType(Scrollable).last,
    );
    await t.pumpAndSettle();
    await t.tap(find.text('Interval workout'));
    await t.pumpAndSettle();
    await parityShot(t, key, 'finish_interval_sheet');
  });

  testWidgets('Live step while recording', (t) async {
    final (deps, key) = await app(t);
    final b = deps.backend as FakeBackend;
    b.live = LiveStatus(
      state: RunState.moving,
      distanceM: 3420,
      elapsedMs: 1260000,
      movingMs: 1240000,
      points: 1200,
      laps: 4,
      lastLat: 47.0,
      lastLon: 8.0,
      elevationGainM: 38,
      interval: LiveInterval.fromJson({
        'index': 4,
        'count': 13,
        'name': 'Work 3 of 6',
        'kind': 'distance',
        'target': 400,
        'done': 152,
        'work': true,
        'finished': false,
        'next': 'Recovery 90 s',
      }),
    );
    await t.pump(const Duration(seconds: 2));
    await t.pump(const Duration(milliseconds: 500));
    await parityShot(t, key, 'finish_live_interval');
    b.live = null;
    await t.pump(const Duration(seconds: 2));
  });

  for (final bg in ['Plain', 'Clear']) {
    testWidgets('Share picture, $bg', (t) async {
      parityView(t);
      final key = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildTheme(WaypointColors.light, Brightness.light),
            home: ShareCardPage(
              deps: AppDeps(backend: FakeBackend()),
              summary: sampleSummary(name: 'Lakeside tempo'),
              id: 'a1',
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      if (bg != 'Plain') {
        await t.tap(find.text(bg));
        await t.pumpAndSettle();
      }
      await parityShot(t, key, 'finish_share_${bg.toLowerCase()}');
    });
  }
}
