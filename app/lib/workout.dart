/// Strength workouts in the app (Stage 5): the same shapes as the core's workout.rs, so they
/// cross the bridge as JSON unchanged. Weights are kilograms at full precision; pounds are only
/// a way of showing them.
library;

/// Normal, warm-up (not counted in volume or records), drop or to failure.
enum SetKind { normal, warmup, drop, failure }

SetKind _kind(String? s) => switch (s) {
  'warmup' => SetKind.warmup,
  'drop' => SetKind.drop,
  'failure' => SetKind.failure,
  _ => SetKind.normal,
};

class WorkoutSet {
  const WorkoutSet({
    this.kind = SetKind.normal,
    this.weightKg,
    this.reps,
    this.durationS,
    this.distanceM,
    this.doneMs,
  });

  final SetKind kind;
  final double? weightKg;
  final int? reps;
  final int? durationS;
  final double? distanceM;

  /// When it was ticked; a set never ticked is planned, not done.
  final int? doneMs;

  bool get done => doneMs != null;
  bool get counts => done && kind != SetKind.warmup;

  double get volumeKg =>
      counts && (weightKg ?? 0) > 0 && reps != null ? weightKg! * reps! : 0;

  /// Epley, as the core: a single is the weight; 2 to 12 reps; otherwise none.
  double? get e1rmKg {
    final w = weightKg, r = reps;
    if (!counts || w == null || w <= 0 || r == null) return null;
    if (r == 1) return w;
    if (r >= 2 && r <= 12) return w * (1 + r / 30);
    return null;
  }

  WorkoutSet copyWith({
    SetKind? kind,
    double? weightKg,
    bool clearWeight = false,
    int? reps,
    bool clearReps = false,
    int? durationS,
    double? distanceM,
    int? doneMs,
    bool undone = false,
  }) => WorkoutSet(
    kind: kind ?? this.kind,
    weightKg: clearWeight ? null : (weightKg ?? this.weightKg),
    reps: clearReps ? null : (reps ?? this.reps),
    durationS: durationS ?? this.durationS,
    distanceM: distanceM ?? this.distanceM,
    doneMs: undone ? null : (doneMs ?? this.doneMs),
  );

  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    'weight_kg': weightKg,
    'reps': reps,
    'duration_s': durationS,
    'distance_m': distanceM,
    'done_ms': doneMs,
  };

  factory WorkoutSet.fromJson(Map<String, dynamic> j) => WorkoutSet(
    kind: _kind(j['kind'] as String?),
    weightKg: (j['weight_kg'] as num?)?.toDouble(),
    reps: (j['reps'] as num?)?.toInt(),
    durationS: (j['duration_s'] as num?)?.toInt(),
    distanceM: (j['distance_m'] as num?)?.toDouble(),
    doneMs: (j['done_ms'] as num?)?.toInt(),
  );

  @override
  bool operator ==(Object other) =>
      other is WorkoutSet &&
      other.kind == kind &&
      other.weightKg == weightKg &&
      other.reps == reps &&
      other.durationS == durationS &&
      other.distanceM == distanceM &&
      other.doneMs == doneMs;

  @override
  int get hashCode =>
      Object.hash(kind, weightKg, reps, durationS, distanceM, doneMs);
}

class ExerciseEntry {
  const ExerciseEntry({
    required this.exercise,
    required this.name,
    this.sets = const [],
    this.restS = 90,
    this.note = '',
  });

  /// The library id, or `own:<id>` for your own exercise.
  final String exercise;
  final String name;
  final List<WorkoutSet> sets;
  final int restS;
  final String note;

  ExerciseEntry copyWith({List<WorkoutSet>? sets, int? restS, String? note}) =>
      ExerciseEntry(
        exercise: exercise,
        name: name,
        sets: sets ?? this.sets,
        restS: restS ?? this.restS,
        note: note ?? this.note,
      );

  Map<String, dynamic> toJson() => {
    'exercise': exercise,
    'name': name,
    'sets': [for (final s in sets) s.toJson()],
    'rest_s': restS,
    'note': note,
  };

  factory ExerciseEntry.fromJson(Map<String, dynamic> j) => ExerciseEntry(
    exercise: j['exercise'] as String,
    name: j['name'] as String,
    sets: [
      for (final s in (j['sets'] as List? ?? const []))
        WorkoutSet.fromJson((s as Map).cast<String, dynamic>()),
    ],
    restS: (j['rest_s'] as num?)?.toInt() ?? 90,
    note: (j['note'] as String?) ?? '',
  );
}

