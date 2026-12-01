import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/post_media.dart';
import 'package:waypoint_app/post_queue.dart';
import 'package:waypoint_app/privacy_zones.dart';
import 'package:waypoint_app/profile_service.dart';
import 'package:waypoint_app/social_service.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';
import 'support/fake_profile.dart';
import 'social_service_test.dart' show SocialTransport, FakeCrypto;

/// A route that leaves home, goes out and comes back past home again.
List<(double, double)> loop({
  double lat = 48.60,
  double lon = 2.02,
  int n = 800,
}) => [
  for (var i = 0; i < n; i++)
    (
      lat + 0.01 * math.sin(i / n * 2 * math.pi),
      lon + 0.015 * (1 - math.cos(i / n * 2 * math.pi)),
    ),
];

/// Sending media: what reached the "server", in order with the JSON calls.
class FakeMediaHttp implements MediaHttp {
  FakeMediaHttp(this.calls);
  final List<String> calls;
  final stored = <String, Uint8List>{};
  final passes = <String, String?>{};
  int status = 204;

  @override
  Future<int> upload(
    String path,
    String mediaId,
    String postId,
    String token, {
    void Function(int sent, int total)? progress,
  }) async {
    calls.add('MEDIA $mediaId for $postId');
    if (status != 204) return status;
    final b = await File(path).readAsBytes();
    stored[mediaId] = b;
    progress?.call(b.length, b.length);
    return 204;
  }

  @override
  Future<int> download(
    String mediaId,
    String token,
    String toPath, {
    String? pass,
  }) async {
    passes[mediaId] = pass;
    final b = stored[mediaId];
    if (b == null) return 404;
    await File(toPath).writeAsBytes(b);
    return 200;
  }

  @override
  Future<int> delete(String mediaId, String token) async => 204;
}

class FakeMediaNative implements MediaNative {
  FakeMediaNative(this.dir);
  final String dir;
  @override
  Future<Picked> pick({required int max, bool photosOnly = false}) async =>
      const Picked();
  @override
  Future<List<Uint8List>> frames(
    String uri,
    int startMs,
    int endMs, {
    int count = 8,
    int height = 96,
  }) async => const [];
  @override
  Future<LocalMedia> prepareVideo(String uri, int startMs, int endMs) async =>
      throw UnimplementedError();
  @override
  Future<LocalMedia> fromImage(Uint8List png) async =>
      throw UnimplementedError();
  @override
  Future<({String out, String cache})> dirs() async => (out: dir, cache: dir);
  @override
  Future<void> clean(Set<String> keep, Duration olderThan) async {}
}

