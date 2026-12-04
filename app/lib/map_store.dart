import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'diagnostics.dart';
import 'map_downloader.dart' show squareOf;

/// The Terrain and Satellite pictures kept on this phone, and the places ("areas") all offline
/// maps belong to (docs/maps.md, "Offline storage").
///
/// An area is one map square (one degree by one degree, named like `n48e002`). It holds the
/// automatic standard map of that square (`auto_n48e002.pmtiles`) and every Terrain and
/// Satellite picture whose middle lies in it. Each area remembers when it was last used: looked
/// at on the map, recorded in, or downloaded for. An area unused for [keepDays] days is removed,
/// except your home area; and when the maps take more than the limit you set, the areas used
/// longest ago go first. Map files you added yourself are never removed by the app.
class MapStore extends ChangeNotifier {
  MapStore({required Future<String> Function() dir, int Function()? nowMs})
    : _dirOf = dir,
      _now = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final Future<String> Function() _dirOf;
  final int Function() _now;

  /// Days an area is kept after it was last used.
  static const keepDays = 30;

  /// Pictures closer out than this are shared by the whole world (a few small tiles).
  static const worldBelowZoom = 8;

  /// The name of the shared far-out pictures.
  static const world = 'world';

  /// The picture layers kept offline.
  static const layers = ['topo', 'satellite'];

  static const _dayMs = 24 * 3600 * 1000;

  String? _dir;
  Future<String?>? _opening;
  final Map<String, int> _used = {};
  final Map<String, int> _bytes = {};
  final Map<String, int> _packs = {};
  String? _homeChosen;
  String? _homeGuess;
  bool _dirty = false;
  bool _saving = false;
  int _savedAt = 0;

  /// The area that is always kept: the one you chose, or else the one most of your activities
  /// start in.
  String? get home => _homeChosen ?? _homeGuess;
  bool get homeChosen => _homeChosen != null;

  /// The area a picture tile belongs to: the square its middle lies in.
  static String areaOfTile(int z, int x, int y) {
    if (z < worldBelowZoom) return world;
    final n = math.pow(2, z).toDouble();
    final lon = (x + 0.5) / n * 360 - 180;
    final lat =
        math.atan(_sinh(math.pi * (1 - 2 * (y + 0.5) / n))) * 180 / math.pi;
    return squareOf(lat, lon) ?? world;
  }

  static double _sinh(double v) => (math.exp(v) - math.exp(-v)) / 2;

  Future<String?> _open() => _opening ??= () async {
    try {
      final d = await _dirOf();
      if (d.isEmpty) return null;
      _dir = d;
      final f = File('$d/areas.json');
      if (await f.exists()) {
        final j = jsonDecode(await f.readAsString());
        if (j is Map) {
          _read(j['used'], _used);
          _read(j['bytes'], _bytes);
          _read(j['packs'], _packs);
          final h = j['home'];
          if (h is String && h.isNotEmpty) _homeChosen = h;
          final g = j['homeGuess'];
          if (g is String && g.isNotEmpty) _homeGuess = g;
        }
      }
      // Squares downloaded before areas were kept count as used today, so nothing is removed
      // the moment this version starts.
      final now = _now();
      for (final sq in await _vectorSquares(d)) {
        _used.putIfAbsent(sq, () => now);
      }
      return d;
    } on Object catch (e) {
      AppLog.add('map storage: open', e);
      return _dir;
    }
  }();

  static void _read(Object? from, Map<String, int> into) {
    if (from is! Map) return;
    for (final e in from.entries) {
      final v = e.value;
      if (e.key is String && v is num) into[e.key as String] = v.toInt();
    }
  }

  static final _autoName = RegExp(r'^auto_([ns]\d{2}[ew]\d{3})\.pmtiles$');

  static Future<List<String>> _vectorSquares(String d) async {
    final out = <String>[];
    final dir = Directory(d);
    if (!await dir.exists()) return out;
    await for (final e in dir.list()) {
      final m = _autoName.firstMatch(e.uri.pathSegments.last);
      if (e is File && m != null) out.add(m[1]!);
    }
    return out;
  }

