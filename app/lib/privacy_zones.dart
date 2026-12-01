import 'dart:math' as math;

export 'privacy_store.dart';

/// Privacy zones (stage 3): places you never want a shared route to show, such as home. Each is
/// a circle you place with a pin. The circle's centre is moved a random distance from your pin
/// when you save it (at most a quarter of its size), so the middle of a gap in a route never
/// points at the door. The start and end of every shared route are hidden by a place: a zone, or
/// an area made for you the first time a route started or ended there, the same circle for every
/// route from it (ADR 0032; kept and worked out in the Rust core, core/src/places).
class PrivacyZone {
  const PrivacyZone({
    required this.id,
    required this.lat,
    required this.lon,
    required this.radiusM,
    this.name = '',
  });

  final String id;

  /// The saved (already moved) centre. Your pin is never stored.
  final double lat, lon;
  final double radiusM;
  final String name;

  Map<String, Object?> toJson() => {
    'id': id,
    'lat': lat,
    'lon': lon,
    'r': radiusM,
    'name': name,
  };

  static PrivacyZone? fromJson(Object? j) {
    if (j is! Map) return null;
    final lat = (j['lat'] as num?)?.toDouble(),
        lon = (j['lon'] as num?)?.toDouble();
    final r = (j['r'] as num?)?.toDouble();
    if (lat == null || lon == null || r == null || r <= 0) return null;
    return PrivacyZone(
      id: j['id'] as String? ?? '',
      lat: lat,
      lon: lon,
      radiusM: r,
      name: j['name'] as String? ?? '',
    );
  }
}

/// Smallest and largest zone, and the steps the slider moves in.
const zoneMinM = 200.0, zoneMaxM = 1600.0, zoneStepM = 100.0;

/// How far the start and end are hidden by default, and the choices.
const defaultEndsM = 200.0;
const endsChoicesM = [0.0, 100.0, 200.0, 400.0, 800.0];

/// A zone's centre moves at most this share of its radius from your pin.
const zoneOffsetShare = 0.25;

const _earthM = 6371008.8;

double metresBetween(double lat1, double lon1, double lat2, double lon2) {
  final p1 = lat1 * math.pi / 180, p2 = lat2 * math.pi / 180;
  final dp = p2 - p1, dl = (lon2 - lon1) * math.pi / 180;
  final a =
      math.sin(dp / 2) * math.sin(dp / 2) +
      math.cos(p1) * math.cos(p2) * math.sin(dl / 2) * math.sin(dl / 2);
  return 2 * _earthM * math.asin(math.min(1, math.sqrt(a)));
}

/// The point [distM] from ([lat], [lon]) towards [bearing] (radians).
(double, double) moveBy(double lat, double lon, double distM, double bearing) {
  final d = distM / _earthM, p1 = lat * math.pi / 180, l1 = lon * math.pi / 180;
  final p2 = math.asin(
    math.sin(p1) * math.cos(d) + math.cos(p1) * math.sin(d) * math.cos(bearing),
  );
  final l2 =
      l1 +
      math.atan2(
        math.sin(bearing) * math.sin(d) * math.cos(p1),
        math.cos(d) - math.sin(p1) * math.sin(p2),
      );
  return (p2 * 180 / math.pi, l2 * 180 / math.pi);
}

/// A circle to keep a route out of.
class Circle {
  const Circle(this.lat, this.lon, this.radiusM);
  final double lat, lon, radiusM;

  bool contains(double lat, double lon) =>
      metresBetween(this.lat, this.lon, lat, lon) <= radiusM;

  /// Whether the straight line between two points passes through the circle. Worked on a flat
  /// map around the circle, which is exact enough at these sizes.
  bool crossedBy((double, double) a, (double, double) b) {
    final k = math.cos(lat * math.pi / 180);
    double x(double lon2) => (lon2 - lon) * math.pi / 180 * _earthM * k;
    double y(double lat2) => (lat2 - lat) * math.pi / 180 * _earthM;
    final ax = x(a.$2), ay = y(a.$1), bx = x(b.$2), by = y(b.$1);
    final dx = bx - ax, dy = by - ay;
    final len2 = dx * dx + dy * dy;
    final t = len2 == 0 ? 0.0 : ((-ax * dx - ay * dy) / len2).clamp(0.0, 1.0);
    final px = ax + t * dx, py = ay + t * dy;
    return px * px + py * py <= radiusM * radiusM;
  }
}

