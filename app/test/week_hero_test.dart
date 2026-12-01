import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_health.dart';
import 'package:waypoint_app/feed_screen.dart' show WeekCard;
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/week_view.dart';
import 'package:waypoint_app/your_week.dart';

import 'support/fake_backend.dart';

final now = DateTime(2026, 11, 10, 19);

List<LogItem> log() => [
  LogItem(
    'Tuesday ride',
    sampleSummary(
      name: 'Tuesday ride',
      sport: 'ride',
      distanceM: 20000,
      startMs: DateTime(2026, 11, 10, 17).millisecondsSinceEpoch,
      movingS: 1800,
      elapsedS: 1850,
    ),
  ),
];

/// While the ring is in flight it must be a full ring, with a Material (so a text style)
/// above its words.
void expectFlightOk(WidgetTester t) {
  expect(t.takeException(), isNull);
  final rings = t.widgetList<WpRing>(find.byType(WpRing)).toList();
  expect(rings, isNotEmpty);
  expect(rings.every((r) => !r.animate), isTrue);
  expect(
    find.ancestor(of: find.byType(Text), matching: find.byType(Material)),
    findsWidgets,
  );
  final shuttleText = find.descendant(
    of: find.byType(WpRing),
    matching: find.byType(Text),
  );
  expect(shuttleText, findsWidgets);
  for (final e in shuttleText.evaluate()) {
    final style = DefaultTextStyle.of(e).style;
    // The red debug style has a double underline; the app's text never does.
    expect(style.decoration, isNot(TextDecoration.underline));
    expect(style.fontFamily, isNot('monospace'));
  }
}

void main() {
  testWidgets('the This week ring flies full, with a text style, both ways', (
    t,
  ) async {
    t.view.physicalSize = const Size(412, 1200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final b = FakeBackend();
    for (final i in log()) {
      b.items[i.id] = i.summary;
    }
    final deps = AppDeps(backend: b);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: WeekCard(
              weekView(log(), now),
              imperial: false,
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => YourWeekPage(deps: deps, now: () => now),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('This week'));
    await t.pump();
    for (var i = 0; i < 3; i++) {
      await t.pump(const Duration(milliseconds: 100));
      expectFlightOk(t);
    }
    await t.pumpAndSettle();
    expect(find.byType(YourWeekPage), findsOneWidget);

    await t.pageBack();
    await t.pump();
    for (var i = 0; i < 3; i++) {
      await t.pump(const Duration(milliseconds: 100));
      expectFlightOk(t);
    }
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });
}
