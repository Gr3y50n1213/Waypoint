import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/design/wp_layout.dart';
import 'package:waypoint_app/theme.dart';

/// The title bar on pages opened over a tab (WpPage, ADR 0021): large at the top, one line as
/// it shrinks, then it slides away; scrolling up brings it back, growing as you go. A hairline
/// edge shows when content passes under it, and content is never drawn through the title.
void main() {
  Future<void> show(WidgetTester t, Widget page, {double width = 411}) async {
    t.view.physicalSize = Size(width, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.dark, Brightness.dark),
        home: page,
      ),
    );
    await t.pumpAndSettle();
  }

  final rows = [
    for (var i = 0; i < 40; i++)
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: SizedBox(height: 60, child: Text('Row $i')),
      ),
  ];

  double fontOf(WidgetTester t, String title) =>
      t.widget<Text>(find.text(title)).style!.fontSize!;

  Finder bar() => find.ancestor(
    of: find.byTooltip('Back'),
    matching: find.byType(AnimatedContainer),
  );

  BoxDecoration deco(WidgetTester t) =>
      t.widget<AnimatedContainer>(bar()).decoration! as BoxDecoration;

  /// The bar's bottom edge: the hairline when content is under it, else invisible (page colour).
  Color edge(WidgetTester t) => (deco(t).border! as Border).bottom.color;

  /// Whether the bar's title is on screen (below the top of the window).
  bool barShown(WidgetTester t, String title) {
    final f = find.text(title);
    if (f.evaluate().isEmpty) return false;
    return t.getRect(f).bottom > 0;
  }

  /// A finger dragging the page down (scrolling up) in steps, as a real drag does.
  Future<void> scrollUp(WidgetTester t, double dy) async {
    final g = await t.startGesture(t.getCenter(find.byType(CustomScrollView)));
    for (var i = 0; i < 4; i++) {
      await g.moveBy(Offset(0, dy / 4));
      await t.pump();
    }
    await g.up();
    await t.pumpAndSettle();
  }

  testWidgets(
    'large at the top; slides away going down; one line back going up',
    (t) async {
      await show(t, WpPage(title: 'Sensors and apps', children: rows));
      final c = WaypointColors.dark;
      expect(fontOf(t, 'Sensors and apps'), 34);
      expect(deco(t).color, c.paper);
      expect(edge(t), c.paper, reason: 'no edge at the top');
      // The title wraps to two lines at the top on a phone this wide (the S20 FE).
      expect(t.getSize(find.text('Sensors and apps')).height, greaterThan(60));

      await t.drag(find.byType(CustomScrollView), const Offset(0, -600));
      await t.pumpAndSettle();
      expect(barShown(t, 'Sensors and apps'), isFalse, reason: 'slid away');

      // A short scroll up brings the bar back, smaller than at the top, with its hairline edge
      // (it grows back to the large title as you keep scrolling up, as the Material 3 large top
      // app bar does).
      await scrollUp(t, 80);
      expect(barShown(t, 'Sensors and apps'), isTrue);
      expect(fontOf(t, 'Sensors and apps'), lessThan(34));
      expect(edge(t), c.contour);

      // Back at the top: large again, no edge.
      await t.drag(find.byType(CustomScrollView), const Offset(0, 3000));
      await t.pumpAndSettle();
      expect(fontOf(t, 'Sensors and apps'), 34);
      expect(edge(t), c.paper);
    },
  );

  testWidgets('content is never drawn through the title', (t) async {
    await show(t, WpPage(title: 'Sensors and apps', children: rows));
    for (final dy in [-20.0, -60.0, -120.0, -300.0, 60.0, 30.0]) {
      await t.drag(find.byType(CustomScrollView), Offset(0, dy));
      await t.pumpAndSettle();
      if (!barShown(t, 'Sensors and apps')) continue;
      final title = t.getRect(find.text('Sensors and apps'));
      // The bar ends below the letters; rows go beneath the bar, never over the title.
      expect(t.getRect(bar()).bottom, greaterThanOrEqualTo(title.bottom + 4));
    }
  });

  testWidgets('a short title stays one line and Back still works', (t) async {
    var popped = false;
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async {
                  await Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => WpPage(title: 'Route', children: rows),
                    ),
                  );
                  popped = true;
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(t.getSize(find.text('Route')).height, lessThan(45));
    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();
    expect(popped, isTrue);
  });

  testWidgets(
    'a form page: the title fits one line, stays, and gets an edge once scrolled',
    (t) async {
      await show(
        t,
        WpPage(
          title: 'Add manually',
          body: ListView(children: rows),
        ),
      );
      expect(t.getSize(find.text('Add manually')).height, lessThan(45));
      // Shrunk from the large size just enough to fit on one line.
      expect(fontOf(t, 'Add manually'), inInclusiveRange(26, 32));
      expect(edge(t), WaypointColors.dark.paper);
      await t.drag(find.byType(ListView), const Offset(0, -300));
      await t.pumpAndSettle();
      expect(
        barShown(t, 'Add manually'),
        isTrue,
        reason: 'forms keep their bar',
      );
      expect(edge(t), WaypointColors.dark.contour);
    },
  );

  testWidgets('very large text: no overflow, and it still collapses', (
    t,
  ) async {
    t.view.physicalSize = const Size(360, 800);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(360, 800),
          textScaler: TextScaler.linear(2),
        ),
        child: MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: WpPage(title: 'Sensors and apps', children: rows),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    await t.drag(find.byType(CustomScrollView), const Offset(0, -500));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    await scrollUp(t, 60);
    expect(t.takeException(), isNull);
    expect(fontOf(t, 'Sensors and apps'), lessThan(34));
  });

  testWidgets(
    'a short title is large at the top too, and shrinks as it scrolls',
    (t) async {
      await show(t, WpPage(title: 'Share', children: rows));
      expect(fontOf(t, 'Share'), 34);
      await t.drag(find.byType(CustomScrollView), const Offset(0, -20));
      await t.pump();
      final mid = fontOf(t, 'Share');
      expect(mid, lessThan(34));
      expect(mid, greaterThan(22));
    },
  );
}
