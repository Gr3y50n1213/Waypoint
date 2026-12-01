import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/motion.dart';
import 'package:waypoint_app/design/wp_controls.dart';
import 'package:waypoint_app/design/wp_haptics.dart';
import 'package:waypoint_app/design/wp_health.dart';
import 'package:waypoint_app/design/wp_icons.dart';
import 'package:waypoint_app/design/wp_layout.dart';
import 'package:waypoint_app/design/wp_profile.dart';
import 'package:waypoint_app/feed_screen.dart';
import 'package:waypoint_app/format.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/week_view.dart';

import 'support/fake_backend.dart';

/// The feel of the app (style guide "Typeface and numbers", "Motion, button states and
/// haptics", "Health-style fitness numbers"): the font, equal-width digits, springs, haptics,
/// colours that pass contrast, and the Feed's week card.

Widget host(Widget child, {Brightness b = Brightness.light}) => MaterialApp(
  theme: buildTheme(
    b == Brightness.dark ? WaypointColors.dark : WaypointColors.light,
    b,
  ),
  home: Scaffold(body: child),
);

PeriodTotal week(String start, double km, {int count = 1}) => PeriodTotal(
  key: start,
  startDate: start,
  count: count,
  distanceM: km * 1000,
  movingS: km * 330,
  ascentM: km * 10,
);

LogItem at(DateTime t, double km) => LogItem(
  't${t.millisecondsSinceEpoch}',
  sampleSummary(startMs: t.millisecondsSinceEpoch, distanceM: km * 1000),
);

