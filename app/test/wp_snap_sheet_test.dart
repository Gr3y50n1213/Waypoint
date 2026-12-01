import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/design/wp_haptics.dart';
import 'package:waypoint_app/design/wp_snap_sheet.dart';

/// Snap targeting, fling rules, tap stepping and the controller of the shared pull-up sheet
/// (ADR 0025). Snap tops are pixels from the top, smaller = higher: 100 expanded, 400 default,
/// 800 collapsed.
void main() {
  const snaps = [100.0, 400.0, 800.0];

  group('nearest snap', () {
    test('a slow release goes to the nearest', () {
      expect(WpSnapMath.target(snaps, 120, 0), 0);
      expect(WpSnapMath.target(snaps, 260, 100), 1);
      expect(WpSnapMath.target(snaps, 560, -300), 1);
      expect(WpSnapMath.target(snaps, 640, 599), 2);
    });

    test('at the halfway point the higher snap wins', () {
      expect(WpSnapMath.nearest(snaps, 250), 0);
    });

    test('one snap, or none to move to, stays put', () {
      expect(WpSnapMath.target(const [300], 500, 4000), 0);
    });
  });

  group('fling goes to the next snap in the direction of the throw', () {
    test('up from default reaches expanded, down reaches collapsed', () {
      expect(WpSnapMath.target(snaps, 400, -1200), 0);
      expect(WpSnapMath.target(snaps, 400, 1200), 2);
    });

    test(
      'a fling counts from where the sheet is, not from where it started',
      () {
        // Dragged most of the way up, then thrown DOWN gently: the next snap down is default.
        expect(WpSnapMath.target(snaps, 150, 900), 1);
        // Dragged a little way up from default, thrown UP: the next snap up is expanded.
        expect(WpSnapMath.target(snaps, 380, -900), 0);
        // Dragged a little way down from default, thrown down: collapsed.
        expect(WpSnapMath.target(snaps, 420, 900), 2);
      },
    );

    test('a snap the sheet is on (within a pixel) is not "ahead"', () {
      expect(WpSnapMath.target(snaps, 400.5, 900), 2);
      expect(WpSnapMath.target(snaps, 399.5, -900), 0);
    });

    test('a very hard throw skips one snap when there is one to skip', () {
      expect(
        WpSnapMath.target(snaps, 100, 4000),
        2,
        reason: 'expanded to collapsed',
      );
      expect(
        WpSnapMath.target(snaps, 800, -4000),
        0,
        reason: 'collapsed to expanded',
      );
      expect(WpSnapMath.target(snaps, 400, -4000), 0, reason: 'only one above');
      expect(WpSnapMath.target(snaps, 400, 4000), 2, reason: 'only one below');
      expect(
        WpSnapMath.target(snaps, 100, 3400),
        1,
        reason: 'just under the limit',
      );
    });

    test('with four snaps a hard throw skips exactly one', () {
      const four = [100.0, 300.0, 500.0, 700.0];
      expect(WpSnapMath.target(four, 100, 5000), 2);
      expect(WpSnapMath.target(four, 100, 1500), 1);
      expect(WpSnapMath.target(four, 700, -5000), 1);
    });

    test('thrown at the end it stays on the end', () {
      expect(WpSnapMath.target(snaps, 100, -3000), 0);
      expect(WpSnapMath.target(snaps, 800, 3000), 2);
    });

    test('the speed limits are what the doc says', () {
      expect(WpSnapMath.flingSpeed, 600);
      expect(WpSnapMath.hardFlingSpeed, 3500);
      // Exactly at the fling speed counts as a fling.
      expect(WpSnapMath.target(snaps, 420, 600), 2);
    });
  });

  group('tap on the grab bar', () {
    test('steps up from the middle, turns round at the ends', () {
      // Direction -1 = up. Start at default (1).
      var (i, d) = (1, -1);
      final seen = <int>[];
      for (var n = 0; n < 6; n++) {
        (i, d) = WpSnapMath.step(i, d, 3);
        seen.add(i);
      }
      expect(seen, [0, 1, 2, 1, 0, 1]);
    });

    test('from collapsed it goes to default, then expanded, then default', () {
      expect(WpSnapMath.step(2, 1, 3), (1, -1));
      expect(WpSnapMath.step(1, -1, 3), (0, -1));
      expect(WpSnapMath.step(0, -1, 3), (1, 1));
    });

    test('two snaps just swap', () {
      expect(WpSnapMath.step(0, -1, 2), (1, 1));
      expect(WpSnapMath.step(1, 1, 2), (0, -1));
    });
  });

  group('controller', () {
    late WpSnapSheetController c;

    Future<void> pumpC(
      WidgetTester t, {
      bool reduce = false,
      List<double> tops = snaps,
      int initial = 1,
    }) async {
      c = WpSnapSheetController(
        vsync: const TestVSync(),
        initialIndex: initial,
      );
      addTearDown(c.dispose);
      c.attach(tops, reduceMotion: reduce, initialIndex: initial);
    }

    testWidgets('starts on the chosen snap', (t) async {
      await pumpC(t);
      expect(c.index, 1);
      expect(c.settledIndex, 1);
      expect(c.top, 400);
      expect(c.hiddenBottom, 300);
    });

    testWidgets('animates to a snap with a spring and settles on it', (
      t,
    ) async {
      await pumpC(t);
      c.animateTo(0);
      expect(c.index, 0);
      expect(c.settledIndex, 1, reason: 'not settled yet');
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      expect(c.top, lessThan(400));
      expect(c.top, greaterThan(100));
      await t.pump(const Duration(seconds: 3));
      expect(c.top, closeTo(100, 0.5));
      expect(c.settledIndex, 0);
      expect(
        c.hiddenBottom,
        0,
        reason: 'the hidden part changes only when settled',
      );
    });

    testWidgets('reduce motion jumps', (t) async {
      await pumpC(t, reduce: true);
      c.animateTo(2);
      expect(c.top, 800);
      expect(c.settledIndex, 2);
    });

    testWidgets('a tap steps up, then back, then down, as documented', (
      t,
    ) async {
      await pumpC(t, reduce: true);
      final seen = <int>[];
      for (var n = 0; n < 5; n++) {
        c.stepNext();
        seen.add(c.index);
      }
      expect(seen, [0, 1, 2, 1, 0]);
    });

    testWidgets('tapRises says which way the next tap goes', (t) async {
      await pumpC(t, reduce: true);
      expect(c.tapRises, isTrue);
      c.animateTo(0);
      expect(c.tapRises, isFalse, reason: 'at the top the next tap goes down');
      c.animateTo(2);
      expect(c.tapRises, isTrue, reason: 'at the bottom the next tap goes up');
    });

    testWidgets('moveUp and moveDown stop at the ends', (t) async {
      await pumpC(t, reduce: true);
      c.moveUp();
      c.moveUp();
      expect(c.index, 0);
      c.moveDown();
      c.moveDown();
      c.moveDown();
      expect(c.index, 2);
    });

    testWidgets('dragging follows the finger inside the snaps', (t) async {
      await pumpC(t, reduce: true);
      c.dragStart();
      c.dragBy(-50);
      expect(c.top, 350);
      c.dragBy(-1000);
      expect(c.top, 100, reason: 'clamped at the highest snap');
      c.dragBy(5000);
      expect(c.top, 800, reason: 'clamped at the lowest snap');
    });

    testWidgets('letting go applies the fling rules', (t) async {
      await pumpC(t, reduce: true);
      c.dragStart();
      c.dragBy(-100); // 300: nearest is default (400) at rest
      c.dragEnd(0);
      expect(c.index, 1);
      c.dragStart();
      c.dragBy(-100);
      c.dragEnd(-1000);
      expect(c.index, 0, reason: 'a fling up goes to the next snap up');
      c.dragStart();
      c.dragBy(30);
      c.dragEnd(6000);
      expect(c.index, 2, reason: 'a hard throw down skips default');
    });

    testWidgets('the speed of a release comes from the finger samples', (
      t,
    ) async {
      await pumpC(t, reduce: true);
      // 100 px up in 100 ms = 1000 px/s up. Nearest would be default (300 is 100 from
      // both... 100 from default, 200 from expanded); the fling says the next snap up.
      c.dragStart(time: Duration.zero, globalY: 900);
      for (var i = 1; i <= 10; i++) {
        c.dragBy(
          -10,
          time: Duration(milliseconds: i * 10),
          globalY: 900.0 - i * 10,
        );
      }
      c.dragEnd();
      expect(c.index, 0);
    });

    testWidgets('samples that stand still make a slow release', (t) async {
      await pumpC(t, reduce: true);
      c.dragStart(time: Duration.zero, globalY: 900);
      c.dragBy(-100, time: const Duration(milliseconds: 500), globalY: 800);
      c.dragEnd();
      expect(
        c.index,
        1,
        reason: '100 px in half a second is slow: nearest snap',
      );
    });

    testWidgets('progressFrom is 0 at the snap and +-1 at the neighbours', (
      t,
    ) async {
      await pumpC(t, reduce: true);
      expect(c.progressFrom(1), 0);
      c.dragStart();
      c.dragBy(200);
      expect(c.progressFrom(1), closeTo(0.5, 1e-9));
      c.dragBy(-350);
      expect(c.progressFrom(1), closeTo(-0.5, 1e-9));
      c.dragBy(-150);
      expect(c.progressFrom(1), -1);
      expect(c.progressFrom(0), 0);
    });

    testWidgets('every change of snap plays one select haptic, no more', (
      t,
    ) async {
      await pumpC(t, reduce: true);
      WpHaptics.played.clear();
      c.moveUp();
      expect(WpHaptics.played, [WpHaptic.select]);
      c.moveUp(); // already at the top: nothing changes
      expect(WpHaptics.played.length, 1);
      c.dragStart();
      c.dragBy(10);
      c.dragEnd(0); // back to the same snap
      expect(WpHaptics.played.length, 1, reason: 'same snap, no tick');
      c.moveDown();
      expect(WpHaptics.played.length, 2);
    }, skip: !kDebugMode);

    testWidgets('a snap added at the top keeps the sheet where it was', (
      t,
    ) async {
      await pumpC(t, reduce: true);
      c.attach(const [400, 800], reduceMotion: true);
      expect(
        c.index,
        0,
        reason: 'the top snap went away, so default is index 0',
      );
      c.attach(snaps, reduceMotion: true);
      expect(c.index, 1);
      await t.pump();
      expect(c.top, 400);
    });

    testWidgets(
      'a new layout puts the sheet back on its snap after the frame',
      (t) async {
        await pumpC(t, reduce: true);
        c.attach(const [100, 500, 900], reduceMotion: true);
        await t.pump();
        expect(c.top, 500);
        expect(c.hiddenBottom, 400);
      },
    );
  });

  /// A drag at a steady [speed] (px/s), with real time stamps, so the release has a speed.
  Future<void> slowDrag(
    WidgetTester t,
    Offset from,
    Offset by, {
    double speed = 300,
  }) async {
    const steps = 20;
    final dt = Duration(
      microseconds: (by.distance / speed * 1e6 / steps).round(),
    );
    final g = await t.startGesture(from);
    var now = Duration.zero;
    for (var i = 0; i < steps; i++) {
      now += dt;
      await g.moveBy(by / steps.toDouble(), timeStamp: now);
    }
    await g.up(timeStamp: now);
  }

  group('sheet widget with a list inside', () {
    late WpSnapSheetController c;
    final list = find.byType(ListView);

    Future<void> pump(WidgetTester t, {bool contentDrags = true}) async {
      t.view.physicalSize = const Size(400, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      c = WpSnapSheetController(vsync: const TestVSync(), initialIndex: 1);
      addTearDown(c.dispose);
      // Snaps at 100, 400 and 700 of an 800 dp stack; the panel is 700 tall.
      c.attach(const [100, 400, 700], reduceMotion: true, initialIndex: 1);
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: Scaffold(
            body: Stack(
              children: [
                WpSnapSheet(
                  controller: c,
                  height: 700,
                  contentDrags: contentDrags,
                  child: Builder(
                    builder: (context) => ListView(
                      physics: WpSnapSheet.physicsOf(context),
                      children: [
                        for (var i = 0; i < 40; i++)
                          SizedBox(height: 48, child: Text('Row $i')),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await t.pump();
    }

    testWidgets('content drags move the sheet until it is at the top', (
      t,
    ) async {
      await pump(t);
      expect(c.index, 1);
      await slowDrag(t, const Offset(200, 600), const Offset(0, -400));
      await t.pump();
      expect(c.index, 0);
      expect(c.top, 100);
      expect(
        t.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
        0,
        reason: 'the list did not scroll while the sheet moved',
      );
    });

    testWidgets(
      'at the top the list scrolls, and a pull at its top hands over',
      (t) async {
        await pump(t);
        c.moveUp();
        await t.pump();
        final scroll = t.state<ScrollableState>(find.byType(Scrollable));
        await slowDrag(t, const Offset(200, 500), const Offset(0, -300));
        await t.pump();
        expect(c.index, 0);
        expect(scroll.position.pixels, greaterThan(100));
        // Back to the top of the list, then pull: the sheet comes down.
        scroll.position.jumpTo(0);
        await t.pump();
        await slowDrag(t, const Offset(200, 300), const Offset(0, 250));
        await t.pump();
        expect(c.index, 1, reason: 'handed over to the sheet');
        expect(list, findsOneWidget);
      },
    );

    testWidgets(
      'without contentDrags a list drag at the default snap only scrolls',
      (t) async {
        await pump(t, contentDrags: false);
        await slowDrag(t, const Offset(200, 600), const Offset(0, -200));
        await t.pump();
        expect(c.index, 1);
        expect(
          t.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
          greaterThan(100),
        );
      },
    );
  });
}
