import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/format.dart';
import 'package:waypoint_app/map_downloader.dart';
import 'package:waypoint_app/map_regions.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/stored_tiles.dart';
import 'package:waypoint_app/world_tiles.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';

const session = AccountSession(
  token: 'tok',
  accountId: 'acc1',
  username: 'maria',
);

LogItem started(String id, double lat, double lon) => LogItem(
  id,
  ActivitySummary.fromJson({
    ..._json(sampleSummary()),
    'track': [
      [lat, lon],
      [lat + 0.001, lon],
    ],
  }),
);

MapRegion region(String name, double lat, double lon, {String? path}) =>
    MapRegion(
      name: name,
      path: path ?? '/maps/$name',
      minLat: lat.floorToDouble(),
      minLon: lon.floorToDouble(),
      maxLat: lat.floorToDouble() + 1,
      maxLon: lon.floorToDouble() + 1,
      minZoom: 0,
      maxZoom: 14,
      bytes: 1,
    );

/// What the app does, against a made-up server that answers from [answers] per square.
class World {
  World({bool signedIn = true, bool open = false}) {
    dir = Directory.systemTemp.createTempSync('waypoint-maps-');
    addTearDown(() => dir.deleteSync(recursive: true));
    backend
      ..mapsDirResult = dir.path
      ..items.clear();
    account = FakeAccount(session: signedIn ? session : null)..openMaps = open;
    final regions = this.regions;
    maps = MapRegions(
      backend,
      scan: (d) async => [
        ...regions,
        for (final f in dir.listSync().whereType<File>())
          if (f.path.endsWith('.pmtiles'))
            region(f.uri.pathSegments.last, _lat(f), _lon(f), path: f.path),
      ],
    );
    settings = Settings();
    down = MapDownloader(
      backend: backend,
      account: account,
      maps: maps,
      settings: settings,
      fetch: _fetch,
      pause: (d) async => pauses.add(d),
      validate: (f) async => !rejectFiles,
    );
  }

  late final Directory dir;
  final backend = FakeBackend();
  late final FakeAccount account;
  late final MapRegions maps;
  late final Settings settings;
  late final MapDownloader down;
  final regions = <MapRegion>[];

  /// Answers per square, in order; the last one repeats.
  final answers = <String, List<MapAnswer>>{};
  final asked = <String>[];
  final pauses = <Duration>[];
  bool rejectFiles = false;
  Object? networkError;

  /// The account sent with each request, and the copy the phone said it had, per square.
  final tokens = <String?>[];
  final haves = <String, DateTime?>{};

  /// Squares the server has a newer copy of: a phone with a copy is sent it; otherwise 304.
  final newer = <String>{};

  /// Makes the update checks look a week and a day old.
  void aWeekLater() {
    final f = File('${dir.path}/update_checks.json');
    final old = DateTime.now()
        .subtract(const Duration(days: 8))
        .millisecondsSinceEpoch;
    final m = (jsonDecode(f.readAsStringSync()) as Map<String, dynamic>).map(
      (k, _) => MapEntry(k, old),
    );
    f.writeAsStringSync(jsonEncode(m));
  }

  static double _lat(File f) {
    final m = RegExp(r'auto_([ns])(\d\d)').firstMatch(f.path)!;
    return (m[1] == 's' ? -1 : 1) * int.parse(m[2]!) + 0.5;
  }

  static double _lon(File f) {
    final m = RegExp(r'([ew])(\d\d\d)\.pmtiles').firstMatch(f.path)!;
    return (m[1] == 'w' ? -1 : 1) * int.parse(m[2]!) + 0.5;
  }

  Future<MapAnswer> _fetch(
    String square,
    File into, {
    String? token,
    DateTime? have,
  }) async {
    asked.add(square);
    tokens.add(token);
    haves[square] = have;
    final e = networkError;
    if (e != null) throw e;
    if (have != null) {
      if (!newer.contains(square)) return const MapAnswer(304);
      await into.writeAsString('newer map of $square');
      return const MapAnswer(200);
    }
    final list = answers[square] ?? [const MapAnswer(200)];
    final a = list.length > 1 ? list.removeAt(0) : list.first;
    if (a.status == 200) await into.writeAsString('map of $square');
    return a;
  }

  /// The files in the maps folder, without the note of when squares were last checked.
  List<String> get kept => [
    for (final f in dir.listSync().whereType<File>())
      if (f.uri.pathSegments.last != 'update_checks.json')
        f.uri.pathSegments.last,
  ]..sort();
}

