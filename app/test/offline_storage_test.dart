import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_map/flutter_map.dart' show TileCoordinates, TileLayer;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/format.dart';
import 'package:waypoint_app/map_downloader.dart';
import 'package:waypoint_app/map_store.dart';
import 'package:waypoint_app/models.dart' show PhoneLocation;
import 'package:waypoint_app/stored_tiles.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/track_map.dart';
import 'package:waypoint_app/you_pages.dart';

import 'map_downloader_test.dart' show started;
import 'support/fake_account.dart';
import 'support/fake_backend.dart';
import 'support/fake_sync.dart';

const _day = 24 * 3600 * 1000;

/// A tile at a place, as (z, x, y).
(int, int, int) tileAt(double lat, double lon, int z) {
  final n = 1 << z;
  final x = ((lon + 180) / 360 * n).floor();
  final r = lat * math.pi / 180;
  final y = ((1 - math.log(math.tan(r) + 1 / math.cos(r)) / math.pi) / 2 * n)
      .floor();
  return (z, x, y);
}

class Clock {
  int ms = DateTime(2026, 11, 5, 12).millisecondsSinceEpoch;
  int call() => ms;
}

Uint8List bytes(int n, [int fill = 7]) => Uint8List(n)..fillRange(0, n, fill);

void main() {
  late Directory dir;
  late Clock clock;
  late MapStore store;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('waypoint-store-');
    clock = Clock();
    store = MapStore(dir: () async => dir.path, nowMs: clock.call);
  });
  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  group('areas', () {
    test(
      'a picture belongs to the square its middle is in; far out, to the world',
      () {
        final (z, x, y) = tileAt(48.6059, 2.0167, 14);
        expect(MapStore.areaOfTile(z, x, y), 'n48e002');
        final (z2, x2, y2) = tileAt(-33.9, 151.2, 12);
        expect(MapStore.areaOfTile(z2, x2, y2), 's34e151');
        expect(MapStore.areaOfTile(5, 8, 12), MapStore.world);
      },
    );

    test('pictures are kept, read back and counted for their area', () async {
      final (z, x, y) = tileAt(48.6, 2.1, 15);
      expect(await store.read('topo', z, x, y), isNull);
      await store.write('topo', z, x, y, bytes(1000));
      await store.write('satellite', z, x, y, bytes(500));
      expect(await store.read('topo', z, x, y), bytes(1000));
      expect(await store.has('satellite', z, x, y), isTrue);
      File('${dir.path}/auto_n48e002.pmtiles').writeAsBytesSync(bytes(3000));
      final areas = await store.areas();
      expect(areas.single.square, 'n48e002');
      expect(areas.single.label, '48° N, 2° E');
      expect(areas.single.pictureBytes, 1500);
      expect(areas.single.mapBytes, 3000);
      expect(await store.totalBytes(), 4500);
    });

    test(
      'the list is kept between starts, with the home area and saved places',
      () async {
        await store.write('topo', 15, 16602, 11294, bytes(10));
        await store.chooseHome('n48e002');
        await store.markPack(48.6, 2.1);
        await store.save();
        final again = MapStore(dir: () async => dir.path, nowMs: clock.call);
        expect(await again.packDone(48.6, 2.1), isTrue);
        expect(
          await again.packDone(48.6, 2.3),
          isFalse,
          reason: 'another place',
        );
        expect(again.home, 'n48e002');
        expect(again.homeChosen, isTrue);
        clock.ms += 31 * _day;
        expect(
          await again.packDone(48.6, 2.1),
          isFalse,
          reason: 'saved again after 30 days',
        );
      },
    );

    test('maps downloaded before areas existed count as used today', () async {
      File('${dir.path}/auto_n40w075.pmtiles').writeAsBytesSync(bytes(10));
      clock.ms += 10 * _day;
      final a = (await store.areas()).single;
      expect(a.usedMs, clock.ms);
      expect(await store.tidy(limitBytes: 1 << 30), isEmpty);
    });

    test('an area unused for 30 days is removed, but never home', () async {
      File('${dir.path}/auto_n48e002.pmtiles').writeAsBytesSync(bytes(10));
      File('${dir.path}/auto_n40w075.pmtiles').writeAsBytesSync(bytes(10));
      File('${dir.path}/auto_n51w001.pmtiles').writeAsBytesSync(bytes(10));
      await store.areas();
      await store.guessHome('n48e002');
      clock.ms += 20 * _day;
      await store.touch(51.5, -0.12);
      clock.ms += 11 * _day;
      var refreshed = 0;
      final removed = await store.tidy(
        limitBytes: 1 << 30,
        onMapRemoved: () async => refreshed++,
      );
      expect(removed, ['n40w075']);
      expect(refreshed, 1);
      expect(File('${dir.path}/auto_n40w075.pmtiles').existsSync(), isFalse);
      expect(
        File('${dir.path}/auto_n48e002.pmtiles').existsSync(),
        isTrue,
        reason: 'home',
      );
      expect(
        File('${dir.path}/auto_n51w001.pmtiles').existsSync(),
        isTrue,
        reason: 'used 11 days ago',
      );
    });

    test(
      'over the limit, the areas used longest ago go first, never home',
      () async {
        for (final (i, sq) in [
          'n48e002',
          'n40w075',
          'n51w001',
          's34e151',
        ].indexed) {
          File('${dir.path}/auto_$sq.pmtiles').writeAsBytesSync(bytes(1000));
          await store.areas();
          clock.ms += _day;
          // Each used one day after the one before: n48e002 oldest.
          if (i == 0) await store.chooseHome(sq);
        }
        await store.touch(40.5, -74.5);
        clock.ms += _day;
        await store.touch(51.5, -0.5);
        clock.ms += _day;
        await store.touch(-33.5, 151.5);
        final removed = await store.tidy(limitBytes: 2500);
        expect(removed, ['n40w075', 'n51w001']);
        expect(await store.totalBytes(), 2000);
        expect((await store.areas()).map((a) => a.square), [
          's34e151',
          'n48e002',
        ]);
      },
    );

    test(
      'a simulated month of travel stays under the limit and keeps home',
      () async {
        const limit = 60000;
        // Home: a square visited every few days.
        await store.write('topo', 15, 16602, 11294, bytes(8000));
        final home = MapStore.areaOfTile(15, 16602, 11294);
        await store.chooseHome(home);
        final seen = <String>{};
        for (var day = 0; day < 45; day++) {
          clock.ms += _day;
          // A new place each day (one degree further east), 10 KB of pictures there.
          final lon = -80.5 + day;
          final (z, x, y) = tileAt(40.5, lon, 14);
          await store.write('satellite', z, x, y, bytes(10000));
          seen.add(MapStore.areaOfTile(z, x, y));
          if (day % 3 == 0) {
            await store.write('topo', 15, 16602, 11295 + day, bytes(100));
          }
          await store.tidy(limitBytes: limit);
          expect(
            await store.totalBytes(),
            lessThanOrEqualTo(limit),
            reason: 'day $day',
          );
          final kept = (await store.areas()).map((a) => a.square).toList();
          expect(kept, contains(home), reason: 'home on day $day');
        }
        final kept = (await store.areas()).map((a) => a.square).toSet();
        expect(
          kept.length,
          lessThanOrEqualTo(6),
          reason: 'the newest places and home',
        );
        expect(
          kept,
          isNot(
            contains(
              MapStore.areaOfTile(
                14,
                tileAt(40.5, -80.5, 14).$2,
                tileAt(40.5, -80.5, 14).$3,
              ),
            ),
          ),
        );
        expect(seen.length, 45);
      },
    );

    test('counting again finds what is really there', () async {
      final f = File('${dir.path}/tiles/n48e002/topo/15/16602/11294');
      f.parent.createSync(recursive: true);
      f.writeAsBytesSync(bytes(777));
      expect(await store.areas(), isEmpty, reason: 'not counted yet');
      await store.rescan();
      expect((await store.areas()).single.pictureBytes, 777);
    });

    test('removing an area deletes its pictures and map', () async {
      await store.write('topo', 15, 16602, 11294, bytes(10));
      final sq = MapStore.areaOfTile(15, 16602, 11294);
      File('${dir.path}/auto_$sq.pmtiles').writeAsBytesSync(bytes(10));
      await store.remove(sq);
      expect(Directory('${dir.path}/tiles/$sq').existsSync(), isFalse);
      expect(await store.areas(), isEmpty);
      await store.remove('../escape');
      expect(dir.existsSync(), isTrue, reason: 'only square names are removed');
    });

    test('sizes read like people say them', () {
      expect(storageSize(500 * 1000 * 1000), '500 MB');
      expect(storageSize(2 * 1000 * 1000 * 1000), '2.0 GB');
      expect(storageSize(10 * 1000 * 1000 * 1000), '10 GB');
      expect(storageSize(3400000), '3.4 MB');
    });
  });

  group('pictures on the map', () {
    StoredTileImage image(
      int z,
      int x,
      int y, {
      PictureFetch? fetch,
      MapStore? s,
    }) => StoredTileImage(
      layer: 'topo',
      z: z,
      x: x,
      y: y,
      store: s ?? store,
      fetch: fetch,
    );

    test('from the phone first, without asking the server', () async {
      await store.write('topo', 15, 16602, 11294, bytes(10, 1));
      var asked = 0;
      final got = await image(
        15,
        16602,
        11294,
        fetch: (l, z, x, y) async {
          asked++;
          return bytes(10, 2);
        },
      ).bytes();
      expect(got!.$1, bytes(10, 1));
      expect(asked, 0);
    });

    test('from the server otherwise, and kept for next time', () async {
      final got = await image(
        15,
        16602,
        11294,
        fetch: (l, z, x, y) async => bytes(10, 2),
      ).bytes();
      expect(got, isNotNull);
      expect(await store.read('topo', 15, 16602, 11294), bytes(10, 2));
    });

    test(
      'offline, a farther-out picture is borrowed instead of a hole',
      () async {
        await store.write('topo', 13, 16602 >> 2, 11294 >> 2, bytes(10, 3));
        final got = await image(
          15,
          16602,
          11294,
          fetch: (l, z, x, y) async {
            throw const SocketException('no signal');
          },
        ).bytes();
        expect(got!.$2, 2, reason: 'two zooms out');
        expect(
          await image(15, 16602, 11294).bytes(),
          isNotNull,
          reason: 'signed out too',
        );
      },
    );

    test(
      'no picture anywhere is a plain miss; so is a place the server has none',
      () async {
        expect(await image(15, 16602, 11294).bytes(), isNull);
        expect(
          await image(
            15,
            16602,
            11294,
            fetch: (l, z, x, y) async => null,
          ).bytes(),
          isNull,
        );
        expect(await image(3, 0, 9).bytes(), isNull, reason: 'off the world');
      },
    );

    testWidgets('a borrowed picture is cut to its part and enlarged', (
      t,
    ) async {
      await t.runAsync(() async {
        // Four colours, one per quarter of a 256 picture.
        final rec = ui.PictureRecorder();
        final c = ui.Canvas(rec);
        final colours = [0xFFFF0000, 0xFF00FF00, 0xFF0000FF, 0xFFFFFF00];
        for (var i = 0; i < 4; i++) {
          c.drawRect(
            ui.Rect.fromLTWH((i % 2) * 128.0, (i ~/ 2) * 128.0, 128, 128),
            ui.Paint()..color = ui.Color(colours[i]),
          );
        }
        final img = await rec.endRecording().toImage(256, 256);
        final png = (await img.toByteData(format: ui.ImageByteFormat.png))!
            .buffer
            .asUint8List();
        await store.write('topo', 14, 100, 200, png);
        // The bottom-right child (odd x, odd y) is the yellow quarter.
        final provider = StoredTileProvider(
          layer: 'topo',
          store: store,
        ).getImage(const TileCoordinates(201, 401, 15), TileLayer());
        final stream = provider.resolve(ImageConfiguration.empty);
        final done = Completer<ImageInfo>();
        stream.addListener(
          ImageStreamListener(
            (i, _) => done.complete(i),
            onError: (e, _) => done.completeError(e),
          ),
        );
        final info = await done.future;
        expect((info.image.width, info.image.height), (256, 256));
        final px = (await info.image.toByteData())!;
        // RGBA of the middle pixel.
        final at = (128 * 256 + 128) * 4;
        expect(
          [px.getUint8(at), px.getUint8(at + 1), px.getUint8(at + 2)],
          [255, 255, 0],
        );
      });
    });
  });

  group('saving the places you go', () {
    late FakeBackend backend;
    late Settings settings;
    late FakeAccount account;
    late MapDownloader down;
    late List<String> fetched;
    Object? failure;
    var slowDowns = 0;
    late List<Duration> paused;

    setUp(() {
      backend = FakeBackend()
        ..mapsDirResult = dir.path
        ..items.clear()
        ..unmetered = true;
      settings = Settings();
      account = FakeAccount(
        session: const AccountSession(
          token: 'tok',
          accountId: 'a',
          username: 'maria',
        ),
      );
      fetched = [];
      failure = null;
      slowDowns = 0;
      paused = [];
      down = MapDownloader(
        backend: backend,
        account: account,
        maps: MapRegions(backend, scan: (_) async => const []),
        settings: settings,
        // Every square is already there, so only the pictures are fetched.
        fetch: (sq, into, {token, have}) async => const MapAnswer(404),
        pause: (d) async => paused.add(d),
        validate: (_) async => true,
        store: store,
        pictures: () => (layer, z, x, y) async {
          final f = failure;
          if (f != null) throw f;
          if (slowDowns > 0) {
            slowDowns--;
            throw const SlowDown(7);
          }
          fetched.add('$layer/$z/$x/$y');
          return bytes(20);
        },
      );
    });

    test('around a place: wide far out, narrow close in, hundreds of pictures a layer', () {
      final tiles = MapDownloader.packTiles(48.6, 2.02);
      expect(tiles.map((t) => t.$1).toSet(), {for (var z = 6; z <= 16; z++) z});
      // A whole cell and its margin, so no request points at the place itself.
      expect(tiles.length, inInclusiveRange(350, 900));
      final z16 = tiles.where((t) => t.$1 == 16).length;
      expect(z16, inInclusiveRange(100, 450));
    });

    test('where the phone is is saved once, then not again', () async {
      backend.location = const PhoneLocation(48.6, 2.02, 5);
      await down.run();
      final n = fetched.length;
      expect(
        n,
        MapDownloader.packTiles(48.6, 2.02).length * 2,
        reason: 'Terrain and Satellite',
      );
      expect(fetched.first, startsWith('topo/'));
      expect(await store.packDone(48.6, 2.02), isTrue);
      final areas = await store.areas();
      expect(areas.map((a) => a.square), contains('n48e002'));
      await down.run();
      expect(fetched.length, n, reason: 'already saved');
    });

    test(
      'the place most activities start is the home area, and is saved too',
      () async {
        for (var i = 0; i < 3; i++) {
          backend.items['h$i'] = started('h$i', 48.61, 2.03).summary;
        }
        backend.items['far'] = started('far', 40.7, -74.0).summary;
        await down.run();
        expect(store.home, 'n48e002');
        expect(await store.packDone(48.61, 2.03), isTrue);
        expect(
          await store.packDone(40.7, -74.0),
          isFalse,
          reason: 'started there only once',
        );
      },
    );

    test(
      'while recording, the area around you is saved, again every 2 km',
      () async {
        down.recordingAt(51.5, -0.12);
        await Future<void>.delayed(Duration.zero);
        while (down.running) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(await store.packDone(51.5, -0.12), isTrue);
        final n = fetched.length;
        down.recordingAt(51.505, -0.12);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(fetched.length, n, reason: 'half a kilometre on: nothing new');
      },
    );

    test(
      'only on Wi-Fi unless allowed, and never past the storage limit',
      () async {
        backend.location = const PhoneLocation(48.6, 2.02, 5);
        backend.unmetered = false;
        await down.run();
        expect(fetched, isEmpty);
        backend.unmetered = true;
        // A big map already fills the limit.
        settings.mapsLimitMb = 500;
        File('${dir.path}/auto_n48e002.pmtiles').writeAsBytesSync(bytes(10));
        await store.chooseHome('n48e002');
        final big = File('${dir.path}/tiles/n48e002/topo/9/1/1');
        big.parent.createSync(recursive: true);
        big.writeAsBytesSync(Uint8List(500 * 1000 * 1000 ~/ 100));
        await store.rescan();
        // Pretend it is 100 times bigger than written, to keep the test small.
        for (var i = 0; i < 99; i++) {
          await store.write(
            'topo',
            9,
            1,
            2 + i,
            Uint8List(500 * 1000 * 1000 ~/ 100),
          );
        }
        await down.run();
        expect(fetched, isEmpty);
        expect(down.status, contains('storage limit'));
      },
    );

    test(
      'when the server says to slow down, saving waits as asked and carries on',
      () async {
        backend.location = const PhoneLocation(48.6, 2.02, 5);
        slowDowns = 2;
        await down.run();
        expect(paused.where((d) => d == const Duration(seconds: 7)).length, 2);
        expect(
          fetched.length,
          MapDownloader.packTiles(48.6, 2.02).length * 2,
          reason: 'nothing skipped',
        );
        expect(await store.packDone(48.6, 2.02), isTrue);
      },
    );

    test('a server that keeps saying slow down ends the run for now', () async {
      backend.location = const PhoneLocation(48.6, 2.02, 5);
      slowDowns = 1 << 30;
      await down.run();
      expect(paused, isNotEmpty);
      expect(
        paused.length,
        lessThanOrEqualTo(
          MapDownloader.picturesAtOnce * MapDownloader.slowDownWaits,
        ),
      );
      expect(
        await store.packDone(48.6, 2.02),
        isFalse,
        reason: 'tried again next time',
      );
    });

    test('no signal stops the run quietly and says so', () async {
      backend.location = const PhoneLocation(48.6, 2.02, 5);
      failure = const SocketException('no signal');
      await down.run();
      expect(down.status, contains('No map download right now'));
      expect(
        await store.packDone(48.6, 2.02),
        isFalse,
        reason: 'tried again next time',
      );
    });

    test('the storage limit is saved and comes back', () {
      final saved = <String, String>{};
      final s = Settings()..persist = (k, v) => saved[k] = v;
      expect(s.mapsLimitMb, 2000);
      s.mapsLimitMb = 5000;
      s.mapsLimitMb = 1234;
      expect(saved, {'mapslimit': '5000'});
      expect((Settings()..restore(saved)).mapsLimitMb, 5000);
      expect((Settings()..restore({'mapslimit': '7'})).mapsLimitMb, 2000);
    });
  });

  group('screens', () {
    Widget host(Widget child) => MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: Scaffold(body: child),
    );

    testWidgets(
      'Offline maps shows each area, what it takes and why it is kept',
      (t) async {
        t.view.physicalSize = const Size(412, 1600);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final backend = FakeBackend()..mapsDirResult = dir.path;
        final deps = AppDeps(backend: backend);
        await t.runAsync(() async {
          File('${dir.path}/auto_n48e002.pmtiles')
              .writeAsBytesSync(Uint8List(3000000));
          File('${dir.path}/auto_n40w075.pmtiles')
              .writeAsBytesSync(Uint8List(1000000));
          await deps.mapStore.areas();
          await deps.mapStore.chooseHome('n48e002');
        });
        // The page reads real files, which only happens outside the test's fake clock.
        await t.runAsync(() async {
          await t.pumpWidget(host(OfflineMapsPage(deps: deps)));
          await Future<void>.delayed(const Duration(milliseconds: 500));
        });
        await t.pump();
        // Named for people (the home area here); the square is in the line under it.
        expect(find.text('Your home area'), findsOneWidget);
        expect(find.textContaining('Square 48° N, 2° E'), findsOneWidget);
        expect(find.textContaining('Home area, always kept'), findsOneWidget);
        expect(find.textContaining('Used today, kept until'), findsOneWidget);
        expect(find.text('4.0 MB of 2.0 GB'), findsOneWidget);
        await t.tap(find.text('Storage limit'));
        await t.pumpAndSettle();
        await t.tap(find.text('5.0 GB'));
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 300)),
        );
        await t.pumpAndSettle();
        expect(deps.settings.mapsLimitMb, 5000);
        expect(find.text('4.0 MB of 5.0 GB'), findsOneWidget);
      },
    );

    testWidgets('Backup health tells the truth once signed in', (t) async {
      final sync = FakeSync()..lastSynced = DateTime(2026, 11, 5, 9, 30);
      final deps = AppDeps(
        backend: FakeBackend(),
        account: FakeAccount(
          session: const AccountSession(
            token: 't',
            accountId: 'a',
            username: 'maria',
          ),
        ),
        sync: sync,
      );
      t.view.physicalSize = const Size(412, 1600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(host(BackupHealthPage(deps: deps)));
      expect(find.textContaining('Backed up'), findsOneWidget);
      expect(
        find.textContaining('arrives in a later version'),
        findsOneWidget,
        reason: 'other servers only',
      );
      expect(find.textContaining('Accounts and sync'), findsNothing);
      sync.set(problem: 'No connection.');
      await t.pump();
      expect(find.textContaining('did not finish'), findsOneWidget);
    });

    testWidgets('the map credit is a quiet button that shows every source', (
      t,
    ) async {
      await t.pumpWidget(
        host(const Center(child: MapCreditsButton(raster: 'satellite'))),
      );
      expect(find.textContaining('OpenStreetMap'), findsNothing);
      expect(find.bySemanticsLabel('Map credits'), findsOneWidget);
      await t.tap(find.byType(MapCreditsButton));
      await t.pumpAndSettle();
      expect(find.textContaining('OpenStreetMap contributors'), findsOneWidget);
      expect(find.textContaining('EOxCloudless 2016'), findsOneWidget);
      expect(find.textContaining('USGS'), findsOneWidget);
      expect(mapCredits('topo').last.$2, contains('Terrain Tiles on AWS'));
      expect(mapCredits(null).length, 1);
    });
  });

  test('map areas are named from home, worked out on the phone', () {
    const home = MapArea(
      square: 'n48e002',
      usedMs: 0,
      pictureBytes: 0,
      mapBytes: 0,
      home: true,
    );
    const north = MapArea(
      square: 'n49e002',
      usedMs: 0,
      pictureBytes: 0,
      mapBytes: 0,
      home: false,
    );
    expect(home.nameFrom(home, imperial: true), 'Your home area');
    expect(north.nameFrom(home, imperial: true), 'About 70 mi north of home');
    expect(north.nameFrom(home, imperial: false), 'About 110 km north of home');
    // No home area yet: the square itself.
    expect(north.nameFrom(null, imperial: true), '49° N, 2° E');
  });
}
