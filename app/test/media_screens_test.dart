import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vector_map_tiles_pmtiles/vector_map_tiles_pmtiles.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/compose_page.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_haptics.dart';
import 'package:waypoint_app/feed_media.dart';
import 'package:waypoint_app/feed_screen.dart';
import 'package:waypoint_app/media_widgets.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/post_media.dart';
import 'package:waypoint_app/post_queue.dart';
import 'package:waypoint_app/privacy_page.dart';
import 'package:waypoint_app/route_show_page.dart';
import 'package:waypoint_app/social_service.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/track_map.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';
import 'support/fake_profile.dart';
import 'support/fake_social.dart';

const session = AccountSession(
  token: 'tok',
  accountId: 'acc1',
  username: 'maria',
);

/// The phone's picker, answering with what a test sets.
class PickerMedia implements MediaNative {
  Picked next = const Picked();
  final calls = <String>[];
  int nextVideo = 0;

  @override
  Future<Picked> pick({required int max, bool photosOnly = false}) async {
    calls.add('pick $max${photosOnly ? ' photos' : ''}');
    final p = next;
    next = const Picked();
    return p;
  }

  @override
  Future<List<Uint8List>> frames(
    String uri,
    int startMs,
    int endMs, {
    int count = 8,
    int height = 96,
  }) async => const [];

  @override
  Future<LocalMedia> prepareVideo(String uri, int startMs, int endMs) async {
    calls.add('prepare $startMs-$endMs');
    return LocalMedia(
      path: '/v/${nextVideo++}.mp4',
      kind: MediaKind.video,
      width: 720,
      height: 1280,
      durationMs: endMs - startMs,
      posterPath: '/v/p.jpg',
    );
  }

  @override
  Future<LocalMedia> fromImage(Uint8List png) async => const LocalMedia(
    path: '/m.jpg',
    kind: MediaKind.map,
    width: 4,
    height: 3,
  );
  @override
  Future<({String out, String cache})> dirs() async =>
      (out: '/tmp', cache: '/tmp');
  @override
  Future<void> clean(Set<String> keep, Duration olderThan) async {}
}

/// A media cache folder on this computer.
class _CacheFolder extends NoMedia {
  _CacheFolder(this.path);
  final String path;
  @override
  Future<({String out, String cache})> dirs() async =>
      (out: path, cache: path);
}

/// A server that has every item asked for.
class _EveryItem implements MediaHttp {
  @override
  Future<int> upload(
    String path,
    String mediaId,
    String postId,
    String token, {
    void Function(int sent, int total)? progress,
  }) async => 204;

  @override
  Future<int> download(
    String mediaId,
    String token,
    String toPath, {
    String? pass,
  }) async {
    await File(toPath).writeAsBytes(const [1, 2, 3]);
    return 200;
  }

  @override
  Future<int> delete(String mediaId, String token) async => 204;
}

LocalMedia photo(int i) =>
    LocalMedia(path: '/p/$i.jpg', kind: MediaKind.photo, width: 4, height: 5);

Future<({AppDeps d, FakeSocial s, PickerMedia m, FakeBackend b})> show(
  WidgetTester t,
  Widget Function(AppDeps) page,
) async {
  t.view.physicalSize = const Size(412, 915);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  final s = FakeSocial();
  final m = PickerMedia();
  final b = FakeBackend();
  final d = AppDeps(
    backend: b,
    account: FakeAccount(session: session),
    profile: FakeProfile(),
    social: s,
    mediaNative: m,
  );
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: Scaffold(body: page(d)),
    ),
  );
  await t.pumpAndSettle();
  return (d: d, s: s, m: m, b: b);
}