void main() {
  httpTests();
  freshTests();
  wantTests();
  coarseTests();
  test('squares are named like the server names them', () {
    expect(squareOf(48.6059, 2.0167), 'n48e002');
    expect(squareOf(-33.9, 151.2), 's34e151');
    expect(squareOf(0.2, 0.3), 'n00e000');
    expect(squareOf(-0.2, -0.3), 's01w001');
    expect(squareOf(86, 0), isNull);
    expect(squareOf(double.nan, 0), isNull);
    expect(
      region('auto_n48e002.pmtiles', 48.5, 2.5).label,
      'Map square 48 N, 2 E',
    );
    expect(region('north_paris.pmtiles', 48, 2).label, 'north paris');
  });

  test(
    'fetches the square where the phone is and where activities started',
    () async {
      final w = World();
      w.backend.location = const PhoneLocation(48.6059, 2.0167, 5);
      w.backend.items['a'] = started('a', 40.7, -74.0).summary;
      w.backend.items['b'] = started('b', 48.7, 2.5).summary;
      await w.down.run();
      expect(w.asked, unorderedEquals(['n48e002', 'n40w074']));
      expect(w.tokens, [
        'tok',
        'tok',
      ], reason: 'an older server wants the account');
      expect(w.kept, ['auto_n40w074.pmtiles', 'auto_n48e002.pmtiles']);
      expect(w.down.status, isNull);
      expect(w.down.running, isFalse);
      // A second run finds nothing missing and asks for nothing.
      w.asked.clear();
      await w.down.run();
      expect(w.asked, isEmpty);
    },
  );

  test('a place already on a map is left alone', () async {
    final w = World();
    w.regions.add(region('north_paris.pmtiles', 48.6, 2.1));
    w.backend.location = const PhoneLocation(48.6059, 2.0167, 5);
    await w.down.run();
    expect(w.asked, isEmpty);
  });

  test(
    'waits and asks again while the server is still making the square',
    () async {
      final w = World();
      w.backend.location = const PhoneLocation(48.6, 2.1, 5);
      w.answers['n48e002'] = [
        const MapAnswer(202, retryAfterS: 20),
        const MapAnswer(202, retryAfterS: 30),
        const MapAnswer(200),
      ];
      final said = <String?>[];
      w.down.addListener(() => said.add(w.down.status));
      await w.down.run();
      expect(w.asked, ['n48e002', 'n48e002', 'n48e002']);
      expect(w.pauses, [
        const Duration(seconds: 20),
        const Duration(seconds: 30),
      ]);
      expect(said.any((s) => s?.contains('preparing a map') ?? false), isTrue);
      expect(w.kept, ['auto_n48e002.pmtiles']);
    },
  );

  test('only on Wi-Fi unless the person allows mobile data', () async {
    final w = World();
    w.backend
      ..location = const PhoneLocation(48.6, 2.1, 5)
      ..unmetered = false;
    await w.down.run();
    expect(w.asked, isEmpty);
    expect(w.down.status, contains('Wi-Fi'));
    w.settings.mapsWifiOnly = false;
    await w.down.run();
    expect(w.asked, ['n48e002']);
    // Back on Wi-Fi nothing is left to fetch.
    w.settings.mapsWifiOnly = true;
    w.backend.unmetered = true;
    w.asked.clear();
    await w.down.run();
    expect(w.asked, isEmpty);
  });

  test('off, or signed out, nothing is asked', () async {
    final off = World();
    off.backend.location = const PhoneLocation(48.6, 2.1, 5);
    off.settings.autoMaps = false;
    await off.down.run();
    expect(off.asked, isEmpty);

    final out = World(signedIn: false);
    out.backend.location = const PhoneLocation(48.6, 2.1, 5);
    await out.down.run();
    expect(out.asked, isEmpty);
  });

  test('a server that gives maps to anyone: a signed-out phone gets them, with no account sent', () async {
    final w = World(signedIn: false, open: true);
    w.backend.location = const PhoneLocation(48.6059, 2.0167, 5);
    await w.down.run();
    expect(w.asked, ['n48e002']);
    expect(w.kept, ['auto_n48e002.pmtiles']);
    expect(w.tokens, [null]);
    // Signed in, still no account is sent.
    final s = World(open: true);
    s.backend.location = const PhoneLocation(40.7, -74.0, 5);
    await s.down.run();
    expect(s.tokens, [null]);
  });

  test('while the server manifest is not known, no map square is asked for and no account is sent', () async {
    // Full review 2026-11-17: squares near home went out with the token before the manifest
    // was read.
    final w = World();
    w.account.manifestKnown = false;
    w.backend.location = const PhoneLocation(48.6059, 2.0167, 5);
    await w.down.run();
    expect(w.asked, isEmpty);
    expect(w.tokens, isEmpty);
  });

  test('kept squares are checked for a newer copy once a week, and a newer one replaces the old', () async {
    final w = World(open: true);
    w.backend.location = const PhoneLocation(48.6059, 2.0167, 5);
    await w.down.run();
    expect(w.kept, ['auto_n48e002.pmtiles']);
    final kept = File('${w.dir.path}/auto_n48e002.pmtiles');

    // Within the week nothing is asked.
    w.asked.clear();
    await w.down.run();
    expect(w.asked, isEmpty);

    // A week on, the phone says which copy it has; the server has nothing newer.
    w.aWeekLater();
    await w.down.run();
    expect(w.asked, ['n48e002']);
    expect(w.haves['n48e002'], isNotNull);
    expect(kept.readAsStringSync(), 'map of n48e002');
    w.asked.clear();
    await w.down.run();
    expect(w.asked, isEmpty, reason: 'checked: not again for a week');

    // Another week on, the server has cut it again from newer map data: the copy is replaced.
    w.newer.add('n48e002');
    w.aWeekLater();
    await w.down.run();
    expect(kept.readAsStringSync(), 'newer map of n48e002');
    expect(w.kept, [
      'auto_n48e002.pmtiles',
    ], reason: 'no half-made file is left');
  });

  test('a server with no map source is asked once, then left alone', () async {
    final w = World();
    w.backend.location = const PhoneLocation(48.6, 2.1, 5);
    w.answers['n48e002'] = [const MapAnswer(404)];
    await w.down.run();
    await w.down.run();
    expect(w.asked, ['n48e002']);
    expect(w.down.status, contains('does not offer map downloads'));
  });

  test(
    'a failed square is reported and not retried in the same session',
    () async {
      final w = World();
      w.backend.location = const PhoneLocation(48.6, 2.1, 5);
      w.answers['n48e002'] = [const MapAnswer(503)];
      await w.down.run();
      expect(w.down.status, contains('could not make this map'));
      expect(w.kept, isEmpty);
      w.asked.clear();
      await w.down.run();
      expect(w.asked, isEmpty);
    },
  );

  test('a file that is not a map is thrown away', () async {
    final w = World();
    w.backend.location = const PhoneLocation(48.6, 2.1, 5);
    w.rejectFiles = true;
    await w.down.run();
    expect(
      w.kept,
      isEmpty,
      reason: 'neither the map nor a half-made file is kept',
    );
    expect(w.down.status, contains('Could not read'));
  });

  test(
    'a lost connection stops quietly and leaves no half-made file',
    () async {
      final w = World();
      w.backend.location = const PhoneLocation(48.6, 2.1, 5);
      w.networkError = const MapNetworkError('No connection to the server.');
      await w.down.run();
      expect(w.kept, isEmpty);
      expect(w.down.status, contains('No connection'));
      w.networkError = null;
      await w.down.run();
      expect(w.kept, ['auto_n48e002.pmtiles'], reason: 'tries again next time');
    },
  );

  test('a few squares at a time', () async {
    final w = World();
    for (var i = 0; i < 6; i++) {
      w.backend.items['a$i'] = started('a$i', 30.5 + i, -80.5).summary;
    }
    await w.down.run();
    expect(w.asked.length, MapDownloader.perRun);
    await w.down.run();
    expect(w.asked.length, MapDownloader.perRun * 2);
  });

  test('the two settings are saved and come back', () {
    final saved = <String, String>{};
    final s = Settings()..persist = (k, v) => saved[k] = v;
    expect((s.autoMaps, s.mapsWifiOnly), (true, true));
    s
      ..autoMaps = false
      ..mapsWifiOnly = false;
    expect(saved, {'automaps': '0', 'mapswifi': '0'});
    final back = Settings()..restore(saved);
    expect((back.autoMaps, back.mapsWifiOnly), (false, false));
    expect((Settings()..restore({})).autoMaps, isTrue);
  });
}