void main() {
  setUp(() {
    WpHaptics.enabled = true;
    WpHaptics.played.clear();
  });

  for (final scale in [1.0, 1.3, 2.0]) {
    _barsAt(scale);
  }

  group('typeface and numbers', () {
    test('every text style uses Google Sans Flex with equal-width digits', () {
      for (final b in Brightness.values) {
        final theme = buildTheme(
          b == Brightness.dark ? WaypointColors.dark : WaypointColors.light,
          b,
        );
        final t = theme.textTheme;
        for (final s in [
          t.displayLarge,
          t.headlineSmall,
          t.titleLarge,
          t.titleMedium,
          t.bodyLarge,
          t.bodyMedium,
          t.bodySmall,
          t.labelLarge,
          t.labelSmall,
        ]) {
          expect(s?.fontFamily, wpFontFamily);
          expect(s?.fontFeatures, contains(const FontFeature.tabularFigures()));
        }
      }
    });

    test('the font files and their licence are bundled, not downloaded', () {
      // pubspec lists the static weights and the licence; nothing fetches fonts at run time.
      final pubspec = File('pubspec.yaml').readAsStringSync();
      for (final w in [400, 500, 600, 700, 800]) {
        expect(pubspec, contains('assets/fonts/GoogleSansFlex-$w.ttf'));
        expect(File('assets/fonts/GoogleSansFlex-$w.ttf').existsSync(), isTrue);
      }
      expect(pubspec, contains('assets/fonts/OFL.txt'));
      expect(pubspec.contains('google_fonts'), isFalse);
    });
  });

  group('springs', () {
    test('spatial springs overshoot a little, effects springs never do', () {
      double peak(WpSpring s) {
        final sim = s.simulation(0, 1);
        var top = 0.0;
        for (var t = 0.0; t < 2; t += 0.002) {
          top = top > sim.x(t) ? top : sim.x(t);
        }
        return top;
      }

      expect(peak(WpMotion.spatialFast), greaterThan(1.02));
      expect(peak(WpMotion.spatialFast), lessThan(1.2));
      for (final s in [
        WpMotion.effectsFast,
        WpMotion.effectsDefault,
        WpMotion.effectsSlow,
        WpMotion.calm,
      ]) {
        expect(peak(s), lessThanOrEqualTo(1.0005));
      }
    });

    test('springs settle in a sensible time and the curve ends at 1', () {
      for (final s in [
        WpMotion.spatialFast,
        WpMotion.spatialDefault,
        WpMotion.spatialSlow,
        WpMotion.effectsFast,
      ]) {
        expect(s.duration.inMilliseconds, inInclusiveRange(40, 1500));
        expect(s.curve.transform(0), 0);
        expect(s.curve.transform(1), closeTo(1, 0.01));
      }
    });
  });

  group('haptics and button states', () {
    testWidgets('a button plays a tap, a confirm button a confirm', (t) async {
      var n = 0;
      await t.pumpWidget(
        host(
          Column(
            children: [
              WpButton.primary(onPressed: () => n++, child: const Text('Next')),
              WpButton.primary(
                onPressed: () => n++,
                haptic: WpHaptic.confirm,
                child: const Text('Save'),
              ),
            ],
          ),
        ),
      );
      await t.tap(find.text('Next'));
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(n, 2);
      expect(WpHaptics.played, [WpHaptic.tap, WpHaptic.confirm]);
    });

    testWidgets('a disabled button plays nothing', (t) async {
      await t.pumpWidget(
        host(const WpButton.primary(onPressed: null, child: Text('Save'))),
      );
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(WpHaptics.played, isEmpty);
    });

    testWidgets('a pressed button dips and springs back', (t) async {
      await t.pumpWidget(
        host(
          Center(
            child: WpButton.primary(onPressed: () {}, child: const Text('Go')),
          ),
        ),
      );
      final scale = find.descendant(
        of: find.byType(WpButton),
        matching: find.byType(Transform),
      );
      double now() => t.widget<Transform>(scale.first).transform.storage[0];
      expect(now(), 1);
      final g = await t.startGesture(t.getCenter(find.text('Go')));
      // The first frame starts the spring; the next shows it moving.
      await t.pump();
      await t.pump(const Duration(milliseconds: 120));
      expect(now(), lessThan(0.99));
      await g.up();
      await t.pumpAndSettle();
      expect(now(), closeTo(1, 0.001));
    });

    testWidgets('Reduce Motion keeps the button still', (t) async {
      await t.pumpWidget(
        host(
          Builder(
            builder: (c) => MediaQuery(
              data: MediaQuery.of(c).copyWith(disableAnimations: true),
              child: Center(
                child: WpButton.primary(
                  onPressed: () {},
                  child: const Text('Go'),
                ),
              ),
            ),
          ),
        ),
      );
      final g = await t.startGesture(t.getCenter(find.text('Go')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 120));
      final tr = t.widget<Transform>(
        find
            .descendant(
              of: find.byType(WpButton),
              matching: find.byType(Transform),
            )
            .first,
      );
      expect(tr.transform.storage[0], 1);
      await g.up();
    });

    testWidgets('switches, segments and tabs play their own haptics', (
      t,
    ) async {
      var on = false;
      var seg = 0;
      await t.pumpWidget(
        host(
          StatefulBuilder(
            builder: (c, set) => Column(
              children: [
                WpGroupSwitch(
                  'Notifications',
                  value: on,
                  onChanged: (v) => set(() => on = v),
                ),
                WpSegmented<int>(
                  pill: true,
                  segments: const [WpSegment(0, 'Week'), WpSegment(1, 'Month')],
                  selected: seg,
                  onChanged: (v) => set(() => seg = v),
                ),
              ],
            ),
          ),
        ),
      );
      await t.tap(find.text('Notifications'));
      await t.pumpAndSettle();
      await t.tap(find.text('Notifications'));
      await t.pumpAndSettle();
      await t.tap(find.text('Month'));
      await t.pumpAndSettle();
      // Tapping the chosen segment again is not a change, so it is silent.
      await t.tap(find.text('Month'));
      await t.pumpAndSettle();
      expect(WpHaptics.played, [
        WpHaptic.toggleOn,
        WpHaptic.toggleOff,
        WpHaptic.select,
      ]);
    });

    testWidgets('the Haptics setting turns them all off and is saved', (
      t,
    ) async {
      final saved = <String, String>{};
      final d = AppDeps(backend: FakeBackend());
      d.settings.persist = (k, v) => saved[k] = v;
      d.settings.haptics = false;
      expect(WpHaptics.enabled, isFalse);
      expect(saved['haptics'], '0');
      await t.pumpWidget(
        host(WpButton.primary(onPressed: () {}, child: const Text('Go'))),
      );
      await t.tap(find.text('Go'));
      expect(WpHaptics.played, isEmpty);
      final back = Settings()..onHaptics = (v) => WpHaptics.enabled = v;
      back.restore(saved);
      expect(back.haptics, isFalse);
      back.restore({});
      expect(back.haptics, isTrue);
      expect(WpHaptics.enabled, isTrue);
    });
  });

  group('icons', () {
    test('every icon has a filled form for the chosen state', () {
      for (final i in [
        WpIcons.feed,
        WpIcons.map,
        WpIcons.record,
        WpIcons.log,
        WpIcons.person,
        WpIcons.cheer,
      ]) {
        expect(WpIcons.filled(i), isNot(i));
        expect(WpIcons.filled(i).fontFamily, 'PhosphorFill');
      }
    });
  });

  group('colour', () {
    test('initials pass 4.5 to 1 on every person tint, in both themes', () {
      // The avatar is now a soft tint with text of the same hue (it was white on a dark hue).
      for (final b in Brightness.values) {
        for (var i = 0; i < 400; i++) {
          final (bg, fg) = personTint('person $i', b);
          expect(
            contrastRatio(fg, bg),
            greaterThanOrEqualTo(4.5),
            reason: 'person $i in $b',
          );
        }
      }
    });

    testWidgets('each metric icon passes 3 to 1 on its chip, in both themes', (
      t,
    ) async {
      for (final b in Brightness.values) {
        late BuildContext ctx;
        await t.pumpWidget(
          host(
            Builder(
              builder: (c) {
                ctx = c;
                return const SizedBox();
              },
            ),
            b: b,
          ),
        );
        for (final m in WpMetric.values) {
          final ratio = contrastRatio(
            metricInk(ctx, m.hue),
            metricTint(ctx, m.hue),
          );
          expect(ratio, greaterThanOrEqualTo(3), reason: '$m $b');
        }
      }
    });
  });

  group('your week', () {
    // A Wednesday, so the week began on Monday 2 November 2026.
    final wed = DateTime(2026, 11, 4, 18);

    test('finds this week by its first day, from the activities', () {
      final v = weekView([
        for (final d in [26, 27, 28]) at(DateTime(2026, 10, d, 7), 10),
      ], wed);
      expect(v.count, 0);
      expect(v.distanceM, 0);
      // Last week reached the target, and counts until this week ends.
      expect(v.streak, 1);
    });

    test('your usual week averages the four before, empty weeks as zero', () {
      final v = weekView(
        [
          at(DateTime(2026, 11, 2, 7), 10),
          at(DateTime(2026, 11, 3, 7), 10),
          at(DateTime(2026, 10, 26, 7), 30),
          at(DateTime(2026, 10, 19, 7), 10),
          // 2026-10-12 had nothing.
          at(DateTime(2026, 10, 5, 7), 40),
          at(DateTime(2026, 9, 28, 7), 100), // five weeks back: not counted.
        ],
        wed,
        target: 1,
      );
      expect(v.usualM, 20000);
      expect(v.progress, closeTo(1, 1e-9));
      // The same streak as Record and Progress: the empty week is a rest week, so it runs from
      // 28 September, five weeks that count.
      expect(v.streak, 5);
    });

    test('no earlier weeks means no ring goal', () {
      final v = weekView([at(DateTime(2026, 11, 3, 7), 5)], wed);
      expect(v.usualM, isNull);
      expect(v.progress, 0);
    });

    test('the day bars add each activity to its own day', () {
      final v = weekView([
        at(DateTime(2026, 11, 2, 7), 5),
        at(DateTime(2026, 11, 2, 18), 3),
        at(DateTime(2026, 11, 4, 6), 10),
        at(DateTime(2026, 11, 1, 9), 99), // Sunday last week.
        at(DateTime(2026, 11, 9, 9), 99), // next Monday.
      ], wed);
      expect(v.days, [8000, 0, 10000, 0, 0, 0, 0]);
      expect(v.today, 2);
    });

    testWidgets('the Feed shows the ring, the streak and the numbers', (
      t,
    ) async {
      t.view.physicalSize = const Size(412, 915);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      ActivitySummary on(int month, int day, double km) => sampleSummary(
        startMs: DateTime(2026, month, day, 7).millisecondsSinceEpoch,
        distanceM: km * 1000,
        records: const [],
      );
      final b = FakeBackend()..items['a'] = sampleSummary();
      // This week 20 km; the two weeks before reached the target of three, 30 and 10 km.
      b.items['n2'] = on(11, 2, 10);
      b.items['n3'] = on(11, 3, 10);
      for (final d in [26, 27, 28]) {
        b.items['o$d'] = on(10, d, 10);
      }
      for (final d in [19, 20, 21]) {
        b.items['p$d'] = on(10, d, 10 / 3);
      }
      await t.pumpWidget(
        host(
          FeedScreen(
            deps: AppDeps(backend: b),
            now: () => wed,
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('This week'), findsOneWidget);
      expect(find.text('20.0'), findsOneWidget);
      expect(find.text('of 10.0 km'), findsOneWidget);
      expect(find.text('2-week streak'), findsOneWidget);
      expect(
        find.bySemanticsLabel(
          RegExp('20.0 km this week, of your usual 10.0 km'),
        ),
        findsOneWidget,
      );
      // Your own activities, each with who can see it.
      expect(find.text('Only you'), findsWidgets);
      expect(t.takeException(), isNull);
    });

    test('hours and minutes read naturally', () {
      expect(hoursMinutes(11520), '3 h 12 m');
      expect(hoursMinutes(2880), '48 m');
    });
  });
}

void _barsAt(double scale) {
  testWidgets('the day bars fit their labels at ${scale}x text', (t) async {
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: const Scaffold(
            body: WpWeekBars(values: [9, 0, 2, 0, 0, 0, 0], today: 1, hue: 211),
          ),
        ),
      ),
    );
    expect(t.takeException(), isNull);
  });
}
