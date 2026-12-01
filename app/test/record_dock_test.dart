import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/motion.dart';
import 'package:waypoint_app/design/wp_shapes.dart';
import 'package:waypoint_app/record_dock.dart';
import 'package:waypoint_app/record_screen.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

// The Record dock (ADR 0024): one bar for ready-to-start and recording. Start morphs into
// Pause, Options and Sensor give way to Lap and Map, and the same dock stays on screen.

Widget host(Widget child, {bool still = false}) => MaterialApp(
  theme: buildTheme(WaypointColors.light, Brightness.light),
  builder: still
      ? (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        )
      : null,
  home: Scaffold(body: child),
);

void setSize(WidgetTester t, Size s) {
  t.view.physicalSize = s;
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
}

const phone = Size(412, 915);

/// Start is 136 on a phone (glove mode off), Pause 115.
const startSize = 136.0, pauseSize = 115.0;

Finder startButton() =>
    find.bySemanticsLabel(RegExp(r'^(Start|Allow location and start) '));
Finder pauseButton() => find.bySemanticsLabel('Pause');

Future<FakeBackend> pumpIdle(WidgetTester t, {bool still = false}) async {
  final b = FakeBackend();
  await t.pumpWidget(
    host(
      RecordScreen(
        deps: AppDeps(backend: b),
        pollEvery: const Duration(milliseconds: 100),
      ),
      still: still,
    ),
  );
  await t.pumpAndSettle();
  return b;
}

/// Pumps single frames until [f] shows, as the screen learns that recording began (or ended).
Future<void> pumpUntil(WidgetTester t, Finder f) async {
  for (var i = 0; i < 200 && f.evaluate().isEmpty; i++) {
    await t.pump(const Duration(milliseconds: 16));
  }
  expect(f, findsOneWidget);
}

State dockState(WidgetTester t) => t.state(find.byType(RecordDock));

