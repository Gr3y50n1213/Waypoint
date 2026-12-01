import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/feed_screen.dart';
import 'package:waypoint_app/post_media.dart';
import 'package:waypoint_app/post_queue.dart';
import 'package:waypoint_app/social_service.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';
import 'support/fake_profile.dart';
import 'support/fake_social.dart';
import 'social_screens_test.dart' show session;

/// A post is one post: changing a shared activity updates its post, never makes a second, and
/// the Feed shows it once (owner, 2026-11-19).
void main() {
  const start = 1767254400000;

  SharedActivity act(String name) => SharedActivity(
    name: name,
    sport: 'run',
    startMs: start,
    distanceM: 10200,
    movingS: 3100,
    elapsedS: 3100,
    ascentM: 0,
    avgHr: null,
    maxHr: null,
    efforts: 0,
    track: const [],
  );

  FeedPost mine(String id, String name) => FeedPost(
    id: id,
    owner: 'maria',
    ownerAccountId: 'acc1',
    audience: Audience.followers,
    epoch: 1,
    createdMs: start + 4000000,
    cheers: 0,
    cheered: false,
    comments: 0,
    mine: true,
    lock: PostLock.open,
    activity: act(name),
  );

  ({FakeBackend b, FakeSocial s, PostQueue q}) queue() {
    final b = FakeBackend()..items['a1'] = sampleSummary(startMs: start);
    final s = FakeSocial();
    final q = PostQueue(b, s, retryEvery: const Duration(days: 1))
      ..extras = ExtrasStore(b);
    return (b: b, s: s, q: q);
  }

  group('on a phone two people share (independent review 2026-11-25, A1)', () {
    test('a waiting post goes out only as the account that wrote it', () async {
      final b = FakeBackend()..items['a1'] = sampleSummary(startMs: start);
      final s = FakeSocial()..available = false;
      var who = 'acc-a';
      final q = PostQueue(
        b,
        s,
        retryEvery: const Duration(days: 1),
        account: () => who,
      )..extras = ExtrasStore(b);
      await q.add(
        'my morning run',
        const [],
        Audience.followers,
        activityId: 'a1',
      );
      await q.add('a note', const [], Audience.followers);
      expect(q.mine, hasLength(2));
      // A signs out; B signs in on the same phone.
      who = 'acc-b';
      s.available = true;
      await q.run();
      expect(
        s.log.where((l) => l.startsWith('share') || l.startsWith('note')),
        isEmpty,
        reason: "A's posts are never sent as B",
      );
      expect(
        q.mine,
        isEmpty,
        reason: "B's Feed shows none of A's waiting posts",
      );
      expect(q.posts, hasLength(2), reason: 'kept for A');
      // A new post by B does not replace A's waiting post of the same activity.
      await q.add(
        'b posts it too',
        const [],
        Audience.followers,
        activityId: 'a1',
      );
      // B's own post goes out at once, as B; A's two still wait.
      await q.run();
      expect(s.log.where((l) => l.startsWith('share a1')), hasLength(1));
      expect(q.posts.map((p) => p.accountId), ['acc-a', 'acc-a']);
      // A comes back: A's posts go out, as A.
      who = 'acc-a';
      await q.run();
      expect(s.log.where((l) => l.startsWith('share a1')), hasLength(2));
      expect(s.log.where((l) => l.startsWith('note a note')), hasLength(1));
      expect(q.posts, isEmpty);
    });

    test('posts kept before accounts were noted belong to whoever is signed in when read', () async {
      final b = FakeBackend()
        ..prefs['posts.pending'] =
            '[{"id":"0123456789abcdef0123456789abcdef","text":"old","media":[],"audience":"followers","created":1}]';
      final s = FakeSocial()..available = false;
      final q = PostQueue(b, s, account: () => 'acc-a');
      await q.load();
      expect(q.posts.single.accountId, 'acc-a');
      expect(b.prefs['posts.pending'], contains('"account":"acc-a"'));
    });
  });

  group('the post queue', () {
    test(
      'two changes to one activity wait as one post, under one id',
      () async {
        final (:b, :s, :q) = queue();
        s.available = false;
        await q.add('first', const [], Audience.followers, activityId: 'a1');
        final id = q.posts.single.id;
        await q.add('second', const [], Audience.followers, activityId: 'a1');
        expect(q.posts, hasLength(1));
        expect(q.posts.single.id, id);
        expect(q.posts.single.text, 'second');
        s.available = true;
        await pumpEventQueue();
        await q.run();
        expect(q.posts, isEmpty);
        expect(s.log.where((l) => l.startsWith('share a1')), hasLength(1));
        // A first share goes under the waiting post's own id: a try whose reply was lost and
        // the next try are the same post.
        expect(s.postOf('a1'), id);
        expect(b.items, contains('a1'));
      },
    );

    test('a change made while the same activity is sending goes up in the same run', () async {
      final (:b, :s, :q) = queue();
      final gate = s.shareGate = Completer<void>();
      final first = q.add('first', const [], Audience.followers, activityId: 'a1');
      await pumpEventQueue();
      expect(q.posts.single.sending, isTrue);
      // Changed while it goes up: kept beside the one sending, not merged into it.
      await q.add('second', const [], Audience.followers, activityId: 'a1');
      expect(q.posts, hasLength(2));
      // The run already going (run() hands it back while it lasts) must take the change too.
      final going = q.run();
      gate.complete();
      s.shareGate = null;
      await first;
      await going;
      expect(q.posts, isEmpty, reason: 'no wait for another trigger');
      expect(s.log.where((l) => l.startsWith('share a1')), hasLength(2));
    });

    test('a change waits only for an activity that is shared', () async {
      final (:b, :s, :q) = queue();
      s.available = false;
      await q.update('a1');
      expect(q.posts, isEmpty, reason: 'only you can see it: no post');
      s.shared['a1'] = ('p1', Audience.followers);
      await q.update('a1');
      expect(q.posts.single.activityId, 'a1');
      expect(q.posts.single.audience, Audience.followers);
      s.available = true;
      await pumpEventQueue();
      await q.run();
      expect(s.postOf('a1'), 'p1', reason: 'the same post, updated');
    });

    test('a split keeps one post, now of the first part', () async {
      final (:b, :s, :q) = queue();
      s.shared['a1'] = ('p1', Audience.followers);
      final parts = await b.split('a1', start + 1000000);
      await q.replaced(['a1'], parts.first);
      await q.run();
      expect(s.postOf(parts.first), 'p1');
      expect(s.postOf('a1'), isNull);
      expect(s.postOf(parts.last), isNull);
      expect(s.log, contains('share ${parts.first} followers'));
    });

    test(
      'joining two shared activities keeps one post and takes the other down',
      () async {
        final (:b, :s, :q) = queue();
        b.items['a2'] = sampleSummary(startMs: start + 5000000);
        s.shared['a1'] = ('p1', Audience.followers);
        s.shared['a2'] = ('p2', Audience.followers);
        final joined = await b.merge('a1', 'a2');
        await q.replaced(['a1', 'a2'], joined);
        await q.run();
        expect(s.postOf(joined), 'p1');
        expect(s.log, contains('withdraw a2'));
        expect(s.shared.values.map((v) => v.$1), ['p1']);
      },
    );
  });

  test('a share whose reply was lost waits under the id it already used', () async {
    final (:b, :s, :q) = queue();
    s.available = false;
    const used = '0123456789abcdef0123456789abcdef';
    await q.add('', const [], Audience.followers, activityId: 'a1', postId: used);
    expect(q.posts.single.id, used);
    s.available = true;
    await pumpEventQueue();
    await q.run();
    expect(s.postOf('a1'), used, reason: 'the same post, not a second one');
  });

  test('a joined post that could not be taken down is taken down at the next run', () async {
    final (:b, :s, :q) = queue();
    b.items['a2'] = sampleSummary(startMs: start + 5000000);
    s.shared['a1'] = ('p1', Audience.followers);
    s.shared['a2'] = ('p2', Audience.followers);
    final joined = await b.merge('a1', 'a2');
    s.failNext = const SocialException('Cannot reach the server.', offline: true);
    await q.replaced(['a1', 'a2'], joined);
    await q.run();
    // The first try failed; the run after it took the post down.
    expect(s.log.where((l) => l == 'withdraw a2'), hasLength(2));
    expect(s.postOf('a2'), isNull);
    expect(s.shared.values.map((v) => v.$1), ['p1']);
    expect((await b.prefsGet())['posts.takedown'] ?? '', isEmpty, reason: 'nothing left owed');
  });

  group('the Feed', () {
    Future<AppDeps> show(WidgetTester t, FakeSocial s, FakeBackend b) async {
      t.view.physicalSize = const Size(520, 1400);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      final d = AppDeps(
        backend: b,
        account: FakeAccount(session: session),
        profile: FakeProfile(),
        social: s,
      );
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: Scaffold(body: FeedScreen(deps: d)),
        ),
      );
      await t.pumpAndSettle();
      return d;
    }

    testWidgets(
      'a shared activity being updated shows once, with how it goes on its card',
      (t) async {
        final b = FakeBackend()
          ..items['a1'] = sampleSummary(name: 'Bridge loop', startMs: start);
        final s = FakeSocial()
          ..shared['a1'] = ('p1', Audience.followers)
          ..posts = [mine('p1', 'Bridge loop')]
          ..shareGate = Completer<void>();
        final d = await show(t, s, b);
        expect(find.text('Bridge loop'), findsOneWidget);
        await d.postQueue.update('a1');
        await t.pump();
        await t.pump();
        expect(find.text('Bridge loop'), findsOneWidget);
        expect(find.text('Updating your post'), findsOneWidget);
        expect(find.text('Posting'), findsNothing);
        s.shareGate!.complete();
        await t.pumpAndSettle();
        expect(find.text('Updating your post'), findsNothing);
        expect(find.text('Bridge loop'), findsOneWidget);
        expect(s.postOf('a1'), 'p1');
      },
    );

    testWidgets(
      'your post shared from another phone shows once and is linked here',
      (t) async {
        final b = FakeBackend()
          ..items['a1'] = sampleSummary(name: 'Bridge loop', startMs: start);
        final s = FakeSocial()..posts = [mine('p9', 'Bridge loop')];
        await show(t, s, b);
        expect(find.text('Bridge loop'), findsOneWidget);
        expect(s.log, contains('adopt a1 p9'));
        // A change made on this phone now updates that post.
        expect(s.postOf('a1'), 'p9');
      },
    );

    testWidgets(
      'your post whose activity is gone from this phone still shows, once',
      (t) async {
        final b = FakeBackend()
          ..items['a1'] = sampleSummary(name: 'Bridge loop', startMs: start);
        final s = FakeSocial()
          ..shared['gone'] = ('p1', Audience.followers)
          ..posts = [mine('p1', 'Old loop')];
        await show(t, s, b);
        expect(find.text('Old loop'), findsOneWidget);
        expect(find.text('Bridge loop'), findsOneWidget);
      },
    );
  });
}