Map<String, Object?> _json(ActivitySummary s) => {
  'name': s.name,
  'sport': s.sport,
  'start_ms': s.startMs,
  'point_count': s.pointCount,
  'distance_m': s.distanceM,
  'elapsed_s': s.elapsedS,
  'moving_s': s.movingS,
  'elevation_gain_m': s.elevationGainM,
  'elevation_loss_m': s.elevationLossM,
  'avg_hr': s.avgHr,
  'max_hr': s.maxHr,
  'avg_power': s.avgPower,
  'distance_source': s.distanceSource,
  'splits_km': const [],
  'records': const [],
  'quality': const [],
  'track': const [],
  'charts': {
    'elapsed_s': const [],
    'distance_m': const [],
    'elevation_m': const [],
    'hr_bpm': const [],
    'power_w': const [],
    'speed_ms': const [],
  },
};

void httpTests() {
  group('the real request', () {
    test('the real request turns 429 into a wait, and does not ask again during it', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var asked = 0;
      server.listen((req) async {
        asked++;
        req.response
          ..statusCode = 429
          ..headers.set('retry-after', '12');
        await req.response.close();
      });
      final get = httpPictureFetch(
        OnlineMaps(Uri.parse('http://127.0.0.1:${server.port}')),
      );
      await expectLater(
        get('topo', 12, 1, 2),
        throwsA(isA<SlowDown>().having((e) => e.seconds, 'seconds', 12)),
      );
      await expectLater(get('topo', 12, 1, 3), throwsA(isA<SlowDown>()));
      expect(asked, 1, reason: 'waits instead of asking again');
    });

    late HttpServer server;
    late Uri base;
    final seen = <String>[];

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      base = Uri.parse('http://127.0.0.1:${server.port}');
      seen.clear();
      server.listen((req) async {
        seen.add(
          '${req.method} ${req.uri.path} ${req.headers.value('authorization')} ${req.headers.value('x-map-have')}',
        );
        final r = req.response;
        switch (req.uri.pathSegments.last) {
          case 'n49e002':
            r.statusCode = 304;
          case 'n48e002':
            r.statusCode = 200;
            r.add(List<int>.filled(1000, 7));
          case 'n40w074':
            r.statusCode = 202;
            r.headers.set('retry-after', '20');
          case 'n10e010':
            r.statusCode = 404;
          default:
            r.statusCode = 503;
        }
        await r.close();
      });
    });

    tearDown(() => server.close(force: true));

    test('sends no account unless given one, saves the file and reports the status', () async {
      final dir = Directory.systemTemp.createTempSync('waypoint-http-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final fetch = httpMapFetch(base);
      final file = File('${dir.path}/a.part');
      final ok = await fetch('n48e002', file);
      expect(ok.status, 200);
      expect(await file.length(), 1000);
      expect(seen.single, 'GET /v1/maps/n48e002 null null');
      seen.clear();
      await fetch('n48e002', File('${dir.path}/c.part'), token: 'tok');
      expect(
        seen.single,
        'GET /v1/maps/n48e002 Bearer tok null',
        reason: 'an older server',
      );

      final waiting = File('${dir.path}/b.part');
      final later = await fetch('n40w074', waiting);
      expect((later.status, later.retryAfterS), (202, 20));
      expect(
        waiting.existsSync(),
        isFalse,
        reason: 'nothing is written unless it is the file',
      );
      expect((await fetch('n10e010', waiting)).status, 404);
      expect((await fetch('s01w001', waiting)).status, 503);
    });

    test('says which copy it has, as the day in UTC, and hears 304', () async {
      final dir = Directory.systemTemp.createTempSync('waypoint-http-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final a = await httpMapFetch(base)(
        'n49e002',
        File('${dir.path}/a.part'),
        have: DateTime.utc(2026, 11, 5, 23, 30),
      );
      expect(a.status, 304);
      expect(seen.single, 'GET /v1/maps/n49e002 null 20261105');
      expect(mapDay(DateTime.utc(2027, 1, 2)), '20270102');
    });

    test(
      'a server that is not there is a lost connection, not a crash',
      () async {
        final dir = Directory.systemTemp.createTempSync('waypoint-http-');
        addTearDown(() => dir.deleteSync(recursive: true));
        await server.close(force: true);
        await expectLater(
          httpMapFetch(base)('n48e002', File('${dir.path}/a.part')),
          throwsA(isA<MapNetworkError>()),
        );
      },
    );
  });
}

