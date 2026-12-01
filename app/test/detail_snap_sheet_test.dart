import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/detail.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

/// The three-state pull-up sheet on Activity Detail (ADR 0025): Expanded, Default, Collapsed.
/// A 412 x 915 window: the map is 38% (347.7 dp), Expanded stops 64 dp from the top (8 + the
/// 48 dp button row + 8), Collapsed leaves the 76 dp strip at the bottom.
const _mapH = 915 * 0.38;
const _expandedTop = 64.0;

Future<void> pumpDetail(
  WidgetTester t, {
  bool dark = false,
  double textScale = 1,
  bool reduceMotion = false,
  Size size = const Size(412, 915),
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  final b = FakeBackend()..items['a'] = sampleSummary();
  await t.pumpWidget(
    MaterialApp(
      theme: dark
          ? buildTheme(WaypointColors.dark, Brightness.dark)
          : buildTheme(WaypointColors.light, Brightness.light),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: reduceMotion,
        ),
        child: child!,
      ),
      home: Scaffold(
        body: ActivityDetail(
          deps: AppDeps(backend: b),
          id: 'a',
          showBack: true,
          onDeleted: () {},
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

final _name = find.text('Morning run');

/// Where the panel's top is, from where its title sits (the title is a fixed distance below).
double _nameY(WidgetTester t) => t.getTopLeft(_name).dy;

double _chipOpacity(WidgetTester t) => t
    .widget<Opacity>(
      find
          .ancestor(of: find.text('10.20 km'), matching: find.byType(Opacity))
          .first,
    )
    .opacity;

ScrollableState _overviewScroll(WidgetTester t) => t.state<ScrollableState>(
  find
      .byWidgetPredicate((w) => w is Scrollable && w.axis == Axis.vertical)
      .first,
);

void main() {
  group('three snaps', () {
    testWidgets('opens at Default with the numbers on the map', (t) async {
      await pumpDetail(t);
      final open = _nameY(t);
      // The title sits under the grab bar, about 21 dp below the panel's top.
      expect(open, closeTo(_mapH + 21, 12));
      expect(_chipOpacity(t), 1);
      expect(t.takeException(), isNull);
    });

    testWidgets(
      'a drag up reaches Expanded, under the Back, Share and More row',
      (t) async {
        await pumpDetail(t);
        final open = _nameY(t);
        await t.drag(_name, const Offset(0, -600));
        await t.pumpAndSettle();
        expect(_nameY(t), closeTo(open - (_mapH - _expandedTop), 1));
        expect(
          _chipOpacity(t),
          0,
          reason: 'the numbers fade out above Default',
        );
        // The buttons stay above the panel and can be reached.
        expect(
          t.getRect(find.text('Share')).bottom,
          lessThanOrEqualTo(_expandedTop),
        );
        expect(
          t.getRect(find.text('Back')).bottom,
          lessThanOrEqualTo(_expandedTop),
        );
      },
    );

    testWidgets(
      'a drag down reaches Collapsed, and shows the numbers on the strip',
      (t) async {
        await pumpDetail(t);
        final open = _nameY(t);
        await t.drag(_name, const Offset(0, 700));
        await t.pumpAndSettle();
        expect(_nameY(t), greaterThan(open + 400));
        expect(_nameY(t), lessThan(915));
        expect(find.textContaining('10.20 km ·'), findsOneWidget);
        expect(_chipOpacity(t), 0);
      },
    );

    testWidgets('a half drag settles on the nearest snap', (t) async {
      await pumpDetail(t);
      final open = _nameY(t);
      await t.drag(_name, const Offset(0, -80));
      await t.pumpAndSettle();
      expect(
        _nameY(t),
        closeTo(open, 1),
        reason: 'less than half way up: back to Default',
      );
      await t.drag(_name, const Offset(0, -200));
      await t.pumpAndSettle();
      expect(_nameY(t), closeTo(open - (_mapH - _expandedTop), 1));
    });

    testWidgets('the key numbers fade as the panel leaves Default', (t) async {
      await pumpDetail(t);
      final g = await t.startGesture(t.getCenter(_name));
      await g.moveBy(const Offset(0, -20)); // past the drag slop
      await g.moveBy(const Offset(0, -20));
      await t.pump();
      final partway = _chipOpacity(t);
      expect(partway, lessThan(1));
      expect(partway, greaterThan(0));
      await g.moveBy(const Offset(0, -150));
      await t.pump();
      expect(_chipOpacity(t), 0);
      await g.up();
      await t.pumpAndSettle();
    });

    testWidgets('a fling goes to the next snap, a hard throw skips one', (
      t,
    ) async {
      await pumpDetail(t);
      final open = _nameY(t);
      final expanded = open - (_mapH - _expandedTop);
      // A short, quick flick up: nearest would be Default, the fling says Expanded.
      await t.fling(_name, const Offset(0, -60), 1500);
      await t.pumpAndSettle();
      expect(_nameY(t), closeTo(expanded, 1));
      // A quick flick down from Expanded goes only as far as Default.
      await t.fling(_name, const Offset(0, 40), 1500);
      await t.pumpAndSettle();
      expect(_nameY(t), closeTo(open, 1));
      // Up again, then a very hard throw down skips Default.
      await t.fling(_name, const Offset(0, -60), 1500);
      await t.pumpAndSettle();
      await t.fling(_name, const Offset(0, 40), 6000);
      await t.pumpAndSettle();
      expect(_nameY(t), greaterThan(open + 400));
    });
  });

  group('tapping the grab bar', () {
    testWidgets('steps Default, Expanded, Default, Collapsed, Default', (
      t,
    ) async {
      await pumpDetail(t);
      final open = _nameY(t);
      final expanded = open - (_mapH - _expandedTop);
      Future<void> tap() async {
        await t.tap(_name);
        await t.pumpAndSettle();
      }

      await tap();
      expect(
        _nameY(t),
        closeTo(expanded, 1),
        reason: 'first tap: more details',
      );
      await tap();
      expect(_nameY(t), closeTo(open, 1), reason: 'back to Default');
      await tap();
      expect(
        _nameY(t),
        greaterThan(open + 400),
        reason: 'then on to Collapsed',
      );
      await tap();
      expect(
        _nameY(t),
        closeTo(open, 1),
        reason: 'a tap on the strip opens Default',
      );
      await tap();
      expect(_nameY(t), closeTo(expanded, 1));
    });

    testWidgets('with reduce motion the panel jumps', (t) async {
      await pumpDetail(t, reduceMotion: true);
      final open = _nameY(t);
      await t.tap(_name);
      await t.pump();
      expect(_nameY(t), closeTo(open - (_mapH - _expandedTop), 1));
    });

    testWidgets('with motion it takes a few frames', (t) async {
      await pumpDetail(t);
      final open = _nameY(t);
      await t.tap(_name);
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      expect(_nameY(t), lessThan(open - 5));
      expect(_nameY(t), greaterThan(open - (_mapH - _expandedTop) + 5));
      await t.pumpAndSettle();
    });
  });

  group('scrolling inside the panel', () {
    testWidgets('at Default the tab content scrolls and the panel stays', (
      t,
    ) async {
      await pumpDetail(t);
      final open = _nameY(t);
      final scroll = _overviewScroll(t);
      expect(
        scroll.position.maxScrollExtent,
        greaterThan(100),
        reason: 'long content',
      );
      await t.dragFrom(const Offset(200, 760), const Offset(0, -200));
      await t.pumpAndSettle();
      expect(scroll.position.pixels, greaterThan(50));
      expect(_nameY(t), closeTo(open, 1));
      // And back down: the content scrolls back, the panel still does not move.
      await t.dragFrom(const Offset(200, 600), const Offset(0, 400));
      await t.pumpAndSettle();
      expect(scroll.position.pixels, 0);
      expect(
        _nameY(t),
        closeTo(open, 1),
        reason: 'only the grab bar and title drag at Default',
      );
    });

    testWidgets(
      'at Expanded, pulling down on content at its top moves the panel to Default',
      (t) async {
        await pumpDetail(t);
        final open = _nameY(t);
        final expanded = open - (_mapH - _expandedTop);
        await t.tap(_name);
        await t.pumpAndSettle();
        expect(_nameY(t), closeTo(expanded, 1));
        await t.dragFrom(const Offset(200, 600), const Offset(0, 260));
        await t.pumpAndSettle();
        expect(_nameY(t), closeTo(open, 1));
        expect(_overviewScroll(t).position.pixels, 0);
      },
    );

    testWidgets(
      'at Expanded, scrolling up moves the content and the panel stays',
      (t) async {
        // A short window, so the overview is longer than the panel even at Expanded.
        await pumpDetail(t, size: const Size(412, 640));
        final open = _nameY(t);
        final expanded = open - (640 * 0.38 - _expandedTop);
        await t.tap(_name);
        await t.pumpAndSettle();
        expect(_nameY(t), closeTo(expanded, 1));
        final scroll = _overviewScroll(t);
        expect(scroll.position.maxScrollExtent, greaterThan(100));
        await t.dragFrom(const Offset(6, 500), const Offset(0, -200));
        await t.pumpAndSettle();
        expect(_nameY(t), closeTo(expanded, 1));
        expect(scroll.position.pixels, greaterThan(50));
        // Pulled down while the content is NOT at its top: the content scrolls first.
        await t.dragFrom(const Offset(6, 400), const Offset(0, 100));
        await t.pumpAndSettle();
        expect(_nameY(t), closeTo(expanded, 1));
        expect(scroll.position.pixels, lessThan(150));
      },
    );

    testWidgets('at Expanded a short tab still hands the pull to the panel', (
      t,
    ) async {
      await pumpDetail(t);
      final open = _nameY(t);
      await t.tap(_name);
      await t.pumpAndSettle();
      await t.tap(find.text('Compare'));
      await t.pumpAndSettle();
      await t.dragFrom(const Offset(200, 700), const Offset(0, 260));
      await t.pumpAndSettle();
      expect(_nameY(t), closeTo(open, 1));
    });

    testWidgets('the last item can scroll into view at Default', (t) async {
      await pumpDetail(t);
      final scroll = _overviewScroll(t);
      scroll.position.jumpTo(scroll.position.maxScrollExtent);
      await t.pump();
      final viewport = t.getRect(
        find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axis == Axis.vertical,
            )
            .first,
      );
      expect(
        viewport.bottom,
        lessThanOrEqualTo(915.5),
        reason: 'the scrollable ends at the screen edge, not below it',
      );
    });
  });

  group('words for TalkBack', () {
    // The grab bar's node: a button whose label is the next step, with the other steps as
    // custom actions.
    final stepNode = find.semantics.byLabel(RegExp('^Show more'));
    List<String> actions(WidgetTester t) => [
      for (final id
          in stepNode
                  .evaluate()
                  .single
                  .getSemanticsData()
                  .customSemanticsActionIds ??
              <int>[])
        CustomSemanticsAction.getAction(id)!.label!,
    ];

    testWidgets('a button and two custom actions move the panel', (t) async {
      final handle = t.ensureSemantics();
      await pumpDetail(t);
      final open = _nameY(t);
      final expanded = open - (_mapH - _expandedTop);
      expect(actions(t), ['Show more details', 'Show more of the map']);

      t.semantics.customAction(
        stepNode,
        const CustomSemanticsAction(label: 'Show more details'),
      );
      await t.pumpAndSettle();
      expect(_nameY(t), closeTo(expanded, 1));
      // At the top, "more details" is gone and only "more of the map" is offered.
      expect(actions(t), ['Show more of the map']);
      t.semantics.customAction(
        stepNode,
        const CustomSemanticsAction(label: 'Show more of the map'),
      );
      await t.pumpAndSettle();
      expect(_nameY(t), closeTo(open, 1));
      handle.dispose();
    });

    testWidgets('the button says where it goes and the state is read out', (
      t,
    ) async {
      final handle = t.ensureSemantics();
      await pumpDetail(t);
      var data = stepNode.evaluate().single.getSemanticsData();
      expect(data.label, startsWith('Show more details'));
      expect(data.value, 'Default');
      expect(data.flagsCollection.isButton, isTrue);
      t.semantics.tap(stepNode);
      await t.pumpAndSettle();
      data = stepNode.evaluate().single.getSemanticsData();
      expect(data.label, startsWith('Show more of the map'));
      expect(data.value, 'Expanded');
      handle.dispose();
    });
  });

  group('looks', () {
    testWidgets(
      'text at twice the size reaches all three snaps without overflow',
      (t) async {
        // 500 dp wide: the tests draw text in a block font that is wider than the real one, and
        // the Back, Share and More row (not part of the sheet) would not fit 412 at this size.
        await pumpDetail(t, textScale: 2, size: const Size(500, 915));
        final open = _nameY(t);
        await t.tap(_name);
        await t.pumpAndSettle();
        expect(_nameY(t), lessThan(open - 200));
        await t.tap(_name);
        await t.pumpAndSettle();
        await t.drag(_name, const Offset(0, 700));
        await t.pumpAndSettle();
        expect(_nameY(t), greaterThan(open + 300));
        expect(_nameY(t), lessThan(915));
        final err = t.takeException();
        if (err != null) {
          fail(err is FlutterError ? err.toStringDeep() : '$err');
        }
      },
    );

    testWidgets('dark mode draws all three snaps', (t) async {
      await pumpDetail(t, dark: true);
      await t.tap(_name);
      await t.pumpAndSettle();
      await t.tap(_name);
      await t.pumpAndSettle();
      await t.drag(_name, const Offset(0, 700));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      final paper = WaypointColors.dark.paper;
      final decorated = t.widgetList<DecoratedBox>(find.byType(DecoratedBox));
      expect(
        decorated.any(
          (d) =>
              d.decoration is BoxDecoration &&
              (d.decoration as BoxDecoration).color == paper,
        ),
        isTrue,
        reason: 'the panel uses the dark page colour',
      );
    });

    testWidgets('a wide window keeps two snaps (no Expanded)', (t) async {
      await pumpDetail(t, size: const Size(1280, 800));
      final open = _nameY(t);
      await t.tap(_name);
      await t.pumpAndSettle();
      expect(
        _nameY(t),
        greaterThan(open + 300),
        reason: 'a tap goes down, there is no Expanded',
      );
      await t.tap(_name);
      await t.pumpAndSettle();
      expect(_nameY(t), closeTo(open, 1));
    });
  });
}
