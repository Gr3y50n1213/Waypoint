import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/calories.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/detail.dart';
import 'package:waypoint_app/edit_page.dart';
import 'package:waypoint_app/theme.dart';

import '../support/fake_backend.dart';
import 'parity.dart';

/// A VR workout (docs/plan-vr-fitness.md): its activity page and the kind of game in Edit, in
/// light, dark and at 200 percent text. Does nothing unless `WP_PARITY_OUT` is set.
void main() {
  if (parityOut == null) return;
  setUpAll(loadParityFonts);

  Future<GlobalKey> open(
    WidgetTester t,
    Widget Function(AppDeps) page, {
    required bool dark,
    double text = 1.0,
    double height = 1400,
  }) async {
    WidgetsApp.debugAllowBannerOverride = false;
    t.view.devicePixelRatio = parityRatio;
    t.view.physicalSize = Size(360 * parityRatio, height * parityRatio);
    addTearDown(t.view.reset);
    final b = FakeBackend()
      ..items['a'] = sampleSummary(
        name: 'Evening VR workout',
        sport: 'vr',
        distanceM: 0,
        records: const [],
        indoor: true,
      ).copyWith(variant: 'rhythm');
    final d = AppDeps(backend: b);
    d.settings.body = const BodyInfo(weightKg: 70);
    final key = GlobalKey();
    final colors = dark ? WaypointColors.dark : WaypointColors.light;
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildTheme(colors, dark ? Brightness.dark : Brightness.light),
          builder: (c, child) => MediaQuery(
            data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(text)),
            child: child!,
          ),
          home: Scaffold(body: page(d)),
        ),
      ),
    );
    await t.pumpAndSettle();
    return key;
  }

  Widget detail(AppDeps d) =>
      ActivityDetail(deps: d, id: 'a', showBack: true, onDeleted: () {});
  Widget edit(AppDeps d) => EditActivityPage(deps: d, id: 'a');

  for (final dark in [false, true]) {
    final name = dark ? 'dark' : 'light';
    testWidgets('VR activity page, $name', (t) async {
      final key = await open(t, detail, dark: dark);
      await parityShot(t, key, 'vr_detail_$name');
    });
    testWidgets('VR kind of game in Edit, $name', (t) async {
      final key = await open(t, edit, dark: dark);
      await parityShot(t, key, 'vr_edit_$name');
    });
  }

  testWidgets('VR kind of game in Edit, 200 percent text', (t) async {
    final key = await open(t, edit, dark: false, text: 2.0, height: 2400);
    await parityShot(t, key, 'vr_edit_text200');
  });
}
