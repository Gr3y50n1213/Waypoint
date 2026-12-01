import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/exercise_picker.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/phone_link.dart';
import 'package:waypoint_app/record_screen.dart';
import 'package:waypoint_app/sport_def.dart';
import 'package:waypoint_app/strength_items.dart';
import 'package:waypoint_app/strength_start.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/workout.dart';
import 'package:waypoint_app/workout_controller.dart';
import 'package:waypoint_app/workout_detail.dart';
import 'package:waypoint_app/workout_logger.dart';

import 'support/fake_backend.dart';

class _Phone extends NoPhoneLink {
  final rests = <(int?, String?)>[];
  final lines = <String?>[];
  @override
  Future<void> workoutRest(int? endsMs, String? next) async =>
      rests.add((endsMs, next));
  @override
  Future<void> workoutLine(String? text) async => lines.add(text);
}

Widget host(Widget child) => MaterialApp(
  theme: buildTheme(WaypointColors.light, Brightness.light),
  home: Scaffold(body: child),
);

const bench = Exercise(
  id: 'barbell_bench_press',
  name: 'Barbell bench press',
  category: 'chest',
  kind: 'weight_reps',
  primary: ['chest'],
  equipment: 'barbell',
  restS: 120,
);
const plank = Exercise(
  id: 'plank',
  name: 'Plank',
  category: 'core',
  kind: 'time',
  primary: ['abs'],
  equipment: 'bodyweight',
  restS: 60,
);

const live = LiveStatus(
  state: RunState.moving,
  distanceM: 0,
  elapsedMs: 600000,
  movingMs: 600000,
  points: 0,
  laps: 0,
);

int get strength => sportByKey('strength').code;

