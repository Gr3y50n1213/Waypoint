import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/design/wp_overlays.dart';
import 'package:waypoint_app/theme.dart';

/// A confirm dialog's two buttons sit in one row when they fit (S20 FE, 360 dp wide: "Keep
/// recording" and "Finish" were stacked and staggered), and wrap neatly when they do not.
void main() {
  // Tests draw text in a wide stand-in font unless the real one is loaded; the buttons only fit
  // or not at the real size.
  setUpAll(() async {
    final loader = FontLoader(wpFontFamily)
      ..addFont(rootBundle.load('assets/fonts/GoogleSansFlex-700.ttf'));
    await loader.load();
  });

  Future<void> open(
    WidgetTester t, {
    double scale = 1,
    Brightness b = Brightness.dark,
  }) async {
    t.view.physicalSize = const Size(1080, 2400);
    t.view.devicePixelRatio = 3.0;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(
          b == Brightness.dark ? WaypointColors.dark : WaypointColors.light,
          b,
        ),
        builder: (c, w) => MediaQuery(
          data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
          child: w!,
        ),
        home: Builder(
          builder: (c) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showWpConfirm(
                  c,
                  title: 'Finish this activity?',
                  message: 'Next you can name it, then save it or discard it.',
                  cancel: 'Keep recording',
                  confirm: 'Finish',
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
  }

  for (final b in Brightness.values) {
    testWidgets('the two buttons share a row at normal text (${b.name})', (
      t,
    ) async {
      await open(t, b: b);
      final keep = t.getRect(find.text('Keep recording'));
      final fin = t.getRect(find.text('Finish'));
      expect(
        (keep.center.dy - fin.center.dy).abs(),
        lessThan(8),
        reason: 'same row',
      );
      expect(
        fin.left,
        greaterThan(keep.right),
        reason: 'Finish is on the right',
      );
      final dialog = t.getRect(find.byType(AlertDialog));
      expect(fin.right, lessThanOrEqualTo(dialog.right));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('at very large text they wrap without overflowing', (t) async {
    await open(t, scale: 2);
    expect(t.takeException(), isNull);
    expect(find.text('Keep recording'), findsOneWidget);
    expect(find.text('Finish'), findsOneWidget);
  });
}
