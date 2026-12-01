import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/adaptive.dart';
import 'package:waypoint_app/design/wp_navigation.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/main.dart';

import 'support/fake_backend.dart';

import 'package:waypoint_app/feed_screen.dart';

/// Logical sizes of the project test devices (approximate) and common tablets.
const _a13 = Size(360, 800); // Galaxy A13 4G
const _s20fe = Size(412, 915); // Galaxy S20 FE
const _tabPortrait = Size(800, 1280); // Galaxy Tab S11+ class, portrait
const _tabLandscape = Size(1280, 800);
const _ipad = Size(820, 1180); // iPad Air portrait
const _phoneLandscape = Size(800, 360);

void main() {
  group('device classification', () {
    test('phones are phones in both orientations', () {
      expect(classify(_a13), DeviceClass.phone);
      expect(classify(_s20fe), DeviceClass.phone);
      expect(classify(_phoneLandscape), DeviceClass.phone);
    });
    test('tablets and iPads are tablets in both orientations', () {
      expect(classify(_tabPortrait), DeviceClass.tablet);
      expect(classify(_tabLandscape), DeviceClass.tablet);
      expect(classify(_ipad), DeviceClass.tablet);
    });
    test('phones are portrait only; tablets rotate freely', () {
      expect(allowedOrientations(DeviceClass.phone), [
        DeviceOrientation.portraitUp,
      ]);
      expect(allowedOrientations(DeviceClass.tablet), DeviceOrientation.values);
    });
  });

  Future<void> pumpAt(
    WidgetTester t,
    Size size,
    List<List<DeviceOrientation>> log,
  ) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      WaypointApp(
        deps: AppDeps(backend: FakeBackend()),
        applyOrientations: (o) async => log.add(o),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('phone: bottom bar, portrait lock requested', (t) async {
    final log = <List<DeviceOrientation>>[];
    await pumpAt(t, _s20fe, log);
    expect(find.byType(WpNavigationBar), findsOneWidget);
    expect(find.byType(WpNavigationRail), findsNothing);
    expect(log.single, [DeviceOrientation.portraitUp]);
  });

  testWidgets(
    'tablet landscape: side rail with all five text labels, all orientations',
    (t) async {
      final log = <List<DeviceOrientation>>[];
      await pumpAt(t, _tabLandscape, log);
      expect(find.byType(WpNavigationRail), findsOneWidget);
      expect(find.byType(WpNavigationBar), findsNothing);
      for (final l in ['Record', 'Feed', 'Maps', 'Log', 'You']) {
        expect(find.text(l), findsWidgets);
      }
      expect(log.single, DeviceOrientation.values);
    },
  );

  testWidgets(
    'tablet portrait uses the rail too (wide enough) and rotation is allowed',
    (t) async {
      final log = <List<DeviceOrientation>>[];
      await pumpAt(t, _tabPortrait, log);
      expect(find.byType(WpNavigationRail), findsOneWidget);
      expect(log.single, DeviceOrientation.values);
    },
  );

  testWidgets('rail navigation switches tabs', (t) async {
    await pumpAt(t, _tabLandscape, []);
    await t.tap(find.text('Log').first);
    await t.pumpAndSettle();
    expect(find.textContaining('Nothing here yet'), findsOneWidget);
  });

  // At 840 dp and wider the ready check, sport and Start take the left half and your week,
  // streak and last activity the right (the approved large-screen layout), so Start is no longer
  // centred on the whole screen; under 840 dp it stays one centred column.
  testWidgets(
    'wide tablet: Start sits in the left column, capped to a readable width',
    (t) async {
      await pumpAt(t, const Size(1280, 800), []);
      final start = find.bySemanticsLabel(RegExp('^Start '));
      final row = t.getRect(find.text('Add manually'));
      expect(row.width, lessThanOrEqualTo(560));
      final centre = t.getCenter(start).dx;
      // Right of the rail (under 120 dp wide) and in the left half of the page.
      expect(centre, greaterThan(150));
      expect(centre, lessThan(640));
    },
  );

  testWidgets('tablet portrait: Record stays one centred column', (t) async {
    await pumpAt(t, _tabPortrait, []);
    final start = find.bySemanticsLabel(RegExp('^Start '));
    final row = t.getRect(find.text('Add manually'));
    expect(row.width, lessThanOrEqualTo(560));
    final centre = t.getCenter(start).dx;
    expect(centre, greaterThan(300));
    expect(centre, lessThan(600));
  });

  testWidgets(
    'phone: Start sits in the middle, with the sport row across the width',
    (t) async {
      await pumpAt(t, _s20fe, []);
      final start = t.getCenter(find.bySemanticsLabel(RegExp('^Start ')));
      expect(start.dx, closeTo(_s20fe.width / 2, 2));
      final more = t.getCenter(find.bySemanticsLabel('More sports'));
      expect(more.dx, greaterThan(_s20fe.width - 100));
    },
  );

  testWidgets('tablet portrait (876 dp) already shows the Log as two panes', (
    t,
  ) async {
    await pumpAt(t, const Size(876, 1400), []);
    await t.tap(find.text('Log').first);
    await t.pumpAndSettle();
    // The second pane is there; with an empty log it says so.
    expect(find.text('No activity to show.'), findsOneWidget);
  });

  testWidgets('phone Log is a single list, never two panes', (t) async {
    await pumpAt(t, _s20fe, []);
    await t.tap(find.text('Log').last);
    await t.pumpAndSettle();
    expect(find.text('No activity to show.'), findsNothing);
  });

  testWidgets(
    'tabs are in the agreed order: Feed, Maps, Record, Log, You (PLAN.md 18.7)',
    (t) async {
      await pumpAt(t, _s20fe, []);
      final labels = t
          .widget<WpNavigationBar>(find.byType(WpNavigationBar))
          .destinations
          .map((d) => d.label)
          .toList();
      expect(labels, ['Feed', 'Maps', 'Record', 'Log', 'You']);
      // Opens on Record.
      expect(find.bySemanticsLabel(RegExp('^Start ')), findsOneWidget);
    },
  );

  testWidgets('the rail uses the same order on tablets', (t) async {
    await pumpAt(t, _tabLandscape, []);
    final labels = t
        .widgetList<WpNavigationRail>(find.byType(WpNavigationRail))
        .expand((r) => r.destinations)
        .map((d) => d.label)
        .toList();
    expect(labels, ['Feed', 'Maps', 'Record', 'Log', 'You']);
  });

  group('large screens', () {
    void screen(WidgetTester t, Size size, {Rect? fold}) {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1.0;
      if (fold != null) {
        t.view.displayFeatures = [
          DisplayFeature(
            bounds: fold,
            type: DisplayFeatureType.fold,
            state: DisplayFeatureState.postureHalfOpened,
          ),
        ];
      }
      addTearDown(t.view.reset);
    }

    testWidgets(
      'two panes split exactly at an upright fold, even behind a side rail',
      (t) async {
        const crease = Rect.fromLTWH(496, 0, 8, 800);
        screen(t, const Size(1000, 800), fold: crease);
        await t.pumpWidget(
          MaterialApp(
            home: Row(
              children: [
                const SizedBox(width: 80),
                Expanded(
                  child: TwoPane(
                    list: Container(key: const Key('list')),
                    detail: Container(key: const Key('detail')),
                  ),
                ),
              ],
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(
          t.getTopRight(find.byKey(const Key('list'))).dx,
          closeTo(crease.left, 0.5),
        );
        expect(
          t.getTopLeft(find.byKey(const Key('detail'))).dx,
          closeTo(crease.right, 0.5),
        );
      },
    );

    testWidgets('without a fold the list keeps its width', (t) async {
      screen(t, const Size(1280, 800));
      await t.pumpWidget(
        MaterialApp(
          home: TwoPane(
            list: Container(key: const Key('list')),
            detail: Container(key: const Key('detail')),
          ),
        ),
      );
      expect(t.getSize(find.byKey(const Key('list'))).width, 380);
    });

    testWidgets(
      'Record on an unfolded foldable keeps Start left of the crease and your week right of it',
      (t) async {
        const crease = Rect.fromLTWH(596, 0, 8, 900);
        screen(t, const Size(1200, 900), fold: crease);
        final b = FakeBackend()..items['a'] = sampleSummary();
        await t.pumpWidget(
          WaypointApp(
            deps: AppDeps(backend: b),
            applyOrientations: (_) async {},
          ),
        );
        await t.pumpAndSettle();
        final start = find.bySemanticsLabel(RegExp('^Start '));
        expect(t.getTopRight(start).dx, lessThanOrEqualTo(crease.left));
        expect(
          t.getTopLeft(find.text('This week').first).dx,
          greaterThanOrEqualTo(crease.right),
        );
      },
    );

    testWidgets(
      'the Log on an unfolded foldable keeps cards left of the crease',
      (t) async {
        const crease = Rect.fromLTWH(596, 0, 8, 900);
        screen(t, const Size(1200, 900), fold: crease);
        final b = FakeBackend()..items['a'] = sampleSummary();
        await t.pumpWidget(
          WaypointApp(
            deps: AppDeps(backend: b),
            applyOrientations: (_) async {},
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.text('Log').first);
        await t.pumpAndSettle();
        await t.tap(find.bySemanticsLabel('List'));
        await t.pumpAndSettle();
        final card = find.text('Morning run').first;
        expect(t.getTopRight(card).dx, lessThanOrEqualTo(crease.left));
        expect(
          t.getTopLeft(find.text('Overview')).dx,
          greaterThanOrEqualTo(crease.right),
        );
      },
    );

    testWidgets(
      'on a tablet, recording and saving keep the Record screen (the Saved message stays)',
      (t) async {
        screen(t, const Size(1280, 800));
        final b = FakeBackend();
        await t.pumpWidget(
          WaypointApp(
            deps: AppDeps(backend: b),
            applyOrientations: (_) async {},
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.bySemanticsLabel(RegExp('^Start ')));
        await t.pump(const Duration(seconds: 2));
        await t.pump();
        await t.pump(const Duration(milliseconds: 100));
        expect(find.text('Finish'), findsOneWidget);
        // The rail is hidden while recording.
        expect(find.byType(WpNavigationRail), findsNothing);
        // On a tablet Finish is always beside Pause; it is held.
        await t.longPress(find.text('Finish'));
        await t.pump(const Duration(seconds: 3));
        await t.pumpAndSettle();
        await t.tap(find.widgetWithText(FilledButton, 'Save'));
        await t.pump(const Duration(seconds: 2));
        await t.pump();
        await t.pump(const Duration(milliseconds: 100));
        expect(find.byType(WpNavigationRail), findsOneWidget);
        expect(find.textContaining('Saved'), findsOneWidget);
      },
    );

    testWidgets('the Feed on a tablet is a readable column, not full width', (
      t,
    ) async {
      screen(t, const Size(1280, 800));
      final b = FakeBackend()..items['a'] = sampleSummary();
      await t.pumpWidget(
        WaypointApp(
          deps: AppDeps(backend: b),
          applyOrientations: (_) async {},
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Feed').first);
      await t.pumpAndSettle();
      final width = t.getSize(find.byType(FeedActivityCard).first).width;
      expect(width, lessThanOrEqualTo(720));
      // Option B: your week sits in a column beside the feed.
      expect(find.text('This week'), findsOneWidget);
      expect(
        t.getTopLeft(find.text('This week')).dx,
        greaterThan(t.getTopRight(find.byType(FeedActivityCard).first).dx),
      );
    });
  });
}
