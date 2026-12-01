import 'dart:math' as math;

import 'models.dart';
import 'training_load.dart' show HeartZones;

/// Time in your heart-rate zones during one activity: light (not counted), easy, moderate and
/// hard, placed by your own maximum and resting heart rate (training_load.dart HeartZones), never
/// by the highest reading of this one activity.
class ZoneTimes {
  const ZoneTimes(this.seconds, this.zones);

  /// Seconds in light, easy, moderate and hard.
  final List<double> seconds;
  final HeartZones zones;

  double get total => seconds.fold(0.0, (a, b) => a + b);
}

/// Gaps longer than this between samples (paused or lost sensor) are not counted.
const _maxGapS = 10.0;

/// The activity's time in your zones: from the core's heart-rate profile (the same minutes its
/// training load counts), or from the chart samples for an older activity without one. Null with
/// under a minute of heart rate.
ZoneTimes? zoneTimes(ActivitySummary s, HeartZones zones) {
  if (s.manual) return null;
  final profile = s.hrSeconds.fold(0.0, (a, b) => a + b);
  if (profile >= 60) return ZoneTimes(zones.secondsByZone(s.hrSeconds), zones);
  final c = s.charts;
  final hr = c.hrBpm;
  if (hr.whereType<double>().length < 2 || c.elapsedS.length != hr.length) {
    return null;
  }
  final secs = List<double>.filled(4, 0);
  for (var i = 1; i < hr.length; i++) {
    final v = hr[i];
    if (v == null || v < 30) continue;
    final dt = c.elapsedS[i] - c.elapsedS[i - 1];
    if (dt <= 0 || dt > _maxGapS) continue;
    secs[zones.zoneOf(v)] += dt;
  }
  final z = ZoneTimes(secs, zones);
  return z.total < 60 ? null : z;
}

/// Index of the fastest full split by pace, or null when there are fewer than two full ones (one
/// split is not a contest). A split is full when it covers the whole unit ([unitM]: 1000 m, or
/// 1609.344 m for miles), so the short last one never wins.
int? fastestSplit(List<Split> splits, {double unitM = 1000}) {
  final full = [
    for (final s in splits)
      if (s.distanceM >= unitM - 1 && s.timeS > 0) s,
  ];
  if (full.length < 2) return null;
  var best = full.first;
  for (final s in full) {
    if (s.timeS / s.distanceM < best.timeS / best.distanceM) best = s;
  }
  return best.index;
}

double _meters(double la1, double lo1, double la2, double lo2) {
  const r = 6371000.0;
  double rad(double d) => d * math.pi / 180;
  final dLa = rad(la2 - la1), dLo = rad(lo2 - lo1);
  final a =
      math.pow(math.sin(dLa / 2), 2) +
      math.cos(rad(la1)) * math.cos(rad(la2)) * math.pow(math.sin(dLo / 2), 2);
  return 2 * r * math.asin(math.min(1.0, math.sqrt(a)));
}

/// Other recorded GPS activities of the same sport that cover the same route: they start and
/// end within [nearM] metres of this one and are within 15 percent of its distance. Newest first.
List<LogItem> sameRoute(
  String id,
  ActivitySummary me,
  List<LogItem> all, {
  double nearM = 150,
}) {
  if (me.manual || me.track.length < 2 || me.distanceM < 200) return const [];
  final a0 = me.track.first, a1 = me.track.last;
  final out = <LogItem>[];
  for (final it in all) {
    final o = it.summary;
    if (it.id == id || o.manual || o.sport != me.sport || o.track.length < 2) {
      continue;
    }
    if ((o.distanceM - me.distanceM).abs() > me.distanceM * 0.15) continue;
    if (_meters(a0.$1, a0.$2, o.track.first.$1, o.track.first.$2) > nearM) {
      continue;
    }
    if (_meters(a1.$1, a1.$2, o.track.last.$1, o.track.last.$2) > nearM) {
      continue;
    }
    out.add(it);
  }
  out.sort((x, y) => y.summary.startMs.compareTo(x.summary.startMs));
  return out;
}

/// The track with the first and last [meters] removed, for pictures that are shared: it hides
/// where an activity started and finished. Returns an empty list if nothing would be left.
List<(double, double)> trimEnds(List<(double, double)> track, double meters) {
  if (track.length < 2 || meters <= 0) return track;
  final cum = <double>[0];
  for (var i = 1; i < track.length; i++) {
    cum.add(
      cum.last +
          _meters(track[i - 1].$1, track[i - 1].$2, track[i].$1, track[i].$2),
    );
  }
  final total = cum.last;
  if (total <= meters * 2 + 50) return const [];
  return [
    for (var i = 0; i < track.length; i++)
      if (cum[i] >= meters && cum[i] <= total - meters) track[i],
  ];
}
