import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/private_follows.dart';

import 'support/fake_backend.dart';

/// Answers by "METHOD path" (a missing one is 404) and records what was sent.
class _Net implements AccountTransport {
  final replies = <String, ServerReply>{};
  final calls = <String>[];
  final bodies = <String, Map<String, Object?>?>{};
  final tokens = <String?>[];
  final sentHeaders = <Map<String, String>?>[];

  @override
  Future<ServerReply> send(
    String method,
    String path, {
    Map<String, Object?>? body,
    String? token,
    Map<String, String>? headers,
  }) async {
    final key = '$method $path';
    calls.add(key);
    bodies[key] = body;
    tokens.add(token);
    sentHeaders.add(headers);
    return replies[key] ?? const ServerReply(404, {});
  }
}

/// The core's follow list and note steps, played by the test. A sealed note is readable text
/// here ("note|kind|from|fromAccount|to|mailbox|sent"); real sealing is tested end to end in
/// ffi/tests/account_flow.rs.
class _Core {
  final list = <String, Map<String, Object?>>{};
  final opened = <String>[];
  var mailboxes = 0;
  final bad = <String>{};

  Map<String, dynamic> sync(String method, Map<String, Object?> a) {
    switch (method) {
      case 'sync_follows_get':
        return {
          'entries': [
            for (final e in list.values)
              if (a['all'] == true || e['state'] != 'removed') e,
          ],
        };
      case 'sync_follows_set':
        final k = '${a['direction']}:${a['account_id']}';
        final had = list[k];
        if (had != null && (had['changed_ms'] as int) > (a['changed_ms'] as int)) {
          return {'changed': false};
        }
        list[k] = Map.of(a);
        return {'changed': true};
    }
    throw BackendError('unknown $method');
  }

  Map<String, dynamic> account(String method, Map<String, Object?> a) {
    switch (method) {
      case 'account_note_mailbox':
        mailboxes++;
        return {'mailbox': '$mailboxes'.padLeft(64, '0')};
      case 'account_note_seal':
        return {
          'note': 'note|${a['kind']}|${a['from_username']}|${a['account_id']}|${a['to_account']}|${a['mailbox']}|${a['sent_ms']}',
        };
      case 'account_note_open':
        final p = (a['note'] as String).split('|');
        return {
          'kind': p[1],
          'from_username': p[2],
          'from_account': p[3],
          'to_account': p[4],
          'mailbox': p[5],
          'sent_ms': int.parse(p[6]),
          'signature': 'sig',
        };
      case 'account_note_check':
        return {'ok': !bad.contains(a['from_username'])};
      case 'account_group_open':
        opened.add('${a['scope']}#${a['epoch']}');
        return {};
      case 'account_feed_token':
        return {'token': 'T${a['scope']}', 'hash': 'H', 'signature': 'S'};
    }
    throw BackendError('unknown $method');
  }
}

const me = AccountSession(token: 'tok', accountId: 'acc-me', username: 'maria');

