import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/profile_service.dart';
import 'package:waypoint_app/private_follows.dart';
import 'package:waypoint_app/privacy_zones.dart';
import 'package:waypoint_app/social_service.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';
import 'support/fake_profile.dart';

/// Answers like the server for the routes a test sets, and remembers what was asked.
class SocialTransport implements AccountTransport {
  final calls = <String>[];
  final bodies = <String, Map<String, Object?>?>{};
  final headers = <String, Map<String, String>?>{};
  final replies = <String, ServerReply>{};

  /// Sign-ins the server refuses (401).
  final refused = <String>{};

  @override
  Future<ServerReply> send(
    String method,
    String path, {
    Map<String, Object?>? body,
    String? token,
    Map<String, String>? headers,
  }) async {
    final key = '$method ${path.replaceAll(RegExp('[0-9a-f]{32}'), '<id>')}';
    calls.add(key);
    bodies[key] = body;
    this.headers[key] = headers;
    if (refused.contains(token)) return const ServerReply(401, {});
    return replies[key] ?? const ServerReply(200, {});
  }
}

/// A stand-in for the native core's locking: "sealed" is the body with a marker in front, a
/// signature is "sig:" and the item id. Real locking is tested end to end in
/// ffi/tests/account_flow.rs against the real server.
class FakeCrypto {
  final keys = <String>{};
  final opened = <String>[];

  Map<String, dynamic> call(String method, Map<String, Object?> a) {
    String k() => '${a['scope']}#${a['epoch']}';
    switch (method) {
      case 'account_group_has':
        return {'has': keys.contains(k())};
      case 'account_group_open':
        if (a['envelope'] != 'env-${a['epoch']}') {
          throw Exception('envelope_unreadable');
        }
        keys.add(k());
        opened.add(k());
        return {};
      case 'account_content_seal':
        if (!keys.contains(k())) throw Exception('no_group_key');
        return {
          'sealed': base64Encode(
            utf8.encode(
              'L:${a['item']}:${utf8.decode(base64Decode(a['body'] as String))}',
            ),
          ),
        };
      case 'account_content_open':
        final s = utf8.decode(base64Decode(a['sealed'] as String));
        final prefix = 'L:${a['item']}:';
        if (!s.startsWith(prefix) || !keys.contains(k())) {
          throw Exception('content_unreadable');
        }
        return {'body': base64Encode(utf8.encode(s.substring(prefix.length)))};
      case 'account_group_new':
        keys.add(k());
        return {};
      case 'account_group_forget':
        final before = keys.length;
        keys.removeWhere((x) => x.startsWith('${a['scope']}#'));
        return {'forgotten': before - keys.length};
      case 'account_group_seal':
        if (!keys.contains(k())) throw Exception('no_group_key');
        final list = (a['recipients'] as List).cast<Map<String, Object?>>();
        return {
          'envelopes': [
            for (final r in list)
              if (r['public'] != 'bad')
                {'username': r['username'], 'envelope': 'env-${a['epoch']}'},
          ],
          'refused': [
            for (final r in list)
              if (r['public'] == 'bad') r['username'],
          ],
        };
      case 'account_clean_text':
        // The core's rule, enough of it for tests: edge spaces go.
        return {'text': (a['text'] as String).trim()};
      case 'account_sign':
        return {'signature': 'sig:${a['id']}'};
      case 'account_feed_token':
        return {'token': 'T${a['scope']}#${a['epoch']}'};
      case 'account_stamp':
        final item = a['item'] as Map;
        return {'stamp': 'stamp:${item['id']}:${a['version']}'};
      case 'account_sign_deletion':
        return {'signature': 'del:${a['id']}:${a['version']}'};
      case 'account_verify':
        return {
          'ok': a['signature'] == 'sig:${a['id']}' && a['public'] != 'bad',
        };
    }
    throw Exception('unexpected $method');
  }
}

String sealedFor(String item, Map<String, Object?> json) =>
    base64Encode(utf8.encode('L:$item:${jsonEncode(json)}'));