void main() {
  group('Workout numbers', () {
    test('volume and the estimate leave out warm-ups and unticked sets', () {
      const log = WorkoutLog(
        exercises: [
          ExerciseEntry(
            exercise: 'b',
            name: 'B',
            sets: [
              WorkoutSet(
                kind: SetKind.warmup,
                weightKg: 40,
                reps: 10,
                doneMs: 1,
              ),
              WorkoutSet(weightKg: 60, reps: 8, doneMs: 2),
              WorkoutSet(weightKg: 60, reps: 8),
            ],
          ),
        ],
      );
      expect(log.volumeKg, 480);
      expect(log.setsDone, 2);
      expect(log.exercises[0].sets[0].e1rmKg, isNull);
      expect(log.exercises[0].sets[1].e1rmKg, closeTo(76, 0.001));
      expect(
        const WorkoutSet(weightKg: 100, reps: 15, doneMs: 1).e1rmKg,
        isNull,
        reason: 'Epley only for 1 to 12 reps',
      );
    });

    test('pounds show as typed: 135 lb stays 135 lb', () {
      final kg = weightKgFrom(135, true);
      expect(weightNumber(kg, true), '135');
      expect(weightNumber(62.5, false), '62.5');
      expect(weightNumber(60, false), '60');
    });

    test('a workout reads back from the core JSON unchanged', () {
      const log = WorkoutLog(
        routine: 'r1',
        exercises: [
          ExerciseEntry(
            exercise: 'plank',
            name: 'Plank',
            restS: 60,
            sets: [WorkoutSet(durationS: 60, doneMs: 5)],
          ),
        ],
      );
      final back = WorkoutLog.fromJson(log.toJson());
      expect(back.routine, 'r1');
      expect(
        back.exercises.single.sets.single,
        log.exercises.single.sets.single,
      );
    });

    test('a record describes itself in the person\'s units', () {
      const r = WorkoutRecord(
        exercise: 'b',
        name: 'Bench',
        kind: 'heaviest',
        value: 65,
        before: 62.5,
      );
      expect(r.describe(false), 'Heaviest: 65 kg (was 62.5 kg)');
    });
  });

  group('Workout controller', () {
    test(
      'ticking a set takes last time\'s numbers and starts the rest',
      () async {
        var now = 1000000;
        final b = FakeBackend()
          ..lastSets = {
            'barbell_bench_press': const [
              WorkoutSet(weightKg: 60, reps: 8, doneMs: 1),
              WorkoutSet(weightKg: 62.5, reps: 6, doneMs: 2),
            ],
          };
        final phone = _Phone();
        final w = WorkoutController(b, phone: phone, clock: () => now);
        await w.begin(const WorkoutLog());
        await w.addExercises([bench]);
        w.addSet(0);
        w.toggleDone(0, 0);
        expect(w.log.exercises[0].sets[0].weightKg, 60);
        expect(w.log.exercises[0].sets[0].reps, 8);
        expect(w.log.exercises[0].sets[0].done, isTrue);
        expect(w.restLeftS(), 120);
        expect(phone.rests.last, (now + 120000, 'Barbell bench press, set 2'));
        expect(phone.lines.last, '1 set done');
        // The second set follows last time's second set, not the first.
        expect(w.suggested(0, 1).weightKg, 62.5);
        now += 30000;
        expect(w.restLeftS(), 90);
        w.addRest(15);
        expect(w.restLeftS(), 105);
        w.skipRest();
        expect(w.restLeftS(), isNull);
        expect(phone.rests.last, (null, null));
        // Every change went to the recording's journal.
        expect(b.workout!.setsDone, 1);
      },
    );

    test('Finish leaves out what was never ticked', () async {
      final b = FakeBackend();
      final w = WorkoutController(b);
      await w.begin(const WorkoutLog());
      await w.addExercises([bench, plank]);
      w.addSet(0);
      w.toggleDone(0, 0);
      await w.dropUnticked();
      expect(w.log.exercises.map((e) => e.name), ['Barbell bench press']);
      expect(w.log.exercises.single.sets.length, 1);
      expect(b.workout!.setsPlanned, 1);
    });

    test('a routine keeps the done sets as a plan, nothing ticked', () {
      const w = WorkoutLog(
        exercises: [
          ExerciseEntry(
            exercise: 'b',
            name: 'B',
            sets: [
              WorkoutSet(weightKg: 60, reps: 8, doneMs: 1),
              WorkoutSet(weightKg: 60, reps: 8),
            ],
          ),
        ],
      );
      final r = Routine.fromWorkout('r1', 'Push day', w, 5);
      final back = Routine.fromJson(r.toJson());
      expect(back.exercises.single.sets.length, 1);
      expect(back.start().exercises.single.sets.single.done, isFalse);
      expect(back.start().routine, 'r1');
    });
  });

  group('Found on the tablet, 2026-11-12', () {
    test('records read per exercise', () {
      const recs = [
        WorkoutRecord(
          exercise: 'b',
          name: 'Bench',
          kind: 'heaviest',
          value: 62.5,
          before: 60,
        ),
        WorkoutRecord(
          exercise: 'b',
          name: 'Bench',
          kind: 'e1rm',
          value: 79.2,
          before: 76,
        ),
        WorkoutRecord(
          exercise: 'b',
          name: 'Bench',
          kind: 'session_volume',
          value: 980,
          before: 960,
        ),
      ];
      expect(
        recordsText(recs, false),
        'New records. Bench: heaviest 62.5 kg (was 60 kg), best estimated 1RM 79.2 kg (was 76 kg), and 1 more.',
      );
    });

    test('rest times read 3:00, not 03:00', () {
      expect(shortClock(180), '3:00');
      expect(shortClock(45), '0:45');
    });

    test('a routine plans its sets; its numbers are suggestions', () async {
      const w = WorkoutLog(
        exercises: [
          ExerciseEntry(
            exercise: 'barbell_bench_press',
            name: 'Barbell bench press',
            sets: [
              WorkoutSet(
                kind: SetKind.warmup,
                weightKg: 40,
                reps: 10,
                doneMs: 1,
              ),
              WorkoutSet(weightKg: 60, reps: 8, doneMs: 2),
            ],
          ),
        ],
      );
      final r = Routine.fromWorkout('r1', 'Push', w, 1);
      final start = r.start();
      final sets = start.exercises.single.sets;
      expect(sets.map((s) => s.kind), [SetKind.warmup, SetKind.normal]);
      expect(sets.every((s) => s.weightKg == null && s.reps == null), isTrue);
      // No history yet: the routine's numbers are what a tick takes.
      final c = WorkoutController(FakeBackend());
      await c.begin(start, planned: r.planned);
      expect(c.suggested(0, 1).weightKg, 60);
      c.toggleDone(0, 1);
      expect(c.log.exercises.single.sets[1].reps, 8);
    });
  });

  testWidgets('an indoor sport never asks for GPS on Record; Run does', (
    t,
  ) async {
    final b = FakeBackend();
    final deps = AppDeps(backend: b)..settings.useSport(strength);
    await t.pumpWidget(
      host(
        RecordScreen(deps: deps, pollEvery: const Duration(milliseconds: 100)),
      ),
    );
    await t.pumpAndSettle();
    expect(b.gpsAsked, 0);
    deps.settings.useSport(sportByKey('run').code);
    await t.pumpAndSettle();
    expect(b.gpsAsked, greaterThan(0));
    await t.pumpWidget(const SizedBox());
  });

  group('Routines and own exercises as sealed items', () {
    test('saved, read back, deleted; each change asks for a backup', () async {
      final b = FakeBackend();
      final items = StrengthItems(b);
      var backups = 0;
      items.onLocalChange = () => backups++;
      final r = await items.saveRoutine(
        const Routine(id: '', name: 'Legs', exercises: [], updatedMs: 5),
      );
      expect(RegExp(r'^[0-9a-f]{32}$').hasMatch(r.id), isTrue);
      final e = await items.saveOwnExercise(
        const Exercise(
          id: 'own:x',
          name: 'Sled push',
          category: 'full_body',
          kind: 'time',
          primary: ['quads'],
          equipment: 'other',
        ),
      );
      expect(e.id, startsWith('own:'));
      expect(b.strengthStore.length, 2);
      final again = StrengthItems(b);
      await again.load();
      expect(again.routines.single.name, 'Legs');
      expect(again.ownExercises.single.kind, 'time');
      await again.deleteRoutine(r.id);
      expect(b.strengthStore.length, 1);
      expect(backups, 2);
    });

    test('one unreadable item never hides the rest', () async {
      final b = FakeBackend()
        ..strengthStore['a' * 32] = {'type': 'routine', 'v': 9}
        ..strengthStore['b' * 32] = {
          'type': 'routine',
          'v': 1,
          'name': 'Push',
          'exercises': [],
        };
      final items = StrengthItems(b);
      await items.load();
      expect(items.routines.map((r) => r.name), contains('Push'));
    });

    test(
      'routines the first builds kept in settings move into the store once',
      () async {
        final b = FakeBackend();
        b.prefs['routines'] = jsonEncode([
          {'id': 'r1', 'name': 'Old push', 'exercises': [], 'updated_ms': 1},
        ]);
        final deps = AppDeps(backend: b);
        await deps.init();
        await Future<void>.delayed(Duration.zero);
        expect(deps.strength.routines.single.name, 'Old push');
        expect(b.strengthStore.values.single['type'], 'routine');
        expect(deps.settings.legacyRoutines, isEmpty);
      },
    );
  });

  group('Workout screens', () {
    testWidgets('the logger: add an exercise, tick a set, rest, skip', (
      t,
    ) async {
      t.view.physicalSize = const Size(412, 915);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final b = FakeBackend()
        ..lastSets = {
          'barbell_bench_press': const [
            WorkoutSet(weightKg: 60, reps: 8, doneMs: 1),
          ],
        };
      final deps = AppDeps(backend: b);
      await deps.workout.begin(const WorkoutLog());
      await t.pumpWidget(host(WorkoutLogger(deps: deps, status: live)));
      await t.pumpAndSettle();
      expect(find.text('Strength'), findsOneWidget);
      expect(find.text('10:00 · 0 of 0 sets'), findsOneWidget);

      await t.tap(find.text('Add exercise'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'bench');
      await t.pumpAndSettle();
      await t.tap(find.text('Barbell bench press'));
      await t.pump();
      await t.tap(find.text('Add 1 exercise'));
      await t.pumpAndSettle();

      // Last time's set shows faintly, and ticking takes it.
      expect(find.text('60 kg × 8'), findsOneWidget);
      await t.tap(find.bySemanticsLabel('Set 1 done'));
      await t.pump();
      expect(deps.workout.log.exercises.single.sets.single.weightKg, 60);
      expect(find.textContaining('REST'), findsOneWidget);
      await t.tap(find.text('Skip'));
      await t.pump();
      expect(find.textContaining('REST'), findsNothing);
      deps.workout.end();
      await t.pumpAndSettle();
    });

    testWidgets('exercises done before come first, most recent first', (
      t,
    ) async {
      t.view.physicalSize = const Size(412, 1600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      ExerciseSummary done(String id, String name, int ms) => ExerciseSummary(
        exercise: id,
        name: name,
        lastMs: ms,
        bests: const ExerciseBests(),
      );
      final b = FakeBackend()
        ..exercisesDone = [
          done('plank', 'Plank', 1000),
          done('pull_up', 'Pull-up', 2000),
        ];
      final deps = AppDeps(backend: b);
      await t.pumpWidget(
        host(
          Builder(
            builder: (c) => TextButton(
              onPressed: () => pickExercises(c, deps),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(find.text('RECENT'), findsOneWidget);
      expect(find.text('ALL EXERCISES'), findsOneWidget);
      double y(String name) => t.getTopLeft(find.text(name).first).dy;
      expect(y('Pull-up'), lessThan(y('Plank')));
      expect(y('Plank'), lessThan(y('ALL EXERCISES')));

      // Searching: the ones done before lead the results.
      await t.enterText(find.byType(TextField), 'a');
      await t.pumpAndSettle();
      expect(find.text('DONE BEFORE'), findsOneWidget);
      expect(find.text('RECENT'), findsNothing);
      expect(y('Plank'), lessThan(y('Barbell bench press')));
    });

    testWidgets('a timed exercise shows time, not weight and reps', (t) async {
      final deps = AppDeps(backend: FakeBackend());
      await deps.workout.begin(const WorkoutLog());
      await deps.workout.addExercises([plank]);
      await t.pumpWidget(host(WorkoutLogger(deps: deps, status: live)));
      await t.pumpAndSettle();
      expect(find.text('TIME'), findsOneWidget);
      expect(find.text('REPS'), findsNothing);
      expect(find.text('KG'), findsNothing);
      deps.workout.end();
      await t.pumpAndSettle();
    });

    testWidgets('weights step by 2.5 kg and snap to the step', (t) async {
      double? got;
      await t.pumpWidget(
        host(
          Builder(
            builder: (c) => TextButton(
              onPressed: () async => got = await showNumberPad(
                c,
                title: 'Weight, kg',
                value: 61,
                step: 2.5,
                decimals: true,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      await t.tap(find.bySemanticsLabel('Plus 2.5'));
      await t.pump();
      await t.tap(find.text('Done'));
      await t.pumpAndSettle();
      expect(got, 62.5);
    });

    testWidgets('Strength start lists routines; Back starts nothing', (
      t,
    ) async {
      final b = FakeBackend();
      final deps = AppDeps(backend: b);
      final saved = await deps.strength.saveRoutine(
        Routine.fromWorkout(
          'r1',
          'Push day',
          const WorkoutLog(
            exercises: [
              ExerciseEntry(
                exercise: 'barbell_bench_press',
                name: 'Barbell bench press',
                sets: [WorkoutSet(weightKg: 60, reps: 8, doneMs: 1)],
              ),
            ],
          ),
          1,
        ),
      );
      WorkoutLog? picked;
      await t.pumpWidget(
        host(
          Builder(
            builder: (c) => TextButton(
              onPressed: () async => picked = await Navigator.of(c).push(
                MaterialPageRoute<WorkoutLog>(
                  builder: (_) => StrengthStartPage(deps: deps),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(find.text('Push day'), findsOneWidget);
      expect(
        find.textContaining('1 exercise · Barbell bench press'),
        findsOneWidget,
      );
      await t.tap(find.text('Start'));
      await t.pumpAndSettle();
      // Saved as a sealed store item under a store id, not in settings.
      expect(picked!.routine, saved.id);
      expect(b.strengthStore[saved.id]!['type'], 'routine');
      expect(picked!.exercises.single.sets.single.done, isFalse);
    });

    testWidgets(
      'Record, Strength: Start opens the workout, then the logger records',
      (t) async {
        t.view.physicalSize = const Size(412, 915);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final b = FakeBackend();
        final deps = AppDeps(backend: b)..settings.useSport(strength);
        await t.pumpWidget(
          host(
            RecordScreen(
              deps: deps,
              pollEvery: const Duration(milliseconds: 100),
            ),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.bySemanticsLabel(RegExp(r'^Start ')));
        await t.pumpAndSettle();
        expect(find.text('Start an empty workout'), findsOneWidget);
        expect(b.calls.where((c) => c.startsWith('start:')), isEmpty);
        await t.tap(find.text('Start an empty workout'));
        await t.pumpAndSettle(const Duration(seconds: 1));
        expect(b.calls, contains('start:$strength'));
        expect(deps.workout.active, isTrue);
        // Laps mark distance; a gym session has none (found on the tablet).
        expect(find.text('Lap').hitTestable(), findsNothing);
        expect(
          find.text(
            'Add your first exercise. Each set you tick starts the rest timer.',
          ),
          findsOneWidget,
        );
        expect(find.text('Add exercise'), findsWidgets);
        deps.workout.end();
        await t.pumpWidget(const SizedBox());
      },
    );
    testWidgets(
      'a saved workout lists its ticked sets and saves as a routine',
      (t) async {
        final deps = AppDeps(backend: FakeBackend());
        const w = WorkoutLog(
          exercises: [
            ExerciseEntry(
              exercise: 'barbell_bench_press',
              name: 'Barbell bench press',
              sets: [
                WorkoutSet(
                  kind: SetKind.warmup,
                  weightKg: 40,
                  reps: 10,
                  doneMs: 1,
                ),
                WorkoutSet(weightKg: 60, reps: 8, doneMs: 2),
                WorkoutSet(weightKg: 65, reps: 6),
              ],
            ),
            ExerciseEntry(
              exercise: 'plank',
              name: 'Plank',
              sets: [WorkoutSet()],
            ),
          ],
        );
        await t.pumpWidget(
          host(
            SingleChildScrollView(
              child: WorkoutSection(deps: deps, workout: w, name: 'Push day'),
            ),
          ),
        );
        expect(find.text('Barbell bench press'), findsOneWidget);
        expect(find.text('Plank'), findsNothing, reason: 'nothing ticked');
        expect(find.text('W'), findsOneWidget);
        expect(find.text('60 kg × 8'), findsOneWidget);
        expect(find.text('65 kg × 6'), findsNothing, reason: 'never ticked');
        expect(find.text('Best estimated 1RM 76 kg'), findsOneWidget);
        await t.tap(find.text('Save as routine'));
        await t.pumpAndSettle();
        expect(deps.strength.routines.single.name, 'Push day');
        expect(deps.strength.routines.single.exercises.single.sets.length, 2);
      },
    );
  });
}
