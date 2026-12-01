import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_map_tiles/vector_map_tiles.dart';
import 'package:waypoint_app/format.dart';
import 'package:waypoint_app/map_regions.dart';
import 'package:waypoint_app/world_tiles.dart';

/// A map file on the phone that has tiles up to [maxZoom], except those listed as missing.
class FakeFile extends VectorTileProvider {
  FakeFile(this.name, {this.maxZoom = 14, this.missing = const {}});
  final String name;
  final int maxZoom;
  final Set<String> missing;
  final asked = <String>[];

  @override
  int get maximumZoom => maxZoom;
  @override
  int get minimumZoom => 0;
  @override
  TileOffset get tileOffset => TileOffset.DEFAULT;

  @override
  Future<Uint8List> provide(TileIdentity t) async {
    final id = '${t.z}/${t.x}/${t.y}';
    asked.add(id);
    if (missing.contains(id)) {
      throw ProviderException(message: 'none', retryable: Retryable.none);
    }
    return Uint8List.fromList('$name $id'.codeUnits);
  }
}

MapRegion square(double lat, double lon) => MapRegion(
  name: 'auto',
  path: '/m',
  minLat: lat,
  minLon: lon,
  maxLat: lat + 1,
  maxLon: lon + 1,
  minZoom: 0,
  maxZoom: 14,
  bytes: 1,
);

String text(Uint8List b) => String.fromCharCodes(b);

void main() {
  // Zoom 10 tiles: one inside the square at 48 N 2 E, one far away.
  final inside = TileIdentity(10, 519, 353);
  final faraway = TileIdentity(10, 301, 385);

  test('tile bounds are where they should be', () {
    final b = tileBounds(10, 519, 353);
    expect(b.west, closeTo(2.46, 0.01));
    expect(b.east, closeTo(2.81, 0.01));
    expect(b.north, greaterThan(b.south));
    expect(b.south, greaterThan(48));
    expect(b.north, lessThan(49));
  });

  test(
    'a tile on this phone is used first, even with the server there',
    () async {
      final file = FakeFile('file');
      final served = <String>[];
      final p = WorldTileProvider(
        local: [(square(48, 2), file)],
        fetch: (z, x, y) async {
          served.add('$z/$x/$y');
          return Uint8List.fromList('server'.codeUnits);
        },
      );
      expect(text(await p.provide(inside)), 'file 10/519/353');
      expect(served, isEmpty);
      // Elsewhere in the world the server fills in: no edge.
      expect(text(await p.provide(faraway)), 'server');
      expect(served, ['10/301/385']);
      expect(file.asked, [
        '10/519/353',
      ], reason: 'the file is not asked outside its area');
    },
  );

  test(
    'a gap at the edge of a file and closer zooms go to the server',
    () async {
      final file = FakeFile('file', missing: {'10/519/353'});
      final p = WorldTileProvider(
        local: [(square(48, 2), file)],
        fetch: (z, x, y) async => Uint8List.fromList('server $z'.codeUnits),
      );
      expect(text(await p.provide(inside)), 'server 10');
      expect(p.maximumZoom, WorldTileProvider.worldMaxZoom);
    },
  );

  test(
    'offline, places with no file have no tile, and nothing is fetched',
    () async {
      final p = WorldTileProvider(local: [(square(48, 2), FakeFile('file'))]);
      expect(text(await p.provide(inside)), 'file 10/519/353');
      await expectLater(p.provide(faraway), throwsA(isA<ProviderException>()));
      expect(p.maximumZoom, 14);
    },
  );

  test(
    'no map at all in a place is a plain miss, not an error to retry',
    () async {
      final p = WorldTileProvider(
        local: const [],
        fetch: (z, x, y) async => null,
      );
      await expectLater(
        p.provide(faraway),
        throwsA(
          isA<ProviderException>().having(
            (e) => e.retryable,
            'retry',
            Retryable.none,
          ),
        ),
      );
    },
  );

  test('tile addresses, and the account only for an older server', () {
    final o = OnlineMaps(Uri.parse('https://waypoint.example.org'));
    expect(
      o.template('topo'),
      'https://waypoint.example.org/v1/tiles/topo/{z}/{x}/{y}',
    );
    expect(
      o.headers,
      isEmpty,
      reason: 'a current server is asked with no account',
    );
    final older = OnlineMaps(
      Uri.parse('https://old.example.org'),
      token: 'tok',
    );
    expect(older.headers, {'Authorization': 'Bearer tok'});
  });

  test('the chosen map layer is saved and comes back', () {
    final saved = <String, String>{};
    final s = Settings()..persist = (k, v) => saved[k] = v;
    expect(s.mapLayer, 0);
    s.mapLayer = 2;
    s.mapLayer = 7;
    expect(saved, {'maplayer': '2'});
    expect((Settings()..restore(saved)).mapLayer, 2);
    expect((Settings()..restore({'maplayer': '9'})).mapLayer, 2);
  });
}