class WorkoutLog {
  const WorkoutLog({this.exercises = const [], this.routine = ''});
  final List<ExerciseEntry> exercises;

  /// The routine it was started from, if any.
  final String routine;

  bool get isEmpty => exercises.isEmpty;

  double get volumeKg =>
      exercises.expand((e) => e.sets).fold(0.0, (a, s) => a + s.volumeKg);

  int get setsDone =>
      exercises.expand((e) => e.sets).where((s) => s.done).length;
  int get setsPlanned => exercises.expand((e) => e.sets).length;

  WorkoutLog copyWith({List<ExerciseEntry>? exercises, String? routine}) =>
      WorkoutLog(
        exercises: exercises ?? this.exercises,
        routine: routine ?? this.routine,
      );

  Map<String, dynamic> toJson() => {
    'exercises': [for (final e in exercises) e.toJson()],
    'routine': routine,
  };

  factory WorkoutLog.fromJson(Map<String, dynamic> j) => WorkoutLog(
    exercises: [
      for (final e in (j['exercises'] as List? ?? const []))
        ExerciseEntry.fromJson((e as Map).cast<String, dynamic>()),
    ],
    routine: (j['routine'] as String?) ?? '',
  );
}

/// One exercise of the library (core/data/exercises.json) or one of your own.
class Exercise {
  const Exercise({
    required this.id,
    required this.name,
    this.aliases = const [],
    required this.category,
    required this.kind,
    required this.primary,
    this.secondary = const [],
    required this.equipment,
    this.unilateral = false,
    this.restS = 90,
    this.how = const [],
  });

  final String id;
  final String name;
  final List<String> aliases;
  final String category;

  /// What a set holds: 'weight_reps', 'reps', 'time', 'weight_time' or 'distance_time'.
  final String kind;
  final List<String> primary;
  final List<String> secondary;
  final String equipment;
  final bool unilateral;
  final int restS;
  final List<String> how;

  bool get own => id.startsWith('own:');
  bool get usesWeight => kind == 'weight_reps' || kind == 'weight_time';
  bool get usesReps => kind == 'weight_reps' || kind == 'reps';
  bool get usesTime =>
      kind == 'time' || kind == 'weight_time' || kind == 'distance_time';
  bool get usesDistance => kind == 'distance_time';

  bool matches(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    if (name.toLowerCase().contains(q)) return true;
    return aliases.any((a) => a.toLowerCase().contains(q));
  }

  factory Exercise.fromJson(Map<String, dynamic> j) => Exercise(
    id: j['id'] as String,
    name: j['name'] as String,
    aliases: (j['aliases'] as List? ?? const []).cast<String>(),
    category: (j['category'] as String?) ?? 'full_body',
    kind: (j['kind'] as String?) ?? 'weight_reps',
    primary: (j['primary'] as List? ?? const []).cast<String>(),
    secondary: (j['secondary'] as List? ?? const []).cast<String>(),
    equipment: (j['equipment'] as String?) ?? 'other',
    unilateral: j['unilateral'] == true,
    restS: (j['rest_s'] as num?)?.toInt() ?? 90,
    how: (j['how'] as List? ?? const []).cast<String>(),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'aliases': aliases,
    'category': category,
    'kind': kind,
    'primary': primary,
    'secondary': secondary,
    'equipment': equipment,
    'unilateral': unilateral,
    'rest_s': restS,
    'how': how,
  };
}

/// Plain names for the library's words.
String muscleName(String m) => switch (m) {
  'upper_back' => 'Upper back',
  'lower_back' => 'Lower back',
  'front_shoulders' => 'Front shoulders',
  'side_shoulders' => 'Side shoulders',
  'rear_shoulders' => 'Rear shoulders',
  'inner_thighs' => 'Inner thighs',
  'outer_hips' => 'Outer hips',
  _ => '${m[0].toUpperCase()}${m.substring(1)}',
};

String equipmentName(String e) => switch (e) {
  'smith_machine' => 'Smith machine',
  'ez_bar' => 'EZ bar',
  'trap_bar' => 'Trap bar',
  'pull_up_bar' => 'Pull-up bar',
  'medicine_ball' => 'Medicine ball',
  'bodyweight' => 'Body weight',
  _ => '${e[0].toUpperCase()}${e.substring(1)}',
};

String categoryName(String c) => switch (c) {
  'full_body' => 'Full body',
  _ => '${c[0].toUpperCase()}${c.substring(1)}',
};

