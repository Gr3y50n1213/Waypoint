import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_map_tiles/vector_map_tiles.dart';

import 'map_regions.dart';

/// The server, for maps that come from it while online (docs/maps.md). A current server is asked
/// with no account ([token] null), so map requests say nothing about who looks where; [token] is
/// only for an older server that wants an account for maps.
class OnlineMaps {
  const OnlineMaps(this.base, {this.token});
  final Uri base;
  final String? token;

  /// Address of a tile of [layer] (standard, topo or satellite), in flutter_map's template form.
  String template(String layer) =>
      '${base.resolve('/v1/tiles/$layer')}/{z}/{x}/{y}';

  Map<String, String> get headers =>
      token == null ? const {} : {'Authorization': 'Bearer $token'};
}

/// Fetches one standard-map tile from the server: the bytes, null when there is no map there,
/// or a [ProviderException] when the network fails.
typedef WorldFetch = Future<Uint8List?> Function(int z, int x, int y);

WorldFetch httpWorldFetch(OnlineMaps online, {HttpClient? client}) {
  final c =
      client ?? (HttpClient()..connectionTimeout = const Duration(seconds: 15));
  return (z, x, y) async {
    try {
      final req = await c.getUrl(
        online.base.resolve('/v1/tiles/standard/$z/$x/$y'),
      );
      online.headers.forEach(req.headers.set);
      final resp = await req.close().timeout(const Duration(seconds: 30));
      if (resp.statusCode == 404) {
        await resp.drain<void>();
        return null;
      }
      if (resp.statusCode != 200) {
        await resp.drain<void>();
        throw ProviderException(
          message: 'server answered ${resp.statusCode}',
          statusCode: resp.statusCode,
          retryable: Retryable.retry,
        );
      }
      final b = BytesBuilder(copy: false);
      await for (final chunk in resp) {
        b.add(chunk);
      }
      return b.takeBytes();
    } on SocketException catch (e) {
      throw ProviderException(message: e.message, retryable: Retryable.retry);
    } on TimeoutException {
      throw ProviderException(message: 'timed out', retryable: Retryable.retry);
    } on HttpException catch (e) {
      throw ProviderException(message: e.message, retryable: Retryable.retry);
    }
  };
}

/// The latitude and longitude box a tile covers.
({double south, double west, double north, double east}) tileBounds(
  int z,
  int x,
  int y,
) {
  final n = math.pow(2, z).toDouble();
  double lat(int row) =>
      math.atan(_sinh(math.pi * (1 - 2 * row / n))) * 180 / math.pi;
  return (
    north: lat(y),
    south: lat(y + 1),
    west: x / n * 360 - 180,
    east: (x + 1) / n * 360 - 180,
  );
}

double _sinh(double v) => (math.exp(v) - math.exp(-v)) / 2;

/// One map with no edges (the visionary's rule: online, the whole world; offline, the places you
/// go). A tile comes from a map file on this phone when one covers it, which works with no
/// signal, and otherwise from the account's server.
class WorldTileProvider extends VectorTileProvider {
  WorldTileProvider({required this.local, this.fetch});

  /// Map files on this phone and the area each covers.
  final List<(MapRegion, VectorTileProvider)> local;

  /// The server, or null when offline-only (not signed in, or no server in this build).
  final WorldFetch? fetch;

  /// The public world map stops at zoom 15; closer zooms reuse those tiles.
  static const worldMaxZoom = 15;

  @override
  int get maximumZoom => fetch != null
      ? worldMaxZoom
      : local.fold(0, (m, l) => math.max(m, l.$2.maximumZoom));

  @override
  int get minimumZoom => 0;

  @override
  TileOffset get tileOffset => TileOffset.DEFAULT;

  @override
  Future<Uint8List> provide(TileIdentity tile) async {
    final b = tileBounds(tile.z, tile.x, tile.y);
    for (final (r, p) in local) {
      final covers =
          b.south < r.maxLat &&
          b.north > r.minLat &&
          b.west < r.maxLon &&
          b.east > r.minLon;
      if (!covers || tile.z > p.maximumZoom) continue;
      try {
        return await p.provide(tile);
      } on ProviderException {
        // That file has no tile here (its edge); try the next one, then the server.
      }
    }
    final get = fetch;
    if (get != null) {
      final data = await get(tile.z, tile.x, tile.y);
      if (data != null) return data;
    }
    throw ProviderException(
      message: 'no map here',
      statusCode: 404,
      retryable: Retryable.none,
    );
  }
}

/// A whole-world area to start the map in when no map file is on this phone yet.
const worldRegion = MapRegion(
  name: '',
  path: '',
  minLat: -60,
  minLon: -170,
  maxLat: 75,
  maxLon: 170,
  minZoom: 0,
  maxZoom: 15,
  bytes: 0,
);
