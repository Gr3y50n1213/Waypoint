import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:pmtiles/pmtiles.dart';

import 'account_service.dart';
import 'backend.dart';
import 'deps.dart' show MapRegions;
import 'diagnostics.dart';
import 'format.dart';
import 'map_store.dart';
import 'stored_tiles.dart';

/// What the server said to a request for a map square.
class MapAnswer {
  const MapAnswer(this.status, {this.retryAfterS});
  final int status;
  final int? retryAfterS;
}

/// The network failed (offline, a timeout, a connection that is not secure).
class MapNetworkError implements Exception {
  const MapNetworkError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Asks the server for [square] and, when it answers with the file, writes it to [into]. [token]
/// is sent only to an older server that wants an account for maps. [have] is when the phone got
/// the copy it has: the server answers 304 when its own is not newer.
typedef MapFetch = Future<MapAnswer> Function(
  String square,
  File into, {
  String? token,
  DateTime? have,
});

/// A day as the server writes versions: `YYYYMMDD` (UTC).
String mapDay(DateTime d) {
  final u = d.toUtc();
  return '${u.year.toString().padLeft(4, '0')}${u.month.toString().padLeft(2, '0')}${u.day.toString().padLeft(2, '0')}';
}

/// One request for a whole file (a map square or path data) to [path] on the server.
Future<MapAnswer> _fileFetch(
  HttpClient c,
  Uri url,
  File into, {
  required String? token,
  required DateTime? have,
  required int maxBytes,
  required String tooBig,
  required Duration wait,
}) async {
  final req = await c.getUrl(url);
  if (token != null) {
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
  }
  if (have != null) req.headers.set('x-map-have', mapDay(have));
  final resp = await req.close().timeout(const Duration(seconds: 60));
  if (resp.statusCode != 200) {
    await resp.drain<void>();
    return MapAnswer(
      resp.statusCode,
      retryAfterS: int.tryParse(resp.headers.value('retry-after') ?? ''),
    );
  }
  final sink = into.openWrite();
  var n = 0;
  try {
    await for (final chunk in resp.timeout(wait)) {
      n += chunk.length;
      if (n > maxBytes) throw MapNetworkError(tooBig);
      sink.add(chunk);
    }
  } finally {
    await sink.close();
  }
  return const MapAnswer(200);
}

MapAnswer _networkFailed(Object e) => throw switch (e) {
  TimeoutException() => const MapNetworkError(
    'The server did not answer in time.',
  ),
  SocketException() => const MapNetworkError('No connection to the server.'),
  HandshakeException() => const MapNetworkError(
    'The connection to the server is not secure.',
  ),
  HttpException() => const MapNetworkError(
    'The connection to the server broke.',
  ),
  _ => e,
};

/// The largest map square file the app will keep.
const maxMapBytes = 250 << 20;

/// The real request: `GET /v1/maps/{square}` on the server (docs/maps.md).
MapFetch httpMapFetch(Uri base, {HttpClient? client}) =>
    (square, into, {token, have}) async {
      final c =
          client ??
          (HttpClient()..connectionTimeout = const Duration(seconds: 20));
      try {
        return await _fileFetch(
          c,
          base.resolve('/v1/maps/$square'),
          into,
          token: token,
          have: have,
          maxBytes: maxMapBytes,
          tooBig: 'That map is too big.',
          wait: const Duration(seconds: 60),
        );
      } on Exception catch (e) {
        return _networkFailed(e);
      }
    };

/// The largest routing data file the app will keep (dense areas reach a few hundred MB).
const maxRoutingBytes = 900 << 20;

/// `GET /v1/routing/{tile}.rd5` on the server: BRouter's path data for one 5 by 5 degree square,
/// which the server fetches from the public build and keeps (docs/adr/0010). Asked for with no
/// account, so it says only roughly which part of the world someone plans routes in.
MapFetch httpRoutingFetch(Uri base, {HttpClient? client}) =>
    (tile, into, {token, have}) async {
      final c =
          client ??
          (HttpClient()..connectionTimeout = const Duration(seconds: 20));
      try {
        return await _fileFetch(
          c,
          base.resolve('/v1/routing/$tile.rd5'),
          into,
          token: token,
          have: have,
          maxBytes: maxRoutingBytes,
          tooBig: 'That path data file is too big.',
          wait: const Duration(seconds: 120),
        );
      } on Exception catch (e) {
        return _networkFailed(e);
      }
    };

/// The square (one degree by one degree) a place is in, named as the server names it: its
/// south-west corner, like `n48e002`. Null for places outside the map (the poles).
String? squareOf(double lat, double lon) {
  if (!lat.isFinite || !lon.isFinite) return null;
  final la = lat.floor(), lo = lon.floor();
  if (la < -85 || la > 84 || lo < -180 || lo > 179) return null;
  String two(int n) => n.abs().toString().padLeft(2, '0');
  return '${la < 0 ? 's' : 'n'}${two(la)}${lo < 0 ? 'w' : 'e'}${lo.abs().toString().padLeft(3, '0')}';
}

/// Downloads the map squares you need, by itself (style guide "Maps": automatic, never a chore).
/// It looks at where the phone is and where your activities started, and for each place with no
/// map it asks the server for that square; the server cuts it from the public map data and the
/// phone keeps it for offline use. Where you are stays on the phone: the server is asked for
/// squares by name, with no account (ADR 0013; an older server that wants one is asked only while
/// signed in). Only on Wi-Fi unless the person allows mobile data, a few squares at a time. Kept
/// squares and path data are checked now and then for a newer copy, which replaces the old one.
class MapDownloader extends ChangeNotifier {
  MapDownloader({
    required this.backend,
    required this.account,
    required this.maps,
    required this.settings,
    this.fetch,
    this.routingFetch,
    Listenable? triggers,
    Future<void> Function(Duration)? pause,
    Future<bool> Function(File)? validate,
    this.store,
    this.pictures,
  }) : _pause = pause ?? Future<void>.delayed,
       _validate = validate ?? _isPmTiles {
    triggers?.addListener(_poke);
  }