/// The muscle groups the add-exercise sheet filters by, and the muscles in each.
const muscleGroups = <(String, List<String>)>[
  ('Chest', ['chest']),
  ('Back', ['upper_back', 'lats', 'lower_back']),
  ('Shoulders', ['front_shoulders', 'side_shoulders', 'rear_shoulders']),
  ('Arms', ['biceps', 'triceps', 'forearms']),
  (
    'Legs',
    ['glutes', 'quads', 'hamstrings', 'inner_thighs', 'outer_hips', 'calves'],
  ),
  ('Core', ['abs', 'obliques']),
];

const _lbPerKg = 2.2046226218;

/// A weight shown in the person's unit, without a trailing ".0" ("62.5", "135").
String weightNumber(double kg, bool imperial) {
  final v = imperial ? kg * _lbPerKg : kg;
  final r = (v * 10).round() / 10;
  return r == r.roundToDouble() ? r.toStringAsFixed(0) : r.toStringAsFixed(1);
}

String weightUnit(bool imperial) => imperial ? 'lb' : 'kg';

String weightText(double kg, bool imperial) =>
    '${weightNumber(kg, imperial)} ${weightUnit(imperial)}';

/// A typed weight in the person's unit, back to kilograms (full precision, so 135 lb shows as
/// 135 lb again).
double weightKgFrom(double value, bool imperial) =>
    imperial ? value / _lbPerKg : value;

/// The step the weight buttons move by: 2.5 kg or 5 lb.
double weightStepKg(bool imperial) => imperial ? 5 / _lbPerKg : 2.5;

/// "Nov 12, 2026": the day of a workout.
String workoutDate(int ms) {
  const m = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${m[d.month - 1]} ${d.day}, ${d.year}';
}

/// A short time: "3:00", "0:45", "1:02:03".
String shortClock(int seconds) {
  final s = seconds < 0 ? 0 : seconds;
  final h = s ~/ 3600, m = (s ~/ 60) % 60, sec = s % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '$m:${two(sec)}';
}

/// "60 × 8", "Body weight × 12", "1:00".
String setText(WorkoutSet s, bool imperial) {
  final parts = <String>[];
  if (s.weightKg != null && s.weightKg! > 0) {
    parts.add(weightText(s.weightKg!, imperial));
  }
  if (s.reps != null) parts.add('${s.reps}');
  if (s.durationS != null) {
    final d = s.durationS!;
    parts.add('${d ~/ 60}:${(d % 60).toString().padLeft(2, '0')}');
  }
  return parts.join(' × ');
}

/// "New records. Bench press: heaviest 65 kg (was 62.5 kg), best estimated 1RM 79.2 kg." At
/// most two per exercise and two exercises; the rest are counted.
String recordsText(List<WorkoutRecord> recs, bool imperial) {
  final by = <String, List<WorkoutRecord>>{};
  for (final r in recs) {
    (by[r.name] ??= []).add(r);
  }
  final parts = <String>[];
  var shown = 0;
  for (final e in by.entries.take(2)) {
    final some = e.value.take(2).toList();
    shown += some.length;
    final words = some.map((r) {
      final d = r.describe(imperial);
      return d[0].toLowerCase() + d.substring(1).replaceFirst(':', '');
    });
    parts.add('${e.key}: ${words.join(', ')}');
  }
  final more = recs.length - shown;
  final head = recs.length == 1 ? 'New record' : 'New records';
  return '$head. ${parts.join('; ')}${more > 0 ? ', and $more more' : ''}.';
}

/// One exercise across every saved workout (core "exercise_history").
class ExerciseHistory {
  const ExerciseHistory({required this.sessions, required this.bests});
  final List<ExerciseSession> sessions;
  final ExerciseBests bests;

  factory ExerciseHistory.fromJson(Map<String, dynamic> j) => ExerciseHistory(
    sessions: [
      for (final s in (j['sessions'] as List? ?? const []))
        ExerciseSession.fromJson((s as Map).cast<String, dynamic>()),
    ],
    bests: ExerciseBests.fromJson(
      ((j['bests'] as Map?) ?? const {}).cast<String, dynamic>(),
    ),
  );
}

class ExerciseSession {
  const ExerciseSession({
    required this.startMs,
    required this.sets,
    this.bestE1rmKg,
    this.volumeKg = 0,
  });
  final int startMs;
  final List<WorkoutSet> sets;
  final double? bestE1rmKg;
  final double volumeKg;

  factory ExerciseSession.fromJson(Map<String, dynamic> j) => ExerciseSession(
    startMs: (j['start_ms'] as num).toInt(),
    sets: [
      for (final s in (j['sets'] as List? ?? const []))
        WorkoutSet.fromJson((s as Map).cast<String, dynamic>()),
    ],
    bestE1rmKg: (j['best_e1rm_kg'] as num?)?.toDouble(),
    volumeKg: (j['volume_kg'] as num?)?.toDouble() ?? 0,
  );
}