/// An area made for you where a route started or ended outside every zone (ADR 0032). Its
/// centre is moved from where the route was, and [radiusM] is its circle at today's hide distance.
class PlaceArea {
  const PlaceArea({
    required this.id,
    required this.lat,
    required this.lon,
    required this.radiusM,
    required this.madeMs,
  });
  final String id;
  final double lat, lon, radiusM;
  final int madeMs;

  static PlaceArea? fromJson(Object? j) {
    if (j is! Map) return null;
    final lat = (j['lat'] as num?)?.toDouble(),
        lon = (j['lon'] as num?)?.toDouble();
    final r = (j['r'] as num?)?.toDouble();
    final id = j['id'], made = j['made_ms'];
    if (lat == null ||
        lon == null ||
        r == null ||
        id is! String ||
        made is! int) {
      return null;
    }
    return PlaceArea(id: id, lat: lat, lon: lon, radiusM: r, madeMs: made);
  }
}

/// The circles one item is kept out of (every zone at its own size, and the places hiding its
/// start and end), with the ids of those places.
class PlaceCircles {
  const PlaceCircles(this.circles, this.places, [this.stamp = 'v4|']);
  final List<Circle> circles;
  final List<String> places;

  /// What a map picture drawn with these was drawn with, as the core gives it: a fingerprint of
  /// the exact circles, the places and the route's ends (review of a380b70, 1). A picture whose
  /// stamp no longer matches is not sent (second review of ADR 0031, #3): it may show what the
  /// places now hide.
  final String stamp;
}

/// What names an item for its places: plain ASCII without '|', at most 128 bytes, as the bridge
/// takes it (review L10: a non-ASCII id cut by characters could pass 128 bytes and be refused).
String placeItem(String raw) {
  final clean = raw
      .replaceAll('|', '/')
      .replaceAll(RegExp(r'[^\x20-\x7e]'), '_');
  return clean.length > 128 ? clean.substring(0, 128) : clean;
}

/// The route as it may be shared: the parts outside every zone and away from the start and end,
/// as separate pieces wherever something was hidden, each at most [maxPoints] points in all.
/// No point lies inside a circle and no straight line between two kept points crosses one.
/// [circles] come from the Rust core for this item ([PrivacyStore.circlesFor]); without them
/// nothing is shown (fail closed).
List<List<(double, double)>> privateRoute(
  List<(double, double)> track, {
  required PlaceCircles? circles,
  int maxPoints = 400,
}) {
  if (track.length < 2 || circles == null) return const [];
  final kept = circles.circles;
  bool hidden((double, double) p) => kept.any((c) => c.contains(p.$1, p.$2));

  // Pieces of consecutive points outside every circle.
  var pieces = <List<(double, double)>>[];
  var cur = <(double, double)>[];
  for (final p in track) {
    if (hidden(p)) {
      if (cur.isNotEmpty) pieces.add(cur);
      cur = [];
    } else {
      cur.add(p);
    }
  }
  if (cur.isNotEmpty) pieces.add(cur);

  // Fewer points for the Feed, keeping each piece's ends.
  final total = pieces.fold<int>(0, (a, p) => a + p.length);
  if (total > maxPoints) {
    final step = (total / maxPoints).ceil();
    pieces = [
      for (final p in pieces)
        [
          for (var i = 0; i < p.length; i++)
            if (i % step == 0 || i == p.length - 1) p[i],
        ],
    ];
  }

  // Break any straight line that would cross a circle (points far apart around a zone).
  final out = <List<(double, double)>>[];
  for (final p in pieces) {
    var run = <(double, double)>[p.first];
    for (var i = 1; i < p.length; i++) {
      if (kept.any((c) => c.crossedBy(p[i - 1], p[i]))) {
        out.add(run);
        run = [p[i]];
      } else {
        run.add(p[i]);
      }
    }
    out.add(run);
  }
  return [
    for (final p in out)
      if (p.length >= 2) p,
  ];
}
