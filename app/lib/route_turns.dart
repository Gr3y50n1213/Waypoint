import 'dart:math' as math;

/// Which way a turn goes and how sharply.
enum TurnKind {
  slightLeft,
  left,
  sharpLeft,
  uTurn,
  slightRight,
  right,
  sharpRight,
}

/// "Left", "Slight right", "U-turn": what a turn is called on screen and by voice.
String turnName(TurnKind k) => switch (k) {
  TurnKind.slightLeft => 'Slight left',
  TurnKind.left => 'Left',
  TurnKind.sharpLeft => 'Sharp left',
  TurnKind.uTurn => 'U-turn',
  TurnKind.slightRight => 'Slight right',
  TurnKind.right => 'Right',
  TurnKind.sharpRight => 'Sharp right',
};

/// One turn on a route: how far along the route it is, and which way.
class RouteTurn {
  const RouteTurn(this.atM, this.kind, this.angle);
  final double atM;
  final TurnKind kind;

  /// Degrees, positive to the right.
  final double angle;
}

/// Spacing of the evenly spaced copy of a route the guide works on.
const _stepM = 10.0;

/// How far before and after a point the direction is measured: long enough that a wobbly
/// drawn or GPS-made route does not look like a turn, short enough to place a turn well.
const _armM = 30.0;

/// Smaller bends than this are not called out.
const _minTurnDeg = 40.0;

/// Follows a route as you move along it and says when a turn is coming (Stage 8: turn cues).
/// Works on the route alone, on the phone: nothing is sent anywhere.
class RouteGuide {
  RouteGuide(List<(double, double)> points) {
    _resample(points);
    turns = _findTurns();
  }

  /// The route every 10 m, as (x, y) metres from its first point, and how far along each is.
  final List<(double, double)> _xy = [];
  final List<double> _along = [];
  double _lat0 = 0, _mPerDegLon = 111195.0;
  static const _mPerDegLat = 111195.0;

  late final List<RouteTurn> turns;

  /// How far along the route you are (m), kept moving forward so a route that doubles back
  /// on itself is not confused with its way back.
  double? progressM;

  /// The turns already called out: (index, 0 for the early call, 1 for "now").
  final Set<(int, int)> _said = {};

  double get lengthM => _along.isEmpty ? 0 : _along.last;

  (double, double) _toXy(double lat, double lon) =>
      ((lon - _xy0lon) * _mPerDegLon, (lat - _lat0) * _mPerDegLat);
  double _xy0lon = 0;

