import 'dart:io';

import 'package:pmtiles/pmtiles.dart';

import 'diagnostics.dart';

/// An offline map region: one PMTiles file on the phone. Everything is read from the file's
/// own header, so any valid regional extract can simply be dropped in.
class MapRegion {
  const MapRegion({
    required this.name,
    required this.path,
    required this.minLat,
    required this.minLon,
    required this.maxLat,
    required this.maxLon,
    required this.minZoom,
    required this.maxZoom,
    required this.bytes,
  });

  final String name;
  final String path;
  final double minLat, minLon, maxLat, maxLon;
  final int minZoom, maxZoom;
  final int bytes;

  double get centerLat => (minLat + maxLat) / 2;
  double get centerLon => (minLon + maxLon) / 2;

  bool containsPoint(double lat, double lon) =>
      lat >= minLat && lat <= maxLat && lon >= minLon && lon <= maxLon;

  /// Fraction (0 to 1) of the route's points that lie inside this region.
  double coverage(List<(double, double)> points) => points.isEmpty
      ? 0
      : points.where((p) => containsPoint(p.$1, p.$2)).length / points.length;

  /// True when every point of the route lies inside the region, so the whole route can be drawn
  /// on this map.
  bool coversAll(List<(double, double)> points) =>
      points.isNotEmpty && points.every((p) => containsPoint(p.$1, p.$2));

  String get label {
    // A map the app fetched by itself: auto_n48e002.pmtiles is the square at 48 N, 2 E.
    final auto = RegExp(r'^auto_([ns])(\d{2})([ew])(\d{3})\.pmtiles$')
        .firstMatch(name);
    if (auto != null) {
      return 'Map square ${int.parse(auto[2]!)} ${auto[1]!.toUpperCase()}, '
          '${int.parse(auto[4]!)} ${auto[3]!.toUpperCase()}';
    }
    final n = name.endsWith('.pmtiles')
        ? name.substring(0, name.length - 8)
        : name;
    return n.replaceAll('_', ' ');
  }
}

/// A map is only worth showing when it covers at least this much of the route.
const minUsefulCoverage = 0.5;

/// Picks the region that covers the largest share of the route, if that share is useful.
/// A route that crosses the edge of a map still gets the map for the part inside it.
MapRegion? regionFor(List<MapRegion> regions, List<(double, double)> track) {
  MapRegion? best;
  var bestCoverage = 0.0;
  for (final r in regions) {
    final c = r.coverage(track);
    if (c > bestCoverage) {
      best = r;
      bestCoverage = c;
    }
  }
  return bestCoverage >= minUsefulCoverage ? best : null;
}

/// Reads every `*.pmtiles` file in [dir]. Unreadable or corrupt files are skipped, never fatal.
Future<List<MapRegion>> scanRegions(String dir) async {
  final d = Directory(dir);
  if (!await d.exists()) return const [];
  final out = <MapRegion>[];
  await for (final e in d.list()) {
    if (e is! File || !e.path.toLowerCase().endsWith('.pmtiles')) continue;
    try {
      final a = await PmTilesArchive.fromFile(e);
      out.add(
        MapRegion(
          name: e.uri.pathSegments.last,
          path: e.path,
          minLat: a.minPosition.latitude,
          minLon: a.minPosition.longitude,
          maxLat: a.maxPosition.latitude,
          maxLon: a.maxPosition.longitude,
          minZoom: a.minZoom,
          maxZoom: a.maxZoom,
          bytes: await e.length(),
        ),
      );
    } catch (e) {
      // Not a usable PMTiles file: it is left out of the list, and the reason is logged.
      AppLog.add('map file skipped', e);
    }
  }
  out.sort((a, b) => a.name.compareTo(b.name));
  return out;
}
