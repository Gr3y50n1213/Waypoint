import 'dart:convert';

/// An interval workout (Record, a sport's options, Interval workout): an optional warm-up, a
/// number of repeats of work and recovery, and an optional cool-down. The phone's recording
/// service runs it, so it keeps going with the screen off: at each step it speaks, vibrates and
/// marks a lap, so the saved activity shows every interval.
///
/// Work and recovery are by time (seconds) or by distance (metres). Warm-up and cool-down are by
/// time. Time counts while recording, but not while paused by hand: standing still during a
/// recovery still counts.
class IntervalStep {
  const IntervalStep.time(this.value) : byDistance = false;
  const IntervalStep.distance(this.value) : byDistance = true;

  final bool byDistance;

  /// Seconds, or metres.
  final int value;

  String get code => '${byDistance ? 'd' : 't'}$value';

  static IntervalStep? parse(String s) {
    if (s.length < 2) return null;
    final v = int.tryParse(s.substring(1));
    if (v == null || v <= 0) return null;
    return switch (s[0]) {
      'd' => v <= 50000 ? IntervalStep.distance(v) : null,
      't' => v <= 4 * 3600 ? IntervalStep.time(v) : null,
      _ => null,
    };
  }

  /// "400 m", "1 km", "1 mi", "90 s", "3 min", "2:30".
  String get label => byDistance ? distanceLabel(value) : timeLabel(value);

  /// The same, as words to be spoken.
  String get spoken => byDistance ? _spokenDistance(value) : spokenTime(value);

  @override
  bool operator ==(Object other) =>
      other is IntervalStep &&
      other.byDistance == byDistance &&
      other.value == value;

  @override
  int get hashCode => Object.hash(byDistance, value);
}

const _mile = 1609;

String distanceLabel(int m) {
  if (m == _mile) return '1 mi';
  if (m == 2 * _mile) return '2 mi';
  if (m >= 1000 && m % 1000 == 0) return '${m ~/ 1000} km';
  if (m >= 1000) return '${(m / 1000).toStringAsFixed(1)} km';
  return '$m m';
}

String _spokenDistance(int m) {
  if (m == _mile) return '1 mile';
  if (m == 2 * _mile) return '2 miles';
  if (m >= 1000 && m % 1000 == 0) {
    final k = m ~/ 1000;
    return k == 1 ? '1 kilometre' : '$k kilometres';
  }
  if (m >= 1000) return '${(m / 1000).toStringAsFixed(1)} kilometres';
  return '$m metres';
}