  /// A downloader that does nothing (no server in this build).
  MapDownloader.off({
    required this.backend,
    required this.account,
    required this.maps,
    required this.settings,
    this.store,
  }) : fetch = null,
       routingFetch = null,
       pictures = null,
       _pause = Future<void>.delayed,
       _validate = _isPmTiles;

  final Backend backend;
  final AccountService account;
  final MapRegions maps;
  final Settings settings;
  final MapFetch? fetch;

  /// Terrain and Satellite pictures and the areas they belong to (none in most tests).
  final MapStore? store;

  /// How pictures are fetched while signed in; null when there is no server.
  final PictureFetch? Function()? pictures;
  final Future<void> Function(Duration) _pause;
  final Future<bool> Function(File) _validate;

  /// Squares fetched in one go; the rest wait for the next trigger.
  static const perRun = 3;

  /// Automatic squares fetched at most; the storage limit usually removes old ones well before.
  static const keepAtMost = 200;

  /// Places whose Terrain and Satellite pictures are saved in one run.
  static const packsPerRun = 2;

  /// Pictures fetched at once (a few, so one phone saving a place does not crowd the server).
  static const picturesAtOnce = 4;

  /// Times one picture waits for the server to be ready again before it is left for later.
  static const slowDownWaits = 3;

  /// How many times to ask for a square the server is still cutting (about 15 minutes).
  static const maxAsks = 45;

  /// How often a kept square is checked for a newer copy (the server cuts each again from the
  /// newest map data after 30 days).
  static const checkEvery = Duration(days: 7);

  /// How often kept path data is checked (the public build is weekly).
  static const checkRoutingEvery = Duration(days: 30);

  /// Whether the server may be asked: it gives maps to anyone, or its manifest said it is an
  /// older server that wants an account and the phone is signed in. Not known yet: not asked.
  bool get _canAsk => account.mapsOpen || (account.mapsNeedAccount && account.session != null);

