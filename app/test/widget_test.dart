import 'package:flutter/painting.dart' show Color, HSLColor;
import 'package:flutter/widgets.dart' show Brightness;
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/main.dart';

import 'support/fake_backend.dart';

import 'package:waypoint_app/design/wp_palette.dart';
import 'package:waypoint_app/theme.dart';

void main() {
  contrastSanity();
  testWidgets('shows the five labelled tabs and switches between them', (
    tester,
  ) async {
    await tester.pumpWidget(WaypointApp(deps: AppDeps(backend: FakeBackend())));
    for (final label in ['Record', 'Feed', 'Maps', 'Log', 'You']) {
      expect(find.text(label), findsWidgets);
    }
    await tester.tap(find.text('Log').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Nothing here yet'), findsOneWidget);
  });

  group('WCAG AA contrast (style guide palette)', () {
    for (final entry in {
      'light': WaypointColors.light,
      'dark': WaypointColors.dark,
    }.entries) {
      final c = entry.value;
      final pairs = {
        'ink on paper': [c.ink, c.paper],
        'primary on paper': [c.primary, c.paper],
        'onPrimary on primary': [c.onPrimary, c.primary],
        'secondary on paper': [c.secondary, c.paper],
        'onSecondary on secondary': [c.onSecondary, c.secondary],
        'warning on paper': [c.warning, c.paper],
        'ink on surface': [c.ink, c.surface],
        'ink on surfaceAlt': [c.ink, c.surfaceAlt],
        'inkMuted on paper': [c.inkMuted, c.paper],
        'inkMuted on surface': [c.inkMuted, c.surface],
        'inkMuted on surfaceAlt': [c.inkMuted, c.surfaceAlt],
        'primary on surface': [c.primary, c.surface],
        'primary on surfaceAlt': [c.primary, c.surfaceAlt],
        'positive on paper': [c.positive, c.paper],
        'positive on surface': [c.positive, c.surface],
        'warning on surface': [c.warning, c.surface],
        'danger on paper': [c.danger, c.paper],
        'danger on surface': [c.danger, c.surface],
        'tertiary on paper': [c.tertiary, c.paper],
        'tertiary on surface': [c.tertiary, c.surface],
      };
      pairs.forEach((name, p) {
        test('${entry.key}: $name >= 4.5', () {
          final r = contrastRatio(p[0], p[1]);
          expect(
            r,
            greaterThanOrEqualTo(4.5),
            reason: '$name is ${r.toStringAsFixed(2)}',
          );
        });
      });
    }
  });

  group('the route colour', () {
    // The route follows the accent the person chose (the visionary, 2026-11-07), so it can share
    // the buttons' hue; the white casing on maps keeps it apart. Line graphics need 3:1 against
    // what they are drawn on: the map land the offline style draws under a route.
    for (final a in WpAccent.all) {
      test('${a.name}: at least 3:1 on light and dark map land', () {
        final light = WaypointColors.of(a, Brightness.light).route;
        final dark = WaypointColors.of(a, Brightness.dark).route;
        expect(
          contrastRatio(light, const Color(0xFFE4DFD0)),
          greaterThanOrEqualTo(3.0),
        );
        expect(
          contrastRatio(light, WaypointColors.of(a, Brightness.light).paper),
          greaterThanOrEqualTo(3.0),
        );
        expect(
          contrastRatio(dark, const Color(0xFF232823)),
          greaterThanOrEqualTo(3.0),
        );
        expect(
          contrastRatio(dark, WaypointColors.of(a, Brightness.dark).paper),
          greaterThanOrEqualTo(3.0),
        );
        expect(
          HSLColor.fromColor(light).hue,
          closeTo(a.hue, 2),
          reason: 'the accent\'s own hue',
        );
      });
    }
  });
}

void contrastSanity() {
  test('contrast function matches known WCAG values', () {
    expect(
      contrastRatio(const Color(0xFF000000), const Color(0xFFFFFFFF)),
      closeTo(21.0, 0.01),
    );
    expect(
      contrastRatio(const Color(0xFFFFFFFF), const Color(0xFFFFFFFF)),
      closeTo(1.0, 0.001),
    );
    // #767676 on white is the classic ~4.54:1 boundary case.
    expect(
      contrastRatio(const Color(0xFF767676), const Color(0xFFFFFFFF)),
      closeTo(4.54, 0.02),
    );
  });
}