  File _tileFile(String d, String layer, int z, int x, int y) =>
      File('$d/tiles/${areaOfTile(z, x, y)}/$layer/$z/$x/$y');

  /// A kept picture, or null when this phone does not have it.
  Future<Uint8List?> read(String layer, int z, int x, int y) async {
    final d = _dir ?? await _open();
    if (d == null) return null;
    final f = _tileFile(d, layer, z, x, y);
    try {
      return await f.readAsBytes();
    } on FileSystemException {
      return null;
    }
  }

  Future<bool> has(String layer, int z, int x, int y) async {
    final d = _dir ?? await _open();
    return d != null && await _tileFile(d, layer, z, x, y).exists();
  }

  /// Keeps a picture (written whole, so a crash never leaves half a tile).
  Future<void> write(String layer, int z, int x, int y, Uint8List bytes) async {
    final d = _dir ?? await _open();
    if (d == null || bytes.isEmpty) return;
    final f = _tileFile(d, layer, z, x, y);
    try {
      await f.parent.create(recursive: true);
      final part = File('${f.path}.part');
      await part.writeAsBytes(bytes, flush: false);
      await part.rename(f.path);
      final a = areaOfTile(z, x, y);
      _bytes[a] = (_bytes[a] ?? 0) + bytes.length;
      _used[a] = _now();
      _dirty = true;
      await _saveSoon();
    } on FileSystemException catch (e) {
      AppLog.add('map storage: keep tile', e);
    }
  }

  /// The place at [lat], [lon] was used just now (looked at, recorded in): its area is kept
  /// another [keepDays] days.
  Future<void> touch(double lat, double lon) async {
    final sq = squareOf(lat, lon);
    if (sq == null || await _open() == null) return;
    final now = _now();
    // Within the hour it changes nothing worth writing.
    if (now - (_used[sq] ?? 0) < 3600 * 1000) return;
    _used[sq] = now;
    _dirty = true;
    await _saveSoon();
  }

  /// The square most of your activities start in, when you have not chosen a home area.
  Future<void> guessHome(String? square) async {
    if (square == _homeGuess || await _open() == null) return;
    _homeGuess = square;
    _dirty = true;
    await save();
    notifyListeners();
  }

  /// Makes [square] the home area, which is never removed.
  Future<void> chooseHome(String square) async {
    if (await _open() == null) return;
    _homeChosen = square;
    _used[square] = _now();
    _dirty = true;
    await save();
    notifyListeners();
  }

  /// The cell of the grid a place is in, a twentieth of a degree each way (about 5 km). Pictures
  /// saved by themselves are chosen from the cell alone, never from the place, so what the server
  /// is asked for says no more than which cell it was.
  static (int, int) cellOf(double lat, double lon) =>
      ((lat * cellsPerDegree).floor(), (lon * cellsPerDegree).floor());
  static const cellsPerDegree = 20;

  /// [box] (south, west, north, east) rounded outward to whole cells: what the server is told
  /// instead of the exact edges of a view or of an activity, which would say where someone is or
  /// where they start.
  static (double, double, double, double) coarseBox((double, double, double, double) box) {
    // Within a few centimetres of a grid line counts as on it (floating point).
    const slack = 1e-6;
    final s = (box.$1 * cellsPerDegree + slack).floor();
    final w = (box.$2 * cellsPerDegree + slack).floor();
    final n = math.max((box.$3 * cellsPerDegree - slack).ceil(), s + 1);
    final e = math.max((box.$4 * cellsPerDegree - slack).ceil(), w + 1);
    return (s / cellsPerDegree, w / cellsPerDegree, n / cellsPerDegree, e / cellsPerDegree);
  }

  // Pictures for a cell are downloaded once, and again after [keepDays].
  static String _packKey(double lat, double lon) {
    final (y, x) = cellOf(lat, lon);
    return 'c$y,$x';
  }

  Future<bool> packDone(double lat, double lon) async {
    if (await _open() == null) return true;
    final at = _packs[_packKey(lat, lon)];
    return at != null && _now() - at < keepDays * _dayMs;
  }

  Future<void> markPack(double lat, double lon) async {
    if (await _open() == null) return;
    _packs[_packKey(lat, lon)] = _now();
    _dirty = true;
    await save();
  }