  /// Sent only to an older server whose manifest said it wants an account for maps.
  String? get _token => account.mapsNeedAccount ? account.session?.token : null;

  /// A last-known position older than this (seconds) is replaced by a fresh fix.
  static const freshAfterS = 15 * 60;

  bool _locationOff = false;
  bool _knowsPlaces = false;

  /// A plain sentence about what is happening, or null when nothing is.
  String? status;
  bool running = false;

  bool _noMapsOnServer = false;

  /// Places looked at on the map, newest first: their squares are fetched before the rest.
  final _wanted = <(double, double)>[];

  var _wantSerial = 0;

  /// Asks for the square at [lat], [lon] (a place the person looked at or located), then fetches.
  /// The place's area counts as used today.
  void want(double lat, double lon) {
    final sq = squareOf(lat, lon);
    if (sq == null) return;
    unawaited(store?.touch(lat, lon));
    _wantSerial++;
    _wanted.removeWhere((p) => squareOf(p.$1, p.$2) == sq);
    _wanted.insert(0, (lat, lon));
    if (_wanted.length > perRun) _wanted.removeLast();
    _poke();
  }

  final _failed = <String>{};

  /// Places to save pictures for first (where you record), newest first.
  final _packWanted = <(double, double)>[];
  (double, double)? _lastRecordPack;

  /// Recording at [lat], [lon]: the area around is saved even with signal, so the map works
  /// if it is lost further on. A new place about every 2 km.
  void recordingAt(double lat, double lon) {
    final last = _lastRecordPack;
    if (last != null && _km(last, (lat, lon)) < 2) {
      unawaited(store?.touch(lat, lon));
      return;
    }
    _lastRecordPack = (lat, lon);
    _packWanted.insert(0, (lat, lon));
    if (_packWanted.length > 4) _packWanted.removeLast();
    want(lat, lon);
  }

  static double _km((double, double) a, (double, double) b) {
    const r = 6371.0;
    final dLat = (b.$1 - a.$1) * math.pi / 180;
    final dLon = (b.$2 - a.$2) * math.pi / 180;
    final h =
        math.pow(math.sin(dLat / 2), 2) +
        math.cos(a.$1 * math.pi / 180) *
            math.cos(b.$1 * math.pi / 180) *
            math.pow(math.sin(dLon / 2), 2);
    return 2 * r * math.asin(math.sqrt(h.toDouble()));
  }

  /// Removes areas unused for 30 days (never home) and keeps the maps under the limit.
  Future<void> tidy() async {
    final s = store;
    if (s == null) return;
    try {
      await s.tidy(
        limitBytes: settings.mapsLimitMb * 1000 * 1000,
        onMapRemoved: maps.refresh,
      );
    } on Object catch (e) {
      AppLog.add('map storage: tidy', e);
    }
  }

  bool get available => fetch != null;

  static Future<bool> _isPmTiles(File f) async {
    try {
      await PmTilesArchive.fromFile(f);
      return true;
    } catch (e) {
      AppLog.add('downloaded map rejected', e);
      return false;
    }
  }

  void _poke() {
    unawaited(
      run().catchError((Object e) {
        AppLog.add('automatic maps', e);
      }),
    );
  }

  void _say(String? s) {
    status = s;
    notifyListeners();
  }