void main() {
  late FakeBackend b;
  late _Net net;
  late _Net anon;
  late _Core core;
  late PrivateFollows f;
  var clock = 1000;

  void keys(String who) {
    // Looked up without sign-in.
    anon.replies['GET /v1/people/$who/identity'] = ServerReply(200, {
      'public': 'PUB-$who',
      'claim': 'CLAIM-$who',
      'account_id': 'acc-$who',
    });
  }

  setUp(() {
    b = FakeBackend();
    net = _Net();
    anon = _Net();
    core = _Core();
    b.syncHandler = core.sync;
    b.accountHandler = core.account;
    clock = 1000;
    f = PrivateFollows(b, net, anon, pause: () => Duration.zero, now: () => clock)
      ..trust = (_) async => true;
    net.replies['GET /v1/blocks'] = const ServerReply(200, {'people': []});
  });

  test('asking goes into their inbox without your sign-in, and waits unless they are public', () async {
    keys('olive');
    anon.replies['POST /v1/inbox/olive'] = const ServerReply(204, {});
    final k = await f.keysOf(me, 'olive');
    expect(await f.ask(me, k, theyArePublic: false), FollowState.requested);
    expect(anon.calls, ['GET /v1/people/olive/identity', 'POST /v1/inbox/olive']);
    expect(anon.tokens, everyElement(isNull), reason: 'no sign-in on the lookup or the request');
    expect(net.calls, isNot(contains('POST /v1/inbox/olive')));
    final e = (await f.entries()).single;
    expect((e.direction, e.state, e.username), (FollowDirection.following, FollowState.requested, 'olive'));
    // A public profile: followed at once.
    keys('pat');
    anon.replies['POST /v1/inbox/pat'] = const ServerReply(204, {});
    expect(await f.ask(me, await f.keysOf(me, 'pat'), theyArePublic: true), FollowState.accepted);
  });

  test('the inbox: a request waits, a public profile approves at once, and bad or old notes change nothing', () async {
    for (final w in ['fern', 'gus', 'mal']) {
      keys(w);
    }
    core.bad.add('mal');
    net.replies['GET /v1/inbox?after=0'] = ServerReply(200, {
      'notes': [
        {'id': 1, 'note': 'note|follow_request|fern|acc-fern|acc-me|${'a' * 64}|900'},
        {'id': 2, 'note': 'note|follow_request|mal|acc-mal|acc-me|${'b' * 64}|900'},
      ],
    });
    net.replies['GET /v1/inbox?after=2'] = const ServerReply(200, {'notes': []});
    final approved = <String>[];
    final waiting = await f.readInbox(me, imPublic: false, approve: (e) async => approved.add(e.username));
    expect(waiting, 1);
    expect(approved, isEmpty);
    final list = await f.entries();
    expect(list.map((e) => (e.username, e.state)), [('fern', FollowState.requested)], reason: 'mal\'s signature did not check');
    expect(net.bodies['POST /v1/inbox/clear'], {'up_to': 2});

    // As a public profile, gus is approved at once.
    net.replies['GET /v1/inbox?after=0'] = ServerReply(200, {
      'notes': [
        {'id': 3, 'note': 'note|follow_request|gus|acc-gus|acc-me|${'c' * 64}|950'},
      ],
    });
    net.replies['GET /v1/inbox?after=3'] = const ServerReply(200, {'notes': []});
    await f.readInbox(me, imPublic: true, approve: (e) async => approved.add(e.username));
    expect(approved, ['gus']);

    // Fern unfollows; an old copy of her request replayed later brings nothing back.
    net.replies['GET /v1/inbox?after=0'] = ServerReply(200, {
      'notes': [
        {'id': 4, 'note': 'note|unfollow|fern|acc-fern|acc-me|${'a' * 64}|980'},
        {'id': 5, 'note': 'note|follow_request|fern|acc-fern|acc-me|${'a' * 64}|900'},
      ],
    });
    net.replies['GET /v1/inbox?after=5'] = const ServerReply(200, {'notes': []});
    await f.readInbox(me, imPublic: false, approve: (e) async {});
    expect((await f.entries()).map((e) => e.username), ['gus']);
  });

  test('serving: each approved follower lacking the newest key gets it, removed ones lose theirs, the token is published', () async {
    keys('fern');
    keys('gus');
    core.list['follower:acc-fern'] = {'direction': 'follower', 'account_id': 'acc-fern', 'username': 'fern', 'mailbox': 'a' * 64, 'state': 'accepted', 'changed_ms': 1};
    core.list['follower:acc-gus'] = {'direction': 'follower', 'account_id': 'acc-gus', 'username': 'gus', 'mailbox': 'c' * 64, 'state': 'accepted', 'changed_ms': 1};
    core.list['follower:acc-hal'] = {'direction': 'follower', 'account_id': 'acc-hal', 'username': 'hal', 'mailbox': 'd' * 64, 'state': 'removed', 'changed_ms': 1};
    net.replies['GET /v1/mailboxes'] = ServerReply(200, {
      'mailboxes': [
        {'mailbox': 'a' * 64, 'epoch': 2},
        {'mailbox': 'c' * 64, 'epoch': 1},
        {'mailbox': 'd' * 64, 'epoch': 1},
        // Made by another of your phones and not known here yet: left alone.
        {'mailbox': 'e' * 64, 'epoch': 1},
      ],
    });
    final sealedFor = <String>[];
    await f.serve(me, 2, seal: (to) async {
      sealedFor.addAll(to.map((k) => k.username));
      return {for (final k in to) k.username: 'ENV-${k.username}'};
    });
    expect(sealedFor, ['gus'], reason: 'fern has the newest key already');
    expect(net.bodies['PUT /v1/mailboxes/${'c' * 64}'], {'epoch': 2, 'envelope': 'ENV-gus'});
    expect(net.calls, contains('DELETE /v1/mailboxes/${'d' * 64}'), reason: 'hal was removed');
    expect(net.calls, isNot(contains('DELETE /v1/mailboxes/${'e' * 64}')));
    expect(net.bodies['PUT /v1/feed-token'], {'epoch': 2, 'hash': 'H', 'signature': 'S'});
  });

  test('collecting: keys come from the mailbox without sign-in, and a request then counts as approved', () async {
    core.list['following:acc-olive'] = {'direction': 'following', 'account_id': 'acc-olive', 'username': 'olive', 'mailbox': 'e' * 64, 'state': 'requested', 'changed_ms': 1};
    anon.replies['GET /v1/mailboxes/${'e' * 64}'] = const ServerReply(200, {
      'envelopes': [
        {'epoch': 3, 'envelope': 'ENV3'},
        {'epoch': 2, 'envelope': 'ENV2'},
      ],
    });
    clock = 2000;
    keys('olive');
    final newest = await f.collect(me);
    expect(newest, {'acc-olive': 3});
    expect(core.opened, ['followers/acc-olive#3', 'followers/acc-olive#2']);
    expect(anon.tokens.every((t) => t == null), isTrue);
    expect((await f.entries()).single.state, FollowState.accepted);
    expect(await f.tokenFor('acc-olive', 3), 'Tfollowers/acc-olive');
  });

  // Review 2026-12-01, core 3: follower keys sealed by changed (or unchecked) keys open
  // nothing.
  test('collecting opens nothing from keys this phone does not trust, or cannot check', () async {
    for (final check in <Future<bool> Function(PublishedKeys)?>[(_) async => false, null]) {
      core.opened.clear();
      core.list['following:acc-olive'] = {'direction': 'following', 'account_id': 'acc-olive', 'username': 'olive', 'mailbox': 'e' * 64, 'state': 'requested', 'changed_ms': 1};
      anon.replies['GET /v1/mailboxes/${'e' * 64}'] = const ServerReply(200, {
        'envelopes': [
          {'epoch': 3, 'envelope': 'ENV3'},
        ],
      });
      keys('olive');
      f.trust = check;
      expect(await f.collect(me), isEmpty);
      expect(core.opened, isEmpty);
      expect((await f.entries()).single.state, FollowState.requested);
    }
  });

  test('reading the posts of someone you follow goes without sign-in, with their feed token once their key is here', () async {
    core.list['following:acc-olive'] = {'direction': 'following', 'account_id': 'acc-olive', 'username': 'olive', 'mailbox': 'e' * 64, 'state': 'accepted', 'changed_ms': 1};
    anon.replies['GET /v1/people/olive/posts'] = const ServerReply(200, {
      'posts': [
        {'id': 'p1'},
      ],
    });
    // No key yet: public posts only, no token.
    final first = await f.readPosts('olive', 'acc-olive');
    expect(first.rows.single['id'], 'p1');
    expect(first.next, isNull);
    expect(anon.sentHeaders.last, isNull);
    expect(anon.tokens.last, isNull);
    anon.replies['GET /v1/mailboxes/${'e' * 64}'] = const ServerReply(200, {
      'envelopes': [
        {'epoch': 4, 'envelope': 'ENV4'},
      ],
    });
    keys('olive');
    await f.collect(me);
    await f.readPosts('olive', 'acc-olive');
    expect(anon.sentHeaders.last, {'x-feed-token': 'Tfollowers/acc-olive'});
    expect(anon.tokens.last, isNull);
    expect(await f.follows('acc-olive'), isTrue);
  });

  test('a mailbox note from someone you do not follow changes nothing', () async {
    keys('spam');
    net.replies['GET /v1/inbox?after=0'] = ServerReply(200, {
      'notes': [
        {'id': 1, 'note': 'note|mailbox|spam|acc-spam|acc-me|${'b' * 64}|900'},
      ],
    });
    net.replies['GET /v1/inbox?after=1'] = const ServerReply(200, {'notes': []});
    await f.readInbox(me, imPublic: false, approve: (e) async {});
    expect(await f.entries(), isEmpty);
  });

  test('a note dated ahead does not outweigh what you decide afterwards', () async {
    keys('fern');
    net.replies['GET /v1/inbox?after=0'] = ServerReply(200, {
      'notes': [
        // A day ahead of this phone's clock.
        {'id': 1, 'note': 'note|follow_request|fern|acc-fern|acc-me|${'a' * 64}|${clock + 86400000}'},
      ],
    });
    net.replies['GET /v1/inbox?after=1'] = const ServerReply(200, {'notes': []});
    await f.readInbox(me, imPublic: false, approve: (e) async {});
    final e = (await f.entries()).single;
    expect(e.state, FollowState.requested);
    await f.setState(e, 'removed');
    expect(await f.entries(), isEmpty, reason: 'declining takes effect at once');
  });

  test('a note that cannot be handled for want of a connection stays in the inbox', () async {
    anon.replies['GET /v1/people/fern/identity'] = const ServerReply(503, {});
    net.replies['GET /v1/inbox?after=0'] = ServerReply(200, {
      'notes': [
        {'id': 1, 'note': 'note|follow_request|fern|acc-fern|acc-me|${'a' * 64}|900'},
      ],
    });
    await f.readInbox(me, imPublic: false, approve: (e) async {});
    expect(net.calls, isNot(contains('POST /v1/inbox/clear')));
    expect(await f.entries(), isEmpty);
  });

  test('a follow request from someone you blocked is dropped', () async {
    keys('bob');
    net.replies['GET /v1/blocks'] = const ServerReply(200, {
      'people': [
        {'username': 'bob'},
      ],
    });
    net.replies['GET /v1/inbox?after=0'] = ServerReply(200, {
      'notes': [
        {'id': 1, 'note': 'note|follow_request|bob|acc-bob|acc-me|${'a' * 64}|900'},
      ],
    });
    net.replies['GET /v1/inbox?after=1'] = const ServerReply(200, {'notes': []});
    var approved = 0;
    await f.readInbox(me, imPublic: true, approve: (e) async => approved++);
    expect(approved, 0);
    expect(await f.entries(), isEmpty);
    expect(net.calls, contains('POST /v1/inbox/clear'), reason: 'dropped, not kept');
  });

  test('a lookup refused for good does not hold the inbox up', () async {
    anon.replies['GET /v1/people/fern/identity'] = const ServerReply(414, {});
    keys('gus');
    net.replies['GET /v1/inbox?after=0'] = ServerReply(200, {
      'notes': [
        {'id': 1, 'note': 'note|follow_request|fern|acc-fern|acc-me|${'a' * 64}|900'},
        {'id': 2, 'note': 'note|follow_request|gus|acc-gus|acc-me|${'b' * 64}|900'},
      ],
    });
    net.replies['GET /v1/inbox?after=2'] = const ServerReply(200, {'notes': []});
    await f.readInbox(me, imPublic: false, approve: (e) async {});
    expect((await f.entries()).map((e) => e.username), ['gus']);
  });

  test('a mailbox another of your phones closed marks that follower removed here too', () async {
    keys('gus');
    core.list['follower:acc-gus'] = {'direction': 'follower', 'account_id': 'acc-gus', 'username': 'gus', 'mailbox': 'c' * 64, 'state': 'accepted', 'changed_ms': 1};
    net.replies['GET /v1/mailboxes'] = const ServerReply(200, {'mailboxes': []});
    net.replies['PUT /v1/mailboxes/${'c' * 64}'] = const ServerReply(410, {});
    await f.serve(me, 2, seal: (to) async => {for (final k in to) k.username: 'ENV'});
    expect(await f.entries(), isEmpty);
  });
}