  /// Writes the list of areas soon: at most every 20 seconds while tiles stream in.
  Future<void> _saveSoon() async {
    if (_now() - _savedAt < 20 * 1000) return;
    await save();
  }

  /// Writes the list of areas now if anything changed.
  Future<void> save() async {
    final d = _dir;
    if (d == null || !_dirty || _saving) return;
    _saving = true;
    try {
      _dirty = false;
      _savedAt = _now();
      // Old pack marks are dropped so the list stays small.
      _packs.removeWhere((_, at) => _now() - at > keepDays * _dayMs);
      final f = File('$d/areas.json');
      final part = File('$d/areas.json.part');
      await part.writeAsString(
        jsonEncode({
          'v': 1,
          'used': _used,
          'bytes': _bytes,
          'packs': _packs,
          'home': _homeChosen ?? '',
          'homeGuess': _homeGuess ?? '',
        }),
      );
      await part.rename(f.path);
    } on FileSystemException catch (e) {
      _dirty = true;
      AppLog.add('map storage: save', e);
    } finally {
      _saving = false;
    }
  }

  /// Counts again what each area takes on this phone (pictures and its standard map).
  Future<void> rescan() async {
    final d = await _open();
    if (d == null) return;
    final sizes = <String, int>{};
    final tiles = Directory('$d/tiles');
    if (await tiles.exists()) {
      await for (final area in tiles.list()) {
        if (area is! Directory) continue;
        final name = area.uri.pathSegments.where((s) => s.isNotEmpty).last;
        var n = 0;
        await for (final e in area.list(recursive: true)) {
          if (e is File) n += await e.length();
        }
        sizes[name] = n;
      }
    }
    _bytes
      ..clear()
      ..addAll(sizes);
    _dirty = true;
    await save();
    notifyListeners();
  }

  /// Every area on this phone, most recently used first, with what it takes and why it is kept.
  Future<List<MapArea>> areas() async {
    final d = await _open();
    if (d == null) return const [];
    final vectors = <String, int>{};
    for (final sq in await _vectorSquares(d)) {
      try {
        vectors[sq] = await File('$d/auto_$sq.pmtiles').length();
      } on FileSystemException {
        // Removed meanwhile.
      }
    }
    final names = {..._bytes.keys, ...vectors.keys}..remove(world);
    final out = [
      for (final sq in names)
        MapArea(
          square: sq,
          usedMs: _used[sq] ?? _now(),
          pictureBytes: _bytes[sq] ?? 0,
          mapBytes: vectors[sq] ?? 0,
          home: sq == home,
        ),
    ]..sort((a, b) => b.usedMs.compareTo(a.usedMs));
    return out;
  }

  /// The far-out pictures shared by every area (always kept).
  int get worldBytes => _bytes[world] ?? 0;

  /// Everything the app downloaded by itself, in bytes.
  Future<int> totalBytes() async {
    final all = await areas();
    return all.fold<int>(worldBytes, (n, a) => n + a.bytes);
  }

  /// Removes an area's pictures and standard map. [onMapRemoved] refreshes the list of maps.
  Future<void> remove(
    String square, {
    Future<void> Function()? onMapRemoved,
  }) async {
    final d = await _open();
    if (d == null || square == world || !_isSquare(square)) return;
    try {
      final pics = Directory('$d/tiles/$square');
      if (await pics.exists()) await pics.delete(recursive: true);
      final map = File('$d/auto_$square.pmtiles');
      if (await map.exists()) {
        await map.delete();
        await onMapRemoved?.call();
      }
    } on FileSystemException catch (e) {
      AppLog.add('map storage: remove', e);
    }
    _bytes.remove(square);
    _used.remove(square);
    if (_homeChosen == square) _homeChosen = null;
    _dirty = true;
    await save();
    notifyListeners();
  }

  static final _squareName = RegExp(r'^[ns]\d{2}[ew]\d{3}$');
  static bool _isSquare(String s) => _squareName.hasMatch(s);

