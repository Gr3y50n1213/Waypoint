import 'package:material_ui/material_ui.dart' hide Split;
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/analysis.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/design/components.dart' show whenLabel;
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/gallery.dart';
import 'package:waypoint_app/design/wp_controls.dart';
import 'package:waypoint_app/design/wp_layout.dart';
import 'package:waypoint_app/detail.dart';
import 'package:waypoint_app/feed_screen.dart';
import 'package:waypoint_app/log_screen.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/record_screen.dart';
import 'package:waypoint_app/share_card.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/training_load.dart';
import 'package:waypoint_app/settings_page.dart';
import 'package:waypoint_app/you_screen.dart';

import 'support/fake_backend.dart';

Widget host(
  Widget child, {
  Brightness brightness = Brightness.light,
  double textScale = 1,
}) {
  final colors = brightness == Brightness.dark
      ? WaypointColors.dark
      : WaypointColors.light;
  return MaterialApp(
    theme: buildTheme(colors, brightness),
    builder: (c, w) => MediaQuery(
      data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(textScale)),
      child: w!,
    ),
    home: Scaffold(body: child),
  );
}

void setSize(WidgetTester t, Size s) {
  t.view.physicalSize = s;
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
}

const phone = Size(412, 915);
const smallPhone = Size(360, 740);

Charts hrCharts(List<double?> hr, {double step = 1}) => Charts(
  elapsedS: [for (var i = 0; i < hr.length; i++) i * step],
  distanceM: [for (var i = 0; i < hr.length; i++) i * 3.0],
  elevationM: [for (var i = 0; i < hr.length; i++) 10.0],
  hrBpm: hr,
  powerW: [for (var i = 0; i < hr.length; i++) null],
  speedMs: [for (var i = 0; i < hr.length; i++) 3.0],
);