  /// Fetches the squares that are missing. Safe to call as often as you like.
  Future<void> run() async {
    final get = fetch;
    if (get == null || running || !settings.autoMaps) return;
    running = true;
    final wants = _wantSerial;
    try {
      await account.learnServer();
      if (!_canAsk) return;
      if (settings.mapsWifiOnly && !await backend.networkUnmetered()) {
        _say('Waiting for Wi-Fi to download maps.');
        return;
      }
      final dir = await backend.mapsDir();
      if (dir.isEmpty) return;
      await tidy();
      await maps.refresh();
      final need = _noMapsOnServer ? <String>[] : await _needed();
      final packs = await _packPlaces();
      if (need.isEmpty) {
        await _picturesFor(packs);
        await _routingFor();
        await _checkForNewer(get, dir);
        if (status != null && _isProblem(status!) && _knowsPlaces) return;
        _say(
          _knowsPlaces
              ? null
              : _locationOff
              ? 'Location is off for Waypoint, so it cannot tell which maps you need. Record an activity, or allow location.'
              : 'Waypoint does not know where you are yet. Maps arrive once it gets a location or you record an activity.',
        );
        return;
      }
      var done = 0;
      for (final sq in need.take(perRun)) {
        if (!settings.autoMaps || !_canAsk) break;
        _say(
          'Downloading maps for your area (${done + 1} of ${need.take(perRun).length}).',
        );
        if (await _download(get, sq, dir)) {
          done++;
        } else if (_noMapsOnServer) {
          break;
        }
      }
      if (done > 0) await maps.refresh();
      await _picturesFor(packs);
      await _routingFor();
      await _checkForNewer(get, dir);
      if (status != null && !_isProblem(status!)) _say(null);
    } on BackendError catch (e) {
      AppLog.add('automatic maps', e);
    } finally {
      running = false;
      notifyListeners();
      // A place asked for while this run was busy gets its own run.
      if (_wantSerial != wants) _poke();
    }
  }

  /// Path data (for drawing routes that follow paths) comes with the maps: for the squares of the
  /// places you go, a file at a time, on the same Wi-Fi rule.
  final MapFetch? routingFetch;
  bool _noRoutingOnServer = false;

  Future<void> _routingFor() async {
    final get = routingFetch;
    if (get == null || _noRoutingOnServer) return;
    final dir = await backend.routingDir();
    if (dir.isEmpty) return;
    final places = <(double, double)>[..._wanted];
    final here = await backend.lastLocation();
    if (here != null) places.insert(0, (here.lat, here.lon));
    final tiles = <String>{for (final p in places) routingTileOf(p.$1, p.$2)};
    final checks = await _checks();
    for (final tile in tiles.take(2)) {
      if (!settings.autoMaps || !_canAsk) return;
      final done = File('$dir/$tile.rd5');
      // A copy on the phone is checked for a newer one now and then.
      DateTime? have;
      if (await done.exists()) {
        final last = checks['routing:$tile'];
        if (last != null &&
            DateTime.now().difference(last) < checkRoutingEvery) {
          continue;
        }
        have = (await done.stat()).modified;
      }
      final part = File('$dir/$tile.rd5.part');
      if (have == null) {
        _say('Downloading path data for drawing routes in your area.');
      }
      try {
        final a = await get(tile, part, token: _token, have: have);
        if (a.status == 200 || a.status == 304) {
          checks['routing:$tile'] = DateTime.now();
          await _saveChecks(checks);
        }
        if (a.status == 200) {
          await part.rename(done.path);
        } else if (a.status == 404) {
          // This server does not offer path data: drawing stays with straight lines.
          _noRoutingOnServer = true;
          return;
        }
      } on MapNetworkError catch (e) {
        AppLog.add('path data', e);
        return;
      } on FileSystemException catch (e) {
        AppLog.add('path data', e);
        return;
      }
    }
  }

  static bool _isProblem(String s) =>
      s.startsWith('Could not') ||
      s.startsWith('The map storage') ||
      s.startsWith('Your server') ||
      s.startsWith('No ') ||
      s.startsWith('Location') ||
      s.startsWith('Waypoint does not');

