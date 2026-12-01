import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/main.dart';

import 'parity.dart';
import 'seed.dart';

/// Opens the debug Design gallery and draws it in four screens, so the shared controls (banners,
/// pills, dialogs, menus, fields) can be compared with the approved prototype. Does nothing
/// unless `WP_PARITY_OUT` is set.
void main() {
  if (parityOut == null) return;
  setUpAll(loadParityFonts);

  testWidgets('Design gallery', (t) async {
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
    await t.tap(find.text('You').last);
    await t.pumpAndSettle();
    await t.scrollUntilVisible(
      find.text('Design gallery'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await t.tap(find.text('Design gallery'));
    await t.pumpAndSettle();
    for (var i = 0; i < 6; i++) {
      await parityShot(t, key, 'gallery_0$i');
      await t.drag(find.byType(Scrollable).first, const Offset(0, -640));
      await t.pumpAndSettle();
    }
  });
}
