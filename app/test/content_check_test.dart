import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/compose_page.dart';
import 'package:waypoint_app/content_checks.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/post_media.dart';
import 'package:waypoint_app/post_queue.dart';
import 'package:waypoint_app/safety_sheets.dart';
import 'package:waypoint_app/social_service.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';
import 'support/fake_social.dart';

LocalMedia photo(String path) => LocalMedia(path: path, kind: MediaKind.photo, width: 4, height: 3);

void main() {
  test('each photo is checked once while the app runs, and a shown one stays shown', () async {
    final b = FakeBackend()..explicitPaths.add('/x/bad.jpg');
    final c = ContentChecks(b);
    expect(await c.explicit('m1', '/x/bad.jpg'), isTrue);
    expect(await c.explicit('m1', '/x/bad.jpg'), isTrue);
    expect(await c.explicit('m2', '/x/fine.jpg'), isFalse);
    expect(b.checkedPaths, ['/x/bad.jpg', '/x/fine.jpg'], reason: 'once each');
    expect(c.shown('m1'), isFalse);
    c.show('m1');
    expect(c.shown('m1'), isTrue);
  });

  test('new bytes under a known id are checked again, and "show anyway" does not carry (L1)', () async {
    final dir = Directory.systemTemp.createTempSync('wp_l1_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final f = File('${dir.path}/m1.jpg')..writeAsBytesSync(List.filled(10, 1));
    final b = FakeBackend();
    final c = ContentChecks(b);
    expect(await c.explicit('m1', f.path), isFalse);
    expect(await c.explicit('m1', f.path), isFalse);
    expect(b.checkedPaths.length, 1, reason: 'the same file is checked once');
    c.show('m1');
    expect(c.shown('m1', f.path), isTrue);
    // The cache was trimmed and the id fetched again, now with other bytes.
    f.writeAsBytesSync(List.filled(20, 2));
    b.explicitPaths.add(f.path);
    expect(c.shown('m1', f.path), isFalse, reason: 'the choice was about the old bytes');
    expect(await c.explicit('m1', f.path), isTrue, reason: 'not the old "clean" answer');
    expect(b.checkedPaths.length, 2);
    expect(c.anyFlagged(['m1']), isTrue);
  });

  test('a file the check cannot read is blurred, and tried again next time (M4)', () async {
    final b = FakeBackend()..unreadablePaths.add('/x/odd.png');
    final c = ContentChecks(b);
    expect(await c.explicit('m1', '/x/odd.png'), isTrue, reason: 'blurred, not shown plainly');
    expect(await c.explicit('m1', '/x/odd.png'), isTrue);
    expect(b.checkedPaths, ['/x/odd.png', '/x/odd.png'], reason: 'a failure is not kept');
    expect(c.anyFlagged(['m1']), isFalse, reason: 'unreadable is not "found explicit"');
    b.unreadablePaths.clear();
    expect(await c.explicit('m1', '/x/odd.png'), isFalse, reason: 'readable again: checked again');
  });

  test('what the check found explicit is known by id, and listeners are told (L7)', () async {
    final b = FakeBackend()..explicitPaths.add('/x/bad.jpg');
    final c = ContentChecks(b);
    var told = 0;
    c.addListener(() => told++);
    await c.explicit('m2', '/x/fine.jpg');
    expect(told, 0);
    await c.explicit('m1', '/x/bad.jpg');
    expect(told, 1);
    expect(c.anyFlagged(['m0', 'm1']), isTrue);
    expect(c.anyFlagged(['m2']), isFalse);
  });

  test('a video is checked at four frames when viewing, once (H1)', () async {
    final b = FakeBackend()..videoFound['/x/clip.mp4'] = 'nudity';
    final c = ContentChecks(b);
    expect(await c.video('v1', '/x/clip.mp4'), isTrue);
    expect(await c.video('v1', '/x/clip.mp4'), isTrue);
    expect(await c.video('v2', '/x/fine.mp4'), isFalse);
    expect(b.videoChecks, ['/x/clip.mp4 4 true false', '/x/fine.mp4 4 true false']);
    b.unreadablePaths.add('/x/broken.mp4');
    expect(await c.video('v3', '/x/broken.mp4'), isTrue, reason: 'frames that cannot be read: blurred');
  });

  group('before posting', () {
    Future<bool?> run(WidgetTester t, FakeBackend b, List<LocalMedia> media, {String? tap}) async {
      t.view.physicalSize = const Size(412, 915);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      final d = AppDeps(backend: b);
      bool? answer;
      var done = false;
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (c) => TextButton(
                onPressed: () async {
                  answer = await checkBeforePosting(c, d, media);
                  done = true;
                },
                child: const Text('Post'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('Post'));
      await t.pumpAndSettle();
      if (tap != null) {
        expect(find.text('This photo may not be for everyone'), findsOneWidget);
        await t.ensureVisible(find.text(tap));
        await t.pumpAndSettle();
        await t.tap(find.text(tap));
        await t.pumpAndSettle();
      }
      expect(done, isTrue);
      return answer;
    }

    testWidgets('normal photos go out with no question', (t) async {
      final b = FakeBackend();
      expect(await run(t, b, [photo('/a.jpg'), photo('/b.jpg')]), isFalse);
      expect(find.text('This photo may not be for everyone'), findsNothing);
      expect(b.checkedPaths, ['/a.jpg', '/b.jpg']);
    });

    testWidgets('a photo that may be explicit is posted marked sensitive, or not at all', (t) async {
      final b = FakeBackend()..explicitPaths.add('/b.jpg');
      expect(await run(t, b, [photo('/a.jpg'), photo('/b.jpg')], tap: 'Post it marked sensitive'), isTrue);
      expect(await run(t, b, [photo('/b.jpg')], tap: 'Choose another photo'), isNull);
      expect(await run(t, b, [photo('/b.jpg')], tap: 'Cancel'), isNull);
    });

    testWidgets('a photo that may show violence gets the same choice, in its own words', (t) async {
      final b = FakeBackend()..violentPaths.add('/c.jpg');
      expect(await run(t, b, [photo('/c.jpg')], tap: 'Post it marked sensitive'), isTrue);
      expect(b.checkedPaths, ['/c.jpg'], reason: 'nudity first');
      expect(b.violenceCheckedPaths, ['/c.jpg']);
    });

    testWidgets('a video is checked at frames through it, not only its still (H1)', (t) async {
      final b = FakeBackend()..videoFound['/v.mp4'] = 'violence';
      const clip = LocalMedia(path: '/v.mp4', kind: MediaKind.video, width: 16, height: 9, posterPath: '/v.webp');
      expect(await run(t, b, [clip], tap: 'Post it marked sensitive'), isTrue);
      expect(b.checkedPaths, ['/v.webp'], reason: 'the still as before');
      expect(b.videoChecks, ['/v.mp4 8 true true'], reason: 'and eight frames, for both');
    });

    testWidgets('a photo the check cannot read is not held back when posting', (t) async {
      final b = FakeBackend()..unreadablePaths.add('/a.jpg');
      expect(await run(t, b, [photo('/a.jpg')]), isFalse);
    });

    testWidgets('the warning names what was found', (t) async {
      final b = FakeBackend()..violentPaths.add('/c.jpg');
      final d = AppDeps(backend: b);
      t.view.physicalSize = const Size(412, 915);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (c) => TextButton(
                onPressed: () => checkBeforePosting(c, d, [photo('/c.jpg')]),
                child: const Text('Post'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('Post'));
      await t.pumpAndSettle();
      expect(find.textContaining('graphic violence or a serious injury'), findsOneWidget);
      expect(find.textContaining('nudity'), findsNothing);
    });
  });

  test('the mark travels with the post: queue, note body and what viewers read', () async {
    final s = FakeSocial();
    final q = PostQueue(FakeBackend(), s, retryEvery: const Duration(hours: 1));
    await q.add('hello', const [], Audience.followers, sensitive: true);
    final saved = PendingPost.fromJson(q.posts.first.toJson())!;
    expect(saved.sensitive, isTrue);
    await q.run();
    expect(s.log.last, 'note hello 0 followers sensitive');
    final note = SharedNote.fromJson(const SharedNote(text: 'hi', sensitive: true).toJson());
    expect(note.sensitive, isTrue);
    expect(SharedNote.fromJson(const SharedNote(text: 'hi').toJson()).sensitive, isFalse);
  });

  test('the mark is kept with the activity, so a later share keeps it (M3)', () {
    final x = ActivityExtras.fromJson(const ActivityExtras(sensitive: true).toJson());
    expect(x.sensitive, isTrue);
    expect(x.isEmpty, isFalse);
    expect(ActivityExtras.fromJson(const ActivityExtras().toJson()).sensitive, isFalse);
    expect(x.copyWith(text: 'hi').sensitive, isTrue);
  });

  test('a report sends the phone check only for sexual and violence reasons with photos', () async {
    final d = AppDeps(backend: FakeBackend());
    expect(await reportCheck(d, 'spam', const []), isNull);
    expect(await reportCheck(d, 'danger', const []), isNull, reason: 'nothing to check');
    expect(await reportCheck(d, 'child', const []), isNull, reason: 'never automated');
  });
}
