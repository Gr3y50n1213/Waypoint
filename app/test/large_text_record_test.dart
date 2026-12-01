import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/record_live.dart';
import 'package:waypoint_app/record_screen.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

/// The Record screens at 130, 150 and 200 percent text on a small (360 dp) phone: the paused
/// hint is never cut off, the unfinished-recording buttons hold their labels, and the countdown
/// stays one number (full review 2026-11-17). Layout checks rather than pictures, so they do not
/// depend on how fonts draw on the machine running them.
void main() {
  const scales = [1.3, 1.5, 2.0];

  Future<void> pump(WidgetTester t, Widget child, double scale) async {
    t.view.physicalSize = const Size(360, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.light, Brightness.light),
        builder: (c, w) => MediaQuery(
          data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
          child: w!,
        ),
        home: Scaffold(body: child),
      ),
    );
    await t.pumpAndSettle();
  }

  /// Whether [text] is laid out whole: its box is as tall as the text needs at its width.
  void whole(WidgetTester t, String text) {
    final p = t.renderObject<RenderParagraph>(find.text(text));
    expect(
      p.size.height,
      greaterThanOrEqualTo(p.getMinIntrinsicHeight(p.size.width) - 0.5),
      reason: '"$text" is cut off',
    );
  }

  for (final s in scales) {
    testWidgets('paused, the hint to hold Finish is shown whole at $s', (t) async {
      await pump(
        t,
        const Align(
          alignment: Alignment.topCenter,
          child: LiveDockTop(
            status: LiveStatus(
              state: RunState.paused,
              distanceM: 3000,
              elapsedMs: 1000000,
              movingMs: 900000,
              points: 1000,
              laps: 0,
            ),
            page: 0,
          ),
        ),
        s,
      );
      expect(t.takeException(), isNull);
      whole(t, 'Hold Finish to end the recording.');
    });

    testWidgets('the unfinished recording buttons hold their labels at $s', (t) async {
      final b = FakeBackend()
        ..pendingRecovery = const PendingRecovery(
          startMs: 1767254400000,
          points: 600,
          sport: 1,
          droppedBytes: 0,
        );
      await pump(
        t,
        RecordScreen(deps: AppDeps(backend: b), pollEvery: const Duration(milliseconds: 100)),
        s,
      );
      expect(t.takeException(), isNull);
      for (final label in ['Continue recording', 'Save what was recorded', 'Discard']) {
        final text = t.getRect(find.text(label));
        final button = t.getRect(
          find.ancestor(of: find.text(label), matching: find.bySubtype<ButtonStyleButton>()).first,
        );
        expect(button.contains(text.topLeft) && button.contains(text.bottomRight - const Offset(0.01, 0.01)), isTrue,
            reason: '"$label" spills out of its button at $s');
        whole(t, label);
      }
    });

    testWidgets('the countdown stays one number at $s', (t) async {
      await pump(t, CountdownView(sport: 0, secondsLeft: 10, onCancel: () {}), s);
      expect(t.takeException(), isNull);
      final p = t.renderObject<RenderParagraph>(find.text('10'));
      final line = p.getFullHeightForCaret(const TextPosition(offset: 0));
      expect((p.size.height / line).round(), 1, reason: '"10" broke over two lines');
      expect(find.text('Cancel'), findsOneWidget);
      final cancel = t.getRect(find.text('Cancel'));
      expect(cancel.bottom, lessThanOrEqualTo(640), reason: 'Cancel is on the screen');
    });
  }
}