class ExerciseBests {
  const ExerciseBests({
    this.heaviestKg,
    this.bestE1rmKg,
    this.mostReps,
    this.mostRepsAtKg,
    this.bestSessionVolumeKg,
    this.longestS,
    this.sessions = 0,
  });
  final double? heaviestKg;
  final double? bestE1rmKg;
  final int? mostReps;
  final double? mostRepsAtKg;
  final double? bestSessionVolumeKg;
  final int? longestS;
  final int sessions;

  factory ExerciseBests.fromJson(Map<String, dynamic> j) {
    final reps = j['most_reps'] as List?;
    return ExerciseBests(
      heaviestKg: (j['heaviest_kg'] as num?)?.toDouble(),
      bestE1rmKg: (j['best_e1rm_kg'] as num?)?.toDouble(),
      mostReps: reps == null ? null : (reps[0] as num).toInt(),
      mostRepsAtKg: reps == null ? null : (reps[1] as num?)?.toDouble(),
      bestSessionVolumeKg: (j['best_session_volume_kg'] as num?)?.toDouble(),
      longestS: (j['longest_s'] as num?)?.toInt(),
      sessions: (j['sessions'] as num?)?.toInt() ?? 0,
    );
  }
}

/// A new best set in a workout (core "workout_records").
class WorkoutRecord {
  const WorkoutRecord({
    required this.exercise,
    required this.name,
    required this.kind,
    required this.value,
    this.before,
  });
  final String exercise;
  final String name;

  /// 'heaviest', 'e1rm', 'reps', 'session_volume' or 'longest'.
  final String kind;
  final double value;
  final double? before;

  factory WorkoutRecord.fromJson(Map<String, dynamic> j) => WorkoutRecord(
    exercise: j['exercise'] as String,
    name: j['name'] as String,
    kind: j['kind'] as String,
    value: (j['value'] as num).toDouble(),
    before: (j['before'] as num?)?.toDouble(),
  );

  /// "Heaviest: 65 kg (was 62.5 kg)".
  String describe(bool imperial) {
    String w(double kg) => weightText(kg, imperial);
    String was(String Function(double) f) =>
        before == null ? '' : ' (was ${f(before!)})';
    return switch (kind) {
      'heaviest' => 'Heaviest: ${w(value)}${was(w)}',
      'e1rm' => 'Best estimated 1RM: ${w(value)}${was(w)}',
      'reps' => 'Most reps: ${value.round()}${was((v) => '${v.round()}')}',
      'session_volume' => 'Most volume: ${w(value)}${was(w)}',
      'longest' => 'Longest: ${value.round()} s${was((v) => '${v.round()} s')}',
      _ => kind,
    };
  }
}

/// One exercise you have done, for the Records list (core "exercise_summary").
class ExerciseSummary {
  const ExerciseSummary({
    required this.exercise,
    required this.name,
    required this.lastMs,
    required this.bests,
  });
  final String exercise;
  final String name;
  final int lastMs;
  final ExerciseBests bests;

  factory ExerciseSummary.fromJson(Map<String, dynamic> j) => ExerciseSummary(
    exercise: j['exercise'] as String,
    name: j['name'] as String,
    lastMs: (j['last_ms'] as num).toInt(),
    bests: ExerciseBests.fromJson(
      ((j['bests'] as Map?) ?? const {}).cast<String, dynamic>(),
    ),
  );
}

/// Each exercise with ticked sets, as (name, "3 sets · best 62.5 kg × 8"), for the share
/// picture and the Feed. Warm-ups are left out.
List<(String, String)> workoutLines(WorkoutLog w, bool imperial) {
  final out = <(String, String)>[];
  for (final e in w.exercises) {
    final sets = e.sets.where((s) => s.counts).toList();
    if (sets.isEmpty) continue;
    WorkoutSet best = sets.first;
    for (final s in sets) {
      final a = s.e1rmKg ?? (s.weightKg ?? 0),
          b = best.e1rmKg ?? (best.weightKg ?? 0);
      if (a > b ||
          (a == b && (s.reps ?? 0) > (best.reps ?? 0)) ||
          (a == b && (s.durationS ?? 0) > (best.durationS ?? 0))) {
        best = s;
      }
    }
    final n = sets.length;
    final top = setText(best, imperial);
    out.add((
      e.name,
      '$n ${n == 1 ? 'set' : 'sets'}${top.isEmpty ? '' : ' · best $top'}',
    ));
  }
  return out;
}