  /// Removes areas unused for [keepDays] days (never home), then, while the automatic maps take
  /// more than [limitBytes], the areas used longest ago (never home). Returns what was removed.
  Future<List<String>> tidy({
    required int limitBytes,
    Future<void> Function()? onMapRemoved,
  }) async {
    final removed = <String>[];
    final all = await areas();
    final now = _now();
    for (final a in all) {
      if (!a.home && now - a.usedMs > keepDays * _dayMs) {
        await remove(a.square, onMapRemoved: onMapRemoved);
        removed.add(a.square);
      }
    }
    var left = [
      for (final a in all)
        if (!removed.contains(a.square)) a,
    ];
    var total = left.fold<int>(worldBytes, (n, a) => n + a.bytes);
    final oldestFirst = [
      for (final a in left.reversed)
        if (!a.home) a,
    ];
    for (final a in oldestFirst) {
      if (total <= limitBytes) break;
      await remove(a.square, onMapRemoved: onMapRemoved);
      removed.add(a.square);
      total -= a.bytes;
    }
    if (removed.isNotEmpty) {
      AppLog.add('map storage', 'removed ${removed.length} area(s)');
    }
    return removed;
  }
}

/// One area kept on this phone.
class MapArea {
  const MapArea({
    required this.square,
    required this.usedMs,
    required this.pictureBytes,
    required this.mapBytes,
    required this.home,
  });

  final String square;
  final int usedMs;

  /// Terrain and Satellite pictures.
  final int pictureBytes;

  /// The standard map of the square.
  final int mapBytes;
  final bool home;

  int get bytes => pictureBytes + mapBytes;

  /// "48 N, 2 E" for `n48e002`.
  String get label {
    final m = RegExp(r'^([ns])(\d{2})([ew])(\d{3})$').firstMatch(square);
    if (m == null) return square;
    return '${int.parse(m[2]!)}° ${m[1]!.toUpperCase()}, ${int.parse(m[4]!)}° ${m[3]!.toUpperCase()}';
  }

  /// The middle of the square (the name is its south-west corner, as in n48e002).
  (double, double)? get centre {
    final m = RegExp(r'^([ns])(\d{2})([ew])(\d{3})$').firstMatch(square);
    if (m == null) return null;
    final lat = int.parse(m[2]!) * (m[1] == 's' ? -1 : 1) + 0.5;
    final lon = int.parse(m[4]!) * (m[3] == 'w' ? -1 : 1) + 0.5;
    return (lat, lon);
  }

  /// A name people understand without coordinates, worked out on the phone (no place lookup
  /// leaves it): "Your home area", or "About 70 mi north-east of home". The square's
  /// coordinates when there is no home area to measure from.
  String nameFrom(MapArea? homeArea, {required bool imperial}) {
    if (home) return 'Your home area';
    final a = homeArea?.centre, b = centre;
    if (a == null || b == null) return label;
    final rad = math.pi / 180;
    final dLat = (b.$1 - a.$1) * rad;
    final dLon = (b.$2 - a.$2) * rad * math.cos((a.$1 + b.$1) / 2 * rad);
    final km = math.sqrt(dLat * dLat + dLon * dLon) * 6371;
    final v = imperial ? km / 1.609344 : km;
    final shown = v < 15 ? (v / 5).round() * 5 : (v / 10).round() * 10;
    if (shown == 0) return 'Next to your home area';
    const dirs = [
      'north', 'north-east', 'east', 'south-east', //
      'south', 'south-west', 'west', 'north-west',
    ];
    final bearing = (math.atan2(dLon, dLat) / rad + 360) % 360;
    final dir = dirs[((bearing + 22.5) ~/ 45) % 8];
    return 'About $shown ${imperial ? 'mi' : 'km'} $dir of home';
  }

  /// When it will be removed if not used again, or null for home.
  DateTime? removedAfter() => home
      ? null
      : DateTime.fromMillisecondsSinceEpoch(usedMs)
            .add(const Duration(days: MapStore.keepDays));
}

/// Megabytes or gigabytes, for people.
String storageSize(int bytes) {
  if (bytes >= 1000 * 1000 * 1000) {
    return '${(bytes / 1e9).toStringAsFixed(bytes >= 10e9 ? 0 : 1)} GB';
  }
  final mb = bytes / 1e6;
  return mb >= 10 ? '${mb.round()} MB' : '${mb.toStringAsFixed(1)} MB';
}
