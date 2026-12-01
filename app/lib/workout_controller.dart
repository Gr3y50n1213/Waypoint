import 'dart:async';

import 'package:flutter/foundation.dart';

import 'backend.dart';
import 'diagnostics.dart';
import 'phone_link.dart';
import 'workout.dart';

/// The strength workout being recorded (Stage 5, plan section 5): its exercises and sets, the
/// rest timer, and last time's numbers. Every change is written into the recording's journal at
/// once (core workout_set), so a set ticked is never lost to a crash.
class WorkoutController extends ChangeNotifier {
  WorkoutController(this.backend, {this.phone, int Function()? clock})
    : _now = clock ?? (() => DateTime.now().millisecondsSinceEpoch);

  final Backend backend;

  /// The recording card: the rest countdown, its end signal, and the sets line.
  final PhoneLink? phone;
  final int Function() _now;

  WorkoutLog _log = const WorkoutLog();
  WorkoutLog get log => _log;

  /// Last time's done sets per exercise, for faint numbers and one-tap repeats.
  Map<String, List<WorkoutSet>> _last = const {};
  Map<String, List<WorkoutSet>> get last => _last;

  /// The rest under way: when it ends, how long it was, and after which exercise.
  int? _restEndsMs;
  int _restTotalS = 0;
  String _restAfter = '';
  int? get restEndsMs => _restEndsMs;
  int get restTotalS => _restTotalS;
  String get restAfter => _restAfter;

  /// Seconds of rest left, or null when not resting.
  int? restLeftS() {
    final e = _restEndsMs;
    if (e == null) return null;
    final left = ((e - _now()) / 1000).ceil();
    return left > 0 ? left : 0;
  }

  bool _active = false;
  bool get active => _active;

  /// Starts a workout: empty, or from a routine's plan ([planned]: its numbers, used where an
  /// exercise has no last time).
  Future<void> begin(
    WorkoutLog start, {
    Map<String, List<WorkoutSet>> planned = const {},
  }) async {
    _active = true;
    _log = start;
    _last = planned;
    _restEndsMs = null;
    notifyListeners();
    await _loadLast();
    await _save();
  }

  /// Picks the running workout up again (the app was opened during a recording).
  Future<void> resume() async {
    try {
      final w = await backend.currentWorkout();
      if (w != null) {
        _log = w;
        _active = true;
        notifyListeners();
        await _loadLast();
      }
    } on BackendError catch (e) {
      AppLog.add('workout resume', e);
    }
  }

  /// Before saving: leaves out the sets never ticked, and exercises with none ticked.
  Future<void> dropUnticked() async {
    _log = _log.copyWith(
      exercises: [
        for (final e in _log.exercises)
          if (e.sets.any((s) => s.done))
            e.copyWith(sets: [...e.sets.where((s) => s.done)]),
      ],
    );
    _restEndsMs = null;
    notifyListeners();
    unawaited(phone?.workoutRest(null, null));
    await _save();
  }

  /// The recording ended (saved or discarded).
  void end() {
    if (_active) {
      unawaited(phone?.workoutRest(null, null));
      unawaited(phone?.workoutLine(null));
    }
    _active = false;
    _log = const WorkoutLog();
    _last = const {};
    _restEndsMs = null;
    notifyListeners();
  }

  Future<void> _loadLast() async {
    final ids = [for (final e in _log.exercises) e.exercise];
    if (ids.isEmpty) return;
    try {
      _last = {..._last, ...await backend.workoutLast(ids)};
      notifyListeners();
    } on BackendError catch (e) {
      AppLog.add('workout last', e);
    }
  }

  Future<void> _save() async {
    try {
      await backend.setWorkout(_log);
    } on BackendError catch (e) {
      AppLog.add('workout save', e);
    }
  }

  void _set(WorkoutLog next) {
    _log = next;
    notifyListeners();
    unawaited(_save());
    _sayLine();
  }

  void _sayLine() {
    final n = _log.setsDone;
    unawaited(phone?.workoutLine(n == 1 ? '1 set done' : '$n sets done'));
  }

  /// What comes after set [j] of exercise [i]: "Bench press, set 3", or the next exercise's first
  /// set not done; null at the end.
  String? nextAfter(int i, int j) {
    final ex = _log.exercises;
    for (var a = i; a < ex.length; a++) {
      final sets = ex[a].sets;
      for (var b = a == i ? j + 1 : 0; b < sets.length; b++) {
        if (!sets[b].done) return '${ex[a].name}, set ${b + 1}';
      }
    }
    return null;
  }

  List<ExerciseEntry> get _ex => [..._log.exercises];

  /// Adds exercises, each with one planned set (filled from last time when ticked).
  Future<void> addExercises(List<Exercise> picked) async {
    _set(
      _log.copyWith(
        exercises: [
          ..._log.exercises,
          for (final x in picked)
            ExerciseEntry(
              exercise: x.id,
              name: x.name,
              sets: const [WorkoutSet()],
              restS: x.restS,
            ),
        ],
      ),
    );
    await _loadLast();
  }

  void removeExercise(int i) {
    final ex = _ex..removeAt(i);
    _set(_log.copyWith(exercises: ex));
  }

  void moveExercise(int from, int to) {
    final ex = _ex;
    final e = ex.removeAt(from);
    ex.insert(to.clamp(0, ex.length), e);
    _set(_log.copyWith(exercises: ex));
  }

