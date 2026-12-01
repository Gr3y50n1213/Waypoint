import 'dart:math';

import 'package:flutter/foundation.dart';

import 'backend.dart';
import 'diagnostics.dart';
import 'workout.dart';
import 'session_plan.dart';
import 'workout_controller.dart';

/// Your strength routines and own exercises (Stage 5). Each is one sealed item in the phone's
/// encrypted store (core kind "strength"), so it is backed up and synced like an activity, item
/// by item: a routine changed on two phones keeps the last one saved, and the other items are
/// untouched. Never stored in plain settings.
class StrengthItems extends ChangeNotifier {
  StrengthItems(this.backend);

  final Backend backend;

  /// Told after each change made here, so a backup follows.
  VoidCallback? onLocalChange;

  List<Routine> _routines = const [];
  List<Exercise> _own = const [];
  List<SessionPlan> _plans = const [];

  /// Session plans for yoga, Pilates, HIIT and the like, by name.
  List<SessionPlan> get plans => _plans;

  SessionPlan? plan(String? id) {
    for (final p in _plans) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// Newest first.
  List<Routine> get routines => _routines;
  List<Exercise> get ownExercises => _own;

  bool _loaded = false;
  bool get loaded => _loaded;

  /// Reads them from the store (at start, and after a sync brought changes).
  Future<void> load() async {
    try {
      final items = await backend.strengthList();
      final routines = <Routine>[];
      final own = <Exercise>[];
      final plans = <SessionPlan>[];
      for (final (id, item) in items) {
        try {
          switch (item['type']) {
            case 'routine':
              routines.add(Routine.fromJson({...item, 'id': id}));
            case 'exercise':
              own.add(Exercise.fromJson({...item, 'id': 'own:$id'}));
            case 'plan':
              final pl = SessionPlan.fromJson({...item, 'id': id});
              if (pl.blocks.isNotEmpty) plans.add(pl);
          }
        } catch (e) {
          // One unreadable item (from a newer app) never hides the others.
          AppLog.add('strength item', e);
        }
      }
      routines.sort((a, b) => b.updatedMs.compareTo(a.updatedMs));
      own.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      plans.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
      _routines = routines;
      _own = own;
      _plans = plans;
      _loaded = true;
      notifyListeners();
    } on BackendError catch (e) {
      AppLog.add('strength load', e);
    }
  }

  /// A new id in the store's form (32 hex digits).
  static String newId() {
    final r = Random.secure();
    return List.generate(
      16,
      (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  static bool _isStoreId(String id) => RegExp(r'^[0-9a-f]{32}$').hasMatch(id);

  /// Saves a routine; one without a store id gets one. Returns it as saved.
  Future<Routine> saveRoutine(Routine r) async {
    final id = _isStoreId(r.id) ? r.id : newId();
    final saved = Routine(
      id: id,
      name: r.name,
      exercises: r.exercises,
      updatedMs: r.updatedMs,
    );
    _routines = [saved, ..._routines.where((x) => x.id != id)];
    notifyListeners();
    try {
      await backend.strengthPut(id, {
        'type': 'routine',
        'v': 1,
        ...saved.toJson()..remove('id'),
      });
      onLocalChange?.call();
    } on BackendError catch (e) {
      AppLog.add('routine save', e);
    }
    return saved;
  }

  Future<void> deleteRoutine(String id) async {
    _routines = [..._routines.where((x) => x.id != id)];
    notifyListeners();
    if (!_isStoreId(id)) return;
    try {
      await backend.strengthDelete(id);
      onLocalChange?.call();
    } on BackendError catch (e) {
      AppLog.add('routine delete', e);
    }
  }

  /// Saves an exercise of your own; its id becomes `own:<store id>`. Returns it as saved.
  Future<Exercise> saveOwnExercise(Exercise e) async {
    final given = e.id.startsWith('own:') ? e.id.substring(4) : '';
    final id = _isStoreId(given) ? given : newId();
    final saved = Exercise.fromJson({...e.toJson(), 'id': 'own:$id'});
    _own = [..._own.where((x) => x.id != saved.id), saved];
    notifyListeners();
    try {
      await backend.strengthPut(id, {
        'type': 'exercise',
        'v': 1,
        ...saved.toJson()..remove('id'),
      });
      onLocalChange?.call();
    } on BackendError catch (e) {
      AppLog.add('exercise save', e);
    }
    return saved;
  }

  /// Saves a session plan; one without a store id gets one. Returns it as saved.
  Future<SessionPlan> savePlan(SessionPlan p) async {
    final id = _isStoreId(p.id) ? p.id : newId();
    final saved = SessionPlan(
      id: id,
      name: p.name,
      blocks: p.blocks,
      updatedMs: p.updatedMs,
    );
    _plans = [..._plans.where((x) => x.id != id), saved]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    notifyListeners();
    try {
      await backend.strengthPut(id, {
        'type': 'plan',
        'v': 1,
        ...saved.toJson(),
      });
      onLocalChange?.call();
    } on BackendError catch (e) {
      AppLog.add('plan save', e);
    }
    return saved;
  }

  Future<void> deletePlan(String id) async {
    _plans = [..._plans.where((x) => x.id != id)];
    notifyListeners();
    if (!_isStoreId(id)) return;
    try {
      await backend.strengthDelete(id);
      onLocalChange?.call();
    } on BackendError catch (e) {
      AppLog.add('plan delete', e);
    }
  }

  /// Moves routines and exercises kept in settings by the first Stage 5 builds into the store,
  /// once. Returns whether there was anything to move.
  Future<bool> adopt(List<Routine> routines, List<Exercise> own) async {
    if (routines.isEmpty && own.isEmpty) return false;
    for (final e in own) {
      await saveOwnExercise(e);
    }
    for (final r in routines.reversed) {
      await saveRoutine(r);
    }
    return true;
  }
}
