import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/streak.dart';
import 'package:waypoint_app/streak_sheet.dart';
import 'package:waypoint_app/theme.dart';

import 'parity.dart';

/// The picture the streak sheet shares. Does nothing unless `WP_PARITY_OUT` is set.
void main() {
  if (parityOut == null) return;
  setUpAll(loadParityFonts);

  testWidgets('Streak share card', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(360, 450);
    addTearDown(t.view.reset);
    final key = GlobalKey();
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: Material(
          type: MaterialType.transparency,
          child: RepaintBoundary(
            key: key,
            child: const StreakCardArt(
              info: StreakInfo(
                target: 3,
                thisWeek: 3,
                previous: 4,
                best: 6,
                recent: [false, false, false, true, true, true, true, true],
                daysLeft: 3,
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await parityShot(t, key, 'streak_card');
  });
}