const postId = '0123456789abcdef0123456789abcdef';
const ride = {
  'v': 1,
  'name': 'Bridge loop',
  'sport': 'ride',
  'start_ms': 1767254400000,
  'distance_m': 42100,
  'moving_s': 5460,
  'elapsed_s': 5600,
  'ascent_m': 120,
  'avg_hr': 141,
  'max_hr': 166,
  'efforts': 1,
  'track': [
    [48.6, 2.02],
    [48.61, 2.03],
  ],
};

Map<String, Object?> postRow({
  String owner = 'jo',
  String ownerId = 'acc2',
  String audience = 'followers',
  int epoch = 1,
  String? body,
  String? signature,
}) => {
  'id': postId,
  'owner': owner,
  'owner_account_id': ownerId,
  'kind': 'activity',
  'audience': audience,
  'epoch': epoch,
  'body': body ?? sealedFor(postId, ride),
  'signature': signature ?? 'sig:$postId',
  'created_ms': 1767254500000,
  'updated_ms': 1767254500000,
  'cheers': 3,
  'cheered': false,
  'comments': 1,
};

({
  ServerSocialService s,
  SocialTransport t,
  FakeBackend b,
  FakeCrypto c,
  FakeProfile p,
})
make() {
  final t = SocialTransport();
  final c = FakeCrypto();
  final b = FakeBackend()..accountHandler = c.call;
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
    )
    ..keys['jo'] = const PersonKeys(
      username: 'jo',
      accountId: 'acc2',
      public: 'jo-keys',
      claim: 'claim-jo',
      check: KeyCheck.same,
    );
  return (
    s: ServerSocialService(b, t, a, p, 'srv.test')..privacy = PrivacyStore(b),
    t: t,
    b: b,
    c: c,
    p: p,
  );
}

