import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/detail.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

void main() {
  testWidgets(
    'pace chart treats stopped moments as gaps, not as a very slow pace',
    (t) async {
      t.view.physicalSize = const Size(900, 3000);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);

      final base = sampleSummary();
      // Half the samples are standing still (0 m/s), half are running at 3 m/s.
      final c = Charts(
        elapsedS: base.charts.elapsedS,
        distanceM: base.charts.distanceM,
        elevationM: base.charts.elevationM,
        hrBpm: base.charts.hrBpm,
        powerW: base.charts.powerW,
        speedMs: [
          for (var i = 0; i < base.charts.elapsedS.length; i++)
            i.isEven ? 0.0 : 3.0,
        ],
      );
      final s = ActivitySummary(
        name: base.name,
        sport: base.sport,
        startMs: base.startMs,
        pointCount: base.pointCount,
        distanceM: base.distanceM,
        elapsedS: base.elapsedS,
        movingS: base.movingS,
        elevationGainM: base.elevationGainM,
        elevationLossM: base.elevationLossM,
        avgHr: base.avgHr,
        maxHr: base.maxHr,
        avgPower: base.avgPower,
        distanceSource: base.distanceSource,
        splitsKm: base.splitsKm,
        records: base.records,
        quality: base.quality,
        track: base.track,
        charts: c,
      );
      final b = FakeBackend()..items['a'] = s;
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: Scaffold(
            body: ActivityDetail(
              deps: AppDeps(backend: b),
              id: 'a',
              onDeleted: () {},
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Charts'));
      await t.pumpAndSettle();
      // 3 m/s is 05:33 per km; the range must not mention a "--:--" pace.
      expect(find.textContaining('--:--'), findsNothing);
      expect(find.textContaining('05:33'), findsWidgets);
    },
  );
}
