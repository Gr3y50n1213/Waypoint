import 'dart:convert';
import 'dart:math' as math;

import 'privacy_zones.dart';

/// Public routes (ADR 0008): a route its owner chose to share with everyone signed in. These are
/// the models and the rules for what may leave the phone; the server calls are in the club
/// service beside the segments.

/// How much of each end is always left out of a public route, whatever the privacy setting.
const publicEndsM = 300.0;

/// The shortest public route: what is left after trimming must be at least this long.
const publicMinM = 1000.0;

/// The shortest segment worth making public, after its ends and your zones are cut.
const segmentMinM = 200.0;

/// The most points a public route has (the server accepts 5,000).
const publicMaxPoints = 1500;

/// One public route in a list, without its line.
class PublicRouteListing {
  const PublicRouteListing({
    required this.id,
    required this.owner,
    required this.name,
    required this.sport,
    required this.distanceM,
    this.bbox,
  });
  final String id;

  /// The username of whoever shared it. Shown, as the server does.
  final String owner;
  final String name;
  final String sport;
  final double distanceM;

  /// The area the shared line covers (min lat, min lon, max lat, max lon), when the server says.
  final (double, double, double, double)? bbox;

  /// The middle of [bbox].
  (double, double)? get middle {
    final b = bbox;
    return b == null ? null : ((b.$1 + b.$3) / 2, (b.$2 + b.$4) / 2);
  }

  static (double, double, double, double)? _box(Object? v) {
    if (v is! List || v.length != 4 || v.any((x) => x is! num)) return null;
    final n = [for (final x in v) (x as num).toDouble()];
    return (n[0], n[1], n[2], n[3]);
  }

  static PublicRouteListing fromJson(Map<String, dynamic> j) =>
      PublicRouteListing(
        id: j['id'] as String,
        owner: j['owner'] as String? ?? '',
        name: j['name'] as String? ?? 'Route',
        sport: j['sport'] as String? ?? 'run',
        distanceM: (j['distance_m'] as num?)?.toDouble() ?? 0,
        bbox: _box(j['bbox']),
      );
}

/// A public route with its line.
class PublicRoute {
  const PublicRoute(this.listing, this.points);
  final PublicRouteListing listing;
  final List<(double, double)> points;
}

/// The body that is uploaded: JSON the phone can read back. Only the line; no times, no heart
/// rate, nothing about the activity it came from.
String encodePublicBody(List<(double, double)> points) => base64.encode(
  utf8.encode(
    jsonEncode({
      'v': 1,
      'points': [
        for (final p in points) [_round(p.$1), _round(p.$2)],
      ],
    }),
  ),
);

double _round(double v) => (v * 1e5).round() / 1e5;

/// The line in a public route's body, or null when it is not something this phone can read
/// (another version, or damaged).
List<(double, double)>? decodePublicBody(String? body) {
  if (body == null || body.isEmpty) return null;
  try {
    final j = jsonDecode(utf8.decode(base64.decode(body)));
    if (j is! Map || j['v'] != 1 || j['points'] is! List) return null;
    final out = <(double, double)>[];
    for (final p in j['points'] as List) {
      if (p is List && p.length >= 2 && p[0] is num && p[1] is num) {
        final lat = (p[0] as num).toDouble(), lon = (p[1] as num).toDouble();
        // Only real places on the map: a broken or hostile route is not drawn off the world.
        if (!lat.isFinite ||
            !lon.isFinite ||
            lat.abs() > 90 ||
            lon.abs() > 180) {
          return null;
        }
        out.add((lat, lon));
        if (out.length > 20000) return null;
      }
    }
    return out.length >= 2 ? out : null;
  } on FormatException {
    return null;
  }
}

/// Why a route cannot be shared, or the line that may be.
class PublicTrim {
  const PublicTrim.ok(this.points, {this.leftOut = false}) : problem = null;
  const PublicTrim.refused(this.problem) : points = const [], leftOut = false;

  /// The line to upload.
  final List<(double, double)> points;

  /// Part of the route was left out because it passes through a privacy zone.
  final bool leftOut;

  /// Plain words for why nothing can be shared.
  final String? problem;
  bool get ok => problem == null;
}

/// What may leave the phone of [track]: kept out of [circles] (every privacy zone, and the
/// places hiding the ends at least [publicEndsM] wide: PrivacyStore.circlesFor with use
/// 'public'), and the longest remaining stretch kept. Refused when under [minM] is left
/// ([publicMinM] for a route; a segment may be shorter), or when the circles are not known.
PublicTrim trimForPublic(
  List<(double, double)> track, {
  required PlaceCircles? circles,
  double minM = publicMinM,
}) {
  final pieces = privateRoute(
    track,
    circles: circles,
    maxPoints: publicMaxPoints,
  );
  List<(double, double)>? best;
  var bestLen = 0.0;
  for (final p in pieces) {
    final l = lineLengthM(p);
    if (l > bestLen) {
      best = p;
      bestLen = l;
    }
  }
  if (best == null || bestLen < minM) {
    return minM == publicMinM
        ? const PublicTrim.refused(
            'After the start, the end and your privacy zones are left out, less than 1 km of this route remains, so it is too short to share.',
          )
        : PublicTrim.refused(
            'After the start, the end and your privacy zones are left out, less than ${minM.round()} m of this line remains, so it is too short to make public.',
          );
  }
  return PublicTrim.ok(best, leftOut: pieces.length > 1);
}

/// Length of a line in metres.
double lineLengthM(List<(double, double)> pts) {
  var m = 0.0;
  for (var i = 1; i < pts.length; i++) {
    m += _haversine(pts[i - 1], pts[i]);
  }
  return m;
}

double _haversine((double, double) a, (double, double) b) {
  const r = 6371000.0;
  double rad(double d) => d * math.pi / 180;
  final dLat = rad(b.$1 - a.$1), dLon = rad(b.$2 - a.$2);
  final h =
      math.pow(math.sin(dLat / 2), 2) +
      math.cos(rad(a.$1)) *
          math.cos(rad(b.$1)) *
          math.pow(math.sin(dLon / 2), 2);
  return 2 * r * math.asin(math.min(1, math.sqrt(h)));
}
