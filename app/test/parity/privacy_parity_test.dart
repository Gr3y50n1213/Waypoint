import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/privacy_page.dart';
import 'package:waypoint_app/theme.dart';

import '../support/fake_backend.dart';
import '../support/fake_sync.dart';
import 'parity.dart';

/// The privacy zones page with a zone and two areas made for you (ADR 0032), in light, dark and
/// at 200 percent text, and its Forget dialog. Simulated Paris. Does nothing unless
/// `WP_PARITY_OUT` is set.
void main() {
  if (parityOut == null) return;
  setUpAll(loadParityFonts);

  Future<GlobalKey> open(
    WidgetTester t, {
    required bool dark,
    double text = 1.0,
    double height = 1500,
    bool paused = false,
    bool replaceable = true,
  }) async {
    WidgetsApp.debugAllowBannerOverride = false;
    t.view.devicePixelRatio = parityRatio;
    t.view.physicalSize = Size(360 * parityRatio, height * parityRatio);
    addTearDown(t.view.reset);
    final b = FakeBackend();
    b.places.zones.add({
      'id': 'z1',
      'kind': 'zone',
      'lat': 48.6059,
      'lon': 2.0167,
      'r': 400.0,
      'name': 'Home',
      'made_ms': 0,
    });
    for (final (i, day) in [12, 20].indexed) {
      b.places.areas.add({
        'id': 'area$i',
        'kind': 'area',
        'lat': 48.62 + i * 0.01,
        'lon': 2.03,
        'made_ms': DateTime(2026, 11, day).millisecondsSinceEpoch,
      });
    }
    final d = AppDeps(backend: b, sync: FakeSync()
        ..placesBroken = paused
        ..placesReplaceable = replaceable,
    );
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
          home: Scaffold(body: PrivacyZonesPage(deps: d)),
        ),
      ),
    );
    await t.pumpAndSettle();
    return key;
  }

  testWidgets('Privacy zones, light', (t) async {
    final key = await open(t, dark: false);
    await parityShot(t, key, 'privacy_light');
    await t.tap(find.text('Forget').first);
    await t.pumpAndSettle();
    await parityShot(t, key, 'privacy_forget_light');
  });

  testWidgets('Privacy zones, dark', (t) async {
    final key = await open(t, dark: true);
    await parityShot(t, key, 'privacy_dark');
    await t.tap(find.text('Forget').first);
    await t.pumpAndSettle();
    await parityShot(t, key, 'privacy_forget_dark');
  });

  testWidgets('Privacy zones, 200 percent text', (t) async {
    final key = await open(t, dark: false, text: 2.0, height: 2900);
    await parityShot(t, key, 'privacy_large_text');
  });

  // The way out when the places copy in the backup cannot be opened (mock-up places-replace.html).
  testWidgets('Privacy zones, sharing paused, light', (t) async {
    final key = await open(t, dark: false, paused: true);
    await parityShot(t, key, 'privacy_paused_light');
    await t.tap(find.text("Use this phone's list"));
    await t.pumpAndSettle();
    await parityShot(t, key, 'privacy_paused_confirm_light');
  });

  testWidgets('Privacy zones, sharing paused, dark', (t) async {
    final key = await open(t, dark: true, paused: true);
    await parityShot(t, key, 'privacy_paused_dark');
    await t.tap(find.text("Use this phone's list"));
    await t.pumpAndSettle();
    await parityShot(t, key, 'privacy_paused_confirm_dark');
  });

  testWidgets('Privacy zones, sharing paused, 200 percent text', (t) async {
    final key = await open(t, dark: false, text: 2.0, height: 3300, paused: true);
    await parityShot(t, key, 'privacy_paused_large_text');
  });

  testWidgets('Privacy zones, sharing paused on a phone without the list, light', (t) async {
    final key = await open(t, dark: false, paused: true, replaceable: false);
    await parityShot(t, key, 'privacy_paused_fresh_light');
  });
}
