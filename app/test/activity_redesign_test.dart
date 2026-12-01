import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/charts.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/detail.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

Future<void> pumpDetail(WidgetTester t) async {
  t.view.physicalSize = const Size(412, 915);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  final b = FakeBackend()..items['a'] = sampleSummary();
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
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

void main() {
  group('activity page (option C)', () {
    testWidgets('the key numbers sit on the map as chips', (t) async {
      await pumpDetail(t);
      expect(find.text('10.20 km'), findsOneWidget);
      expect(find.textContaining('/km'), findsWidgets);
      expect(t.takeException(), isNull);
    });

    testWidgets(
      'pulling the panel down shows the map nearly full screen; pulling up brings it back',
      (t) async {
        await pumpDetail(t);
        final name = find.text('Morning run');
        final open = t.getTopLeft(name).dy;
        await t.drag(name, const Offset(0, 500));
        await t.pumpAndSettle();
        final down = t.getTopLeft(name).dy;
        expect(down, greaterThan(open + 300), reason: 'the panel went down');
        expect(down, lessThan(915), reason: 'its top stays on screen');
        expect(
          find.text('10.20 km · 52:40 · 05:10 /km').evaluate().isNotEmpty ||
              find.textContaining('10.20 km ·').evaluate().isNotEmpty,
          isTrue,
          reason: 'the strip shows the numbers when the panel is down',
        );
        // A tap on the strip brings the panel back.
        await t.tap(name);
        await t.pumpAndSettle();
        expect(t.getTopLeft(name).dy, closeTo(open, 2));
        // So does pulling it up after pulling it down again.
        await t.drag(name, const Offset(0, 500));
        await t.pumpAndSettle();
        await t.drag(name, const Offset(0, -500));
        await t.pumpAndSettle();
        expect(t.getTopLeft(name).dy, closeTo(open, 2));
      },
    );

    testWidgets(
      'dragging on one chart draws the line on all, but only that chart shows a reading',
      (t) async {
        await pumpDetail(t);
        await t.tap(find.text('Charts'));
        await t.pumpAndSettle();
        final hr = find.bySemanticsLabel(RegExp('^Heart rate chart'));
        expect(hr, findsOneWidget);
        final box = t.getRect(hr);
        final g = await t.startGesture(
          Offset(box.left + 40, box.center.dy + 20),
        );
        await g.moveBy(const Offset(60, 0));
        await t.pump();
        // The bubble on heart rate: a value in bpm with your zone for it, and distance.
        expect(
          find.textContaining(
            RegExp(r'^\d+ bpm · (light|easy|moderate|hard) · '),
          ),
          findsOneWidget,
        );
        // No bubble on the pace chart.
        expect(find.textContaining(RegExp(r'/km · .* km$')), findsNothing);
        await g.up();
        await t.pump();
        expect(
          find.textContaining(RegExp(r' bpm · (light|easy|moderate|hard)')),
          findsNothing,
          reason: 'lifting clears it',
        );
      },
    );

    testWidgets('heart rate is coloured by your three zones, with a key', (
      t,
    ) async {
      await pumpDetail(t);
      await t.tap(find.text('Charts'));
      await t.pumpAndSettle();
      for (final z in ['Easy', 'Moderate', 'Hard']) {
        expect(find.text(z), findsWidgets, reason: z);
      }
      // The old five bands of the activity's own highest reading are gone.
      expect(find.text('Z5'), findsNothing);
    });

    testWidgets('tapping a chart opens its analysis', (t) async {
      await pumpDetail(t);
      await t.tap(find.text('Charts'));
      await t.pumpAndSettle();
      await t.tap(find.bySemanticsLabel(RegExp('^Pace chart')));
      await t.pumpAndSettle();
      expect(find.text('Average'), findsOneWidget);
      expect(find.text('Each kilometre'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  });

  group('chart helpers', () {
    test('the cursor knows which chart is touched and clears on release', () {
      final c = ChartCursor();
      var notified = 0;
      c.addListener(() => notified++);
      c.touch(0.4, 'hr');
      expect(c.value, 0.4);
      expect(c.owner, 'hr');
      c.touch(0.4, 'pace');
      expect(c.owner, 'pace');
      expect(
        notified,
        2,
        reason: 'a new owner at the same spot still repaints',
      );
      c.release();
      expect(c.value, isNull);
      expect(c.owner, isNull);
    });
  });
}