void main() {
  setUp(() {
    WpHaptics.played.clear();
    OfflineMap.loader = (_) => Future.error('no map file in tests');
  });
  tearDown(() => OfflineMap.loader = PmTilesVectorTileProvider.fromSource);

  test('a photo opened only part way is never kept', () async {
    final dir = Directory.systemTemp.createTempSync('wp-media');
    addTearDown(() => dir.deleteSync(recursive: true));
    var full = true;
    final b = FakeBackend()
      ..accountHandler = (method, args) {
        final out = File(args['out'] as String);
        if (full) {
          // The phone fills up part way through writing it.
          out.writeAsBytesSync(const [7, 7]);
          throw BackendError('media_write_failed');
        }
        out.writeAsBytesSync(List.filled(10, 7));
        return {'size': 10};
      };
    final cache = MediaCache(
      backend: b,
      native: _CacheFolder(dir.path),
      http: _EveryItem(),
      token: () => 'tok',
    );
    const item = PostMediaItem(
      id: '0123456789abcdef0123456789abcdef',
      key: 'k',
      kind: MediaKind.photo,
      width: 1,
      height: 1,
    );
    expect(await cache.file(item), isNull);
    expect(dir.listSync(), isEmpty);
    full = false;
    final opened = await cache.file(item);
    expect(opened!.lengthSync(), 10);
    expect(dir.listSync(), hasLength(1));
  });

  group('New post', () {
    testWidgets(
      'Post stays off until there are words or a photo; posting queues it and closes',
      (t) async {
        final w = await show(t, (d) => NewPostPage(deps: d));
        bool postOn() =>
            t
                .widget<AnimatedOpacity>(
                  find.ancestor(
                    of: find.text('Post'),
                    matching: find.byType(AnimatedOpacity),
                  ),
                )
                .opacity ==
            1;
        expect(postOn(), isFalse);
        await t.enterText(find.byType(TextField), 'First frost');
        await t.pump();
        expect(postOn(), isTrue);
        await t.tap(find.text('Post'));
        await t.pumpAndSettle();
        expect(w.s.log, contains('note First frost 0 followers'));
        expect(
          w.d.postQueue.posts,
          isEmpty,
          reason: 'sent, so nothing is waiting',
        );
        expect(WpHaptics.played, contains(WpHaptic.success));
      },
    );

    testWidgets('photos are added up to five, removed, and Add says Full', (
      t,
    ) async {
      final w = await show(t, (d) => NewPostPage(deps: d));
      w.m.next = Picked(photos: [for (var i = 0; i < 3; i++) photo(i)]);
      await t.tap(find.bySemanticsLabel('Add photos or a video'));
      await t.pumpAndSettle();
      expect(w.m.calls.last, 'pick 5');
      expect(find.text('3 of 5'), findsOneWidget);
      w.m.next = Picked(photos: [for (var i = 3; i < 7; i++) photo(i)]);
      await t.tap(find.bySemanticsLabel('Add photos or a video'));
      await t.pumpAndSettle();
      expect(
        w.m.calls.last,
        'pick 2',
        reason: 'the picker offers only the room left',
      );
      expect(find.text('5 of 5'), findsOneWidget);
      expect(
        find.bySemanticsLabel('Add photos or a video'),
        findsNothing,
        reason: 'full: no Add',
      );
      expect(find.text('Remove one to add another'), findsOneWidget);
      await t.tap(find.byTooltip('Remove').first);
      await t.pumpAndSettle();
      expect(find.text('4 of 5'), findsOneWidget);
    });

    testWidgets('one video per post; a long one asks which minute to keep', (
      t,
    ) async {
      final w = await show(t, (d) => NewPostPage(deps: d));
      w.m.next = const Picked(
        videos: [
          PickedVideo(
            uri: 'content://v1',
            durationMs: 134000,
            width: 1920,
            height: 1080,
          ),
          PickedVideo(
            uri: 'content://v2',
            durationMs: 20000,
            width: 1920,
            height: 1080,
          ),
        ],
      );
      await t.tap(find.bySemanticsLabel('Add photos or a video'));
      await t.pumpAndSettle();
      expect(
        find.text('A post has one video. The first one you chose was kept.'),
        findsOneWidget,
      );
      expect(find.text('Choose one minute'), findsOneWidget);
      expect(find.textContaining('of 02:14'), findsOneWidget);
      await t.tap(find.text('Use this minute'));
      await t.pumpAndSettle();
      expect(w.m.calls, contains('prepare 0-60000'));
      expect(find.text('1 of 5'), findsOneWidget);
      // With a video in, the picker is for photos only.
      await t.tap(find.bySemanticsLabel('Add photos or a video'));
      await t.pumpAndSettle();
      expect(w.m.calls.last, 'pick 4 photos');
    });

    testWidgets('leaving with words asks first; Keep editing stays', (t) async {
      await show(
        t,
        (d) => Navigator(
          onGenerateRoute: (_) =>
              MaterialPageRoute(builder: (_) => NewPostPage(deps: d)),
        ),
      );
      await t.enterText(find.byType(TextField), 'Hello');
      await t.tap(find.byTooltip('Close'));
      await t.pumpAndSettle();
      expect(find.text('Discard this post?'), findsOneWidget);
      await t.tap(find.text('Keep editing'));
      await t.pumpAndSettle();
      expect(find.text('New post'), findsOneWidget);
    });
  });

  group('in the Feed', () {
    FeedPost note(int photos) => FeedPost(
      id: 'n1',
      owner: 'jo',
      ownerAccountId: 'acc2',
      audience: Audience.followers,
      epoch: 1,
      createdMs: DateTime.now().millisecondsSinceEpoch,
      cheers: 1,
      cheered: false,
      comments: 0,
      mine: false,
      lock: PostLock.open,
      kind: 'note',
      note: SharedNote(
        text: 'First frost on the ridge',
        media: [
          for (var i = 0; i < photos; i++)
            PostMediaItem(
              id: '${'a' * 31}$i',
              key: 'k',
              kind: MediaKind.photo,
              width: 4,
              height: 5,
            ),
        ],
      ),
    );

    testWidgets(
      'a post of words and photos: one frame, the count and dots; New post is next to Search',
      (t) async {
        final s = FakeSocial()..posts = [note(3)];
        t.view.physicalSize = const Size(412, 915);
        t.view.devicePixelRatio = 1.0;
        addTearDown(t.view.reset);
        final d = AppDeps(
          backend: FakeBackend(),
          account: FakeAccount(session: session),
          profile: FakeProfile(),
          social: s,
          mediaNative: PickerMedia(),
        );
        await t.pumpWidget(
          MaterialApp(
            theme: buildTheme(WaypointColors.light, Brightness.light),
            home: Scaffold(body: FeedScreen(deps: d)),
          ),
        );
        // Photos load from files, which never arrive in a widget test: their spinner keeps going.
        for (var i = 0; i < 5; i++) {
          await t.pump(const Duration(milliseconds: 300));
        }
        expect(find.byTooltip('Search people'), findsOneWidget);
        expect(find.byTooltip('New post'), findsOneWidget);
        expect(find.byType(FeedNoteCard), findsOneWidget);
        expect(find.text('First frost on the ridge'), findsOneWidget);
        expect(find.text('1 / 3'), findsOneWidget);
        expect(find.byType(PageDots), findsOneWidget);
        final frame = t.widget<AspectRatio>(
          find
              .descendant(
                of: find.byType(PostMediaFrame),
                matching: find.byType(AspectRatio),
              )
              .first,
        );
        expect(
          frame.aspectRatio,
          closeTo(0.8, 0.001),
          reason: 'a tall photo sets the 4:5 frame',
        );
      },
    );

    testWidgets(
      'a post being sent shows progress and Cancel; a failed one says why and Retry',
      (t) async {
        final w = await show(t, (d) => FeedScreen(deps: d));
        final q = w.d.postQueue;
        q.posts.add(
          PendingPost(
            accountId: session.accountId,
            id: 'x',
            text: 'hi',
            media: [photo(0)],
            audience: Audience.followers,
            createdMs: 0,
          )..sending = true,
        );
        q.posts.add(
          PendingPost(
            accountId: session.accountId,
            id: 'y',
            text: 'hi',
            media: const [],
            audience: Audience.followers,
            createdMs: 0,
            error:
                'No connection. It sends by itself when you are back online.',
          ),
        );
        q.notifyListeners();
        await t.pump();
        expect(find.text('Posting'), findsOneWidget);
        expect(find.text('Sending photo 1 of 1'), findsOneWidget);
        expect(find.text('Cancel'), findsOneWidget);
        expect(find.text('Not posted yet'), findsOneWidget);
        expect(find.textContaining('No connection'), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);
      },
    );

    testWidgets(
      'a post waiting only for a connection says so and offers Try now',
      (t) async {
        final w = await show(t, (d) => FeedScreen(deps: d));
        w.d.postQueue.posts.add(
          PendingPost(
            accountId: session.accountId,
            id: 'z',
            text: 'hi',
            media: const [],
            audience: Audience.followers,
            createdMs: 0,
            error:
                'No connection. It sends by itself when you are back online.',
            offline: true,
          ),
        );
        w.d.postQueue.notifyListeners();
        await t.pump();
        expect(find.text('Waiting for a connection'), findsOneWidget);
        expect(
          find.text('It uploads when you are back online.'),
          findsOneWidget,
        );
        expect(find.text('Try now'), findsOneWidget);
        expect(find.text('Not posted yet'), findsNothing);
      },
    );

    test('frames keep to 4:5 and 16:9', () {
      MediaSlot s(int w, int h) => MediaSlot.item(
        PostMediaItem(
          id: 'a' * 32,
          key: 'k',
          kind: MediaKind.photo,
          width: w,
          height: h,
        ),
      );
      expect(frameAspect([s(9, 16)]), closeTo(0.8, 1e-9));
      expect(frameAspect([s(21, 9)]), closeTo(16 / 9, 1e-9));
      expect(frameAspect([s(4, 3)]), closeTo(4 / 3, 1e-9));
    });

    test('an activity frame: the map first, or a photo first when chosen; no route, photos only', () {
      final item = PostMediaItem(
        id: 'b' * 32,
        key: 'k',
        kind: MediaKind.photo,
        width: 4,
        height: 5,
      );
      final base = SharedActivity.of(
        sampleSummary(),
        route: [
          [(48.6, 2.1), (48.61, 2.09)],
        ],
      ).withMedia([item], const []);
      List<MediaSlot> slotsFor(RouteShow show) => activitySlots(
        SharedActivity.fromJson({...base.toJson(), 'show': show.toJson()}),
        dark: false,
      );
      expect(
        slotsFor(const RouteShow(kind: RouteShowKind.route)).first.isRoute,
        isTrue,
      );
      expect(
        slotsFor(const RouteShow(kind: RouteShowKind.route, photoFirst: true))
            .first
            .isRoute,
        isFalse,
      );
      expect(
        slotsFor(const RouteShow(kind: RouteShowKind.none))
            .every((s) => !s.isRoute),
        isTrue,
      );
    });
  });

  group('Route and map', () {
    testWidgets(
      'the choices redraw the preview; map styles step aside without a map',
      (t) async {
        final w = await show(
          t,
          (d) => RouteAndMapPage(deps: d, item: LogItem('a1', sampleSummary())),
        );
        expect(
          find.bySemanticsLabel(RegExp('Preview of your post')),
          findsOneWidget,
        );
        await t.tap(find.text('Route only'));
        await t.pumpAndSettle();
        expect(WpHaptics.played, contains(WpHaptic.select));
        // Styles are dimmed and do nothing for a route alone.
        final terrain = find.bySemanticsLabel('Map style Terrain');
        expect(
          t.getSemantics(terrain).flagsCollection.isEnabled.toString(),
          contains('isFalse'),
        );
        await t.tap(find.text('No route'));
        await t.pumpAndSettle();
        expect(find.text('Stats only'), findsOneWidget);
        await t.tap(find.text('Done'));
        await t.pumpAndSettle();
        expect(w.d.extras.of('a1').show.kind, RouteShowKind.none);
        expect(
          w.d.extras.defaultShow('run').kind,
          RouteShowKind.none,
          reason: 'remembered for the sport',
        );
      },
    );
  });

  group('privacy zones', () {
    testWidgets('the start and end choice is saved; no zones says so', (
      t,
    ) async {
      final w = await show(t, (d) => PrivacyZonesPage(deps: d));
      expect(find.textContaining('No zones yet'), findsOneWidget);
      await t.tap(find.text('400 m'));
      await t.pumpAndSettle();
      expect(w.d.privacy.endsM, 400);
      expect(w.b.prefs['privacy.ends'], '400.0');
      expect(find.textContaining('about 400 m'), findsOneWidget);
    });

    testWidgets('an area made for you is listed and can be forgotten, after a warning', (
      t,
    ) async {
      final w = await show(t, (d) => PrivacyZonesPage(deps: d));
      t.view.physicalSize = const Size(412, 2400);
      await t.pumpAndSettle();
      expect(find.text('MADE FOR YOU'), findsOneWidget);
      expect(find.text('None yet.'), findsOneWidget);
      w.b.places.areas.add({
        'id': 'area1',
        'kind': 'area',
        'lat': 48.6059,
        'lon': 2.0167,
        'made_ms': DateTime(2026, 11, 12).millisecondsSinceEpoch,
      });
      await w.d.privacy.load();
      await t.pumpAndSettle();
      expect(find.text('Area 1'), findsOneWidget);
      expect(find.textContaining('Made Nov 12, hides 300 m around'), findsOneWidget);
      await t.tap(find.text('Forget'));
      await t.pumpAndSettle();
      expect(find.text('Forget this area?'), findsOneWidget);
      expect(find.textContaining('which narrows the place down'), findsOneWidget);
      await t.tap(find.text('Keep'));
      await t.pumpAndSettle();
      expect(w.b.places.areas, hasLength(1), reason: 'kept');
      // A failure is said plainly, and the area stays.
      w.b.places.fail = true;
      await t.tap(find.text('Forget'));
      await t.pumpAndSettle();
      await t.tap(find.text('Forget').last);
      await t.pumpAndSettle();
      expect(find.text('Something went wrong. Try again.'), findsOneWidget);
      expect(w.b.places.areas, hasLength(1));
      w.b.places.fail = false;
      await t.tap(find.text('Forget'));
      await t.pumpAndSettle();
      await t.tap(find.text('Forget').last);
      await t.pumpAndSettle();
      expect(w.b.places.areas, isEmpty);
      expect(find.text('Area 1'), findsNothing);
    });
  });

  group('event meeting point', () {
    testWidgets('an event with a pin shows it with directions', (t) async {
      final e = ClubEvent(
        id: 'e1',
        clubId: 'c1',
        owner: 'jo',
        startsMs: DateTime.now()
            .add(const Duration(days: 1))
            .millisecondsSinceEpoch,
        endsMs: DateTime.now()
            .add(const Duration(days: 1, hours: 1))
            .millisecondsSinceEpoch,
        going: 2,
        mine: false,
        title: 'Saturday long run',
        place: 'Riverside bridge',
        pin: (48.6059, 2.0167),
      );
      expect(e.pin, (48.6059, 2.0167));
      expect(
        e.withGoing(3).pin,
        e.pin,
        reason: 'the pin survives updates to the event',
      );
    });
  });
}
