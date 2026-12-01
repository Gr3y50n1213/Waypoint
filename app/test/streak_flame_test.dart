import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_haptics.dart';
import 'package:waypoint_app/design/wp_shapes.dart';
import 'package:waypoint_app/design/wp_streak_flame.dart';
import 'package:waypoint_app/progress_view.dart';
import 'package:waypoint_app/record_cards.dart';
import 'package:waypoint_app/streak.dart';
import 'package:waypoint_app/streak_sheet.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

StreakInfo info(int weeks, {bool hit = true}) => StreakInfo(
  target: 3,
  thisWeek: hit ? 3 : 1,
  previous: hit ? weeks - 1 : weeks,
  best: weeks,
  recent: [for (var i = 0; i < 8; i++) i == 7 ? hit : true],
  daysLeft: 3,
);

Widget host(Widget child, {bool still = false}) => MaterialApp(
  theme: buildTheme(WaypointColors.light, Brightness.light),
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: still),
      child: Scaffold(body: Center(child: child)),
    ),
  ),
);

/// The moment around a flame, a title and the dots, as the cards use it.
Future<List<int>> moment(
  WidgetTester t, {
  required int weeks,
  int? seen,
  bool still = false,
}) async {
  final shown = <int>[];
  await t.pumpWidget(
    host(
      StreakMoment(
        weeks: weeks,
        seen: seen,
        onShown: shown.add,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            WpStreakFlame(weeks: weeks),
            WpStreakTitle(weeks, style: const TextStyle(fontSize: 20)),
            WpStreakWeeks(info(weeks), color: const Color(0xFF000000)),
          ],
        ),
      ),
      still: still,
    ),
  );
  return shown;
}

WpCookie cookie(WidgetTester t) => t.widget<WpCookie>(find.byType(WpCookie));

void main() {
  setUp(() {
    WpHaptics.enabled = true;
    WpHaptics.played.clear();
  });

  test('the flame gains a point and a little size at every badge', () {
    expect(WpStreakFlame.shapeOf(0).$2, 0, reason: 'no streak: a plain circle');
    expect(WpStreakFlame.shapeOf(2).$1, 5);
    expect(WpStreakFlame.shapeOf(3).$1, 6);
    expect(WpStreakFlame.shapeOf(52).$1, 13);
    expect(WpStreakFlame.growthOf(52), greaterThan(WpStreakFlame.growthOf(3)));
    expect(WpStreakFlame.growthOf(4), WpStreakFlame.growthOf(3));
  });

  testWidgets(
    'a new week is marked once: gather, bloom, the title rolls, a light buzz',
    (t) async {
      final shown = await moment(t, weeks: 4, seen: 3);
      // Until the short pause is over, the old streak is shown.
      expect(find.text('3'), findsOneWidget);
      expect(find.text('-week streak'), findsOneWidget);
      expect(cookie(t).lobes, WpStreakFlame.shapeOf(3).$1);
      await t.pump(StreakMoment.delay);
      expect(shown, [4]);
      // Gathering: the points relax toward a circle.
      await t.pump(const Duration(milliseconds: 150));
      expect(cookie(t).amp, lessThan(WpStreakFlame.shapeOf(3).$2));
      // Rolling: only the number moves, both for a moment; the words stay.
      await t.pump(const Duration(milliseconds: 250));
      expect(find.text('3'), findsOneWidget);
      expect(find.text('4'), findsOneWidget);
      expect(find.text('-week streak'), findsOneWidget);
      expect(WpHaptics.played, [WpHaptic.confirm]);
      await t.pumpAndSettle();
      expect(find.text('4-week streak'), findsOneWidget);
      expect(find.text('3-week streak'), findsNothing);
      expect(cookie(t).lobes, WpStreakFlame.shapeOf(4).$1);
      expect(cookie(t).amp, closeTo(WpStreakFlame.shapeOf(4).$2, 1e-9));
      expect(WpHaptics.played, [WpHaptic.confirm], reason: 'once');
    },
  );

  testWidgets('a badge week springs further and buzzes for success', (t) async {
    await moment(t, weeks: 5, seen: 4);
    await t.pump(StreakMoment.delay);
    await t.pumpAndSettle();
    expect(WpHaptics.played, [WpHaptic.success]);
    expect(cookie(t).lobes, WpStreakFlame.shapeOf(5).$1);
  });

  testWidgets('the same streak again, or no record, plays nothing', (t) async {
    var shown = await moment(t, weeks: 5, seen: 5);
    await t.pump(StreakMoment.delay);
    expect(shown, isEmpty);
    expect(t.hasRunningAnimations, isFalse);
    shown = await moment(t, weeks: 6);
    await t.pump(StreakMoment.delay);
    expect(shown, isEmpty);
    expect(WpHaptics.played, isEmpty);
  });

  testWidgets('a streak that ended is remembered shorter, quietly', (t) async {
    final shown = await moment(t, weeks: 1, seen: 9);
    await t.pump();
    expect(shown, [1]);
    expect(WpHaptics.played, isEmpty);
  });

  testWidgets('with reduce motion it shows the new streak at once', (t) async {
    final shown = await moment(t, weeks: 8, seen: 7, still: true);
    await t.pump(StreakMoment.delay);
    expect(shown, [8]);
    await t.pump();
    expect(t.hasRunningAnimations, isFalse);
    expect(find.text('8-week streak'), findsOneWidget);
    expect(cookie(t).lobes, WpStreakFlame.shapeOf(8).$1);
  });

  testWidgets('one flame everywhere: Record and You, Progress, the sheet', (
    t,
  ) async {
    await t.pumpWidget(host(StreakCard(info: info(4), onTap: () {})));
    expect(find.byType(WpStreakFlame), findsOneWidget);
    expect(find.byType(WpStreakWeeks), findsOneWidget);
    await t.pumpWidget(
      host(
        SingleChildScrollView(
          child: StreakFullCard(info: info(4), onChange: () {}),
        ),
      ),
    );
    expect(find.byType(WpStreakFlame), findsOneWidget);
    expect(find.byType(WpStreakWeeks), findsOneWidget);
    final deps = AppDeps(backend: FakeBackend());
    await t.pumpWidget(
      host(
        Builder(
          builder: (c) => TextButton(
            onPressed: () => showStreakSheet(
              c,
              settings: deps.settings,
              info: () => info(4),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.byType(WpStreakFlame), findsOneWidget);
    expect(find.textContaining('rest week'), findsOneWidget);
  });

  testWidgets('a rest week has its own dot: a ring with a dash', (t) async {
    final s = StreakInfo(
      target: 3,
      thisWeek: 1,
      previous: 2,
      best: 2,
      recent: const [true, false, true, false],
      rests: const [false, true, false, false],
      daysLeft: 3,
    );
    await t.pumpWidget(host(WpStreakWeeks(s, color: const Color(0xFF000000))));
    // The dash is a short bar inside the ring; only the rest week has one.
    final bars = find.byWidgetPredicate(
      (w) => w is Container && w.constraints?.maxHeight == 16 * 0.16,
    );
    expect(bars, findsOneWidget);
  });
}
