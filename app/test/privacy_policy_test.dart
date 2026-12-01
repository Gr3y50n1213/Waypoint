import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/privacy_policy_page.dart';
import 'package:waypoint_app/theme.dart';

/// The policy as shipped (the same file the web page is made from).
String shipped() => File(privacyPolicyAsset).readAsStringSync();

void main() {
  test(
    'the small Markdown reads as title, headings, paragraphs and bullets',
    () {
      final parts = parsePolicy('''
# Title

A paragraph that
goes on.

## Heading
- one
- two

Last.
''');
      expect(
        [for (final p in parts) p.kind],
        [
          PolicyKind.title,
          PolicyKind.paragraph,
          PolicyKind.heading,
          PolicyKind.bullet,
          PolicyKind.bullet,
          PolicyKind.paragraph,
        ],
      );
      expect(parts[1].text, 'A paragraph that goes on.');
      expect(parts[2].text, 'Heading');
    },
  );

  test('the shipped policy says what Health Connect requires', () {
    final text = shipped();
    final headings = [
      for (final p in parsePolicy(text))
        if (p.kind == PolicyKind.heading) p.text,
    ];
    // The section Health Connect's rationale opens at.
    expect(headings, contains('Health Connect'));
    expect(headings, contains('Deleting your data'));
    // Health Connect's Limited Use statement, word for word.
    expect(
      text,
      contains(
        "Waypoint's use of information received from Health Connect adheres to the Health Connect Permissions policy, including the Limited Use requirements.",
      ),
    );
    // Each kind of data Waypoint reads or writes there is named.
    for (final w in ['workouts', 'routes', 'heart rate', 'distance']) {
      expect(text, contains(w), reason: w);
    }
    expect(text, contains('Last updated'));
    // A contact for questions and for deleting an account without the app (Google Play).
    expect(headings, contains('Contact'));
    expect(text, contains('waypoint@example.org'));
  });

  testWidgets('the page shows the policy and opens at the section asked for', (
    t,
  ) async {
    t.view.physicalSize = const Size(400, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: PrivacyPolicyPage(section: 'Health Connect', source: shipped()),
      ),
    );
    await t.pumpAndSettle();
    // Opened at a section, the page has scrolled, so its title bar has slid away (ADR 0021).
    final heading = find.text('Health Connect');
    expect(heading, findsOneWidget);
    // Scrolled to it: the heading is near the top.
    final y = t.getTopLeft(heading).dy;
    expect(y, lessThan(300));
    expect(y, greaterThanOrEqualTo(0));
    expect(t.takeException(), isNull);
  });

  testWidgets('at double text size nothing spills over', (t) async {
    t.view.physicalSize = const Size(360, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.dark, Brightness.dark),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 800),
            textScaler: TextScaler.linear(2),
          ),
          child: PrivacyPolicyPage(source: shipped()),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });
}
