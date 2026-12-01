import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/exercise_page.dart';
import 'package:waypoint_app/feed_screen.dart';
import 'package:waypoint_app/log_summary.dart';
import 'package:waypoint_app/muscle_map.dart';
import 'package:waypoint_app/post_media.dart';
import 'package:waypoint_app/share_card.dart';
import 'package:waypoint_app/share_layouts.dart';
import 'package:waypoint_app/social_service.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/workout.dart';

import 'support/fake_backend.dart';

Widget host(Widget child) => MaterialApp(
  theme: buildTheme(WaypointColors.light, Brightness.light),
  home: Scaffold(body: child),
);

const day = 1767254400000;

const push = WorkoutLog(
  exercises: [
    ExerciseEntry(
      exercise: 'barbell_bench_press',
      name: 'Barbell bench press',
      sets: [
        WorkoutSet(kind: SetKind.warmup, weightKg: 40, reps: 10, doneMs: 1),
        WorkoutSet(weightKg: 60, reps: 8, doneMs: 2),
        WorkoutSet(weightKg: 62.5, reps: 8, doneMs: 3),
      ],
    ),
    ExerciseEntry(
      exercise: 'plank',
      name: 'Plank',
      sets: [WorkoutSet(durationS: 60, doneMs: 4)],
    ),
    ExerciseEntry(
      exercise: 'pull_up',
      name: 'Pull-up',
      sets: [WorkoutSet(reps: 8)],
    ),
  ],
);

