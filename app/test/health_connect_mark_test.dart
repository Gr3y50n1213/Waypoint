import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_icons.dart';
import 'package:waypoint_app/health_connect_mark.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/you_pages.dart';

import 'support/fake_backend.dart';

// A 1 x 1 PNG, standing in for the icon the phone's Health Connect app draws.
final png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

Future<void> show(WidgetTester t, FakeBackend b) async {
  t.view.physicalSize = const Size(412, 1600);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: SensorsAndAppsPage(deps: AppDeps(backend: b)),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  setUp(HealthConnectMark.forget);

  testWidgets('the real Health Connect logo when the phone has it', (t) async {
    await show(t, FakeBackend()..hcIcon = png);
    expect(
      find.descendant(
        of: find.byType(HealthConnectMark),
        matching: find.byType(Image),
      ),
      findsOneWidget,
    );
  });

  testWidgets('a plain heart when it does not', (t) async {
    await show(t, FakeBackend());
    expect(
      find.descendant(
        of: find.byType(HealthConnectMark),
        matching: find.byIcon(WpIcons.heart),
      ),
      findsOneWidget,
    );
  });

  testWidgets('the page says only what is needed', (t) async {
    await show(t, FakeBackend());
    expect(find.text('Samsung Health, Fitbit and more'), findsOneWidget);
    expect(find.text('Bring in your past workouts'), findsOneWidget);
    expect(find.text('GPX, TCX and FIT files'), findsOneWidget);
    // No row says more than a short line.
    for (final w in t.widgetList<Text>(find.byType(Text))) {
      final s = w.data ?? '';
      expect(s.length, lessThan(90), reason: s);
    }
  });
}