  /// Squares worth fetching, most wanted first: where the phone is, then where your activities
  /// started, newest first. Places already on a map are skipped.
  Future<List<String>> _needed() async {
    final places = <(double, double)>[..._wanted];
    _locationOff = false;
    try {
      var here = await backend.lastLocation();
      // An old or missing fix is not good enough on a phone that has never been anywhere with
      // Waypoint: ask for a new one.
      if (here == null || here.ageS > freshAfterS) {
        here = await backend.freshLocation() ?? here;
      }
      if (here != null) places.add((here.lat, here.lon));
    } on BackendError catch (e) {
      // Location access may be off; the activities still tell where you go.
      _locationOff = true;
      AppLog.add('automatic maps: no location', e);
    }
    for (final it in (await backend.list()).take(30)) {
      final t = it.summary.track;
      if (t.isNotEmpty) places.add(t.first);
    }
    _here = places.length > _wanted.length ? places[_wanted.length] : null;
    _knowsPlaces = places.isNotEmpty;
    final autos = maps.regions.where((r) => r.name.startsWith('auto_')).length;
    final out = <String>[];
    for (final (lat, lon) in places) {
      if (maps.regions.any((r) => r.containsPoint(lat, lon))) continue;
      final sq = squareOf(lat, lon);
      if (sq == null || _failed.contains(sq) || out.contains(sq)) continue;
      if (autos + out.length >= keepAtMost) break;
      out.add(sq);
    }
    return out;
  }

  (double, double)? _here;

  /// Where Terrain and Satellite are saved, most wanted first: where you record, where the phone
  /// is (also a city you travel to), your home area, and the places most of your activities
  /// start. Also works out the home area: the square most activities start in.
  Future<List<(double, double)>> _packPlaces() async {
    final s = store;
    if (s == null) return const [];
    final starts = <(double, double)>[];
    for (final it in (await backend.list()).take(60)) {
      final t = it.summary.track;
      if (t.isNotEmpty) starts.add(t.first);
    }
    final perSquare = <String, int>{};
    for (final (lat, lon) in starts) {
      final sq = squareOf(lat, lon);
      if (sq != null) perSquare[sq] = (perSquare[sq] ?? 0) + 1;
    }
    final top = perSquare.entries.where((e) => e.value >= 2).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    if (top.isNotEmpty) await s.guessHome(top.first.key);
    // Places about 2 km across, by how many activities start there.
    final cells = <String, List<(double, double)>>{};
    for (final p in starts) {
      cells
          .putIfAbsent(
            '${(p.$1 / 0.02).round()},${(p.$2 / 0.02).round()}',
            () => [],
          )
          .add(p);
    }
    final usual = cells.values.where((c) => c.length >= 2).toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    final here = _here;
    return [
      ..._packWanted,
      ?here,
      for (final c in usual.take(3))
        (
          c.map((p) => p.$1).reduce((a, b) => a + b) / c.length,
          c.map((p) => p.$2).reduce((a, b) => a + b) / c.length,
        ),
    ];
  }

  /// The pictures saved around a place: those of the cell it is in ([MapStore.cellOf]) and a
  /// margin around that cell, wide and far out, narrower closer in (margin in km per zoom):
  /// about 700 per layer at 35 degrees from the equator and 850 to 900 at 49, since the same
  /// ground takes more pictures farther from it. Only the cell decides, so the requests do not point
  /// at the place itself, which may be where someone lives.
  static List<(int, int, int)> packTiles(double lat, double lon) {
    double margin(int z) => switch (z) {
      <= 11 => 22,
      12 => 17,
      13 => 10,
      14 => 6,
      15 => 3,
      _ => 1.5,
    };
    final (cy, cx) = MapStore.cellOf(lat, lon);
    const per = MapStore.cellsPerDegree;
    final south = cy / per, north = (cy + 1) / per;
    final west = cx / per, east = (cx + 1) / per;
    // The edge farther from the equator, where a kilometre is the most degrees of longitude.
    final far = math.max(south.abs(), north.abs());
    final out = <(int, int, int)>[];
    for (var z = 6; z <= 16; z++) {
      final r = margin(z);
      final dLat = r / 111.32;
      final dLon = r / (111.32 * math.cos(far * math.pi / 180).clamp(0.05, 1));
      final n = 1 << z;
      int tx(double lo) => ((lo + 180) / 360 * n).floor().clamp(0, n - 1);
      int ty(double la) {
        final s = math.log(
          math.tan(math.pi / 4 + la.clamp(-85.0, 85.0) * math.pi / 360),
        );
        return ((1 - s / math.pi) / 2 * n).floor().clamp(0, n - 1);
      }

      for (var x = tx(west - dLon); x <= tx(east + dLon); x++) {
        for (var y = ty(north + dLat); y <= ty(south - dLat); y++) {
          out.add((z, x, y));
        }
      }
    }
    return out;
  }

