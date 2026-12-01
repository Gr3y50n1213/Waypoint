import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/progress.dart';
import 'package:waypoint_app/progress_screen.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/you_screen.dart';

import 'support/fake_backend.dart';

/// The You tab with a few runs this week, tall enough to show its sections.
Future<AppDeps> pumpYou(WidgetTester t) async {
  t.view.physicalSize = const Size(412, 2600);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final b = FakeBackend();
  final now = DateTime.now();
  for (var i = 0; i < 3; i++) {
    b.items['r$i'] = sampleSummary(
      name: 'Run $i',
      startMs: DateTime(
        now.year,
        now.month,
        now.day - i,
        7,
      ).millisecondsSinceEpoch,
      distanceM: 5000,
    );
  }
  final deps = AppDeps(backend: b);
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: Scaffold(body: YouScreen(deps: deps)),
    ),
  );
  await t.pumpAndSettle();
  return deps;
}

void main() {
  testWidgets('no goal yet: You offers one, starting on a week', (t) async {
    await pumpYou(t);
    expect(find.text('GOALS'), findsOneWidget);
    expect(find.text('Set a goal'), findsOneWidget);
    await t.tap(find.text('Set a goal'));
    await t.pumpAndSettle();
    expect(find.text('New goal'), findsOneWidget);
    // Not the year's 1,000 km: a week's distance.
    expect(find.text('1,000'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'with goals: their cards, under This week, and paused ones left out',
    (t) async {
      final deps = await pumpYou(t);
      await deps.goals.put(
        const Goal(
          id: 'g1',
          kind: GoalKind.distance,
          period: GoalPeriod.week,
          target: 20000,
          sports: ['run'],
        ),
      );
      await deps.goals.put(
        const Goal(
          id: 'g2',
          kind: GoalKind.distance,
          period: GoalPeriod.month,
          target: 80000,
          sports: ['run'],
          paused: true,
        ),
      );
      await t.pumpAndSettle();
      expect(find.byType(GoalCard), findsOneWidget);
      expect(find.text('Weekly goal'), findsOneWidget);
      expect(find.text('Set a goal'), findsNothing);
      expect(find.text('Add a goal'), findsOneWidget);
      // Holding a card offers Edit, Pause and Delete, as on Progress.
      await t.longPress(find.byType(GoalCard));
      await t.pumpAndSettle();
      expect(find.text('Pause'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
