import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_icons.dart';
import 'package:waypoint_app/design/wp_sport_icons.dart';
import 'package:waypoint_app/post_media.dart';
import 'package:waypoint_app/share_card.dart';
import 'package:waypoint_app/share_layouts.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

/// Counts picker opens; gives nothing back (choosing a real photo is checked on the phone).
class _Picker extends NoMedia {
  int opened = 0;
  @override
  Future<Picked> pick({required int max, bool photosOnly = false}) async {
    opened++;
    expect(photosOnly, isTrue);
    expect(max, 1);
    return const Picked();
  }
}

void main() {
  Future<_Picker> open(WidgetTester t) async {
    t.view.physicalSize = const Size(412, 2400);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final picker = _Picker();
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: ShareCardPage(
          deps: AppDeps(backend: FakeBackend(), mediaNative: picker),
          summary: sampleSummary(),
          id: 'a1',
        ),
      ),
    );
    await t.pumpAndSettle();
    return picker;
  }

  testWidgets('Plain, Photo and Clear are offered; Plain is the start', (
    t,
  ) async {
    await open(t);
    for (final s in ['Plain', 'Photo', 'Clear']) {
      expect(find.text(s), findsOneWidget, reason: s);
    }
    expect(find.text('Dark picture'), findsOneWidget);
    expect(
      find.byType(CustomPaint).evaluate().where((e) {
        final w = e.widget as CustomPaint;
        return w.painter is RouteOutlinePainter;
      }),
      isEmpty,
    );
  });

  testWidgets('Clear draws the white route and numbers with nothing behind', (
    t,
  ) async {
    await open(t);
    await t.tap(find.text('Clear'));
    await t.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is RouteOutlinePainter,
      ),
      findsWidgets,
    );
    expect(find.textContaining('see-through picture'), findsOneWidget);
    expect(find.text('Dark picture'), findsNothing, reason: 'only for Plain');
    expect(t.takeException(), isNull);
  });

  testWidgets('Photo with no photos of its own opens the picker', (t) async {
    final picker = await open(t);
    await t.tap(find.text('Photo'));
    await t.pumpAndSettle();
    expect(picker.opened, 1);
    expect(find.text('Choose a photo'), findsOneWidget);
    await t.tap(find.text('Choose a photo'));
    await t.pumpAndSettle();
    expect(picker.opened, 2);
  });

  testWidgets('the Link choice says plainly why there are no links', (t) async {
    await open(t);
    await t.tap(find.text('Link'));
    await t.pumpAndSettle();
    expect(find.textContaining('your activities stay locked'), findsOneWidget);
    expect(find.textContaining('arrive with accounts'), findsNothing);
  });

  test('the outline keeps the shape and fits the space', () async {
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    RouteOutlinePainter([
      [(47.0, 8.0), (47.01, 8.0), (47.01, 8.02), (47.0, 8.02)],
    ]).paint(canvas, const Size(300, 200));
    final pic = rec.endRecording();
    final img = await pic.toImage(300, 200);
    final bytes = (await img.toByteData())!;
    var drawn = 0;
    for (var i = 3; i < bytes.lengthInBytes; i += 4) {
      if (bytes.getUint8(i) > 0) drawn++;
    }
    expect(drawn, greaterThan(500), reason: 'a line was drawn');
    // A single point or nothing draws nothing, without failing.
    RouteOutlinePainter([
      [(47.0, 8.0)],
    ]).paint(Canvas(ui.PictureRecorder()), const Size(100, 100));
    RouteOutlinePainter(const [])
        .paint(Canvas(ui.PictureRecorder()), Size.zero);
  });

  int drawn(ShareLayout l) => find
      .byWidgetPredicate((w) => w is ShareLayoutArt && w.layout == l)
      .evaluate()
      .length;

  testWidgets('four layouts to choose from, each a small live drawing', (
    t,
  ) async {
    await open(t);
    for (final l in ShareLayout.values) {
      expect(find.text(l.label), findsOneWidget, reason: l.label);
    }
    expect(drawn(ShareLayout.stacked), 1, reason: 'only its thumbnail');
    await t.tap(find.text('Stacked'));
    await t.pumpAndSettle();
    expect(drawn(ShareLayout.stacked), 2, reason: 'the big picture follows');
    expect(
      t
          .getSemantics(find.bySemanticsLabel('Stacked layout'))
          .flagsCollection
          .isSelected,
      ui.Tristate.isTrue,
    );
  });

  testWidgets(
    'every layout fits on its own colour and as a sticker, square and story',
    (t) async {
      await open(t);
      for (final story in [false, true]) {
        if (story) {
          await t.tap(find.text('Story size'));
          await t.pumpAndSettle();
        }
        for (final bg in ['Plain', 'Clear']) {
          await t.tap(find.text(bg));
          await t.pumpAndSettle();
          for (final l in ShareLayout.values) {
            await t.tap(find.text(l.label));
            await t.pumpAndSettle();
            expect(
              t.takeException(),
              isNull,
              reason: '${l.label} on $bg, story $story',
            );
          }
        }
      }
    },
  );

  testWidgets(
    'every layout shows the sport, in the icon style chosen in Appearance',
    (t) async {
      addTearDown(() => WpIcons.figureSports = false);
      for (final figures in [false, true]) {
        WpIcons.figureSports = figures;
        await open(t);
        final want = figures ? WpSportIcons.runFigure : WpSportIcons.run;
        for (final bg in ['Plain', 'Clear']) {
          await t.tap(find.text(bg));
          await t.pumpAndSettle();
          for (final l in ShareLayout.values) {
            await t.tap(find.text(l.label));
            await t.pumpAndSettle();
            expect(
              find.descendant(
                of: find.byKey(ShareCardPage.previewKey),
                matching: find.byIcon(want),
              ),
              findsOneWidget,
              reason: '${l.label} on $bg, figures $figures',
            );
          }
        }
      }
    },
  );

  testWidgets(
    'a gym session shares its time and heart rate, never a distance or pace',
    (t) async {
      t.view.physicalSize = const Size(412, 2400);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: ShareCardPage(
            deps: AppDeps(backend: FakeBackend(), mediaNative: _Picker()),
            summary: sampleSummary(
              name: 'Push day',
              sport: 'strength',
              distanceM: 0,
              indoor: true,
            ),
            id: 'a1',
          ),
        ),
      );
      await t.pumpAndSettle();
      for (final l in ShareLayout.values) {
        await t.tap(find.text(l.label));
        await t.pumpAndSettle();
        final card = find.byKey(ShareCardPage.previewKey);
        for (final word in ['Distance', 'Pace', 'Speed']) {
          expect(
            find.descendant(of: card, matching: find.text(word)),
            findsNothing,
            reason: '${l.label}: $word',
          );
        }
      }
    },
  );
}
