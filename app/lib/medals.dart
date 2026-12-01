import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'backend.dart';
import 'diagnostics.dart';
import 'weeks.dart';

/// One medal (plan-to-launch.md, phase F1): worked out on this phone from the log, earned once by
/// the first activity that reached it, never taken away. [earnedMs] null: still ahead.
class Medal {
  const Medal({required this.key, this.earnedMs, this.activityId});
  final String key;
  final int? earnedMs;
  final String? activityId;

  bool get earned => earnedMs != null;

  /// The short mark inside the medal (a distance, a number of weeks).
  String get mark => _label(key).$1;

  /// What it is called.
  String get name => _label(key).$2;

  /// What it takes, said plainly (no countdown, no nudge).
  String get takes => _label(key).$3;

  /// Which group it is shown in.
  String get group => key.startsWith('challenges:')
      ? 'Challenges'
      : key.startsWith('first:')
      ? 'First times'
      : key.startsWith('lifetime:')
      ? 'Lifetime'
      : key.startsWith('records:')
      ? 'Records'
      : 'Weeks active';
}

String _sportWord(String family) => switch (family) {
  'run' => 'running',
  'ride' => 'riding',
  'walk' => 'walking',
  'hike' => 'hiking',
  'swim' => 'swimming',
  'rowing' => 'rowing',
  _ => family,
};

(String, String, String) _label(String key) {
  final p = key.split(':');
  switch (p) {
    case ['first', 'run', '5000']:
      return ('5K', 'First 5 km', 'Run 5 km in one go.');
    case ['first', 'run', '10000']:
      return ('10K', 'First 10 km', 'Run 10 km in one go.');
    case ['first', 'run', 'half']:
      return ('21.1', 'Half marathon', 'Run 21.1 km in one go.');
    case ['first', 'run', 'marathon']:
      return ('42.2', 'Marathon', 'Run 42.2 km in one go.');
    case ['first', 'ride', '100000']:
      return ('100', 'First 100 km ride', 'Ride 100 km in one go.');
    case ['first', 'strength']:
      return ('1st', 'First strength workout', 'Log a strength workout.');
    case ['lifetime', 'all', 'h', final h]:
      return ('$h h', '$h hours active', '$h hours of activity in all.');
    case ['lifetime', final f, 'km', final k]:
      return (k, '$k km ${_sportWord(f)}', '$k km of ${_sportWord(f)} in all.');
    case ['records', '1']:
      return ('PR', 'First personal record', 'Beat one of your own bests: a faster 5 km, a heavier lift.');
    case ['records', final n]:
      return ('$n PR', '$n personal records', 'Set $n personal records in all.');
    case ['challenges', '1']:
      return ('1', 'First challenge completed', 'Finish a challenge you joined.');
    case ['challenges', final n]:
      return (n, '$n challenges completed', 'Finish $n challenges you joined.');
    case ['weeks', final w]:
      return ('$w wk', '$w weeks active', '$w weeks in a row that meet your weekly goal.');
  }
  return ('', key, '');
}

/// The phone's clock changes (summer time) from [from] to [to]: [moment ms, offset ms] pairs,
/// oldest first, the first at [from], each later one the moment (to the minute) the offset
/// became that one. Medals use it to place each activity in its week by the clock of its own
/// time (full review 2026-11-17).
List<List<int>> clockChanges(DateTime from, DateTime to) {
  int off(int ms) => DateTime.fromMillisecondsSinceEpoch(ms).timeZoneOffset.inMilliseconds;
  const day = 86400000;
  var t = from.millisecondsSinceEpoch;
  final end = to.millisecondsSinceEpoch;
  var last = off(t);
  final out = [
    [t, last],
  ];
  while (t < end) {
    final next = t + day;
    final o = off(next);
    if (o != last) {
      var lo = t, hi = next;
      while (hi - lo > 60000) {
        final mid = lo + (hi - lo) ~/ 2;
        if (off(mid) == last) {
          lo = mid;
        } else {
          hi = mid;
        }
      }
      out.add([hi, o]);
      last = o;
    }
    t = next;
  }
  return out;
}

