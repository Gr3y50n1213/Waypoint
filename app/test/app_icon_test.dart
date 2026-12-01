import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/appearance_page.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_layout.dart';
import 'package:waypoint_app/design/wp_palette.dart';
import 'package:waypoint_app/format.dart';
import 'package:waypoint_app/phone_link.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

/// A phone with its native layer, so the app talks to the home screen.
class _Phone extends NoPhoneLink {
  @override
  bool get active => true;
}

void main() {
  group('App icon in your colour (ADR 0020)', () {
    test('is off by default, saved, and restored', () {
      final saved = <String, String>{};
      final s = Settings()..persist = (k, v) => saved[k] = v;
      expect(s.iconAccent, isFalse);
      s.iconAccent = true;
      expect(saved['iconaccent'], '1');
      expect((Settings()..restore(saved)).iconAccent, isTrue);
      expect((Settings()..restore({})).iconAccent, isFalse);
    });

    testWidgets('the home-screen icon follows the setting and the accent', (
      t,
    ) async {
      final b = FakeBackend();
      final d = AppDeps(backend: b, phone: _Phone());
      await d.init();
      expect(b.appIcon, isNull, reason: 'black on white unless turned on');
      List<String> asks() =>
          b.calls.where((c) => c.startsWith('setAppIcon')).toList();
      final before = asks().length;
      d.settings.iconAccent = true;
      expect(b.appIcon, 'Moss');
      d.settings.accent = WpAccent.byName('Blue');
      expect(b.appIcon, 'Blue');
      d.settings.imperial = true; // nothing to do with the icon: no new request
      expect(asks().length, before + 2);
      d.settings.iconAccent = false;
      expect(b.appIcon, isNull);
      // Let the home-screen widgets' one-second refresh run out.
      await t.pump(const Duration(seconds: 2));
    });

    testWidgets('Appearance has the switch, off and black on white at first', (
      t,
    ) async {
      t.view.physicalSize = const Size(412, 2400);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      final d = AppDeps(backend: FakeBackend());
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: AppearancePage(deps: d),
        ),
      );
      await t.pumpAndSettle();
      final row = find.widgetWithText(WpGroupSwitch, 'App icon in your colour');
      expect(row, findsOneWidget);
      expect(find.textContaining('Off: black on white'), findsOneWidget);
      t.widget<WpGroupSwitch>(row).onChanged!(true);
      await t.pumpAndSettle();
      expect(d.settings.iconAccent, isTrue);
      expect(
        find.textContaining('The home-screen icon is moss'),
        findsOneWidget,
      );
    });
  });
}
