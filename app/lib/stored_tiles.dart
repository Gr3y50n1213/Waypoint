import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_map/flutter_map.dart';

import 'map_store.dart';
import 'world_tiles.dart';

/// Fetches one Terrain or Satellite picture from the account's server: the bytes, null when
/// there is no picture there, or an exception when the network fails.
typedef PictureFetch = Future<Uint8List?> Function(
  String layer,
  int z,
  int x,
  int y,
);

/// The server asked the phone to slow down (429): wait [seconds] before asking again.
class SlowDown implements Exception {
  const SlowDown(this.seconds);
  final int seconds;
  @override
  String toString() => 'the server asked to wait $seconds s';
}

/// The real request: `GET /v1/tiles/{layer}/{z}/{x}/{y}`. After a failure (no signal) it does
/// not try again for a little while, so an offline map answers at once from the phone. When the
/// server says to slow down, it waits as long as the server asks.
PictureFetch httpPictureFetch(OnlineMaps online, {HttpClient? client}) {
  final c =
      client ?? (HttpClient()..connectionTimeout = const Duration(seconds: 10));
  var quietUntil = DateTime.fromMillisecondsSinceEpoch(0);
  var slowUntil = DateTime.fromMillisecondsSinceEpoch(0);
  return (layer, z, x, y) async {
    final now = DateTime.now();
    if (now.isBefore(slowUntil)) {
      throw SlowDown(slowUntil.difference(now).inSeconds + 1);
    }
    if (now.isBefore(quietUntil)) {
      throw const SocketException('offline a moment ago');
    }
    try {
      final req = await c.getUrl(
        online.base.resolve('/v1/tiles/$layer/$z/$x/$y'),
      );
      online.headers.forEach(req.headers.set);
      final resp = await req.close().timeout(const Duration(seconds: 30));
      if (resp.statusCode == 404) {
        await resp.drain<void>();
        return null;
      }
      if (resp.statusCode == 429) {
        await resp.drain<void>();
        final s = (int.tryParse(resp.headers.value('retry-after') ?? '') ?? 30)
            .clamp(1, 120);
        slowUntil = DateTime.now().add(Duration(seconds: s));
        throw SlowDown(s);
      }
      if (resp.statusCode != 200) {
        await resp.drain<void>();
        throw HttpException('server answered ${resp.statusCode}');
      }
      final b = BytesBuilder(copy: false);
      await for (final chunk in resp) {
        b.add(chunk);
        if (b.length > 4 << 20) throw const HttpException('too big');
      }
      return b.takeBytes();
    } on SocketException {
      quietUntil = DateTime.now().add(const Duration(seconds: 20));
      rethrow;
    } on TimeoutException {
      quietUntil = DateTime.now().add(const Duration(seconds: 20));
      rethrow;
    }
  };
}

/// Terrain or Satellite pictures for the map: from this phone when it has them (no signal
/// needed), otherwise from the server, and kept for next time. With neither, the nearest
/// farther-out picture on the phone is enlarged, so the map never shows a hole.
class StoredTileProvider extends TileProvider {
  StoredTileProvider({required this.layer, this.store, this.fetch});

  final String layer;
  final MapStore? store;
  final PictureFetch? fetch;

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) {
    final n = 1 << coordinates.z;
    // Across the date line the map repeats.
    final x = ((coordinates.x % n) + n) % n;
    return StoredTileImage(
      layer: layer,
      z: coordinates.z,
      x: x,
      y: coordinates.y,
      store: store,
      fetch: fetch,
    );
  }
}

/// How many zooms out a missing picture may be borrowed from.
const borrowLevels = 6;

@immutable
class StoredTileImage extends ImageProvider<StoredTileImage> {
  const StoredTileImage({
    required this.layer,
    required this.z,
    required this.x,
    required this.y,
    this.store,
    this.fetch,
  });

  final String layer;
  final int z, x, y;
  final MapStore? store;
  final PictureFetch? fetch;

  @override
  Future<StoredTileImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    StoredTileImage key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(_load(decode));

  /// The picture's bytes, and how many zooms out they come from (0 = this very tile).
  Future<(Uint8List, int)?> bytes() async {
    if (y < 0 || y >= (1 << z)) return null;
    final kept = await store?.read(layer, z, x, y);
    if (kept != null) return (kept, 0);
    final get = fetch;
    if (get != null) {
      try {
        final got = await get(layer, z, x, y);
        if (got == null) return null;
        await store?.write(layer, z, x, y, got);
        return (got, 0);
      } on Object {
        // No signal (or the server is away): borrow from farther out below.
      }
    }
    final s = store;
    if (s == null) return null;
    for (var up = 1; up <= borrowLevels && up <= z; up++) {
      final b = await s.read(layer, z - up, x >> up, y >> up);
      if (b != null) return (b, up);
    }
    return null;
  }

  Future<ImageInfo> _load(ImageDecoderCallback decode) async {
    final got = await bytes();
    if (got == null) throw StateError('no picture here');
    final (data, up) = got;
    final codec = await decode(await ui.ImmutableBuffer.fromUint8List(data));
    final frame = await codec.getNextFrame();
    codec.dispose();
    if (up == 0) return ImageInfo(image: frame.image);
    // The part of the farther-out picture this tile covers, enlarged.
    final src = frame.image;
    final parts = 1 << up;
    final w = src.width / parts, h = src.height / parts;
    final rect = ui.Rect.fromLTWH((x % parts) * w, (y % parts) * h, w, h);
    final rec = ui.PictureRecorder();
    ui.Canvas(rec).drawImageRect(
      src,
      rect,
      ui.Rect.fromLTWH(0, 0, src.width.toDouble(), src.height.toDouble()),
      ui.Paint()..filterQuality = ui.FilterQuality.medium,
    );
    final picture = rec.endRecording();
    final out = await picture.toImage(src.width, src.height);
    picture.dispose();
    src.dispose();
    return ImageInfo(image: out);
  }

  @override
  bool operator ==(Object other) =>
      other is StoredTileImage &&
      other.layer == layer &&
      other.z == z &&
      other.x == x &&
      other.y == y &&
      identical(other.store, store) &&
      identical(other.fetch, fetch);

  @override
  int get hashCode => Object.hash(layer, z, x, y, store, fetch);
}