void main() {
  test('item ids are 32 lower-case hex characters', () {
    for (var i = 0; i < 50; i++) {
      expect(newItemId(), matches(RegExp(r'^[0-9a-f]{32}$')));
    }
  });

  group('sharing', () {
    test(
      'to followers: locked under your key, signed, and remembered',
      () async {
        final w = make();
        w.c.keys.add('followers/acc1#2');
        w.t.replies['GET /v1/audience'] = const ServerReply(200, {
          'epoch': 2,
          'needs_rotation': false,
          'missing': [],
        });
        final item = LogItem('act1', sampleSummary());
        await w.s.share(item, Audience.followers);
        final put = w.t.bodies['PUT /v1/posts/<id>']!;
        expect(put['audience'], 'followers');
        expect(put['epoch'], 2);
        final id = w.s.postOf('act1')!;
        expect(put['signature'], 'sig:$id');
        final opened = utf8.decode(base64Decode(put['body'] as String));
        expect(opened, startsWith('L:$id:'));
        expect(w.s.audienceOf('act1'), Audience.followers);
        expect(w.b.prefs['shared:srv.test:acc1:act1'], '$id followers');
        expect(w.s.activityOf(id), 'act1');
      },
    );

    test('the shared route never includes its first and last 200 m', () async {
      final s = sampleSummary();
      final shared = SharedActivity.of(s);
      expect(shared.track.first, isNot(s.track.first));
      expect(shared.track.last, isNot(s.track.last));
      expect(shared.track.length, lessThan(s.track.length));
      final big = SharedActivity.of(
        ActivitySummary.fromJson({
          ...jsonDecode(jsonEncode(_summaryJson(s))) as Map<String, dynamic>,
          'track': [
            for (var i = 0; i < 5000; i++) [48.6 + i * 0.0001, 2.02],
          ],
        }),
      );
      expect(big.track.length, lessThanOrEqualTo(SharedActivity.maxPoints));
      // What is shared reads back the same.
      final back = SharedActivity.fromJson(
        jsonDecode(jsonEncode(shared.toJson())) as Map<String, dynamic>,
      );
      expect(back.name, s.name);
      expect(back.distanceM, s.distanceM);
      // Shared without the activity's id: no personal bests are claimed.
      expect(back.efforts, 0);
    });

    test('an activity whose numbers the core could not give still reads', () {
      // Full review 2026-11-17: "inf" in a file came back as null and stopped the Log loading.
      final j = jsonDecode(jsonEncode(_summaryJson(sampleSummary()))) as Map<String, dynamic>;
      j['elevation_loss_m'] = null;
      j['distance_m'] = null;
      j['hr_seconds'] = [60, null];
      final s = ActivitySummary.fromJson(j);
      expect(s.elevationLossM, 0);
      expect(s.distanceM, 0);
      expect(s.hrSeconds, [60.0, 0.0]);
    });

    test('publicly: plain body at epoch 0, still signed', () async {
      final w = make();
      await w.s.share(LogItem('act1', sampleSummary()), Audience.anyone);
      final put = w.t.bodies['PUT /v1/posts/<id>']!;
      expect(put['audience'], 'public');
      expect(put['epoch'], 0);
      final json = jsonDecode(utf8.decode(base64Decode(put['body'] as String)));
      expect(json['name'], 'Morning run');
      expect(w.t.calls, isNot(contains('GET /v1/audience')));
    });

    test('heart rate is in a public activity only when the member said yes', () async {
      // Health information (compliance review 2.10): left out until the member answers.
      final w = make();
      Map<String, dynamic> sent() => jsonDecode(
        utf8.decode(
          base64Decode(w.t.bodies['PUT /v1/posts/<id>']!['body'] as String),
        ),
      ) as Map<String, dynamic>;
      await w.s.share(LogItem('act1', sampleSummary()), Audience.anyone);
      expect(sent()['avg_hr'], isNull);
      expect(sent()['max_hr'], isNull);
      w.s.heartRatePublic = () => true;
      await w.s.share(LogItem('act1', sampleSummary()), Audience.anyone);
      expect(sent()['avg_hr'], 152);
    });

    test('back to Only you deletes the post and forgets it', () async {
      final w = make();
      await w.s.share(LogItem('act1', sampleSummary()), Audience.anyone);
      await w.s.share(LogItem('act1', sampleSummary()), Audience.onlyYou);
      expect(w.t.calls.last, 'DELETE /v1/posts/<id>');
      expect(w.s.postOf('act1'), isNull);
      expect(w.b.prefs['shared:srv.test:acc1:act1'], '');
    });

    test('a refused upload says so and remembers nothing', () async {
      final w = make();
      w.t.replies['PUT /v1/posts/<id>'] = const ServerReply(413, {});
      await expectLater(
        w.s.share(LogItem('act1', sampleSummary()), Audience.anyone),
        throwsA(isA<SocialException>()),
      );
      expect(w.s.postOf('act1'), isNull);
    });
  });

  group('the Feed', () {
    test('opens a follower post with the key its owner sent you', () async {
      final w = make();
      w.t.replies['GET /v1/feed'] = ServerReply(200, {
        'posts': [postRow()],
      });
      w.t.replies['GET /v1/people/jo/audience-keys'] = const ServerReply(200, {
        'owner_account_id': 'acc2',
        'keys': [
          {'epoch': 1, 'envelope': 'env-1'},
        ],
      });
      final posts = (await w.s.feed()).posts;
      expect(posts, hasLength(1));
      expect(posts.single.lock, PostLock.open);
      expect(posts.single.activity!.name, 'Bridge loop');
      expect(posts.single.activity!.avgHr, 141);
      expect(posts.single.mine, isFalse);
      expect(w.c.opened, ['followers/acc2#1']);
      // A second look does not fetch the key again.
      await w.s.feed();
      expect(w.t.calls.where((c) => c.contains('audience-keys')), hasLength(1));
    });

    test('a post whose signature does not check out is left out', () async {
      final w = make();
      w.t.replies['GET /v1/feed'] = ServerReply(200, {
        'posts': [postRow(signature: 'forged')],
      });
      expect((await w.s.feed()).posts, isEmpty);
    });

    test('changed keys keep the post closed and say why', () async {
      final w = make();
      w.p.keys['jo'] = const PersonKeys(
        username: 'jo',
        accountId: 'acc2',
        public: 'jo-keys',
        claim: 'claim-jo',
        check: KeyCheck.changed,
      );
      w.t.replies['GET /v1/feed'] = ServerReply(200, {
        'posts': [postRow()],
      });
      final post = (await w.s.feed()).posts.single;
      expect(post.lock, PostLock.keysChanged);
      expect(post.activity, isNull);
    });

    test('no key yet: the post waits for it', () async {
      final w = make();
      w.t.replies['GET /v1/feed'] = ServerReply(200, {
        'posts': [postRow()],
      });
      w.t.replies['GET /v1/people/jo/audience-keys'] = const ServerReply(
        404,
        {},
      );
      final post = (await w.s.feed()).posts.single;
      expect(post.lock, PostLock.waitingForKey);
    });

    test(
      'show older never jumps over a busier person: what is not complete yet waits',
      () async {
        // Olive's page reaches back to 800 and has more; Piet's reaches to 100. Showing Piet's
        // old post now would make "show older" ask for posts before 100, losing Olive's
        // between 100 and 800.
        final w = make();
        final anon = SocialTransport();
        w.p.follows = PrivateFollows(w.b, w.t, anon, pause: () => Duration.zero);
        w.b.syncHandler = (m, a) => m == 'sync_follows_get'
            ? {
                'entries': [
                  for (final (i, name) in ['olive', 'piet'].indexed)
                    {
                      'direction': 'following',
                      'account_id': 'acc-$name',
                      'username': name,
                      'mailbox': '$i' * 64,
                      'state': 'accepted',
                      'changed_ms': i,
                    },
                ],
              }
            : <String, dynamic>{};
        Map<String, Object?> at(String id, int ms) {
          final full = id.padRight(32, '0');
          return {
            ...postRow(
              audience: 'public',
              epoch: 0,
              body: base64Encode(utf8.encode(jsonEncode(ride))),
              signature: 'sig:$full',
            ),
            'id': full,
            'created_ms': ms,
          };
        }

        w.t.replies['GET /v1/feed'] = const ServerReply(200, {'posts': []});
        anon.replies['GET /v1/people/olive/posts'] = ServerReply(200, {
          'posts': [at('a', 900), at('b', 800)],
          'next': 800,
        });
        anon.replies['GET /v1/people/piet/posts'] = ServerReply(200, {
          'posts': [at('c', 850), at('d', 100)],
        });
        final first = await w.s.feed();
        expect([for (final p in first.posts) p.createdMs], [900, 850, 800]);
        expect(first.older, 800, reason: 'older posts start where Olive stopped');
      },
    );

    test('a feed with nothing older anywhere shows everything', () {
      final rows = [
        {'created_ms': 5},
        {'created_ms': 1},
      ];
      expect(completeFeed(rows, [null, null]), rows);
      expect(completeFeed(rows, [3, null]), [rows.first]);
    });

    test('a public post opens without any key', () async {
      final w = make();
      w.t.replies['GET /v1/feed'] = ServerReply(200, {
        'posts': [
          postRow(
            audience: 'public',
            epoch: 0,
            body: base64Encode(utf8.encode(jsonEncode(ride))),
          ),
        ],
      });
      final post = (await w.s.feed()).posts.single;
      expect(post.audience, Audience.anyone);
      expect(post.activity!.distanceM, 42100);
      expect(w.c.opened, isEmpty);
    });
  });

  group('cheers and comments', () {
    FeedPost openPost() => FeedPost(
      id: postId,
      owner: 'jo',
      ownerAccountId: 'acc2',
      audience: Audience.followers,
      epoch: 1,
      createdMs: 0,
      cheers: 3,
      cheered: false,
      comments: 1,
      mine: false,
      lock: PostLock.open,
    );

    test('a cheer is sent and counted, and taken back', () async {
      final w = make();
      final on = await w.s.cheer(openPost(), true);
      expect(w.t.calls.last, 'POST /v1/posts/<id>/cheer');
      expect((on.cheers, on.cheered), (4, true));
      final off = await w.s.cheer(on, false);
      expect(w.t.calls.last, 'DELETE /v1/posts/<id>/cheer');
      expect((off.cheers, off.cheered), (3, false));
    });

    test(
      'calls about a followers-only post of a private follow carry its feed pass; others do not',
      () async {
        final w = make();
        w.c.keys.add('followers/acc2#1');
        w.p.follows = PrivateFollows(w.b, w.t, SocialTransport());
        const pass = {'x-feed-token': 'Tfollowers/acc2#1'};
        final post = openPost();
        await w.s.cheer(post, true);
        expect(w.t.headers['POST /v1/posts/<id>/cheer'], pass);
        await w.s.cheer(post.withCheer(true), false);
        expect(w.t.headers['DELETE /v1/posts/<id>/cheer'], pass);
        await w.s.cheerers(post);
        expect(w.t.headers['GET /v1/posts/<id>/cheers'], pass);
        await w.s.comments(post);
        expect(w.t.headers['GET /v1/posts/<id>/comments'], pass);
        final c = await w.s.comment(post, 'Nice');
        expect(w.t.headers['PUT /v1/posts/<id>/comments/<id>'], pass);
        await w.s.deleteComment(post, c);
        expect(w.t.headers['DELETE /v1/posts/<id>/comments/<id>'], pass);

        // A public post, your own, and a club post (the server knows club members) go without.
        FeedPost other({int epoch = 1, bool mine = false, String? club}) =>
            FeedPost(
              id: postId,
              owner: mine ? 'maria' : 'jo',
              ownerAccountId: mine ? 'acc1' : 'acc2',
              audience: epoch == 0 ? Audience.anyone : Audience.followers,
              epoch: epoch,
              createdMs: 0,
              cheers: 0,
              cheered: false,
              comments: 0,
              mine: mine,
              lock: PostLock.open,
              clubId: club,
            );
        for (final p in [other(epoch: 0), other(mine: true), other(club: 'c1')]) {
          await w.s.cheer(p, true);
          expect(w.t.headers['POST /v1/posts/<id>/cheer'], isNull);
        }
        // Without private follows (an older setup) nothing is sent either.
        w.p.follows = null;
        await w.s.cheer(post, true);
        expect(w.t.headers['POST /v1/posts/<id>/cheer'], isNull);
      },
    );

    test(
      'a photo of a followers-only post read from a private follow is fetched with its pass',
      () async {
        final w = make();
        w.c.keys.add('followers/acc2#1');
        const photo = 'abcdefabcdefabcdefabcdefabcdef01';
        final withPhoto = {
          ...ride,
          'media': [
            {'id': photo, 'key': 'k', 'kind': 'photo', 'w': 4, 'h': 3},
          ],
        };
        w.t.replies['GET /v1/feed'] = ServerReply(200, {
          'posts': [postRow(body: sealedFor(postId, withPhoto))],
        });
        final post = (await w.s.feed()).posts.single;
        expect(post.media.single.id, photo);
        // Not known yet as a private follow: nothing to send.
        expect(await w.s.mediaPass(photo), isNull);
        w.p.follows = PrivateFollows(w.b, w.t, SocialTransport());
        expect(await w.s.mediaPass(photo), 'Tfollowers/acc2#1');
        // Some other photo is not this post's.
        expect(await w.s.mediaPass('0' * 32), isNull);
      },
    );

    test('comments are locked under the post key, signed, and read back with replies', () async {
      final w = make();
      w.c.keys.add('followers/acc2#1');
      final mine = await w.s.comment(
        openPost(),
        '  Same loop next week?  ',
        replyTo: 'c0',
      );
      final put = w.t.bodies['PUT /v1/posts/<id>/comments/<id>']!;
      expect(put['epoch'], 1);
      expect(put['signature'], 'sig:${mine.id}');
      expect(mine.text, 'Same loop next week?');

      w.t.replies['GET /v1/posts/<id>/comments'] = ServerReply(200, {
        'comments': [
          {
            'id': mine.id,
            'author': 'maria',
            'author_account_id': 'acc1',
            'epoch': 1,
            'body': put['body'],
            'signature': put['signature'],
            'created_ms': 5,
          },
          {
            'id': 'c9',
            'author': 'jo',
            'author_account_id': 'acc2',
            'epoch': 1,
            'body': sealedFor('c9', {'text': 'Yes!'}),
            'signature': 'forged',
            'created_ms': 6,
          },
        ],
      });
      final list = await w.s.comments(openPost());
      expect(list.first.text, 'Same loop next week?');
      expect(list.first.replyTo, 'c0');
      expect(list.first.mine, isTrue);
      // A comment whose signature fails is shown as not checked, never with its words.
      expect(list.last.text, isNull);
    });

    test(
      'an empty or overlong comment is refused before anything is sent',
      () async {
        final w = make();
        w.c.keys.add('followers/acc2#1');
        await expectLater(
          w.s.comment(openPost(), '   '),
          throwsA(isA<SocialException>()),
        );
        await expectLater(
          w.s.comment(openPost(), 'x' * 1001),
          throwsA(isA<SocialException>()),
        );
        expect(w.t.calls, isEmpty);
      },
    );
  });

  group('alerts', () {
    test('counts the new ones, words them, and marks them read', () async {
      final w = make();
      var told = 0;
      w.s.addListener(() => told++);
      w.t.replies['GET /v1/notifications'] = const ServerReply(200, {
        'notifications': [
          {
            'id': 7,
            'kind': 'cheer',
            'actor': 'jo',
            'target': postId,
            'created_ms': 1,
            'read': false,
          },
          {
            'id': 5,
            'kind': 'follow_request',
            'actor': 'lee',
            'target': 'maria',
            'created_ms': 0,
            'read': true,
          },
        ],
        'unread': 1,
      });
      final list = await w.s.alerts();
      expect(w.s.unreadAlerts, 1);
      expect(told, 1);
      expect(
        list.first.sentence(what: 'Morning run'),
        'jo cheered Morning run',
      );
      expect(list.last.sentence(), 'lee asked to follow you');
      await w.s.markAlertsRead();
      expect(w.t.bodies['POST /v1/notifications/read'], {'up_to': 7});
      expect(w.s.unreadAlerts, 0);
    });
  });

  test('signing out forgets what was shared on this phone', () async {
    final t = SocialTransport();
    final c = FakeCrypto();
    final b = FakeBackend()..accountHandler = c.call;
    final a = FakeAccount(
      session: const AccountSession(
        token: 'tok',
        accountId: 'acc1',
        username: 'maria',
      ),
    );
    final s = ServerSocialService(b, t, a, FakeProfile(), 'srv.test')
      ..privacy = PrivacyStore(b);
    await s.share(LogItem('act1', sampleSummary()), Audience.anyone);
    expect(s.postOf('act1'), isNotNull);
    await a.endExpiredSession();
    expect(s.available, isFalse);
    expect(s.postOf('act1'), isNull);
  });

  test('a sign-in that ran out is renewed quietly with the device key and the call goes through', () async {
    // Full review 2026-11-17: a 401 while the app ran signed the member out and lost the key.
    final b = FakeBackend()..accountHandler = FakeCrypto().call;
    final t = SocialTransport()..refused.add('tok');
    final a = FakeAccount(
      session: const AccountSession(token: 'tok', accountId: 'acc1', username: 'maria'),
    )..renewWith = 'tok2';
    final s = ServerSocialService(b, t, a, FakeProfile(), 'srv.test')
      ..privacy = PrivacyStore(b);
    await s.share(LogItem('act1', sampleSummary()), Audience.anyone);
    expect(a.session?.token, 'tok2');
    expect(s.postOf('act1'), isNotNull);
    // When it cannot be renewed, the member is signed out as before.
    t.refused.add('tok2');
    await expectLater(s.share(LogItem('act2', sampleSummary()), Audience.anyone), throwsA(isA<SocialException>()));
    expect(a.session, isNull);
  });

  group('messages', () {
    void identities(SocialTransport t) {
      t.replies['GET /v1/me/identity'] = const ServerReply(200, {
        'public': 'me',
        'claim': 'c-me',
      });
      t.replies['GET /v1/people/jo/identity'] = const ServerReply(200, {
        'account_id': 'acc2',
        'public': 'jo-keys',
        'claim': 'c-jo',
      });
    }

    test('a new chat seals its first key to everyone, you included', () async {
      final w = make();
      identities(w.t);
      final chat = await w.s.startChat(['jo', 'maria']);
      final body = w.t.bodies['POST /v1/conversations']!;
      expect(body['members'], ['jo']);
      expect(
        [
          for (final e in (body['envelopes'] as List).cast<Map>())
            e['username'],
        ],
        ['maria', 'jo'],
      );
      expect(chat.members, ['maria', 'jo']);
      expect(chat.title('maria'), 'jo');
    });

    test('someone whose keys changed is named and nothing is sent', () async {
      final w = make();
      identities(w.t);
      w.p.keys['jo'] = const PersonKeys(
        username: 'jo',
        accountId: 'acc2',
        public: 'jo-keys',
        claim: 'claim-jo',
        check: KeyCheck.changed,
      );
      await expectLater(
        w.s.startChat(['jo']),
        throwsA(
          isA<SocialException>().having(
            (e) => e.message,
            'message',
            contains('jo'),
          ),
        ),
      );
      expect(w.t.calls, isNot(contains('POST /v1/conversations')));
    });

    const chat = Chat(
      id: 'abcdefabcdefabcdefabcdefabcdefab',
      members: ['maria', 'jo'],
      lastSeq: 2,
      lastMs: 0,
      unread: 2,
    );

    test('a message is locked under the current key and signed', () async {
      final w = make();
      w.c.keys.add('${chat.scope}#3');
      w.t.replies['GET /v1/conversations/<id>/keys/status'] = const ServerReply(
        200,
        {'epoch': 3, 'needs_rotation': false, 'missing': []},
      );
      w.t.replies['PUT /v1/conversations/<id>/messages/<id>'] =
          const ServerReply(200, {'seq': 3});
      final m = await w.s.send(chat, ' Run tomorrow? ');
      final put = w.t.bodies['PUT /v1/conversations/<id>/messages/<id>']!;
      expect(put['epoch'], 3);
      expect(put['signature'], 'sig:${m.id}');
      expect(m.seq, 3);
      expect(m.text, 'Run tomorrow?');
      expect(m.mine, isTrue);
    });

    test(
      'after someone left, the next key is made for those who remain',
      () async {
        final w = make();
        identities(w.t);
        w.t.replies['GET /v1/conversations/<id>/keys/status'] =
            const ServerReply(200, {
              'epoch': 1,
              'needs_rotation': true,
              'missing': [],
            });
        w.t.replies['GET /v1/conversations/<id>'] = const ServerReply(200, {
          'members': ['maria', 'jo'],
        });
        await w.s.send(chat, 'Still on?');
        final rot = w.t.bodies['POST /v1/conversations/<id>/keys']!;
        expect(rot['epoch'], 2);
        expect((rot['envelopes'] as List), hasLength(2));
        expect(
          w.t.bodies['PUT /v1/conversations/<id>/messages/<id>']!['epoch'],
          2,
        );
      },
    );

    test(
      'messages are opened with the key their sealer sent, and checked',
      () async {
        final w = make();
        w.t.replies['GET /v1/conversations/<id>/keys'] = const ServerReply(
          200,
          {
            'keys': [
              {
                'epoch': 1,
                'envelope': 'env-1',
                'sealed_by': 'jo',
                'sealed_by_account_id': 'acc2',
              },
            ],
          },
        );
        w.t.replies['GET /v1/conversations/<id>/messages?after=0'] =
            ServerReply(200, {
              'messages': [
                {
                  'seq': 1,
                  'id': 'm1',
                  'sender': 'jo',
                  'sender_account_id': 'acc2',
                  'epoch': 1,
                  'body': sealedFor('m1', {'text': 'Run tomorrow?'}),
                  'signature': 'sig:m1',
                  'created_ms': 1,
                },
                {
                  'seq': 2,
                  'id': 'm2',
                  'sender': 'jo',
                  'sender_account_id': 'acc2',
                  'epoch': 1,
                  'body': sealedFor('m2', {'text': 'forged'}),
                  'signature': 'nope',
                  'created_ms': 2,
                },
              ],
              'more': false,
            });
        final list = await w.s.messages(chat);
        expect(list.first.text, 'Run tomorrow?');
        expect(list.first.mine, isFalse);
        expect(list.last.text, isNull);
        expect(w.c.opened, ['${chat.scope}#1']);
      },
    );

    // Review 2026-12-01, core 2 and 3: the keys a chat key goes to, and comes from.
    test('the chat key goes to the keys this phone checked, not a second answer', () async {
      final w = make();
      identities(w.t);
      // Whatever the server answers now, the keys sealed to are the checked ones.
      w.t.replies['GET /v1/people/jo/identity'] = const ServerReply(200, {
        'account_id': 'acc2',
        'public': 'server-keys',
        'claim': 'server-claim',
      });
      var sealedTo = <Map<Object?, Object?>>[];
      final inner = w.b.accountHandler!;
      w.b.accountHandler = (m, a) {
        if (m == 'account_group_seal') {
          sealedTo = (a['recipients'] as List).cast<Map<Object?, Object?>>();
        }
        return inner(m, a);
      };
      await w.s.startChat(['jo']);
      expect(
        {for (final r in sealedTo) r['username']: '${r['public']} ${r['claim']}'},
        {'jo': 'jo-keys claim-jo', 'maria': 'me claim-maria'},
      );
    });

    test('a chat key from someone who is not in the chat is never opened', () async {
      final w = make();
      w.p.keys['mallory'] = const PersonKeys(
        username: 'mallory',
        accountId: 'acc9',
        public: 'mallory-keys',
        claim: 'claim-mallory',
        check: KeyCheck.firstSeen,
      );
      w.t.replies['GET /v1/conversations/<id>/keys'] = const ServerReply(200, {
        'keys': [
          {'epoch': 1, 'envelope': 'env-1', 'sealed_by': 'mallory', 'sealed_by_account_id': 'acc9'},
        ],
      });
      w.t.replies['GET /v1/conversations/<id>/messages?after=0'] = ServerReply(200, {
        'messages': [
          {
            'seq': 1,
            'id': 'm1',
            'sender': 'jo',
            'sender_account_id': 'acc2',
            'epoch': 1,
            'body': sealedFor('m1', {'text': 'hello'}),
            'signature': 'sig:m1',
            'created_ms': 1,
          },
        ],
        'more': false,
      });
      final list = await w.s.messages(chat);
      expect(list.single.text, isNull);
      expect(w.c.opened, isEmpty);
    });

    test('unread counts come from the list and drop when read', () async {
      final w = make();
      w.t.replies['GET /v1/conversations'] = const ServerReply(200, {
        'conversations': [
          {
            'id': 'abcdefabcdefabcdefabcdefabcdefab',
            'kind': 'direct',
            'members': ['maria', 'jo'],
            'last_seq': 2,
            'last_ms': 5,
            'unread': 2,
            'muted': false,
          },
          {
            'id': 'bbcdefabcdefabcdefabcdefabcdefab',
            'kind': 'group',
            'members': ['maria', 'jo', 'lee'],
            'last_seq': 9,
            'last_ms': 4,
            'unread': 4,
            'muted': true,
          },
        ],
      });
      final list = await w.s.chats();
      // A muted chat does not count.
      expect(w.s.unreadMessages, 2);
      await w.s.markChatRead(list.first, 2);
      expect(w.t.bodies['POST /v1/conversations/<id>/read'], {'seq': 2});
      expect(w.s.unreadMessages, 0);
      expect(list.last.title('maria'), 'jo, lee');
    });
  });

  test('without the privacy store a route is never sent (ADR 0031 second review #9)', () async {
    final w = make();
    w.s.privacy = null;
    await expectLater(
      w.s.share(LogItem('act1', sampleSummary()), Audience.followers),
      throwsA(isA<SocialException>()),
    );
    expect(w.t.calls.where((c) => c.startsWith('PUT /v1/posts')), isEmpty);
  });
}

Map<String, Object?> _summaryJson(ActivitySummary s) => {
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