String timeLabel(int s) {
  // Under two minutes, an odd time reads better in seconds: a 90 s recovery.
  if (s < 60 || (s < 120 && s % 60 != 0)) return '$s s';
  if (s % 60 == 0) return '${s ~/ 60} min';
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

String spokenTime(int s) {
  final m = s ~/ 60, r = s % 60;
  final parts = <String>[
    if (m > 0) m == 1 ? '1 minute' : '$m minutes',
    if (r > 0) r == 1 ? '1 second' : '$r seconds',
  ];
  return parts.join(' ');
}

class IntervalPlan {
  const IntervalPlan({
    this.warmupS = 0,
    this.repeats = 6,
    this.work = const IntervalStep.distance(400),
    this.rest = const IntervalStep.time(90),
    this.cooldownS = 0,
  });

  /// 0 for none.
  final int warmupS;
  final int repeats;
  final IntervalStep work;
  final IntervalStep rest;

  /// 0 for none.
  final int cooldownS;

  static const warmupChoices = [0, 300, 600, 900, 1200];
  static const cooldownChoices = [0, 300, 600, 900];
  static const repeatChoices = [2, 3, 4, 5, 6, 8, 10, 12, 15, 20];
  static const workChoices = [
    IntervalStep.time(30),
    IntervalStep.time(60),
    IntervalStep.time(120),
    IntervalStep.time(180),
    IntervalStep.time(240),
    IntervalStep.time(300),
    IntervalStep.time(480),
    IntervalStep.time(600),
    IntervalStep.distance(200),
    IntervalStep.distance(400),
    IntervalStep.distance(800),
    IntervalStep.distance(1000),
    IntervalStep.distance(_mile),
    IntervalStep.distance(2000),
  ];
  static const restChoices = [
    IntervalStep.time(30),
    IntervalStep.time(60),
    IntervalStep.time(90),
    IntervalStep.time(120),
    IntervalStep.time(180),
    IntervalStep.time(240),
    IntervalStep.time(300),
    IntervalStep.distance(100),
    IntervalStep.distance(200),
    IntervalStep.distance(400),
  ];

  IntervalPlan copyWith({
    int? warmupS,
    int? repeats,
    IntervalStep? work,
    IntervalStep? rest,
    int? cooldownS,
  }) => IntervalPlan(
    warmupS: warmupS ?? this.warmupS,
    repeats: repeats ?? this.repeats,
    work: work ?? this.work,
    rest: rest ?? this.rest,
    cooldownS: cooldownS ?? this.cooldownS,
  );

  /// Stored form, inside a sport's options: "w600.r6.kd400.et90.c300".
  String encode() =>
      'w$warmupS.r$repeats.k${work.code}.e${rest.code}.c$cooldownS';

  static IntervalPlan? decode(String? s) {
    if (s == null || s.isEmpty) return null;
    var p = const IntervalPlan();
    for (final part in s.split('.')) {
      if (part.length < 2) continue;
      final rest = part.substring(1);
      switch (part[0]) {
        case 'w':
          final v = int.tryParse(rest);
          if (v != null && v >= 0 && v <= 3600) p = p.copyWith(warmupS: v);
        case 'c':
          final v = int.tryParse(rest);
          if (v != null && v >= 0 && v <= 3600) p = p.copyWith(cooldownS: v);
        case 'r':
          final v = int.tryParse(rest);
          if (v != null && v >= 1 && v <= 50) p = p.copyWith(repeats: v);
        case 'k':
          final step = IntervalStep.parse(rest);
          if (step != null) p = p.copyWith(work: step);
        case 'e':
          final step = IntervalStep.parse(rest);
          if (step != null) p = p.copyWith(rest: step);
      }
    }
    return p;
  }

  /// "6 × 400 m, 90 s recovery", with the warm-up and cool-down when there are any.
  String get summary {
    final core = '$repeats × ${work.label}, ${rest.label} recovery';
    final parts = [
      if (warmupS > 0) '${timeLabel(warmupS)} warm-up',
      core,
      if (cooldownS > 0) '${timeLabel(cooldownS)} cool-down',
    ];
    return parts.join(', ');
  }

  /// The short form for a chip: "6 × 400 m".
  String get short => '$repeats × ${work.label}';

  /// Every step in order, as the recording service follows them. No recovery after the last
  /// repeat: the cool-down (or the end) comes straight after it.
  List<Map<String, Object>> steps() => [
    if (warmupS > 0)
      {
        'name': 'Warm-up',
        'kind': 'time',
        'target': warmupS,
        'say': 'Warm-up, ${spokenTime(warmupS)}.',
        'label': timeLabel(warmupS),
      },
    for (var i = 1; i <= repeats; i++) ...[
      {
        'name': 'Work $i of $repeats',
        'kind': work.byDistance ? 'distance' : 'time',
        'target': work.value,
        'say': 'Interval $i of $repeats. Work, ${work.spoken}.',
        'label': work.label,
        'work': true,
      },
      if (i < repeats)
        {
          'name': 'Recovery',
          'kind': rest.byDistance ? 'distance' : 'time',
          'target': rest.value,
          'say': 'Recovery, ${rest.spoken}.',
          'label': rest.label,
        },
    ],
    if (cooldownS > 0)
      {
        'name': 'Cool-down',
        'kind': 'time',
        'target': cooldownS,
        'say': 'Cool-down, ${spokenTime(cooldownS)}.',
        'label': timeLabel(cooldownS),
      },
  ];

  /// The steps as the JSON the recording service reads.
  String stepsJson() => jsonEncode(steps());

  @override
  bool operator ==(Object other) =>
      other is IntervalPlan && other.encode() == encode();

  @override
  int get hashCode => encode().hashCode;
}

/// Where a running interval workout is, as the recording service reports it.
class LiveInterval {
  const LiveInterval({
    required this.index,
    required this.count,
    required this.name,
    required this.byDistance,
    required this.target,
    required this.done,
    required this.work,
    required this.finished,
    this.next,
  });

  /// The step now (0 based) and how many there are.
  final int index;
  final int count;
  final String name;
  final bool byDistance;

  /// Seconds or metres for this step, and how many of them are done.
  final double target;
  final double done;
  final bool work;

  /// Every step done; the recording goes on as normal.
  final bool finished;

  /// The next step's name and size, like "Recovery 90 s".
  final String? next;

  double get fraction => target <= 0 ? 0 : (done / target).clamp(0.0, 1.0);
  double get left => (target - done).clamp(0.0, target);

  static LiveInterval? fromJson(Object? j) {
    if (j is! Map) return null;
    return LiveInterval(
      index: (j['index'] as num?)?.toInt() ?? 0,
      count: (j['count'] as num?)?.toInt() ?? 0,
      name: j['name'] as String? ?? '',
      byDistance: j['kind'] == 'distance',
      target: (j['target'] as num?)?.toDouble() ?? 0,
      done: (j['done'] as num?)?.toDouble() ?? 0,
      work: j['work'] == true,
      finished: j['finished'] == true,
      next: j['next'] as String?,
    );
  }
}
