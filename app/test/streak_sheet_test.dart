import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/streak.dart';
import 'package:waypoint_app/streak_sheet.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

StreakInfo info(int target) => StreakInfo(
  target: target,
  thisWeek: target,
  previous: 4,
  best: 6,
  recent: const [false, false, false, true, true, true, true, true],
  daysLeft: 3,
);

void main() {
  Future<AppDeps> open(
    WidgetTester t, {
    Future<void> Function(Uint8List png)? onShare,
  }) async {
    t.view.physicalSize = const Size(412, 915);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final deps = AppDeps(backend: FakeBackend());
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: Builder(
          builder: (c) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showStreakSheet(
                  c,
                  settings: deps.settings,
                  info: () => info(deps.settings.streakTarget),
                  onShare: onShare,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    return deps;
  }

  testWidgets('says how long the streak is, why, and what the next badge is', (
    t,
  ) async {
    await open(t);
    expect(find.text('5-week streak'), findsOneWidget);
    expect(
      find.textContaining('3 or more activities every week for 5 weeks'),
      findsOneWidget,
    );
    expect(find.textContaining('real consistency'), findsOneWidget);
    expect(find.text('Next badge: 8 weeks'), findsOneWidget);
    expect(find.text('Keep going'), findsOneWidget);
  });

  testWidgets('the weekly target can be changed from the sheet', (t) async {
    final deps = await open(t);
    expect(find.text('Weekly target: 3 a week'), findsOneWidget);
    await t.tap(find.text('Weekly target: 3 a week'));
    await t.pumpAndSettle();
    // Each option: its name, and the count underneath, all the same height.
    expect(find.text('4 activities a week'), findsOneWidget);
    final rows = [
      for (final n in ['Light', 'Steady', 'Committed', 'Dedicated'])
        t
            .getSize(
              find
                  .ancestor(of: find.text(n), matching: find.byType(InkWell))
                  .first,
            )
            .height,
    ];
    expect(rows.toSet().length, 1, reason: 'rows: $rows');
    await t.tap(find.text('Committed'));
    await t.pumpAndSettle();
    expect(deps.settings.streakTarget, 4);
    expect(find.text('Weekly target: 4 a week'), findsOneWidget);
  });

  testWidgets('Share this draws the card and hands over a PNG', (t) async {
    final shared = <Uint8List>[];
    await open(t, onShare: (png) async => shared.add(png));
    expect(find.text('Share this'), findsOneWidget);
    await t.tap(find.text('Share this'));
    await t.pump();
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 500)),
    );
    await t.pumpAndSettle();
    expect(shared, hasLength(1));
    // A PNG: its eight-byte signature, and a card of 1080 by 1350.
    expect(shared.first.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
    final data = ByteData.sublistView(shared.first);
    expect(data.getUint32(16), 1080);
    expect(data.getUint32(20), 1350);
  });

  testWidgets('without a way to share there is no Share this button', (
    t,
  ) async {
    await open(t);
    expect(find.text('Share this'), findsNothing);
  });

  testWidgets('Keep going closes it', (t) async {
    await open(t);
    await t.tap(find.text('Keep going'));
    await t.pumpAndSettle();
    expect(find.text('5-week streak'), findsNothing);
  });
}