  Future<void> _picturesFor(List<(double, double)> places) async {
    final s = store;
    final get = pictures?.call();
    if (s == null || get == null) return;
    final limit = settings.mapsLimitMb * 1000 * 1000;
    var saved = 0;
    for (final (lat, lon) in places) {
      if (saved >= packsPerRun) break;
      if (!settings.autoMaps || !_canAsk) return;
      if (await s.packDone(lat, lon)) continue;
      if (await s.totalBytes() >= limit * 0.95) {
        await tidy();
        if (await s.totalBytes() >= limit * 0.95) {
          _say(
            'The map storage limit is reached. Raise it, or remove areas you no longer need.',
          );
          return;
        }
      }
      if (!await _pack(s, get, lat, lon)) return;
      await s.markPack(lat, lon);
      _packWanted.remove((lat, lon));
      saved++;
    }
  }

  Future<bool> _pack(
    MapStore s,
    PictureFetch get,
    double lat,
    double lon,
  ) async {
    final tiles = [
      for (final layer in MapStore.layers)
        for (final (z, x, y) in packTiles(lat, lon)) (layer, z, x, y),
    ];
    var next = 0, done = 0, failures = 0;
    var stop = false;
    Future<void> worker() async {
      while (!stop && next < tiles.length) {
        final (layer, z, x, y) = tiles[next++];
        if (!settings.autoMaps || !_canAsk) {
          stop = true;
          return;
        }
        if (!await s.has(layer, z, x, y)) {
          for (var waits = 0; ; waits++) {
            try {
              final b = await get(layer, z, x, y);
              if (b != null) await s.write(layer, z, x, y, b);
              failures = 0;
            } on SlowDown catch (e) {
              // The server is busy: wait as long as it asks, then ask for the same picture.
              if (waits < slowDownWaits && !stop) {
                await _pause(Duration(seconds: e.seconds));
                continue;
              }
              if (!stop) AppLog.add('automatic maps: pictures', e);
              stop = true;
              return;
            } on Object catch (e) {
              if (++failures >= 8) {
                if (!stop) AppLog.add('automatic maps: pictures', e);
                stop = true;
                return;
              }
            }
            break;
          }
        }
        done++;
        if (done % 40 == 0) {
          _say(
            'Saving Terrain and Satellite for your area (${(done * 100 / tiles.length).round()}%).',
          );
        }
      }
    }

    await Future.wait([for (var i = 0; i < picturesAtOnce; i++) worker()]);
    await s.save();
    if (failures >= 8) {
      _say('No map download right now: the server could not be reached.');
      return false;
    }
    return !stop;
  }

  /// When each kept square (and path data, `routing:` first) was last checked for a newer copy.
  Future<Map<String, DateTime>> _checks() async {
    final dir = await backend.mapsDir();
    if (dir.isEmpty) return {};
    try {
      final f = File('$dir/update_checks.json');
      if (!await f.exists()) return {};
      final m = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      return {
        for (final e in m.entries)
          if (e.value is int)
            e.key: DateTime.fromMillisecondsSinceEpoch(e.value as int),
      };
    } on Object catch (e) {
      AppLog.add('automatic maps: update checks', e);
      return {};
    }
  }

