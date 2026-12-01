import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/design/components.dart';
import 'package:waypoint_app/theme.dart';

void main() {
  group('system bars', () {
    for (final b in Brightness.values) {
      test('$b: see-through, no scrim, icons readable', () {
        final s = systemBars(b);
        expect(s.statusBarColor, const Color(0x00000000));
        expect(s.systemNavigationBarColor, const Color(0x00000000));
        expect(s.systemNavigationBarDividerColor, const Color(0x00000000));
        expect(s.systemStatusBarContrastEnforced, isFalse);
        expect(s.systemNavigationBarContrastEnforced, isFalse);
        final icons = b == Brightness.dark ? Brightness.light : Brightness.dark;
        expect(s.statusBarIconBrightness, icons);
        expect(s.systemNavigationBarIconBrightness, icons);
      });
    }

    test('the theme gives app bars the same bars', () {
      final t = buildTheme(WaypointColors.dark, Brightness.dark);
      expect(t.appBarTheme.systemOverlayStyle, systemBars(Brightness.dark));
    });
  });

  testWidgets(
    'every sport badge uses the one accent; a split ranks accent, moss, clay',
    (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: Builder(
            builder: (c) {
              ctx = c;
              return const SizedBox();
            },
          ),
        ),
      );
      final c = WaypointColors.light;
      for (final s in [
        'run',
        'ride',
        'walk',
        'hike',
        'swim',
        'strength',
        'yoga',
        'other',
      ]) {
        expect(sportColor(ctx, s), c.primary, reason: s);
      }
      expect(
        [for (var i = 0; i < 5; i++) shareColor(ctx, i)],
        [c.primary, c.secondary, c.tertiary, c.inkMuted, c.inkMuted],
      );
    },
  );

  test('numbers have equal-width digits in buttons, chips, tabs and the bottom bar', () {
    final t = buildTheme(WaypointColors.light, Brightness.light);
    bool tab(TextStyle? s) =>
        s?.fontFeatures?.contains(const FontFeature.tabularFigures()) ?? false;
    expect(tab(t.filledButtonTheme.style?.textStyle?.resolve({})), isTrue);
    expect(tab(t.outlinedButtonTheme.style?.textStyle?.resolve({})), isTrue);
    expect(tab(t.textButtonTheme.style?.textStyle?.resolve({})), isTrue);
    expect(tab(t.chipTheme.labelStyle), isTrue);
    expect(tab(t.tabBarTheme.labelStyle), isTrue);
    expect(tab(t.navigationBarTheme.labelTextStyle?.resolve({})), isTrue);
    expect(tab(t.navigationRailTheme.selectedLabelTextStyle), isTrue);
    expect(tab(t.snackBarTheme.contentTextStyle), isTrue);
    for (final s in [
      t.textTheme.bodyMedium,
      t.textTheme.titleLarge,
      t.textTheme.labelLarge,
    ]) {
      expect(tab(s), isTrue);
    }
  });
}