void main() {
  testWidgets('Start morphs into Pause in the same dock, and back again', (
    t,
  ) async {
    setSize(t, phone);
    final b = await pumpIdle(t);
    final dock = dockState(t);
    expect(t.getSize(startButton()).width, startSize);
    expect(find.text('Options'), findsOneWidget);
    expect(find.text('Sensor'), findsWidgets);
    expect(find.text('Add manually'), findsOneWidget);

    await t.tap(startButton());
    await pumpUntil(t, pauseButton());
    expect(b.calls, contains('start:0'), reason: 'recording began at once');
    // Part way: the button is between Start's size and Pause's.
    await t.pump(const Duration(milliseconds: 150));
    final mid = t.getSize(pauseButton()).width;
    expect(mid, greaterThan(pauseSize + 0.5));
    expect(mid, lessThan(startSize - 0.5));
    expect(
      identical(dockState(t), dock),
      isTrue,
      reason: 'the dock is the same one, not rebuilt',
    );

    await t.pumpAndSettle();
    expect(identical(dockState(t), dock), isTrue);
    expect(t.getSize(pauseButton()).width, pauseSize);
    expect(find.text('Lap'), findsOneWidget);
    expect(find.text('Map'), findsOneWidget);
    expect(find.text('Options'), findsNothing);
    expect(find.text('Sensor'), findsNothing);
    expect(find.text('Add manually'), findsNothing);
    expect(startButton(), findsNothing);
    // The tray now sits on the screen's bottom edge, full width.
    final tray = t.getRect(
      find
          .descendant(
            of: find.byType(RecordDock),
            matching: find.byType(WpTray),
          )
          .first,
    );
    expect(tray.left, 0);
    expect(tray.right, phone.width);
    expect(tray.bottom, phone.height);

    // Stopped from the notification: the same dock runs backwards.
    b.live = null;
    await pumpUntil(t, startButton());
    await t.pump(const Duration(milliseconds: 150));
    final back = t.getSize(startButton()).width;
    expect(back, greaterThan(pauseSize + 0.5));
    expect(back, lessThan(startSize - 0.5));
    await t.pumpAndSettle();
    expect(identical(dockState(t), dock), isTrue);
    expect(t.getSize(startButton()).width, startSize);
    expect(find.text('Start'), findsOneWidget);
    expect(find.text('Options'), findsOneWidget);
    expect(find.text('Sensor'), findsWidgets);
    expect(find.text('Add manually'), findsOneWidget);
    expect(find.text('Lap'), findsNothing);
    expect(pauseButton(), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('after Finish and Save, Pause morphs back into Start', (t) async {
    setSize(t, const Size(412, 1100));
    final b = await pumpIdle(t);
    await t.tap(startButton());
    await t.pumpAndSettle(const Duration(seconds: 1));
    await t.tap(pauseButton());
    await t.pumpAndSettle(const Duration(seconds: 1));
    expect(b.calls, contains('pause:true'));
    expect(find.bySemanticsLabel('Resume'), findsOneWidget);
    await t.longPress(find.text('Finish'));
    await t.pumpAndSettle(const Duration(seconds: 3));
    expect(find.byType(RecordDock), findsNothing, reason: 'the Save screen');
    expect(find.text('Save activity'), findsOneWidget);
    await t.tap(find.widgetWithText(FilledButton, 'Save'));
    await pumpUntil(t, startButton());
    // It holds as Pause while the view fades in, then morphs back into Start.
    await t.pump(const Duration(milliseconds: 100));
    expect(
      t.getSize(startButton()).width,
      pauseSize,
      reason: 'waits for the fade',
    );
    await t.pump(const Duration(milliseconds: 350));
    final back = t.getSize(startButton()).width;
    expect(back, greaterThan(pauseSize + 0.5), reason: 'still morphing back');
    expect(back, lessThan(startSize - 0.5));
    await t.pumpAndSettle();
    expect(t.getSize(startButton()).width, startSize);
    expect(find.text('Options'), findsOneWidget);
    expect(find.text('Finish'), findsNothing);
  });

  testWidgets('with reduce motion it changes in one frame', (t) async {
    setSize(t, phone);
    await pumpIdle(t, still: true);
    await t.tap(startButton());
    await pumpUntil(t, pauseButton());
    // The very frame the recording shows: already the Pause square, Lap beside it.
    expect(t.getSize(pauseButton()).width, pauseSize);
    expect(find.text('Lap'), findsOneWidget);
    expect(find.text('Add manually'), findsNothing);
    await t.pump();
    expect(find.text('Options'), findsNothing);
    await t.pumpAndSettle(const Duration(seconds: 1));
  });

  testWidgets('on a tablet the dock stays under the left pane', (t) async {
    setSize(t, const Size(1280, 800));
    await pumpIdle(t);
    final dock = dockState(t);
    final idle = t.getRect(find.byType(RecordDock));
    expect(idle.right, lessThan(1280 * 0.6));
    expect(find.text('Options'), findsOneWidget);
    await t.tap(startButton());
    await t.pumpAndSettle(const Duration(seconds: 1));
    expect(identical(dockState(t), dock), isTrue);
    final live = t.getRect(find.byType(RecordDock));
    expect(live.right, lessThan(1280 * 0.6));
    expect(live.bottom, 800);
    expect(find.text('Lap'), findsOneWidget);
    expect(find.text('Finish'), findsOneWidget, reason: 'no side button');
    expect(find.text('Options'), findsNothing);
  });

  testWidgets('glove mode: both Start and Pause are larger', (t) async {
    setSize(t, phone);
    final b = FakeBackend();
    final deps = AppDeps(backend: b);
    deps.settings.gloveMode = true;
    await t.pumpWidget(
      host(
        RecordScreen(deps: deps, pollEvery: const Duration(milliseconds: 100)),
      ),
    );
    await t.pumpAndSettle();
    expect(t.getSize(startButton()).width, 160);
    await t.tap(startButton());
    await t.pumpAndSettle(const Duration(seconds: 1));
    expect(t.getSize(pauseButton()).width, pauseSize * 1.25);
    expect(t.takeException(), isNull);
  });

  test('the morph never overshoots and takes about 0.6 s', () {
    expect(WpMotion.morph.damping, 1, reason: 'critically damped: no bounce');
    final ms = WpMotion.morph.duration.inMilliseconds;
    expect(ms, inInclusiveRange(450, 700));
  });
  testWidgets(
    'at 200% text, Options and Sensor shrink to fit rather than being cut',
    (t) async {
      setSize(t, phone);
      t.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpIdle(t, still: true);
      for (final word in ['Options', 'Sensor']) {
        final p = t.renderObject<RenderParagraph>(find.text(word));
        expect(p.didExceedMaxLines, isFalse, reason: word);
        final box = find.ancestor(
          of: find.text(word),
          matching: find.byType(FittedBox),
        );
        expect(t.getSize(box).width, lessThanOrEqualTo(89), reason: word);
      }
    },
  );
}
