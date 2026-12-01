import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/design/wp_navigation.dart';
import 'package:waypoint_app/theme.dart';

/// Owner, 2026-11-26: tapping the centre Record button showed nothing, while the other tabs
/// stretch open when chosen. Record now presses in under the finger and springs back.
void main() {
  Future<void> bar(WidgetTester t) => t.pumpWidget(
    MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: Scaffold(
        bottomNavigationBar: WpNavigationBar(
          selected: 0,
          onSelected: (_) {},
          destinations: const [
            WpDestination('Feed', Icons.home),
            WpDestination('Maps', Icons.map),
            WpDestination('Record', Icons.add, emphasised: true),
            WpDestination('Log', Icons.list),
            WpDestination('You', Icons.person),
          ],
        ),
      ),
    ),
  );

  double scaleOf(WidgetTester t, IconData icon) {
    final transforms = t.widgetList<Transform>(
      find.ancestor(of: find.byIcon(icon), matching: find.byType(Transform)),
    );
    return transforms
        .map((x) => x.transform.storage[0])
        .reduce((a, b) => a < b ? a : b);
  }

  testWidgets('Record presses in while held and springs back', (t) async {
    await bar(t);
    expect(scaleOf(t, Icons.add), closeTo(1, 0.001));
    final g = await t.startGesture(t.getCenter(find.byIcon(Icons.add)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 150));
    expect(
      scaleOf(t, Icons.add),
      lessThan(0.97),
      reason: 'pressed in, so the tap is seen',
    );
    await g.up();
    await t.pumpAndSettle();
    expect(scaleOf(t, Icons.add), closeTo(1, 0.001), reason: 'springs back');
  });

  testWidgets('a quick tap on Record still shows the whole press (owner, 2026-11-28)', (t) async {
    // A real tap lasts a frame or two: the press used to spring back before it showed.
    await bar(t);
    final g = await t.startGesture(t.getCenter(find.byIcon(Icons.add)));
    await t.pump(const Duration(milliseconds: 16));
    await g.up();
    var lowest = 1.0;
    for (var i = 0; i < 12; i++) {
      await t.pump(const Duration(milliseconds: 16));
      final s = scaleOf(t, Icons.add);
      if (s < lowest) lowest = s;
    }
    expect(lowest, lessThan(0.92), reason: 'pressed in far enough to be seen after a quick tap');
    await t.pumpAndSettle();
    expect(scaleOf(t, Icons.add), closeTo(1, 0.001), reason: 'and springs back');
  });

  testWidgets('the other tabs keep their own animation, not the press', (
    t,
  ) async {
    await bar(t);
    final g = await t.startGesture(t.getCenter(find.byIcon(Icons.map)));
    await t.pump(const Duration(milliseconds: 150));
    expect(scaleOf(t, Icons.map), closeTo(1, 0.001));
    await g.up();
    await t.pumpAndSettle();
  });
}