void main() {
  group('analysis', () {
    // Maximum 190, resting not known: easy from 122, moderate from 152, hard from 171.
    const zones = HeartZones(maxHr: 190, source: MaxHrSource.yours);

    test('heart-rate zones are your own, not bands of this activity\'s highest reading', () {
      final hr = <double?>[100, 100, 130, 130, 160, 160, 180, 180];
      final z = zoneTimes(
        sampleSummary(charts: hrCharts(hr, step: 10)),
        zones,
      )!;
      // Light, easy, moderate, hard; the first sample has no interval before it.
      expect(z.seconds, [10, 20, 20, 20]);
      expect(z.total, 70);
      // The highest reading (180) does not move the zones: 180 is hard for this person.
      expect(zones.zoneOf(180), 3);
    });

    test('the heart-rate profile, when there is one, gives the same minutes as training load', () {
      final profile = List<double>.filled(32, 0);
      profile[(155 - 60) ~/ 5] = 600; // 155 to 160 bpm: moderate
      final z = zoneTimes(
        sampleSummary(hrSeconds: profile, charts: hrCharts([100, 100])),
        zones,
      )!;
      expect(z.seconds, [0, 0, 600, 0]);
    });

    test(
      'gaps longer than ten seconds and missing readings are not counted',
      () {
        final c = hrCharts([150, 150, null, 150, 150, 150, 150, 150], step: 10);
        expect(
          zoneTimes(sampleSummary(charts: c), zones)!.total,
          60,
          reason:
              'only the interval that ends on the missing reading is skipped',
        );
        final gap = Charts(
          elapsedS: [0, 10, 20, 30, 40, 50, 60, 159, 169],
          distanceM: [0, 1, 2, 3, 4, 5, 6, 7, 8],
          elevationM: [1, 1, 1, 1, 1, 1, 1, 1, 1],
          hrBpm: [150, 150, 150, 150, 150, 150, 150, 150, 150],
          powerW: [null, null, null, null, null, null, null, null, null],
          speedMs: [1, 1, 1, 1, 1, 1, 1, 1, 1],
        );
        expect(
          zoneTimes(sampleSummary(charts: gap), zones)!.total,
          70,
          reason: 'a 99 second gap is a pause, not exercise',
        );
      },
    );

    test('no zones without a minute of heart rate, or for one typed in', () {
      expect(
        zoneTimes(sampleSummary(charts: hrCharts([null, null, null])), zones),
        isNull,
      );
      expect(
        zoneTimes(sampleSummary(charts: hrCharts([150, 150, 150])), zones),
        isNull,
        reason: 'two seconds is not enough to show',
      );
      expect(
        zoneTimes(
          sampleSummary(manual: true, hrSeconds: List.filled(32, 60)),
          zones,
        ),
        isNull,
      );
    });

    test('the fastest split needs at least two full splits', () {
      expect(fastestSplit(const [Split(1, 1000, 300)]), isNull);
      expect(fastestSplit(const []), isNull);
      expect(
        fastestSplit(const [
          Split(1, 1000, 310),
          Split(2, 1000, 295),
          Split(3, 1000, 300),
        ]),
        2,
      );
      expect(
        fastestSplit(const [
          Split(1, 1000, 310),
          Split(2, 1000, 330),
          Split(3, 120, 20),
        ]),
        1,
        reason: 'a short last split is not a fast one',
      );
      // Metrics audit F01: a 950 m last split is not a full kilometre.
      expect(
        fastestSplit(const [
          Split(1, 1000, 300),
          Split(2, 1000, 300),
          Split(3, 950, 290),
        ]),
        1,
      );
      // Miles: a 1000 m last split must not beat the real miles (7:50 /mi is split 2).
      expect(
        fastestSplit(const [
          Split(1, 1609.344, 480),
          Split(2, 1609.344, 470),
          Split(3, 1000, 300),
        ], unitM: 1609.344),
        2,
      );
    });

    ActivitySummary withTrack(
      List<(double, double)> track, {
      double dist = 5000,
      String sport = 'run',
      bool manual = false,
    }) {
      final s = sampleSummary(sport: sport, distanceM: dist);
      return ActivitySummary(
        name: s.name,
        sport: sport,
        startMs: s.startMs,
        pointCount: s.pointCount,
        distanceM: dist,
        elapsedS: s.elapsedS,
        movingS: s.movingS,
        elevationGainM: 0,
        elevationLossM: 0,
        avgHr: null,
        maxHr: null,
        avgPower: null,
        distanceSource: 'gps',
        splitsKm: const [],
        records: const [],
        quality: const [],
        track: track,
        charts: const Charts(),
        manual: manual,
      );
    }

    test('same route: start, end, sport and distance must all match', () {
      const loop = [
        (48.0, 2.0),
        (48.01, 2.0),
        (48.01, 2.01),
        (48.0001, 1.9999),
      ];
      final me = withTrack(loop);
      final all = [
        LogItem('same', withTrack(loop, dist: 5200)),
        LogItem(
          'moved-start',
          withTrack(const [
            (48.02, 2.0),
            (48.01, 2.01),
            (48.0001, 1.9999),
          ]),
        ),
        LogItem(
          'moved-end',
          withTrack(const [(48.0, 2.0), (48.01, 2.01), (48.05, 2.0)]),
        ),
        LogItem('too-long', withTrack(loop, dist: 8000)),
        LogItem('too-short', withTrack(loop, dist: 4000)),
        LogItem('other-sport', withTrack(loop, sport: 'ride')),
        LogItem('manual', withTrack(loop, manual: true)),
        LogItem('me', me),
      ];
      expect([for (final i in sameRoute('me', me, all)) i.id], ['same']);
    });

    test(
      'same route is empty for hand-entered, trackless or tiny activities',
      () {
        final all = [LogItem('x', sampleSummary())];
        expect(sameRoute('me', withTrack(const [], dist: 5000), all), isEmpty);
        expect(
          sameRoute('me', withTrack(const [(1, 1), (1, 1.001)], dist: 50), all),
          isEmpty,
        );
        expect(
          sameRoute(
            'me',
            withTrack(const [(1, 1), (1, 1.001)], manual: true),
            all,
          ),
          isEmpty,
        );
      },
    );

    test('newest comes first', () {
      const loop = [(48.0, 2.0), (48.01, 2.0), (48.0001, 1.9999)];
      ActivitySummary at(int ms) {
        final s = withTrack(loop);
        return ActivitySummary(
          name: s.name,
          sport: s.sport,
          startMs: ms,
          pointCount: 1,
          distanceM: s.distanceM,
          elapsedS: 1,
          movingS: 1,
          elevationGainM: 0,
          elevationLossM: 0,
          avgHr: null,
          maxHr: null,
          avgPower: null,
          distanceSource: 'gps',
          splitsKm: const [],
          records: const [],
          quality: const [],
          track: loop,
          charts: const Charts(),
        );
      }

      final r = sameRoute('me', withTrack(loop), [
        LogItem('old', at(1000)),
        LogItem('new', at(3000)),
        LogItem('mid', at(2000)),
      ]);
      expect([for (final i in r) i.id], ['new', 'mid', 'old']);
    });

    test('trimEnds removes the start and finish and refuses short tracks', () {
      // About 111 m between points going north.
      final line = [for (var i = 0; i <= 40; i++) (48.0 + i * 0.001, 2.0)];
      final t = trimEnds(line, 200);
      expect(t.first.$1, greaterThan(48.0019));
      expect(t.last.$1, lessThan(48.0381));
      expect(t.length, lessThan(line.length));
      expect(
        trimEnds(line.take(4).toList(), 200),
        isEmpty,
        reason: 'nothing would be left, so nothing is drawn',
      );
      expect(trimEnds(line, 0), line);
      expect(trimEnds(const [(1, 1)], 200), const [(1, 1)]);
    });
  });

  group('share card', () {
    testWidgets('numbers stay readable when the app itself is in dark mode', (
      t,
    ) async {
      // Found on a real phone: the card is drawn in its own light look, and its numbers
      // inherited the dark app's pale text, so they vanished on the pale card.
      setSize(t, const Size(412, 2200));
      await t.pumpWidget(
        host(
          ShareCardPage(
            deps: AppDeps(backend: FakeBackend()),
            summary: sampleSummary(),
          ),
          brightness: Brightness.dark,
        ),
      );
      await t.pumpAndSettle();
      Finder onCard(String s) => find.descendant(
        of: find.byKey(ShareCardPage.previewKey),
        matching: find.text(s),
      );
      final value = t.widget<Text>(onCard('10.20'));
      expect(value.style?.color, WaypointColors.light.ink);
      await t.tap(find.text('Dark picture'));
      await t.pumpAndSettle();
      final dark = t.widget<Text>(onCard('10.20'));
      expect(dark.style?.color, WaypointColors.dark.ink);
    });

    testWidgets('shows the picture and its options, and shares a PNG', (
      t,
    ) async {
      setSize(t, const Size(412, 2200));
      final b = FakeBackend();
      final deps = AppDeps(backend: b);
      await t.pumpWidget(
        host(ShareCardPage(deps: deps, summary: sampleSummary())),
      );
      await t.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (w) => w is Text && w.data == 'Share' && w.style?.fontSize == 34,
        ),
        findsOneWidget,
      );
      expect(find.text('Picture'), findsOneWidget);
      expect(find.text('Link'), findsOneWidget);
      expect(find.text('File'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(ShareCardPage.previewKey),
          matching: find.text('Morning run'),
        ),
        findsOneWidget,
        reason: 'the name is on the card',
      );
      expect(find.text('Hide privacy zones, start and end'), findsOneWidget);
      expect(
        find.textContaining('Nothing is uploaded by Waypoint'),
        findsOneWidget,
      );
      await t.tap(find.widgetWithText(WpButton, 'Share'));
      // The picture is drawn and encoded for real; give a busy machine time (up to 10 s).
      for (
        var i = 0;
        i < 40 && find.text('Share to an app').evaluate().isEmpty;
        i++
      ) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 250)),
        );
        await t.pump();
      }
      await t.pumpAndSettle();
      expect(find.text('Save to Photos'), findsOneWidget);
      await t.tap(find.text('Share to an app'));
      await t.pumpAndSettle();
      expect(
        b.calls.any((c) => c.startsWith('preparePicture:Morning run:')),
        isTrue,
      );
      expect(b.calls, contains('deliver:Morning run.png:share'));
    });

    testWidgets('options change the card: story shape, dark look, no route', (
      t,
    ) async {
      setSize(t, phone);
      await t.pumpWidget(
        host(
          ShareCardPage(
            deps: AppDeps(backend: FakeBackend()),
            summary: sampleSummary(),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Story size'));
      await t.tap(find.text('Story size'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Dark picture'));
      await t.tap(find.text('Dark picture'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Show route'));
      await t.tap(find.text('Show route'));
      await t.pumpAndSettle();
      expect(
        t
            .widget<Switch>(
              find.descendant(
                of: find.widgetWithText(
                  WpGroupSwitch,
                  'Hide privacy zones, start and end',
                ),
                matching: find.byType(Switch),
              ),
            )
            .onChanged,
        isNull,
        reason: 'trimming the ends means nothing when the route is hidden',
      );
      expect(t.takeException(), isNull);
    });

    testWidgets('a hand-entered activity has no pace, climb or route options', (
      t,
    ) async {
      setSize(t, phone);
      final b = FakeBackend();
      final id = await b.addManual(
        name: 'Leg day',
        sport: 5,
        startMs: 1767254400000,
        durationS: 2700,
      );
      await t.pumpWidget(
        host(
          ShareCardPage(
            deps: AppDeps(backend: b),
            summary: b.items[id]!,
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Show pace'), findsNothing);
      expect(find.text('Show climb'), findsNothing);
      expect(
        t
            .widget<Switch>(
              find.descendant(
                of: find.widgetWithText(WpGroupSwitch, 'Show route'),
                matching: find.byType(Switch),
              ),
            )
            .onChanged,
        isNull,
      );
    });
  });

  group('top bar', () {
    testWidgets('the title is centred on the screen, not between the buttons', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(360, 640));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        host(const Scaffold(body: WpTopBar(title: 'Leaderboard'))),
      );
      final centre = tester.getCenter(find.text('Leaderboard'));
      expect(centre.dx, moreOrLessEquals(180, epsilon: 1));
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'a long title ends with an ellipsis and stays clear of the buttons',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(320, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          host(
            Scaffold(
              body: WpTopBar(
                title: 'Dawn Runners Saturday long run leaderboard',
                trailing: WpIconButton(
                  icon: const Icon(Icons.share),
                  tooltip: 'Share',
                  onPressed: () {},
                ),
              ),
            ),
          ),
        );
        final title = tester.getRect(
          find.text('Dawn Runners Saturday long run leaderboard'),
        );
        final back = tester.getRect(find.byTooltip('Back'));
        final share = tester.getRect(find.byTooltip('Share'));
        expect(title.left, greaterThanOrEqualTo(back.right));
        expect(title.right, lessThanOrEqualTo(share.left));
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Feed', () {
    testWidgets('shows this week and your recent activity as cards', (t) async {
      setSize(t, phone);
      final b = FakeBackend()
        ..items['a'] = sampleSummary()
        ..items['b'] = sampleSummary(name: 'Evening ride', sport: 'ride')
        ..totals = const [
          PeriodTotal(
            key: '2026-W45',
            startDate: '2026-11-02',
            count: 2,
            distanceM: 20400,
            movingS: 6500,
            ascentM: 170,
          ),
        ];
      await t.pumpWidget(host(FeedScreen(deps: AppDeps(backend: b))));
      await t.pumpAndSettle();
      expect(find.text('This week'), findsOneWidget);
      expect(find.text('Morning run'), findsOneWidget);
      expect(
        find.textContaining('Sign in under You to follow people'),
        findsOneWidget,
      );
      // Every card has its Share row now, so the second card may be further down.
      await t.scrollUntilVisible(
        find.text('Evening ride'),
        200,
        scrollable: find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .first,
      );
      expect(find.text('Evening ride'), findsOneWidget);
    });

    testWidgets('empty feed offers to start recording', (t) async {
      setSize(t, phone);
      var started = false;
      await t.pumpWidget(
        host(
          FeedScreen(
            deps: AppDeps(backend: FakeBackend()),
            onRecord: () => started = true,
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Start recording'));
      expect(started, isTrue);
    });

    testWidgets(
      'Clubs and Challenges say what they need, and tapping a card opens it',
      (t) async {
        setSize(t, phone);
        final b = FakeBackend()..items['a'] = sampleSummary();
        await t.pumpWidget(host(FeedScreen(deps: AppDeps(backend: b))));
        await t.pumpAndSettle();
        await t.tap(find.text('Clubs'));
        await t.pumpAndSettle();
        expect(find.textContaining('Sign in to join clubs'), findsOneWidget);
        await t.tap(find.text('Challenges'));
        await t.pumpAndSettle();
        expect(
          find.textContaining('Sign in to join challenges'),
          findsOneWidget,
        );
        await t.tap(find.text('Following'));
        await t.pumpAndSettle();
        await t.tap(find.text('Morning run'));
        await t.pumpAndSettle();
        expect(find.text('Overview'), findsOneWidget);
      },
    );

    testWidgets('a load error is explained', (t) async {
      setSize(t, phone);
      final b = FakeBackend()..failNext = BackendError('disk full');
      await t.pumpWidget(host(FeedScreen(deps: AppDeps(backend: b))));
      await t.pumpAndSettle();
      expect(
        find.textContaining('Could not load your activities: disk full'),
        findsOneWidget,
      );
    });
  });

  group('activity card and Log', () {
    testWidgets(
      'rows show the name, distance, time and personal bests, also in words',
      (t) async {
        setSize(t, phone);
        final b = FakeBackend()..items['a'] = sampleSummary();
        await t.pumpWidget(host(LogScreen(deps: AppDeps(backend: b))));
        await t.pumpAndSettle();
        await t.tap(find.bySemanticsLabel('List'));
        await t.pumpAndSettle();
        expect(find.text('Morning run'), findsOneWidget);
        expect(
          find.textContaining('10.20', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.bySemanticsLabel(
            RegExp('Morning run, Run, .*10.20 km.*a personal best'),
          ),
          findsOneWidget,
        );
        expect(
          find.text('This week'),
          findsNothing,
          reason: 'the sample is from January',
        );
        expect(find.byTooltip('More actions'), findsNothing);
      },
    );

    // The test phone uses a 12-hour clock; with a 24-hour one these read 09:05, 23:59 and so on.
    test('today and yesterday are written as words, other days as dates', () {
      final now = DateTime(2026, 11, 2, 18, 30);
      expect(
        whenLabel(DateTime(2026, 11, 2, 9, 5).millisecondsSinceEpoch, now: now),
        'Today 9:05 AM',
      );
      expect(
        whenLabel(
          DateTime(2026, 11, 1, 23, 59).millisecondsSinceEpoch,
          now: now,
        ),
        'Yesterday 11:59 PM',
      );
      expect(
        whenLabel(
          DateTime(2026, 10, 30, 7, 0).millisecondsSinceEpoch,
          now: now,
        ),
        'Oct 30, 2026, 7:00 AM',
      );
      // Just after midnight: still "Today" for an activity from the small hours.
      expect(
        whenLabel(
          DateTime(2026, 11, 2, 0, 1).millisecondsSinceEpoch,
          now: DateTime(2026, 11, 2, 0, 5),
        ),
        'Today 12:01 AM',
      );
    });
  });

  group('Compare tab', () {
    testWidgets(
      'lists other efforts on the same route with the time difference',
      (t) async {
        setSize(t, phone);
        final b = FakeBackend()
          ..items['a'] = sampleSummary(name: 'Today run')
          ..items['b'] = sampleSummary(name: 'Last week run');
        await t.pumpWidget(
          host(
            ActivityDetail(
              deps: AppDeps(backend: b),
              id: 'a',
              onDeleted: () {},
            ),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.text('Compare'));
        await t.pumpAndSettle();
        expect(
          find.textContaining('1 other effort on this route'),
          findsOneWidget,
        );
        expect(find.text('Last week run'), findsOneWidget);
        expect(find.text('Same time'), findsOneWidget);
      },
    );

    testWidgets(
      'differences are written in seconds under a minute, minutes after',
      (t) async {
        setSize(t, phone);
        final b = FakeBackend()
          ..items['a'] = sampleSummary(name: 'Now')
          ..items['b'] = sampleSummary(name: 'Close').copyWith(movingS: 3248)
          ..items['c'] = sampleSummary(name: 'Slow').copyWith(movingS: 3325)
          ..items['d'] = sampleSummary(name: 'Quick').copyWith(movingS: 3100);
        await t.pumpWidget(
          host(
            ActivityDetail(
              deps: AppDeps(backend: b),
              id: 'a',
              onDeleted: () {},
            ),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.text('Compare'));
        await t.pumpAndSettle();
        expect(find.text('2 s faster than this'), findsOneWidget);
        expect(find.text('1:15 slower than this'), findsOneWidget);
        // The list sits under the map now, so the last row may need a scroll to be built.
        await t.scrollUntilVisible(
          find.text('2:30 faster than this'),
          100,
          scrollable: find.byType(Scrollable).last,
        );
        expect(find.text('2:30 faster than this'), findsOneWidget);
      },
    );

    testWidgets('says so when there is nothing to compare', (t) async {
      setSize(t, phone);
      final b = FakeBackend()..items['a'] = sampleSummary();
      await t.pumpWidget(
        host(
          ActivityDetail(
            deps: AppDeps(backend: b),
            id: 'a',
            onDeleted: () {},
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Compare'));
      await t.pumpAndSettle();
      expect(
        find.textContaining('No other run on this route yet'),
        findsOneWidget,
      );
    });

    testWidgets('a hand-entered activity cannot be compared', (t) async {
      setSize(t, phone);
      final b = FakeBackend();
      final id = await b.addManual(
        name: 'Treadmill run',
        sport: 0,
        startMs: 1767254400000,
        durationS: 1800,
      );
      await t.pumpWidget(
        host(
          ActivityDetail(
            deps: AppDeps(backend: b),
            id: id,
            onDeleted: () {},
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Compare'));
      await t.pumpAndSettle();
      expect(
        find.textContaining('Only recorded GPS activities can be compared'),
        findsOneWidget,
      );
      await t.tap(find.text('Charts'));
      await t.pumpAndSettle();
      expect(find.textContaining('typed in by hand'), findsOneWidget);
      await t.tap(find.text('Splits'));
      await t.pumpAndSettle();
      expect(find.textContaining('no splits'), findsOneWidget);
    });

    testWidgets('a sport without distance has no Splits or Compare tab', (
      t,
    ) async {
      setSize(t, phone);
      final b = FakeBackend();
      final id = await b.addManual(
        name: 'Yoga',
        sport: 6,
        startMs: 1767254400000,
        durationS: 1800,
      );
      await t.pumpWidget(
        host(
          ActivityDetail(
            deps: AppDeps(backend: b),
            id: id,
            onDeleted: () {},
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Charts'), findsOneWidget);
      expect(find.text('Splits'), findsNothing);
      expect(find.text('Compare'), findsNothing);
    });

    testWidgets('Share card button opens the share card', (t) async {
      setSize(t, phone);
      final b = FakeBackend()..items['a'] = sampleSummary();
      await t.pumpWidget(
        host(
          ActivityDetail(
            deps: AppDeps(backend: b),
            id: 'a',
            onDeleted: () {},
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Share'));
      await t.pumpAndSettle();
      expect(find.text('Story size'), findsOneWidget);
      expect(find.byType(ShareCardPage), findsOneWidget);
    });
  });

  // Found on a phone: the tabs only got half the spare room, leaving an empty strip under the
  // charts at the bottom of the screen.
  testWidgets('activity tabs fill the screen down to the bottom', (t) async {
    setSize(t, phone);
    final b = FakeBackend()..items['a'] = sampleSummary();
    await t.pumpWidget(
      host(
        ActivityDetail(
          deps: AppDeps(backend: b),
          id: 'a',
          onDeleted: () {},
        ),
      ),
    );
    await t.pumpAndSettle();
    final pages = find.byType(TabBarView);
    expect(t.getBottomLeft(pages).dy, closeTo(phone.height, 1));
  });

  group('Laps', () {
    Future<void> openSplits(WidgetTester t, ActivitySummary s) async {
      setSize(t, phone);
      final b = FakeBackend()..items['a'] = s;
      await t.pumpWidget(
        host(
          ActivityDetail(
            deps: AppDeps(backend: b),
            id: 'a',
            onDeleted: () {},
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Splits'));
      await t.pumpAndSettle();
    }

    testWidgets('a loop course shows its laps above the kilometre splits', (
      t,
    ) async {
      final s = sampleSummary().copyWith(
        laps: const [
          LapEntry(1, 1266, 420),
          LapEntry(2, 1270, 408),
          LapEntry(3, 1262, 415),
          LapEntry(4, 300, 100, complete: false),
        ],
      );
      await openSplits(t, s);
      expect(find.text('Laps found on this loop'), findsOneWidget);
      expect(find.textContaining('Found automatically'), findsOneWidget);
      expect(find.text('4 (part)'), findsOneWidget);
      // The quickest full lap (06:48) is bold.
      expect(
        t
            .widgetList<Text>(find.text('06:48'))
            .any((w) => w.style?.fontWeight == FontWeight.w800),
        isTrue,
      );
      await t.scrollUntilVisible(
        find.text('Every kilometre'),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.text('Every kilometre'), findsOneWidget);
    });

    testWidgets('no laps card when the track is not a loop course', (t) async {
      await openSplits(t, sampleSummary());
      expect(find.text('Laps found on this loop'), findsNothing);
      expect(find.text('Every kilometre'), findsNothing);
    });

    testWidgets(
      'a short loop course with no full kilometre still shows its laps',
      (t) async {
        final s = sampleSummary().copyWith(
          laps: const [LapEntry(1, 400, 120), LapEntry(2, 402, 118)],
        );
        // No kilometre splits: copyWith keeps them, so build one without.
        await openSplits(
          t,
          ActivitySummary(
            name: s.name,
            sport: s.sport,
            startMs: s.startMs,
            pointCount: s.pointCount,
            distanceM: 802,
            elapsedS: 238,
            movingS: 238,
            elevationGainM: 0,
            elevationLossM: 0,
            avgHr: null,
            maxHr: null,
            avgPower: null,
            distanceSource: 'gps',
            splitsKm: const [],
            laps: s.laps,
            records: const [],
            quality: const [],
            track: const [],
            charts: const Charts(),
            manual: false,
            notes: '',
          ),
        );
        expect(find.text('Laps found on this loop'), findsOneWidget);
        expect(find.textContaining('Splits appear once'), findsNothing);
      },
    );
  });

  group('You and settings', () {
    testWidgets('settings are saved as they change and restored at start', (
      t,
    ) async {
      setSize(t, phone);
      final b = FakeBackend();
      final deps = AppDeps(backend: b);
      await deps.init();
      await t.pumpWidget(host(SettingsPage(deps: deps)));
      await t.pumpAndSettle();
      await t.tap(find.text('Units'));
      await t.pumpAndSettle();
      await t.tap(find.textContaining('Imperial'));
      await t.pumpAndSettle();
      await t.tap(find.text('Appearance'));
      await t.pumpAndSettle();
      await t.tap(find.text('Dark'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Back'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Glove mode'));
      await t.tap(find.text('Glove mode'));
      await t.pump();
      expect(b.prefs, {'imperial': '1', 'theme': 'dark', 'glove': '1'});

      final again = AppDeps(backend: b);
      await again.init();
      expect(again.settings.imperial, isTrue);
      expect(again.settings.themeMode, ThemeMode.dark);
      expect(again.settings.gloveMode, isTrue);
    });

    testWidgets('unknown or missing saved values fall back to defaults', (
      t,
    ) async {
      final b = FakeBackend()..prefs = {'theme': 'sepia'};
      final deps = AppDeps(backend: b);
      await deps.init();
      expect(deps.settings.themeMode, ThemeMode.system);
      expect(deps.settings.imperial, isFalse);
      expect(deps.settings.gloveMode, isFalse);
    });

    testWidgets('shows your totals and opens each page', (t) async {
      setSize(t, const Size(412, 1400));
      final b = FakeBackend()..items['a'] = sampleSummary();
      final deps = AppDeps(backend: b);
      await t.pumpWidget(host(YouScreen(deps: deps)));
      await t.pumpAndSettle();
      expect(find.text('Activities'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Distance 10.20')), findsOneWidget);
      await t.tap(find.byTooltip('Settings'));
      await t.pumpAndSettle();
      for (final (row, expected) in [
        ('Sensors and apps', 'Find a sensor'),
        ('Offline maps', 'Storage limit'),
        ('About Waypoint', 'Open source licences'),
        ('Design gallery', 'Colour tokens'),
      ]) {
        // Settings builds rows as they scroll in; the lower ones do not exist until then.
        await t.scrollUntilVisible(find.text(row), 300, scrollable: find.byType(Scrollable).first);
        await t.ensureVisible(find.text(row));
        // Brought up off the bottom edge, where the floating bar sits.
        await t.drag(find.text(row), const Offset(0, -200));
        await t.pumpAndSettle();
        await t.tap(find.text(row));
        await t.pumpAndSettle();
        expect(find.textContaining(expected), findsWidgets, reason: row);
        await t.tap(find.byTooltip('Back'));
        await t.pumpAndSettle();
      }
    });
  });

  group('Record screen', () {
    testWidgets('keep the screen on while recording, released when it ends', (
      t,
    ) async {
      setSize(t, const Size(412, 1100));
      final b = FakeBackend()
        ..live = const LiveStatus(
          state: RunState.moving,
          distanceM: 100,
          elapsedMs: 60000,
          movingMs: 60000,
          points: 10,
          laps: 0,
        );
      await t.pumpWidget(
        host(
          RecordScreen(
            deps: AppDeps(backend: b),
            pollEvery: const Duration(milliseconds: 100),
          ),
        ),
      );
      await t.pumpAndSettle(const Duration(seconds: 1));
      await t.ensureVisible(find.text('Keep the screen on'));
      await t.tap(find.text('Keep the screen on'));
      await t.pump();
      expect(b.calls, contains('keepAwake:true'));
      b.live = null;
      await t.pump(const Duration(milliseconds: 300));
      await t.pumpAndSettle();
      expect(b.calls, contains('keepAwake:false'));
    });

    testWidgets("a connected strap's heart rate shows on the live screen", (
      t,
    ) async {
      setSize(t, phone);
      final b = FakeBackend()
        ..hr = const HrStatus('connected', 'Polar H10', 71)
        ..live = const LiveStatus(
          state: RunState.moving,
          distanceM: 100,
          elapsedMs: 60000,
          movingMs: 60000,
          points: 10,
          laps: 0,
          lastHr: 71,
        );
      await t.pumpWidget(
        host(
          RecordScreen(
            deps: AppDeps(backend: b),
            pollEvery: const Duration(milliseconds: 100),
          ),
        ),
      );
      await t.pumpAndSettle(const Duration(seconds: 1));
      expect(find.bySemanticsLabel('Heart rate 71'), findsOneWidget);
      expect(find.text('71'), findsWidgets);
    });
  });

  group('large text and small phones (no overflow, no clipping errors)', () {
    for (final brightness in Brightness.values) {
      for (final scale in [1.0, 2.0]) {
        final label = '${brightness.name} at ${(scale * 100).round()}%';
        FakeBackend rich() => FakeBackend()
          ..items['a'] = sampleSummary()
          ..items['b'] = sampleSummary(
            name: 'Evening ride with a very long name that goes on and on',
            sport: 'ride',
          )
          ..totals = const [
            PeriodTotal(
              key: '2026-W45',
              startDate: '2026-11-02',
              count: 2,
              distanceM: 20400,
              movingS: 6500,
              ascentM: 170,
            ),
          ]
          ..calendarDays = const [CalendarDay(2, 1, 5000)];

        Future<void> check(WidgetTester t, Widget w) async {
          setSize(t, smallPhone);
          await t.pumpWidget(host(w, brightness: brightness, textScale: scale));
          await t.pumpAndSettle(const Duration(seconds: 1));
          expect(t.takeException(), isNull);
        }

        testWidgets(
          'Record, idle: $label',
          (t) => check(
            t,
            RecordScreen(
              deps: AppDeps(backend: FakeBackend()),
              pollEvery: const Duration(hours: 1),
            ),
          ),
        );
        testWidgets('Record, live: $label', (t) {
          final b = FakeBackend()
            ..live = const LiveStatus(
              state: RunState.autoPaused,
              distanceM: 12345,
              elapsedMs: 3725000,
              movingMs: 3600000,
              points: 900,
              laps: 12,
              lastHr: 188,
            );
          return check(
            t,
            RecordScreen(
              deps: AppDeps(backend: b),
              pollEvery: const Duration(hours: 1),
            ),
          );
        });
        testWidgets(
          'Feed: $label',
          (t) => check(t, FeedScreen(deps: AppDeps(backend: rich()))),
        );
        testWidgets(
          'Log: $label',
          (t) => check(t, LogScreen(deps: AppDeps(backend: rich()))),
        );
        testWidgets(
          'Detail: $label',
          (t) => check(
            t,
            ActivityDetail(
              deps: AppDeps(backend: rich()),
              id: 'b',
              onDeleted: () {},
            ),
          ),
        );
        testWidgets(
          'You: $label',
          (t) => check(t, YouScreen(deps: AppDeps(backend: rich()))),
        );
        testWidgets(
          'Gallery: $label',
          (t) => check(t, const DesignGalleryPage()),
        );
        testWidgets(
          'Share card: $label',
          (t) => check(
            t,
            ShareCardPage(
              deps: AppDeps(backend: rich()),
              summary: sampleSummary(),
            ),
          ),
        );
      }
    }
  });
}