void freshTests() {
  group('where the phone is', () {
    test('an old fix is replaced by a fresh one', () async {
      final w = World();
      w.backend
        ..location = const PhoneLocation(10.5, 10.5, 3600)
        ..freshFix = const PhoneLocation(48.6, 2.1, 0);
      await w.down.run();
      expect(w.backend.freshAsks, 1);
      expect(w.asked, ['n48e002']);
    });

    test('a recent fix is used as it is', () async {
      final w = World();
      w.backend.location = const PhoneLocation(48.6, 2.1, 30);
      await w.down.run();
      expect(w.backend.freshAsks, 0);
      expect(w.asked, ['n48e002']);
    });

    test('no fix at all on a fresh phone asks for one', () async {
      final w = World();
      w.backend.freshFix = const PhoneLocation(48.6, 2.1, 0);
      await w.down.run();
      expect(w.asked, ['n48e002']);
    });

    test('nowhere known says so plainly', () async {
      final w = World();
      await w.down.run();
      expect(w.asked, isEmpty);
      expect(w.down.status, contains('does not know where you are'));
    });

    test('location turned off says so plainly', () async {
      final w = World();
      w.backend.locationError = BackendError(
        'Location access is off for Waypoint',
      );
      await w.down.run();
      expect(w.down.status, contains('Location is off'));
    });

    test('everything already on a map says nothing', () async {
      final w = World();
      w.regions.add(region('home.pmtiles', 48.6, 2.1));
      w.backend.location = const PhoneLocation(48.6, 2.1, 5);
      await w.down.run();
      expect(w.down.status, isNull);
    });
  });
}