void main() {
  group('Exercise page', () {
    testWidgets('the best estimate, how it was found, records and history', (
      t,
    ) async {
      t.view.physicalSize = const Size(412, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final b = FakeBackend()
        ..history = const ExerciseHistory(
          sessions: [
            ExerciseSession(
              startMs: day + 7 * 86400000,
              sets: [WorkoutSet(weightKg: 65, reps: 6, doneMs: 1)],
              bestE1rmKg: 78,
              volumeKg: 390,
            ),
            ExerciseSession(
              startMs: day,
              sets: [WorkoutSet(weightKg: 60, reps: 8, doneMs: 1)],
              bestE1rmKg: 76,
              volumeKg: 480,
            ),
          ],
          bests: ExerciseBests(
            heaviestKg: 65,
            bestE1rmKg: 78,
            mostReps: 8,
            mostRepsAtKg: 60,
            bestSessionVolumeKg: 480,
            sessions: 2,
          ),
        );
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: ExercisePage(
            deps: AppDeps(backend: b),
            exercise: 'barbell_bench_press',
            name: 'Barbell bench press',
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('78 kg'), findsOneWidget);
      expect(find.text('Estimate'), findsOneWidget);
      expect(
        find.textContaining('From 65 kg × 6 on Jan 8, 2026'),
        findsOneWidget,
      );
      expect(find.text('65 kg'), findsOneWidget);
      expect(find.text('most reps at 60 kg'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      // History, newest first.
      expect(find.text('Jan 8, 2026'), findsOneWidget);
      expect(find.text('Jan 1, 2026'), findsOneWidget);
      // How to, with the muscles drawn and named.
      expect(find.byType(MuscleMap), findsOneWidget);
      expect(find.text('1. Lie on the bench.'), findsOneWidget);
    });

    testWidgets('the drawing says what it shows', (t) async {
      await t.pumpWidget(
        host(const MuscleMap(primary: ['chest'], secondary: ['triceps'])),
      );
      expect(
        find.bySemanticsLabel('Works chest, helped by triceps.'),
        findsOneWidget,
      );
    });
  });

  testWidgets('Log, Records, Strength lists each exercise with its bests', (
    t,
  ) async {
    t.view.physicalSize = const Size(412, 1400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final b = FakeBackend()
      ..exercisesDone = const [
        ExerciseSummary(
          exercise: 'barbell_bench_press',
          name: 'Barbell bench press',
          lastMs: day,
          bests: ExerciseBests(heaviestKg: 62.5, bestE1rmKg: 79.2, sessions: 2),
        ),
      ];
    await t.pumpWidget(host(RecordsView(deps: AppDeps(backend: b))));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text('Strength'));
    await t.tap(find.text('Strength'));
    await t.pumpAndSettle();
    expect(find.text('Barbell bench press'), findsOneWidget);
    expect(find.text('79.2'), findsOneWidget);
    expect(
      find.text('heaviest 62.5 kg · 2 sessions · last Jan 1, 2026'),
      findsOneWidget,
    );
    await t.tap(find.text('Barbell bench press'));
    await t.pumpAndSettle();
    expect(find.byType(ExercisePage), findsOneWidget);
  });

  group('Sharing a workout', () {
    test('lines: ticked sets only, best set first by estimate', () {
      expect(workoutLines(push, false), [
        ('Barbell bench press', '2 sets · best 62.5 kg × 8'),
        ('Plank', '1 set · best 1:00'),
      ]);
    });

    test(
      'a post carries the summary, never the set log, and reads it back safely',
      () {
        final s = sampleSummary(
          name: 'Push day',
          sport: 'strength',
          distanceM: 0,
          indoor: true,
          workout: push,
        );
        final shared = SharedActivity.of(
          s,
          route: const [],
          show: const RouteShow(kind: RouteShowKind.none),
        );
        final json = shared.toJson();
        final st = json['strength']! as Map<String, Object?>;
        // Every ticked set, warm-ups included (volume leaves them out).
        expect(st['sets'], 4);
        expect(st['volume_kg'], 980.0);
        expect((st['exercises']! as List).length, 2);
        expect(json.toString(), isNot(contains('done_ms')));
        final back = SharedActivity.fromJson(
          Map<String, dynamic>.from(json)..['strength'] = st,
        );
        expect(
          back.strength!.exercises.first.line(true),
          '2 sets · best 137.8 lb × 8',
        );
        // From someone else: odd values are dropped, names cleaned and bounded.
        final odd = SharedStrength.fromJson({
          'sets': -4,
          'volume_kg': double.infinity,
          'exercises': [
            {'n': '', 's': 3},
            {'n': 'Row', 's': 3, 'w': -5, 'r': 99999},
            'not a map',
          ],
        })!;
        expect(odd.sets, 0);
        expect(odd.volumeKg, 0);
        expect(odd.exercises.single.name, 'Row');
        expect(odd.exercises.single.weightKg, isNull);
        expect(odd.exercises.single.reps, isNull);
        expect(SharedStrength.fromJson('nonsense'), isNull);
      },
    );

    testWidgets('the Feed card shows the exercises, sets and volume', (
      t,
    ) async {
      final s = sampleSummary(
        name: 'Push day',
        sport: 'strength',
        distanceM: 0,
        indoor: true,
        workout: push,
      );
      await t.pumpWidget(
        host(
          SingleChildScrollView(
            child: FeedActivityCard(
              facts: CardFacts.of(s),
              who: 'you',
              imperial: false,
              now: DateTime.fromMillisecondsSinceEpoch(day + 3600000),
            ),
          ),
        ),
      );
      expect(find.text('Sets'), findsOneWidget);
      expect(find.text('Volume'), findsOneWidget);
      expect(find.textContaining('Barbell bench press'), findsOneWidget);
      expect(find.text('Distance'), findsNothing);
    });

    testWidgets('the share picture lists the exercises instead of a route', (
      t,
    ) async {
      t.view.physicalSize = const Size(412, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: ShareCardPage(
            deps: AppDeps(backend: FakeBackend()),
            summary: sampleSummary(
              name: 'Push day',
              sport: 'strength',
              distanceM: 0,
              indoor: true,
              workout: push,
            ),
            id: 'a1',
          ),
        ),
      );
      await t.pumpAndSettle();
      // Every layout lays out without overflowing (a layout error fails the test).
      for (final l in ShareLayout.values) {
        await t.tap(find.text(l.label));
        await t.pumpAndSettle();
      }
      await t.tap(find.text(ShareLayout.values.first.label));
      await t.pumpAndSettle();
      final card = find.byKey(ShareCardPage.previewKey);
      expect(
        find.descendant(of: card, matching: find.text('Barbell bench press')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: card,
          matching: find.text('2 sets · best 62.5 kg × 8'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: card, matching: find.text('Volume')),
        findsOneWidget,
      );
    });
  });
}
