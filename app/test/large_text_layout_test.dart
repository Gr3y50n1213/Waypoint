import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/design/wp_controls.dart';
import 'package:waypoint_app/design/wp_icons.dart';
import 'package:waypoint_app/design/wp_layout.dart';
import 'package:waypoint_app/theme.dart';

/// The S20 FE screenshots: a narrow phone with large text broke "Your body" into "Yo / ur / bo /
/// dy" beside a long value, and the club tab "Members" into "Member / s".
Future<void> pump(WidgetTester t, Widget child, {double scale = 1.3}) async {
  t.view.physicalSize = const Size(360, 800);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(WaypointColors.dark, Brightness.dark),
      home: MediaQuery(
        data: MediaQueryData(
          size: const Size(360, 800),
          textScaler: TextScaler.linear(scale),
        ),
        child: Scaffold(
          body: Padding(padding: const EdgeInsets.all(Sp.l), child: child),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

/// Lines a piece of text was laid out on.
int lines(WidgetTester t, String text) {
  final p = t.renderObject<RenderParagraph>(find.text(text));
  final line = p.getFullHeightForCaret(const TextPosition(offset: 0));
  return (p.size.height / line).round();
}

void main() {
  testWidgets(
    'a long value goes under the title instead of breaking it apart',
    (t) async {
      await pump(
        t,
        WpGroup([
          WpGroupRow(
            'Your body',
            icon: WpIcons.heartRate,
            subtitle: 'For calories and training load',
            value: '200 lb, born 2009, male',
            onTap: () {},
          ),
        ]),
      );
      expect(lines(t, 'Your body'), 1);
      final title = t.getRect(find.text('Your body'));
      final value = t.getRect(find.text('200 lb, born 2009, male'));
      expect(value.top, greaterThanOrEqualTo(title.bottom));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'at large text a button at the end goes under the words, not beside them',
    (t) async {
      // Training load's "Resting heart rate not set" row at double text: the button beside it
      // crushed the words into a sliver, one letter a line, and spilled over the edge.
      Widget row() => WpGroup([
        WpGroupRow(
          'Resting heart rate not set',
          subtitle: 'Setting it makes your zones fit you better',
          trailing: WpButton.tonal(
            onPressed: () {},
            child: const Text('Set it'),
          ),
        ),
      ]);
      await pump(t, row(), scale: 2);
      expect(t.takeException(), isNull);
      final title = t.getRect(find.text('Resting heart rate not set'));
      final button = t.getRect(find.text('Set it'));
      expect(button.top, greaterThanOrEqualTo(title.bottom));
      expect(lines(t, 'Resting heart rate not set'), lessThanOrEqualTo(4));
      // At normal sizes it stays at the end of the row.
      await pump(t, row(), scale: 1);
      final title1 = t.getRect(find.text('Resting heart rate not set'));
      final button1 = t.getRect(find.text('Set it'));
      expect(button1.left, greaterThan(title1.right));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('a short value stays beside the title', (t) async {
    await pump(
      t,
      WpGroup([
        WpGroupRow('Units', icon: WpIcons.distance, value: 'On', onTap: () {}),
      ]),
      scale: 1,
    );
    final title = t.getRect(find.text('Units'));
    final value = t.getRect(find.text('On'));
    expect(value.left, greaterThan(title.right));
    expect((value.center.dy - title.center.dy).abs(), lessThan(4));
  });

  testWidgets('pill tabs never break a label over two lines', (t) async {
    await pump(
      t,
      WpSegmented<int>(
        pill: true,
        segments: const [
          WpSegment(0, 'Posts'),
          WpSegment(1, 'Events'),
          WpSegment(2, 'Members'),
          WpSegment(3, 'Board'),
        ],
        selected: 2,
        onChanged: (_) {},
      ),
      scale: 1.5,
    );
    for (final s in ['Posts', 'Events', 'Members', 'Board']) {
      expect(lines(t, s), 1, reason: s);
    }
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'large text: choices that fit share the row; only too-long ones scroll',
    (t) async {
      Widget row(List<String> words) => WpSegmented<int>(
        segments: [
          for (var i = 0; i < words.length; i++) WpSegment(i, words[i]),
        ],
        selected: 0,
        onChanged: (_) {},
      );
      // Found on a phone (2026-11-15): "Indoors" sat half off the screen at large text although
      // both words fitted.
      await pump(t, row(['Run', 'Ride']), scale: 1.5);
      expect(find.byType(SingleChildScrollView), findsNothing);
      final width = t.getSize(find.byType(WpSegmented<int>)).width;
      expect(
        t.getRect(find.text('Ride')).right,
        lessThanOrEqualTo(Sp.l + width),
      );
      expect(t.takeException(), isNull);
      await pump(t, row(['Outdoors', 'Indoors', 'Treadmill']), scale: 1.5);
      expect(find.byType(SingleChildScrollView), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  group('in the real font', () {
    // The stand-in test font draws every letter a full square wide; whether five short words
    // fit is only true or false at the real size. Loaded last so the tests above keep theirs.
    setUpAll(() async {
      final loader = FontLoader(wpFontFamily)
        ..addFont(rootBundle.load('assets/fonts/GoogleSansFlex-600.ttf'));
      await loader.load();
    });

  testWidgets(
    'normal text: five short choices share a narrow row and do not scroll',
    (t) async {
      // Voice cues, "How often": with the row measured for large-text padding these scrolled
      // and "5 min" sat half off the screen at normal text size (2026-11-17).
      await pump(
        t,
        WpSegmented<int>(
          segments: [
            for (final (i, w) in ['½ km', '1 km', '2 km', '5 min', '10 min'].indexed)
              WpSegment(i, w),
          ],
          selected: 0,
          onChanged: (_) {},
        ),
        scale: 1,
      );
      expect(find.byType(SingleChildScrollView), findsNothing);
      expect(t.getRect(find.text('10 min')).right, lessThanOrEqualTo(360 - Sp.l));
      expect(t.takeException(), isNull);
    },
  );
  });
}