void main() {
  group('privacy zones', () {
    final home = (48.6000, 2.0200);
    final zone = PrivacyZone(id: 'z', lat: home.$1, lon: home.$2, radiusM: 400);

    test('no shared point lies inside a zone, and no line crosses one', () {
      for (var seed = 0; seed < 25; seed++) {
        final r = math.Random(seed);
        final track = loop(
          lat: 48.6 + r.nextDouble() * 0.002,
          n: 200 + r.nextInt(2000),
        );
        final zones = [
          zone,
          PrivacyZone(
            id: 'w',
            lat: track[track.length ~/ 3].$1,
            lon: track[track.length ~/ 3].$2,
            radiusM: 200 + r.nextInt(8) * 100.0,
          ),
        ];
        final pieces = privateRoute(track, circles: PlaceCircles([for (final z in zones) Circle(z.lat, z.lon, z.radiusM)], const []));
        for (final p in pieces) {
          expect(p.length, greaterThanOrEqualTo(2));
          for (final pt in p) {
            for (final z in zones) {
              expect(
                metresBetween(z.lat, z.lon, pt.$1, pt.$2),
                greaterThan(z.radiusM),
                reason: 'seed $seed',
              );
            }
          }
          for (var i = 1; i < p.length; i++) {
            for (final z in zones) {
              expect(
                Circle(z.lat, z.lon, z.radiusM).crossedBy(p[i - 1], p[i]),
                isFalse,
                reason: 'seed $seed',
              );
            }
          }
        }
      }
    });

    test('the start and end are kept out of the circles the core gives, and none means nothing', () {
      final track = loop(lat: 48.7, lon: 2.5);
      final start = track.first;
      final c = PlaceCircles([
        Circle(start.$1 + 0.0004, start.$2, 300),
        Circle(track.last.$1, track.last.$2 - 0.0004, 300),
      ], const ['a', 'b']);
      final a = privateRoute(track, circles: c);
      expect(a, isNotEmpty);
      for (final p in a) {
        for (final pt in p) {
          expect(c.circles.any((k) => k.contains(pt.$1, pt.$2)), isFalse);
        }
      }
      expect(privateRoute(track, circles: c).toString(), a.toString(), reason: 'the same gaps again');
      // Without circles nothing is shown (fail closed); with none to keep out of, all of it.
      expect(privateRoute(track, circles: null), isEmpty);
      expect(privateRoute(track, circles: const PlaceCircles([], [])).first.first, track.first);
    });

    test('a route that is all inside a zone shares nothing; thinning keeps each piece', () {
      final short = [for (var i = 0; i < 50; i++) (48.6 + i * 0.00001, 2.02)];
      expect(
        privateRoute(short, circles: PlaceCircles([for (final z in [zone]) Circle(z.lat, z.lon, z.radiusM)], const [])),
        isEmpty,
      );
      final long = loop(n: 5000);
      final pieces = privateRoute(
        long,
        circles: const PlaceCircles([], []),
        maxPoints: 400,
      );
      final n = pieces.fold<int>(0, (a, p) => a + p.length);
      expect(n, lessThanOrEqualTo(420));
    });

    test(
      'a saved zone comes back moved from the pin, and your pin is never kept',
      () async {
        // The core moves it (core/src/places, tested there); the app keeps what comes back.
        final b = FakeBackend();
        final store = PrivacyStore(b);
        final z = await store.add(home.$1, home.$2, 400);
        final moved = metresBetween(home.$1, home.$2, z.lat, z.lon);
        expect(moved, greaterThan(0));
        expect(z.radiusM, 400);
        expect(b.places.zones.single['lat'], isNot(home.$1));
        // It comes back after a restart, resized and removed as asked.
        final again = PrivacyStore(b);
        await again.load();
        expect(again.zones.single.id, z.id);
        await again.update(again.zones.single, radiusM: 5000);
        expect(
          again.zones.single.radiusM,
          zoneMaxM,
          reason: 'kept within the allowed sizes',
        );
        await again.setEnds(400);
        await again.remove(again.zones.single);
        final third = PrivacyStore(b);
        await third.load();
        expect(third.zones, isEmpty);
        expect(third.endsM, 400);
      },
    );
  });

  group('what a post carries', () {
    test(
      'photos, video, words and the Route and map choice read back the same',
      () {
        const poster = PostMediaItem(
          id: '11111111111111111111111111111111',
          key: 'k1',
          kind: MediaKind.poster,
          width: 720,
          height: 1280,
        );
        const video = PostMediaItem(
          id: '22222222222222222222222222222222',
          key: 'k2',
          kind: MediaKind.video,
          width: 720,
          height: 1280,
          durationMs: 42000,
          poster: poster,
        );
        const map = PostMediaItem(
          id: '33333333333333333333333333333333',
          key: 'k3',
          kind: MediaKind.map,
          width: 1200,
          height: 900,
          dark: true,
        );
        final a = SharedActivity.of(
          sampleSummary(),
          route: [
            [(48.6, 2.02), (48.61, 2.03)],
            [(48.62, 2.04), (48.63, 2.05)],
          ],
          show: const RouteShow(
            style: MapStyleChoice.terrain,
            photoFirst: true,
          ),
          text: 'Frosty',
        ).withMedia(const [video], const [map]);
        final back = SharedActivity.fromJson(
          jsonDecode(jsonEncode(a.toJson())) as Map<String, dynamic>,
        );
        expect(back.text, 'Frosty');
        expect(
          back.segments.length,
          2,
          reason: 'the gap between pieces stays a gap',
        );
        expect(back.media.single.poster!.id, poster.id);
        expect(back.media.single.durationMs, 42000);
        expect(back.show.style, MapStyleChoice.terrain);
        expect(back.show.photoFirst, isTrue);
        expect(back.mapFor(dark: true)!.id, map.id);
      },
    );

    test('No route sends none of the route', () {
      final a = SharedActivity.of(
        sampleSummary(),
        route: [loop(n: 20)],
        show: const RouteShow(kind: RouteShowKind.none),
      );
      final j = a.toJson();
      expect((j['track'] as List), isEmpty);
      expect(j.containsKey('segments'), isFalse);
      expect(
        a.routeHidden,
        isFalse,
        reason: 'it was a choice, not a route too short to share',
      );
    });

    test('a note keeps at most five items and ignores bad ids', () {
      final n = SharedNote.fromJson({
        'text': ' hi ',
        'media': [
          for (var i = 0; i < 7; i++)
            {
              'id': '${'a' * 31}$i',
              'key': 'k',
              'kind': 'photo',
              'w': 4,
              'h': 5,
            },
          {'id': 'not hex', 'key': 'k'},
        ],
      });
      expect(n.text, 'hi');
      expect(n.media.length, maxPostMedia);
    });

    test('an activity\'s photos and choice are kept on this phone per activity, and per sport', () async {
      final b = FakeBackend();
      final x = ExtrasStore(b);
      await x.load();
      await x.put(
        'a1',
        const ActivityExtras(
          media: [
            LocalMedia(
              path: '/p/1.jpg',
              kind: MediaKind.photo,
              width: 4,
              height: 5,
            ),
          ],
          show: RouteShow(kind: RouteShowKind.route),
          text: 'Words',
        ),
        sport: 'ride',
      );
      final y = ExtrasStore(b);
      await y.load();
      expect(y.of('a1').media.single.path, '/p/1.jpg');
      expect(y.of('a1').text, 'Words');
      expect(y.defaultShow('ride').kind, RouteShowKind.route);
      expect(y.defaultShow('run').kind, RouteShowKind.map);
      expect(y.paths, contains('/p/1.jpg'));
    });
  });

  group('sending', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('wp-media-'));
    tearDown(() => dir.deleteSync(recursive: true));

    ({ServerSocialService s, SocialTransport t, FakeBackend b, FakeMediaHttp h})
    make() {
      final t = SocialTransport();
      final c = FakeCrypto();
      final b = FakeBackend()
        ..accountHandler = (m, a) {
          if (m == 'account_media_seal') {
            final plain = File(a['in'] as String).readAsBytesSync();
            File(a['out'] as String)
                .writeAsBytesSync([...utf8.encode('SEALED:'), ...plain]);
            return {'key': 'key-${a['item']}', 'size': plain.length + 7};
          }
          return c.call(m, a);
        };
      final h = FakeMediaHttp(t.calls);
      final a = FakeAccount(
        session: const AccountSession(
          token: 'tok',
          accountId: 'acc1',
          username: 'maria',
        ),
      );
      final p = FakeProfile()
        ..keys['maria'] = const PersonKeys(
          username: 'maria',
          accountId: 'acc1',
          public: 'me',
          claim: 'claim-maria',
          check: KeyCheck.same,
        );
      final s = ServerSocialService(
        b,
        t,
        a,
        p,
        'srv.test',
        media: h,
        mediaNative: FakeMediaNative(dir.path),
      );
      return (s: s, t: t, b: b, h: h);
    }

    LocalMedia photo(String name) {
      final f = File('${dir.path}/$name.jpg')
        ..writeAsBytesSync(List.filled(100, 7));
      return LocalMedia(
        path: f.path,
        kind: MediaKind.photo,
        width: 4,
        height: 5,
      );
    }

    test(
      'a note sends every photo first, sealed, then the post with their keys',
      () async {
        final w = make();
        final sent = <List<LocalMedia>>[];
        await w.s.publishNote(
          '0123456789abcdef0123456789abcdef',
          'First frost',
          [photo('a'), photo('b')],
          Audience.anyone,
          onSent: sent.add,
        );
        final put = w.t.calls.indexOf('PUT /v1/posts/<id>');
        expect(w.t.calls.where((c) => c.startsWith('MEDIA')).length, 2);
        expect(
          w.t.calls.lastIndexWhere((c) => c.startsWith('MEDIA')),
          lessThan(put),
          reason: 'nothing is half-posted',
        );
        for (final b in w.h.stored.values) {
          expect(
            utf8.decode(b.take(7).toList()),
            'SEALED:',
            reason: 'the server gets only sealed bytes',
          );
        }
        final body = jsonDecode(
          utf8.decode(
            base64Decode(w.t.bodies['PUT /v1/posts/<id>']!['body'] as String),
          ),
        );
        expect(body['text'], 'First frost');
        final media = body['media'] as List;
        expect(media.length, 2);
        expect(media.first['key'], startsWith('key-'));
        expect(w.t.bodies['PUT /v1/posts/<id>']!['kind'], 'note');
        expect(sent.last.every((m) => m.sent != null), isTrue);
        // Every photo was sealed for the same post and the sealed copies were cleaned up.
        expect(
          w.t.calls
              .where((c) => c.startsWith('MEDIA'))
              .every((c) => c.endsWith('0123456789abcdef0123456789abcdef')),
          isTrue,
        );
        expect(dir.listSync().where((e) => e.path.contains('up-')), isEmpty);
      },
    );

    test(
      'sending again after a failure does not send what already arrived',
      () async {
        final w = make();
        var media = [photo('a'), photo('b')];
        w.h.status = 204;
        // The first photo arrives, then the connection fails.
        var n = 0;
        final orig = w.h;
        await expectLater(
          w.s.publishNote(
            '0123456789abcdef0123456789abcdef',
            '',
            media,
            Audience.anyone,
            onSent: (m) {
              media = m;
              if (++n == 1) orig.status = 500;
            },
          ),
          throwsA(isA<SocialException>()),
        );
        expect(media.first.sent, isNotNull);
        expect(media.last.sent, isNull);
        orig.status = 204;
        w.t.calls.clear();
        await w.s.publishNote(
          '0123456789abcdef0123456789abcdef',
          '',
          media,
          Audience.anyone,
        );
        expect(w.t.calls.where((c) => c.startsWith('MEDIA')).length, 1);
      },
    );

    test('a shared activity carries its photos, words and choice, with the route made private', () async {
      final w = make();
      final x = ExtrasStore(w.b);
      final privacy = PrivacyStore(w.b);
      w.s.extras = x;
      w.s.privacy = privacy;
      final s = sampleSummary();
      await privacy.add(s.track[30].$1, s.track[30].$2, 200);
      await x.put(
        'act1',
        ActivityExtras(
          media: [photo('p')],
          text: 'Ridge',
          show: const RouteShow(kind: RouteShowKind.route),
        ),
      );
      await w.s.share(LogItem('act1', s), Audience.anyone);
      final body = jsonDecode(
        utf8.decode(
          base64Decode(w.t.bodies['PUT /v1/posts/<id>']!['body'] as String),
        ),
      ) as Map<String, dynamic>;
      expect(body['text'], 'Ridge');
      expect((body['media'] as List).single['kind'], 'photo');
      expect(body['show']['kind'], 'route');
      final back = SharedActivity.fromJson(body);
      final z = privacy.zones.single;
      for (final p in back.pieces) {
        for (final pt in p) {
          expect(
            metresBetween(z.lat, z.lon, pt.$1, pt.$2),
            greaterThan(z.radiusM),
          );
        }
      }
      // Shared again (a new audience), the photo is not sent twice.
      w.t.calls.clear();
      await w.s.share(LogItem('act1', s), Audience.anyone);
      expect(w.t.calls.where((c) => c.startsWith('MEDIA')), isEmpty);
      // Only you: the post goes, and so do the photo's ids, so sharing again sends it afresh.
      await w.s.share(LogItem('act1', s), Audience.onlyYou);
      expect(x.of('act1').media.single.sent, isNull);
    });

    test(
      'a first share that makes an area and backs it up still carries the route, at the size for its audience (review M1, M5)',
      () async {
        final w = make();
        final privacy = PrivacyStore(w.b, account: () => 'acc-a');
        // The backup run reloads the places, as the real one does (markPulled).
        privacy.pull = () async {
          await privacy.markPulled();
          return true;
        };
        w.s.extras = ExtrasStore(w.b);
        w.s.privacy = privacy;
        final s = sampleSummary();
        await w.s.share(LogItem('act1', s), Audience.anyone);
        SharedActivity sent() => SharedActivity.fromJson(
          jsonDecode(
                utf8.decode(
                  base64Decode(
                    w.t.bodies['PUT /v1/posts/<id>']!['body'] as String,
                  ),
                ),
              )
              as Map<String, dynamic>,
        );
        expect(w.b.places.areas, isNotEmpty, reason: 'an area was made');
        expect(sent().pieces, isNotEmpty, reason: 'the route went with it');
        expect(w.b.places.uses.last, 'public', reason: 'Anyone: public sizes');
      },
    );

    test(
      'without its circles (or the zones) an activity is not shared at all',
      () async {
        // Independent review 2026-11-25, A5 and C1b: fail closed, nothing sent.
        final w = make();
        w.s.extras = ExtrasStore(w.b);
        w.s.privacy = PrivacyStore(w.b);
        w.b.places.fail = true;
        await expectLater(
          w.s.share(LogItem('act1', sampleSummary()), Audience.anyone),
          throwsA(isA<SocialException>()),
        );
        expect(w.t.calls.where((c) => c.startsWith('PUT /v1/posts')), isEmpty);
      },
    );

    test('a map picture drawn with older privacy settings is not sent (review #3)', () async {
      final w = make();
      final x = ExtrasStore(w.b);
      final privacy = PrivacyStore(w.b);
      w.s.extras = x;
      w.s.privacy = privacy;
      await privacy.ready();
      await x.put(
        'act1',
        ActivityExtras(
          show: const RouteShow(kind: RouteShowKind.map),
          maps: [photo('map-light'), photo('map-dark')],
          mapsStamp: 'v1|old',
        ),
      );
      await w.s.share(LogItem('act1', sampleSummary()), Audience.anyone);
      final body = jsonDecode(
        utf8.decode(
          base64Decode(w.t.bodies['PUT /v1/posts/<id>']!['body'] as String),
        ),
      ) as Map<String, dynamic>;
      expect(body['maps'], isNull, reason: 'left out, not sent');
      // Drawn again now, with today's settings (the screen asks for the circles, then draws):
      // the pictures drawn with the app's circles go only to followers; a post anyone can read
      // takes only those drawn with its larger circles (ADR 0032 follow-up).
      final track = sampleSummary().track;
      await privacy.circlesFor('act1', track);
      final pc = await privacy.circlesFor(
        'act1',
        track,
        use: 'public',
        minM: SharedActivity.hiddenEnds,
      );
      Map<String, dynamic> lastPost() =>
          jsonDecode(
                utf8.decode(
                  base64Decode(w.t.bodies['PUT /v1/posts/<id>']!['body'] as String),
                ),
              )
              as Map<String, dynamic>;
      await x.put(
        'act1',
        ActivityExtras(
          show: const RouteShow(kind: RouteShowKind.map),
          maps: [photo('map-light'), photo('map-dark')],
          mapsStamp: 'v3|app-only',
        ),
      );
      await w.s.share(LogItem('act1', sampleSummary()), Audience.anyone);
      expect(lastPost()['maps'], isNull, reason: 'no pictures drawn with the public circles');
      await x.put(
        'act1',
        ActivityExtras(
          show: const RouteShow(kind: RouteShowKind.map),
          maps: [photo('map-light'), photo('map-dark')],
          mapsStamp: (await privacy.circlesFor('act1', track))!.stamp,
          publicMaps: [photo('public-light'), photo('public-dark')],
          publicMapsStamp: pc!.stamp,
        ),
      );
      await w.s.share(LogItem('act1', sampleSummary()), Audience.anyone);
      expect(lastPost()['maps'], isNotNull);
      expect(
        x.of('act1').publicMaps.every((m) => m.sent != null),
        isTrue,
        reason: 'the public pair was sent and noted',
      );
      expect(x.of('act1').maps.every((m) => m.sent == null), isTrue, reason: 'the app pair was not');
    });

    test('a picture drawn before a zone moved to another spot at the same size is not sent', () async {
      // Review of a380b70 (1): the stamp held each circle's size but not where it is, so a zone
      // moved along the route at the same size still matched, and the old picture showed what
      // the new zone hides.
      final w = make();
      final x = ExtrasStore(w.b);
      final privacy = PrivacyStore(w.b);
      w.s.extras = x;
      w.s.privacy = privacy;
      await privacy.ready();
      final track = sampleSummary().track;
      final away = await privacy.add(46.5, 7.5, 400);
      final drawn = await privacy.circlesFor(
        'act1',
        track,
        use: 'public',
        minM: SharedActivity.hiddenEnds,
      );
      await x.put(
        'act1',
        ActivityExtras(
          show: const RouteShow(kind: RouteShowKind.map),
          publicMaps: [photo('public-light'), photo('public-dark')],
          publicMapsStamp: drawn!.stamp,
        ),
      );
      await privacy.remove(away);
      final mid = track[track.length ~/ 2];
      await privacy.add(mid.$1, mid.$2, 400);
      await w.s.share(LogItem('act1', sampleSummary()), Audience.anyone);
      final body = jsonDecode(
        utf8.decode(
          base64Decode(w.t.bodies['PUT /v1/posts/<id>']!['body'] as String),
        ),
      ) as Map<String, dynamic>;
      expect(body['maps'], isNull, reason: 'drawn with other circles: left out');
    });

    test('the public pair of map pictures is kept with its stamp', () {
      final x = ActivityExtras(
        publicMaps: [photo('public-light')],
        publicMapsStamp: 'v3|a|300',
      );
      final back = ActivityExtras.fromJson(x.toJson());
      expect(back.publicMaps.single.path, x.publicMaps.single.path);
      expect(back.publicMapsStamp, 'v3|a|300');
      expect(back.isEmpty, isFalse);
    });

    test('a full media space is said plainly', () async {
      final w = make();
      w.h.status = 507;
      await expectLater(
        w.s.publishNote('0123456789abcdef0123456789abcdef', '', [
          photo('a'),
        ], Audience.anyone),
        throwsA(
          isA<SocialException>().having(
            (e) => e.message,
            'message',
            contains('full'),
          ),
        ),
      );
      expect(w.t.calls, isNot(contains('PUT /v1/posts/<id>')));
    });

    test(
      'the queue sends in the background, keeps a failed post and retries it',
      () async {
        final w = make();
        final q = PostQueue(w.b, w.s, retryEvery: const Duration(hours: 1));
        await q.load();
        var arrived = 0;
        q.onSent = () => arrived++;
        w.h.status = 500;
        await q.add('Track night', [photo('a')], Audience.anyone);
        await q.run();
        expect(q.posts.single.error, isNotNull);
        expect(
          w.b.prefs['posts.pending'],
          contains('Track night'),
          reason: 'it survives closing the app',
        );
        w.h.status = 204;
        await q.retry(q.posts.single);
        expect(q.posts, isEmpty);
        expect(arrived, 1);
        expect(w.b.prefs['posts.pending'], '');
      },
    );

    test('a cancelled post is never posted', () async {
      final w = make();
      final q = PostQueue(w.b, w.s);
      await q.load();
      await q.add('Never', [photo('a'), photo('b')], Audience.anyone);
      // Cancel at once: it stops before the next item.
      await q.cancel(q.posts.single);
      await q.run();
      expect(w.t.calls, isNot(contains('PUT /v1/posts/<id>')));
    });

    test('media opens from the cache with its key, once', () async {
      final w = make();
      await w.s.publishNote('0123456789abcdef0123456789abcdef', '', [
        photo('a'),
      ], Audience.anyone);
      final body = jsonDecode(
        utf8.decode(
          base64Decode(w.t.bodies['PUT /v1/posts/<id>']!['body'] as String),
        ),
      );
      final item = PostMediaItem.fromJson((body['media'] as List).single)!;
      var opened = 0;
      final inner = w.b.accountHandler!;
      w.b.accountHandler = (m, a) {
        if (m == 'account_media_open') {
          opened++;
          final sealed = File(a['in'] as String).readAsBytesSync();
          File(a['out'] as String).writeAsBytesSync(sealed.skip(7).toList());
          return {'size': sealed.length - 7};
        }
        return inner(m, a);
      };
      final cache = MediaCache(
        backend: w.b,
        native: FakeMediaNative(dir.path),
        http: w.h,
        token: () => 'tok',
        pass: (id) async => id == item.id ? 'pass-1' : null,
      );
      final f1 = await cache.file(item);
      // The pass for a followers-only post of a private follow goes with the fetch.
      expect(w.h.passes[item.id], 'pass-1');
      final f2 = await cache.file(item);
      expect(f1!.readAsBytesSync(), List.filled(100, 7));
      expect(f2!.path, f1.path);
      expect(opened, 1);
      // Something this phone may not see (or that was deleted) is simply not there.
      final gone = await cache.file(
        const PostMediaItem(
          id: 'ffffffffffffffffffffffffffffffff',
          key: 'k',
          kind: MediaKind.photo,
          width: 1,
          height: 1,
        ),
      );
      expect(gone, isNull);
    });
  });
}