  /// A new set, starting from the one before it (same weight and reps, not done).
  void addSet(int i) {
    final ex = _ex;
    final e = ex[i];
    final prev = e.sets.isEmpty ? const WorkoutSet() : e.sets.last;
    ex[i] = e.copyWith(
      sets: [
        ...e.sets,
        WorkoutSet(
          kind: prev.kind == SetKind.warmup ? SetKind.normal : prev.kind,
          weightKg: prev.weightKg,
          reps: prev.reps,
          durationS: prev.durationS,
          distanceM: prev.distanceM,
        ),
      ],
    );
    _set(_log.copyWith(exercises: ex));
  }

  void updateSet(int i, int j, WorkoutSet s) {
    final ex = _ex;
    final sets = [...ex[i].sets];
    sets[j] = s;
    ex[i] = ex[i].copyWith(sets: sets);
    _set(_log.copyWith(exercises: ex));
  }

  void updateExercise(int i, ExerciseEntry e) {
    final ex = _ex;
    ex[i] = e;
    _set(_log.copyWith(exercises: ex));
  }

  void removeSet(int i, int j) {
    final ex = _ex;
    final sets = [...ex[i].sets]..removeAt(j);
    ex[i] = ex[i].copyWith(sets: sets);
    _set(_log.copyWith(exercises: ex));
  }

  void setRest(int i, int seconds) {
    final ex = _ex;
    ex[i] = ex[i].copyWith(restS: seconds.clamp(0, 600));
    _set(_log.copyWith(exercises: ex));
  }

  /// What a planned set would be if ticked as it is: its own numbers, else last time's for the
  /// same set, else the set before it.
  WorkoutSet suggested(int i, int j) {
    final e = _log.exercises[i];
    final s = e.sets[j];
    final prev = j > 0 ? e.sets[j - 1] : null;
    final lastTime = _last[e.exercise];
    final hint = (lastTime != null && j < lastTime.length)
        ? lastTime[j]
        : (prev ?? (lastTime?.isNotEmpty == true ? lastTime!.last : null));
    return s.copyWith(
      weightKg: s.weightKg ?? hint?.weightKg,
      reps: s.reps ?? hint?.reps,
      durationS: s.durationS ?? hint?.durationS,
      distanceM: s.distanceM ?? hint?.distanceM,
    );
  }

  /// Ticks a set done (taking the suggested numbers when it has none) and starts the rest; or
  /// unticks it.
  void toggleDone(int i, int j) {
    final s = _log.exercises[i].sets[j];
    if (s.done) {
      updateSet(i, j, s.copyWith(undone: true));
      return;
    }
    updateSet(i, j, suggested(i, j).copyWith(doneMs: _now()));
    final e = _log.exercises[i];
    if (e.restS > 0) startRest(e.restS, e.name, next: nextAfter(i, j));
  }

  String? _restNext;

  /// What the rest leads to ("Bench press, set 3"), said when it ends.
  String? get restNext => _restNext;

  void startRest(int seconds, String after, {String? next}) {
    _restTotalS = seconds;
    _restAfter = after;
    _restNext = next;
    _restEndsMs = _now() + seconds * 1000;
    notifyListeners();
    unawaited(phone?.workoutRest(_restEndsMs, next));
  }

  void addRest(int seconds) {
    final e = _restEndsMs;
    if (e == null) return;
    _restEndsMs = e + seconds * 1000;
    _restTotalS += seconds;
    notifyListeners();
    unawaited(phone?.workoutRest(_restEndsMs, _restNext));
  }

  void skipRest() {
    if (_restEndsMs == null) return;
    _restEndsMs = null;
    notifyListeners();
    unawaited(phone?.workoutRest(null, null));
  }

  /// The rest ran out on screen: forget it (the phone already signalled the end).
  void restEnded() {
    _restEndsMs = null;
    notifyListeners();
  }
}

/// A saved plan to start a workout from: exercises with their planned sets (nothing done).
class Routine {
  const Routine({
    required this.id,
    required this.name,
    required this.exercises,
    this.updatedMs = 0,
  });
  final String id;
  final String name;
  final List<ExerciseEntry> exercises;
  final int updatedMs;

  /// A routine from a workout: the exercises done, each done set planned again (warm-ups kept).
  factory Routine.fromWorkout(
    String id,
    String name,
    WorkoutLog w,
    int nowMs,
  ) => Routine(
    id: id,
    name: name,
    updatedMs: nowMs,
    exercises: [
      // Only what was done: an exercise never ticked is not part of the plan.
      for (final e in w.exercises)
        if (e.sets.any((s) => s.done))
          e.copyWith(
            sets: [
              for (final s in e.sets.where((s) => s.done))
                s.copyWith(undone: true),
            ],
          ),
    ],
  );

  /// The workout it starts: the same exercises and number of sets (warm-ups marked), nothing
  /// done and no numbers typed. Last time's numbers show faintly and a tick takes them; the
  /// routine's own numbers stand in when an exercise has no last time ([planned]).
  WorkoutLog start() => WorkoutLog(
    exercises: [
      for (final e in exercises)
        e.copyWith(
          sets: e.sets.isEmpty
              ? const [WorkoutSet()]
              : [for (final s in e.sets) WorkoutSet(kind: s.kind)],
        ),
    ],
    routine: id,
  );

  /// The routine's numbers for each exercise, for a first time with no history.
  Map<String, List<WorkoutSet>> get planned => {
    for (final e in exercises) e.exercise: e.sets,
  };

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'exercises': [for (final e in exercises) e.toJson()],
    'updated_ms': updatedMs,
  };

  factory Routine.fromJson(Map<String, dynamic> j) => Routine(
    id: j['id'] as String,
    name: (j['name'] as String?) ?? 'Routine',
    updatedMs: (j['updated_ms'] as num?)?.toInt() ?? 0,
    exercises: [
      for (final e in (j['exercises'] as List? ?? const []))
        ExerciseEntry.fromJson((e as Map).cast<String, dynamic>()),
    ],
  );
}
