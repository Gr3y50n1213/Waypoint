import 'models.dart';

/// One lap you marked with Lap while recording.
class LiveLap {
  const LiveLap(this.number, this.movingMs, this.distanceM);
  final int number;

  /// Moving time of the lap, in milliseconds.
  final int movingMs;
  final double distanceM;
}

/// What the recording screen remembers between status updates: the path so far (for the live
/// map), where the current lap began, the laps you marked, and enough samples of distance and
/// time to work out a split for each whole kilometre or mile. Kept by the Record screen, so it
/// lasts while you switch tabs.
class LiveTrail {
  final List<(double, double)> points = [];
  final List<LiveLap> laps = [];
  final List<(double, int)> _samples = [(0, 0)];
  int _laps = 0;
  double lapStartM = 0;
  int lapStartMs = 0;

  /// A sample is kept about every 20 m, so a long run stays small.
  static const _sampleEveryM = 20.0;

  void reset() {
    points.clear();
    laps.clear();
    _samples
      ..clear()
      ..add((0, 0));
    _laps = 0;
    lapStartM = 0;
    lapStartMs = 0;
  }

  void add(LiveStatus s) {
    final lat = s.lastLat, lon = s.lastLon;
    if (lat != null && lon != null) {
      final p = (lat, lon);
      if (points.isEmpty || points.last != p) points.add(p);
    }
    if (s.distanceM - _samples.last.$1 >= _sampleEveryM) {
      _samples.add((s.distanceM, s.movingMs));
    }
    if (s.laps != _laps) {
      if (s.laps > _laps) {
        laps.add(
          LiveLap(
            laps.length + 1,
            s.movingMs - lapStartMs,
            s.distanceM - lapStartM,
          ),
        );
      }
      _laps = s.laps;
      lapStartM = s.distanceM;
      lapStartMs = s.movingMs;
    }
  }

  /// Distance and moving time over roughly the last [windowM] metres up to [s], or null before
  /// that much has been covered. Used for the pace and speed "now".
  (double, int)? recent(double windowM, LiveStatus s) {
    if (s.distanceM < windowM) return null;
    final from = s.distanceM - windowM;
    (double, int) a = _samples.first;
    for (final x in _samples) {
      if (x.$1 <= from) {
        a = x;
      } else {
        break;
      }
    }
    final m = s.distanceM - a.$1;
    final ms = s.movingMs - a.$2;
    return m <= 0 || ms <= 0 ? null : (m, ms);
  }

  /// Moving time, in milliseconds, of each whole [unitM] metres covered so far (a kilometre or
  /// a mile): the first entry is the first unit, and so on. Times are interpolated between
  /// samples, so they are good to a second or two.
  List<int> splits(double unitM) {
    final out = <int>[];
    if (unitM <= 0) return out;
    var prevAt = 0;
    var next = unitM;
    for (var i = 1; i < _samples.length; i++) {
      final a = _samples[i - 1], b = _samples[i];
      while (b.$1 >= next) {
        final f = (next - a.$1) / (b.$1 - a.$1);
        final at = (a.$2 + (b.$2 - a.$2) * f).round();
        out.add(at - prevAt);
        prevAt = at;
        next += unitM;
      }
    }
    return out;
  }
}
