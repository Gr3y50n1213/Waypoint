import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/main.dart';

import 'parity.dart';
import 'seed.dart';

/// The tablet layouts, drawn at 1280 by 800 dp (landscape) and 800 by 1280 (portrait), for the
/// side rail, the two-pane Log and the other large-screen rules. Does nothing unless
/// `WP_PARITY_OUT` is set.
void main() {
  if (parityOut == null) return;
  setUpAll(loadParityFonts);

  Future<GlobalKey> open(WidgetTester t, Size size, String tab) async {
    WidgetsApp.debugAllowBannerOverride = false;
    t.view.devicePixelRatio = 1.0;
    t.view.physicalSize = size;
    addTearDown(t.view.reset);
    final deps = await seededDeps();
    final key = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: WaypointApp(deps: deps),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text(tab).last);
    await t.pumpAndSettle();
    return key;
  }

  for (final tab in ['Feed', 'Log', 'Record', 'You', 'Maps']) {
    testWidgets('Tablet landscape, $tab', (t) async {
      final key = await open(t, const Size(1280, 800), tab);
      await parityShot(t, key, 'tabl_${tab.toLowerCase()}');
    });
  }

  // The week's stats row and the Log title, as on the visionary's tablet screenshot.
  testWidgets('Tablet landscape, Log Progress', (t) async {
    final key = await open(t, const Size(1280, 800), 'Log');
    await t.tap(find.text('Progress'));
    await t.pumpAndSettle();
    await parityShot(t, key, 'tabl_log_progress');
    await t.drag(find.text('Week').first, const Offset(0, -520));
    await t.pumpAndSettle();
    await parityShot(t, key, 'tabl_log_progress_stats');
  });

  testWidgets('Tablet portrait, Log', (t) async {
    final key = await open(t, const Size(800, 1280), 'Log');
    await parityShot(t, key, 'tabp_log');
  });
}
