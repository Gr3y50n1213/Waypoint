import 'models.dart';

/// Personal bests: for each sport and each standard distance (an activity's best efforts, such
/// as "5 km" or "1 mile"), the one activity that holds your fastest time. Only those are marked
/// with a trophy on the Feed and in the Log; every other activity's best efforts are just its own
/// splits, shown on its page. Worked out on the phone from your own log.
class PersonalBests {
  PersonalBests._();

  static Map<String, List<String>> _byActivity = const {};

  /// The distances [activityId] holds your personal best at, or none.
  static List<String> of(String activityId) =>
      _byActivity[activityId] ?? const [];

  /// Works them out again from the whole log (called whenever the log is read).
  static void update(List<LogItem> items) => _byActivity = compute(items);

  /// Ties go to the earlier activity: the record was set then.
  static Map<String, List<String>> compute(List<LogItem> items) {
    final best = <String, (String, double, int)>{};
    for (final it in items) {
      final s = it.summary;
      if (s.manual || s.quality.isNotEmpty) continue;
      for (final r in s.records) {
        if (r.timeS <= 0) continue;
        final key = '${s.sport}|${r.label}';
        final have = best[key];
        if (have == null ||
            r.timeS < have.$2 ||
            (r.timeS == have.$2 && s.startMs < have.$3)) {
          best[key] = (it.id, r.timeS, s.startMs);
        }
      }
    }
    final out = <String, List<String>>{};
    for (final e in best.entries) {
      (out[e.value.$1] ??= []).add(e.key.split('|').last);
    }
    return out;
  }
}

/// "Personal best: 5 km", "2 personal bests".
String personalBestWords(List<String> labels) => labels.length == 1
    ? 'Personal best: ${labels.single}'
    : '${labels.length} personal bests';
