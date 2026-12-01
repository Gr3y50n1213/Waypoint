import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/design/wp_tab_frame.dart';
import 'package:waypoint_app/theme.dart';

/// The frame of a main tab (Feed, Log, You; ADR 0021): the header slides away scrolling down,
/// comes back scrolling up, is shown near the top, and lists leave room for it and for the
/// floating bottom bar.
void main() {
  Future<void> show(WidgetTester t, {double barRoom = 90}) async {
    t.view.physicalSize = const Size(400, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(400, 800),
            padding: EdgeInsets.only(top: 24, bottom: barRoom),
          ),
          child: Scaffold(
            body: WpTabFrame(
              header: const SizedBox(height: 100, child: Text('Header')),
              body: Builder(
                builder: (context) => ListView(
                  padding: wpListPadding(context, const EdgeInsets.all(16)),
                  children: [
                    for (var i = 0; i < 60; i++)
                      SizedBox(height: 60, child: Text('Row $i')),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  double headerTop(WidgetTester t) => t.getRect(find.text('Header')).top;

  testWidgets(
    'the first row starts below the header, the last clears the bar',
    (t) async {
      await show(t);
      expect(headerTop(t), 24, reason: 'under the status bar');
      // The header is 100 high plus its 1 px edge.
      expect(t.getRect(find.text('Row 0')).top, 24 + 101 + 16);
      final list = t.widget<ListView>(find.byType(ListView));
      expect((list.padding! as EdgeInsets).bottom, 16 + 90);
    },
  );

  testWidgets('scrolling down hides the header, scrolling up brings it back', (
    t,
  ) async {
    await show(t);
    await t.drag(find.byType(ListView), const Offset(0, -600));
    await t.pumpAndSettle();
    expect(headerTop(t), lessThan(0), reason: 'slid away');
    await t.drag(find.byType(ListView), const Offset(0, 40));
    await t.pumpAndSettle();
    expect(headerTop(t), 24, reason: 'back on a scroll up');
    await t.drag(find.byType(ListView), const Offset(0, -200));
    await t.pumpAndSettle();
    expect(headerTop(t), lessThan(0));
    // Back at the top it is always shown.
    await t.drag(find.byType(ListView), const Offset(0, 5000));
    await t.pumpAndSettle();
    expect(headerTop(t), 24);
  });

  testWidgets('reduce motion: it still hides and shows, without sliding', (
    t,
  ) async {
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await show(t);
    await t.drag(find.byType(ListView), const Offset(0, -600));
    await t.pump();
    await t.pump(const Duration(milliseconds: 20));
    expect(t.takeException(), isNull);
  });
}
