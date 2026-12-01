import 'models.dart';

/// Length bands (kilometres or miles, depending on the user's units).
enum LengthBand { any, short, medium, long, epic }

enum ClimbBand { any, flat, rolling, hilly }

const _kmPerMile = 1.609344;

/// Upper limits of the first three length bands, in kilometres.
List<double> lengthLimitsKm(bool imperial) =>
    imperial ? [3 * _kmPerMile, 6 * _kmPerMile, 12 * _kmPerMile] : [5, 10, 20];

String lengthBandLabel(LengthBand b, bool imperial) {
  final u = imperial ? 'mi' : 'km';
  final l = imperial ? [3, 6, 12] : [5, 10, 20];
  return switch (b) {
    LengthBand.any => 'Any length',
    LengthBand.short => 'Under ${l[0]} $u',
    LengthBand.medium => '${l[0]} to ${l[1]} $u',
    LengthBand.long => '${l[1]} to ${l[2]} $u',
    LengthBand.epic => 'Over ${l[2]} $u',
  };
}

String climbBandLabel(ClimbBand b, bool imperial) => switch (b) {
  ClimbBand.any => 'Any elevation',
  ClimbBand.flat =>
    imperial ? 'Flat (under 165 ft climb)' : 'Flat (under 50 m climb)',
  ClimbBand.rolling =>
    imperial ? 'Rolling (165 to 655 ft)' : 'Rolling (50 to 200 m)',
  ClimbBand.hilly => imperial ? 'Hilly (over 655 ft)' : 'Hilly (over 200 m)',
};

String difficultyLabel(Difficulty d) => switch (d) {
  Difficulty.easy => 'Easy',
  Difficulty.moderate => 'Moderate',
  Difficulty.hard => 'Hard',
};

LengthBand lengthBandOf(double distanceM, bool imperial) {
  final km = distanceM / 1000;
  final l = lengthLimitsKm(imperial);
  if (km < l[0]) return LengthBand.short;
  if (km < l[1]) return LengthBand.medium;
  if (km < l[2]) return LengthBand.long;
  return LengthBand.epic;
}

/// Climb bands use ascent in metres: under 50 flat, 50 up to 200 rolling, 200 and over hilly.
/// Routes with no elevation data are never in a band (they only appear under "Any elevation").
ClimbBand? climbBandOf(double? ascentM) {
  if (ascentM == null) return null;
  if (ascentM < 50) return ClimbBand.flat;
  if (ascentM < 200) return ClimbBand.rolling;
  return ClimbBand.hilly;
}

/// A rectangle on the map (south-west and north-east corners).
class Area {
  const Area(this.minLat, this.minLon, this.maxLat, this.maxLon);
  final double minLat, minLon, maxLat, maxLon;
}

/// The routes to offer, in the order given. Every filter is optional.
List<RouteItem> filterRoutes(
  List<RouteItem> items, {
  required String sportKey,
  String query = '',
  LengthBand length = LengthBand.any,
  ClimbBand climb = ClimbBand.any,
  Difficulty? difficulty,
  Area? area,
  bool imperial = false,
}) {
  final q = query.trim().toLowerCase();
  return [
    for (final it in items)
      if (it.summary.sport == sportKey &&
          (q.isEmpty || it.summary.name.toLowerCase().contains(q)) &&
          (length == LengthBand.any ||
              lengthBandOf(it.summary.distanceM, imperial) == length) &&
          (climb == ClimbBand.any ||
              climbBandOf(it.summary.ascentM) == climb) &&
          (difficulty == null || it.summary.difficulty == difficulty) &&
          (area == null ||
              it.summary.intersects(
                area.minLat,
                area.minLon,
                area.maxLat,
                area.maxLon,
              )))
        it,
  ];
}

/// "About 37 min" or "About 1 h 10 min".
String estimateText(double seconds) {
  final m = (seconds / 60).round();
  if (m < 1) return 'Under a minute';
  if (m < 60) return 'About $m min';
  final h = m ~/ 60, r = m % 60;
  return r == 0 ? 'About $h h' : 'About $h h $r min';
}