/// Works medals out, and notices new ones after a save on this phone.
class MedalsService extends ChangeNotifier {
  MedalsService(this._backend, {required this.goalOf});

  final Backend _backend;

  /// The weekly streak goal (from the settings).
  final int Function() goalOf;

  List<Medal> _earned = const [];
  List<Medal> _ahead = const [];
  List<Medal> get earned => _earned;
  List<Medal> get ahead => _ahead;

  /// Keys of the medals you chose to show on your profile.
  Set<String> _shown = const {};
  Set<String> get shown => _shown;

  /// Where the profile keeps the shown medals (ProfileService.medalsPref).
  static const shownPref = 'medals.published';

  /// Challenges completed, noted on this phone (ClubService.doneChallengesPref).
  static const challengesPref = 'medals.challenges';

  /// Challenges completed in all: earned when the Nth was first seen done.
  static const _challengeLadder = [1, 5, 10, 25, 50];

  void _addChallenges(String? json) {
    if (json == null) return;
    final times = <int>[];
    try {
      for (final v in (jsonDecode(json) as Map<String, dynamic>).values) {
        if (v is num) times.add(v.toInt());
      }
    } on FormatException {
      return;
    }
    times.sort();
    final earned = [
      for (final n in _challengeLadder)
        if (times.length >= n) Medal(key: 'challenges:$n', earnedMs: times[n - 1]),
    ];
    _earned = [..._earned, ...earned];
    final next = _challengeLadder.where((n) => times.length < n);
    if (times.isNotEmpty && next.isNotEmpty) {
      _ahead = [..._ahead, Medal(key: 'challenges:${next.first}')];
    }
  }

  /// Medals earned by the last save on this phone, for the "new medal" moment.
  final ValueNotifier<List<Medal>> fresh = ValueNotifier(const []);

  static const _seenKey = 'medals.seen';

  Future<void> load() async {
    try {
      final now = DateTime.now();
      final r = await _backend.medals(
        goal: goalOf(),
        offsetMs: now.timeZoneOffset.inMilliseconds,
        monday: Weeks.firstDay == DateTime.monday,
        offsets: clockChanges(DateTime(2000), now),
      );
      _earned = [
        for (final m in (r['earned'] as List? ?? const []).cast<Map<String, dynamic>>())
          Medal(
            key: m['key'] as String,
            earnedMs: (m['earned_ms'] as num?)?.toInt(),
            activityId: m['activity_id'] as String?,
          ),
      ];
      _ahead = [
        for (final k in (r['ahead'] as List? ?? const []).cast<String>()) Medal(key: k),
      ];
      final prefs = await _backend.prefsGet();
      _addChallenges(prefs[challengesPref]);
      final shown = prefs[shownPref];
      _shown = {
        if (shown != null)
          for (final m in (jsonDecode(shown) as List? ?? const []))
            if (m is Map && m['key'] is String) m['key'] as String,
      };
      notifyListeners();
    } on BackendError catch (e) {
      AppLog.add('medals', e);
    } on FormatException catch (e) {
      AppLog.add('medals', e);
    }
  }

  /// After a save on this phone: any medal not seen before is shown once. The very first time,
  /// medals already earned are noted quietly (no flood of old ones).
  Future<void> checkNew() async {
    await load();
    try {
      final prefs = await _backend.prefsGet();
      final had = prefs[_seenKey];
      final keys = {for (final m in _earned) m.key};
      if (had == null) {
        await _backend.prefsSet(_seenKey, keys.join(','));
        return;
      }
      final seen = had.split(',').toSet();
      final now = [for (final m in _earned) if (!seen.contains(m.key)) m];
      await _backend.prefsSet(_seenKey, keys.join(','));
      if (now.isNotEmpty) fresh.value = now;
    } on BackendError catch (e) {
      AppLog.add('medals', e);
    }
  }
}
