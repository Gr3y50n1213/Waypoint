import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/record_cards.dart';
import 'package:waypoint_app/streak.dart';
import 'package:waypoint_app/theme.dart';

import 'parity.dart';

/// Frames of the streak moment on the Record card, to look at. Does nothing unless
/// `WP_PARITY_OUT` is set.
void main() {
  if (parityOut == null) return;
  setUpAll(loadParityFonts);

  for (final (name, from, to) in [('week', 3, 4), ('badge', 4, 5)]) {
    testWidgets('Streak moment, $name', (t) async {
      t.view.devicePixelRatio = 2;
      t.view.physicalSize = const Size(412 * 2, 220 * 2);
      addTearDown(t.view.reset);
      final key = GlobalKey();
      await t.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: Scaffold(
            body: RepaintBoundary(
              key: key,
              child: Container(
                color: WaypointColors.light.paper,
                padding: const EdgeInsets.all(16),
                child: StreakCard(
                  info: StreakInfo(
                    target: 3,
                    thisWeek: 3,
                    previous: to - 1,
                    best: to,
                    recent: const [
                      false,
                      false,
                      true,
                      true,
                      true,
                      true,
                      true,
                      true,
                    ],
                    daysLeft: 3,
                  ),
                  seen: from,
                  onShown: (_) {},
                  onTap: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await t.pump();
      await parityShot(t, key, 'streak-$name-0-before');
      await t.pump(const Duration(milliseconds: 350));
      var at = 0;
      for (final ms in [120, 140, 120, 150, 200, 250, 400]) {
        await t.pump(Duration(milliseconds: ms));
        at += ms;
        await parityShot(
          t,
          key,
          'streak-$name-${at.toString().padLeft(4, '0')}',
        );
      }
      await t.pumpAndSettle();
      await parityShot(t, key, 'streak-$name-9-after');
    });
  }
}