  void _resample(List<(double, double)> pts) {
    if (pts.length < 2) return;
    _lat0 = pts.first.$1;
    _xy0lon = pts.first.$2;
    _mPerDegLon = _mPerDegLat * math.cos(_lat0 * math.pi / 180);
    final raw = [for (final p in pts) _toXy(p.$1, p.$2)];
    _xy.add(raw.first);
    _along.add(0);
    var carry = 0.0; // metres walked since the last kept point
    var total = 0.0;
    for (var i = 1; i < raw.length; i++) {
      final (ax, ay) = raw[i - 1];
      final (bx, by) = raw[i];
      final seg = math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay));
      if (seg == 0) continue;
      var pos = _stepM - carry;
      while (pos <= seg) {
        final t = pos / seg;
        _xy.add((ax + (bx - ax) * t, ay + (by - ay) * t));
        _along.add(total + pos);
        pos += _stepM;
      }
      carry = seg - (pos - _stepM);
      total += seg;
    }
    if (_along.last < total - 0.5) {
      _xy.add(raw.last);
      _along.add(total);
    }
  }

  static double _bearing((double, double) a, (double, double) b) =>
      math.atan2(b.$1 - a.$1, b.$2 - a.$2) *
      180 /
      math.pi; // 0 = north, clockwise

  List<RouteTurn> _findTurns() {
    final arm = (_armM / _stepM).round();
    if (_xy.length < 2 * arm + 1) return const [];
    final angles = List<double>.filled(_xy.length, 0);
    for (var i = arm; i < _xy.length - arm; i++) {
      final inB = _bearing(_xy[i - arm], _xy[i]);
      final outB = _bearing(_xy[i], _xy[i + arm]);
      var a = outB - inB;
      while (a > 180) {
        a -= 360;
      }
      while (a <= -180) {
        a += 360;
      }
      angles[i] = a;
    }
    // Each run of points bending the same way past the threshold is one turn, placed where it
    // bends most.
    final out = <RouteTurn>[];
    var i = arm;
    while (i < _xy.length - arm) {
      if (angles[i].abs() < _minTurnDeg) {
        i++;
        continue;
      }
      final sign = angles[i].sign;
      var best = i;
      var j = i;
      while (j < _xy.length - arm &&
          angles[j].abs() >= _minTurnDeg * 0.5 &&
          angles[j].sign == sign) {
        if (angles[j].abs() > angles[best].abs()) best = j;
        j++;
      }
      final a = angles[best];
      // Not right at the start: you are not yet moving along it.
      if (_along[best] >= 30) {
        out.add(RouteTurn(_along[best], _kind(a), a));
      }
      i = j + 1;
    }
    return out;
  }

  static TurnKind _kind(double a) {
    final m = a.abs();
    if (m >= 150) return TurnKind.uTurn;
    final right = a > 0;
    if (m < 60) return right ? TurnKind.slightRight : TurnKind.slightLeft;
    if (m < 125) return right ? TurnKind.right : TurnKind.left;
    return right ? TurnKind.sharpRight : TurnKind.sharpLeft;
  }

  /// Where you are along the route for a position, looking from where you were (from 50 m
  /// back to 500 m ahead) so the route's way back is not mistaken for its way out; the whole
  /// route when nothing near is found. Returns the distance from the route too.
  (double along, double off)? locate(double lat, double lon) {
    if (_xy.length < 2) return null;
    final p = _toXy(lat, lon);
    (double, double)? bestIn(double from, double to) {
      double? bestD, bestA;
      for (var i = 1; i < _xy.length; i++) {
        if (_along[i] < from || _along[i - 1] > to) continue;
        final (ax, ay) = _xy[i - 1];
        final (bx, by) = _xy[i];
        final dx = bx - ax, dy = by - ay;
        final len2 = dx * dx + dy * dy;
        final t = len2 == 0
            ? 0.0
            : (((p.$1 - ax) * dx + (p.$2 - ay) * dy) / len2).clamp(0.0, 1.0);
        final qx = ax + t * dx, qy = ay + t * dy;
        final d = math.sqrt(
          (p.$1 - qx) * (p.$1 - qx) + (p.$2 - qy) * (p.$2 - qy),
        );
        if (bestD == null || d < bestD) {
          bestD = d;
          bestA = _along[i - 1] + t * (_along[i] - _along[i - 1]);
        }
      }
      return bestD == null ? null : (bestA!, bestD);
    }

    final last = progressM;
    if (last != null) {
      final near = bestIn(last - 50, last + 500);
      if (near != null && near.$2 <= 50) return near;
    }
    return bestIn(-1, double.infinity);
  }

  /// The next turn ahead and how far it is, from [along].
  (RouteTurn, double)? nextTurn(double along) {
    for (final t in turns) {
      if (t.atM > along + 5) return (t, t.atM - along);
    }
    return null;
  }

  /// Moves on to a new position; returns what to say now, if anything: the early call
  /// ("Left in 200 metres") once when the turn comes within [earlyM], and "Turn left now"
  /// once within [nowM]. Nothing while off the route (more than 50 m away).
  String? update(
    double lat,
    double lon, {
    required double earlyM,
    required double nowM,
    required bool imperial,
  }) {
    final at = locate(lat, lon);
    if (at == null) return null;
    final (along, off) = at;
    if (off > 50) return null;
    final last = progressM;
    progressM = last == null ? along : math.max(last - 20, along);
    final next = nextTurn(progressM!);
    if (next == null) return null;
    final (turn, dist) = next;
    final idx = turns.indexOf(turn);
    if (dist <= nowM) {
      if (_said.add((idx, 1))) {
        _said.add((idx, 0));
        return turn.kind == TurnKind.uTurn
            ? 'Make a U-turn now.'
            : '${_verb(turn.kind)} now.';
      }
      return null;
    }
    if (dist <= earlyM && _said.add((idx, 0))) {
      return '${turnName(turn.kind)} in ${spokenDistance(dist, imperial)}.';
    }
    return null;
  }

  static String _verb(TurnKind k) => switch (k) {
    TurnKind.slightLeft => 'Bear left',
    TurnKind.slightRight => 'Bear right',
    TurnKind.sharpLeft => 'Turn sharp left',
    TurnKind.sharpRight => 'Turn sharp right',
    TurnKind.left => 'Turn left',
    TurnKind.right => 'Turn right',
    TurnKind.uTurn => 'Make a U-turn',
  };

  /// What the map chip shows: "Left in 200 m", or null with no turn within [withinM].
  String? chipText(double withinM, bool imperial) {
    final p = progressM;
    if (p == null) return null;
    final next = nextTurn(p);
    if (next == null || next.$2 > withinM) return null;
    return '${turnName(next.$1.kind)} in ${shortDistance(next.$2, imperial)}';
  }
}

/// A distance to a turn as said aloud, rounded the way people say it: "200 metres",
/// "50 metres", "600 feet", "0.3 miles".
String spokenDistance(double m, bool imperial) {
  if (imperial) {
    final ft = m * 3.28084;
    if (ft < 1000) return '${_round(ft, ft < 300 ? 50 : 100).toInt()} feet';
    return '${(m / 1609.344).toStringAsFixed(1)} miles';
  }
  if (m < 1000) return '${_round(m, m < 200 ? 10 : 50).toInt()} metres';
  return '${(m / 1000).toStringAsFixed(1)} kilometres';
}

/// The same, short, for the screen: "200 m", "600 ft", "0.3 mi".
String shortDistance(double m, bool imperial) {
  if (imperial) {
    final ft = m * 3.28084;
    if (ft < 1000) return '${_round(ft, ft < 300 ? 50 : 100).toInt()} ft';
    return '${(m / 1609.344).toStringAsFixed(1)} mi';
  }
  if (m < 1000) return '${_round(m, m < 200 ? 10 : 50).toInt()} m';
  return '${(m / 1000).toStringAsFixed(1)} km';
}

double _round(double v, int step) =>
    math.max(step.toDouble(), (v / step).round() * step.toDouble());

/// How early the first call comes, and how close "now" is, for a sport: earlier on a bike.
({double early, double now}) turnCueDistances(bool fast) =>
    fast ? (early: 300.0, now: 40.0) : (early: 150.0, now: 20.0);