  Future<void> _saveChecks(Map<String, DateTime> checks) async {
    final dir = await backend.mapsDir();
    if (dir.isEmpty) return;
    try {
      final f = File('$dir/update_checks.json.part');
      await f.writeAsString(
        jsonEncode({
          for (final e in checks.entries) e.key: e.value.millisecondsSinceEpoch,
        }),
      );
      await f.rename('$dir/update_checks.json');
    } on FileSystemException catch (e) {
      AppLog.add('automatic maps: update checks', e);
    }
  }

  /// Asks about the kept squares not checked for a week, a few at a time: the server says it has
  /// nothing newer (304), or sends the newer copy, which replaces the old one.
  Future<void> _checkForNewer(MapFetch get, String dir) async {
    final checks = await _checks();
    final now = DateTime.now();
    var asked = 0, replaced = 0;
    for (final r in maps.regions) {
      final m = RegExp(r'^auto_([ns]\d{2}[ew]\d{3})\.pmtiles$')
          .firstMatch(r.name);
      if (m == null) continue;
      if (asked >= perRun || !settings.autoMaps || !_canAsk) break;
      final sq = m[1]!;
      final last = checks[sq];
      if (last != null && now.difference(last) < checkEvery) continue;
      final kept = File(r.path);
      final part = File('$dir/auto_$sq.pmtiles.part');
      asked++;
      try {
        final have = (await kept.stat()).modified;
        final a = await get(sq, part, token: _token, have: have);
        if (a.status == 200) {
          if (await _validate(part)) {
            await part.rename(kept.path);
            replaced++;
          } else {
            AppLog.add(
              'automatic maps',
              'a newer copy of $sq could not be read',
            );
          }
        }
        // Being prepared (202) or failed (503): asked again next time.
        if (a.status == 200 || a.status == 304) checks[sq] = now;
      } on MapNetworkError catch (e) {
        AppLog.add('automatic maps: checking for newer maps', e);
        break;
      } on FileSystemException catch (e) {
        AppLog.add('automatic maps: checking for newer maps', e);
      } finally {
        if (await part.exists()) {
          try {
            await part.delete();
          } on FileSystemException catch (e) {
            AppLog.add('automatic maps: cleanup', e);
          }
        }
      }
    }
    if (asked > 0) await _saveChecks(checks);
    if (replaced > 0) await maps.refresh();
  }

  Future<bool> _download(MapFetch get, String sq, String dir) async {
    final part = File('$dir/auto_$sq.pmtiles.part');
    final done = File('$dir/auto_$sq.pmtiles');
    try {
      for (var ask = 0; ask < maxAsks; ask++) {
        if (!settings.autoMaps || !_canAsk) return false;
        final MapAnswer a;
        try {
          a = await get(sq, part, token: _token);
        } on MapNetworkError catch (e) {
          _say('No map download right now: ${e.message}');
          return false;
        }
        switch (a.status) {
          case 200:
            if (!await _validate(part)) {
              _failed.add(sq);
              _say('Could not read the map the server sent.');
              return false;
            }
            await part.rename(done.path);
            // Just fetched: no need to ask about a newer copy for a while.
            final checks = await _checks();
            checks[sq] = DateTime.now();
            await _saveChecks(checks);
            return true;
          case 202:
            _say(
              'Your server is preparing a map for this area. This can take a few minutes.',
            );
            await _pause(
              Duration(seconds: (a.retryAfterS ?? 20).clamp(5, 120)),
            );
          case 404:
            // This server has no map source: stop asking until the app restarts, and say so.
            _noMapsOnServer = true;
            _say(
              'Your server does not offer map downloads. Ask its host to turn them on, or add a map file.',
            );
            return false;
          case 401:
            return false;
          default:
            _failed.add(sq);
            _say(
              'Your server could not make this map right now. It will try again later.',
            );
            return false;
        }
      }
      _say('Your server is still preparing a map. It will check again later.');
      return false;
    } finally {
      if (await part.exists()) {
        try {
          await part.delete();
        } on FileSystemException catch (e) {
          AppLog.add('automatic maps: cleanup', e);
        }
      }
    }
  }
}