/// Lets a download started in the background finish.
Future<void> settle(MapDownloader d) async {
  for (var i = 0; i < 300 && (i < 2 || d.running); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void wantTests() {
  group('places looked at', () {
    test('a place looked at is fetched first, even with no location', () async {
      final w = World();
      w.backend.items['a'] = started('a', 40.7, -74.0).summary;
      w.down.want(46.85, -121.76);
      await settle(w.down);
      await w.down.run();
      expect(w.asked.first, 'n46w122');
      expect(w.asked, contains('n40w074'));
    });

    test('looking at the same square twice asks once', () async {
      final w = World();
      w.down.want(46.85, -121.76);
      await settle(w.down);
      w.down.want(46.2, -121.1);
      await settle(w.down);
      expect(w.asked.where((s) => s == 'n46w122'), hasLength(1));
    });
  });
}

/// The map tile (as the server is asked for it) that holds a point at zoom [z].
(int, int, int) tileAt(int z, double lat, double lon) {
  final n = 1 << z;
  final s = math.log(math.tan(math.pi / 4 + lat * math.pi / 360));
  return (
    z,
    ((lon + 180) / 360 * n).floor(),
    ((1 - s / math.pi) / 2 * n).floor(),
  );
}

void coarseTests() {
  group('pictures saved around a place', () {
    // The server is asked for these by number, so they must not point at the place itself:
    // a circle around a home would give the home away. Simulated Paris area.
    test('say no more than which cell of a twentieth of a degree it is in', () {
      final one = MapDownloader.packTiles(48.8504, 2.3501);
      expect(MapDownloader.packTiles(48.8996, 2.3999), one);
      expect(MapDownloader.packTiles(48.8566, 2.3522), one);
      expect(MapDownloader.packTiles(48.9004, 2.3501), isNot(one));
      expect(MapDownloader.packTiles(48.8504, 2.4001), isNot(one));
    });

    test('still surround every place in the cell', () {
      final tiles = MapDownloader.packTiles(48.8566, 2.3522).toSet();
      for (final (lat, lon) in [
        (48.8501, 2.3501),
        (48.8501, 2.3999),
        (48.8999, 2.3501),
        (48.8999, 2.3999),
        (48.8750, 2.3750),
      ]) {
        for (final (z, km) in [(16, 1.5), (15, 3.0), (14, 6.0), (12, 17.0)]) {
          final dLat = km / 111.32;
          final dLon = km / (111.32 * math.cos(lat * math.pi / 180));
          for (final y in [lat - dLat, lat, lat + dLat]) {
            for (final x in [lon - dLon, lon, lon + dLon]) {
              expect(tiles, contains(tileAt(z, y, x)), reason: '$z $km');
            }
          }
        }
      }
    });

    test('stay within what a phone can keep', () {
      for (final lat in [0.0, 35.0, 48.8566, 60.0, -33.9]) {
        expect(MapDownloader.packTiles(lat, 2.3522).length, lessThan(1500));
      }
    });
  });
}
