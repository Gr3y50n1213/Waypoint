import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/private_follows.dart';
import 'package:waypoint_app/profile_service.dart';

import 'profile_service_test.dart' show ProfileTransport;
import 'support/fake_account.dart';
import 'support/fake_backend.dart';

/// The core, played by the test: the follow list, notes ("note|kind|from|acc|to|mailbox|sent"),
/// identity and follower keys. Real sealing is tested end to end in ffi/tests/account_flow.rs.
class _Core {
  final list = <String, Map<String, Object?>>{};
  final sealedFor = <String>[];
  final calls = <String>[];

  Map<String, dynamic> sync(String m, Map<String, Object?> a) {
    calls.add(m);
    switch (m) {
      case 'sync_follows_get':
        return {
          'entries': [
            for (final e in list.values)
              if (a['all'] == true || e['state'] != 'removed') e,
          ],
        };
      case 'sync_follows_set':
        list['${a['direction']}:${a['account_id']}'] = Map.of(a);
        return {'changed': true};
    }
    throw BackendError('unknown $m');
  }

  Map<String, dynamic> account(String m, Map<String, Object?> a) {
    calls.add(m);
    switch (m) {
      case 'account_identity_open':
        return {'fingerprint': 'aa' * 32, 'words': 'W'};
      case 'account_identity_mine':
        return {'account_id': 'acc1', 'public': 'MEPUB', 'claim': 'MECLAIM'};
      case 'account_identity_check':
        return {'fingerprint': 'bb' * 32, 'words': 'W'};
      case 'account_note_mailbox':
        return {'mailbox': 'e' * 64};
      case 'account_note_seal':
        return {'note': 'note|${a['kind']}|maria|acc1|${a['to_account']}|${a['mailbox']}|${a['sent_ms']}'};
      case 'account_group_has':
        return {'has': true};
      case 'account_group_new':
        return {};
      case 'account_group_seal':
        final rs = (a['recipients'] as List).cast<Map<String, Object?>>();
        sealedFor.addAll(rs.map((r) => '${r['username']}#${a['epoch']}'));
        return {
          'envelopes': [
            for (final r in rs) {'username': r['username'], 'envelope': 'ENV-${r['username']}'},
          ],
          'refused': <String>[],
        };
      case 'account_feed_token':
        return {'token': 'T', 'hash': 'H', 'signature': 'S'};
    }
    throw BackendError('unknown $m');
  }
}

class _Anon implements AccountTransport {
  final calls = <String>[];
  @override
  Future<ServerReply> send(String method, String path, {Map<String, Object?>? body, String? token, Map<String, String>? headers}) async {
    calls.add('$method $path');
    expect(token, isNull, reason: 'no sign-in on these');
    if (method == 'POST' && path.startsWith('/v1/inbox/')) return const ServerReply(204, {});
    final who = RegExp(r'^/v1/people/([a-z]+)(/identity)?$').firstMatch(path);
    if (who != null) {
      final u = who.group(1)!;
      // An account the server no longer has.
      if (u.startsWith('gone')) return const ServerReply(404, {});
      return who.group(2) != null
          ? ServerReply(200, {'public': 'PUB-$u', 'claim': 'CLAIM-$u', 'account_id': 'acc-$u'})
          : ServerReply(200, {'username': u, 'display_name': u.toUpperCase(), 'public': false});
    }
    return const ServerReply(200, {'envelopes': []});
  }
}

({ServerProfileService s, ProfileTransport t, FakeBackend b, _Core c, _Anon anon}) make() {
  final t = ProfileTransport();
  final b = FakeBackend();
  final c = _Core();
  final anon = _Anon();
  b.accountHandler = c.account;
  b.syncHandler = c.sync;
  final a = FakeAccount(session: const AccountSession(token: 'tok', accountId: 'acc1', username: 'maria'));
  final f = PrivateFollows(b, t, anon, pause: () => Duration.zero);
  t.replies['GET /v1/me/identity'] = const ServerReply(200, {'public': 'MEPUB', 'claim': 'MECLAIM', 'sealed': 'SEALED', 'account_id': 'acc1'});
  t.replies['GET /v1/profile'] = const ServerReply(200, {'username': 'maria', 'display_name': 'Maria', 'public': false});
  t.replies['GET /v1/inbox?after=0'] = const ServerReply(200, {'notes': []});
  t.replies['GET /v1/blocks'] = const ServerReply(200, {'people': []});
  t.replies['GET /v1/mailboxes'] = const ServerReply(200, {'mailboxes': []});
  for (final who in ['olive', 'fern']) {
    t.replies['GET /v1/people/$who/identity'] = ServerReply(200, {'public': 'PUB-$who', 'claim': 'CLAIM-$who', 'account_id': 'acc-$who'});
    t.replies['GET /v1/people/$who'] = ServerReply(200, {'username': who, 'display_name': who.toUpperCase(), 'public': false, 'relation': 'none', 'follows_you': false});
  }
  return (s: ServerProfileService(b, t, a, '127.0.0.1:8787', follows: f), t: t, b: b, c: c, anon: anon);
}

void main() {
  test('following a private profile asks through their inbox and shows as requested', () async {
    final m = make();
    expect(await m.s.follow('olive'), Relation.requested);
    expect(m.anon.calls, contains('POST /v1/inbox/olive'));
    expect(m.t.calls, isNot(contains('GET /v1/people/olive/identity')), reason: 'looked up without sign-in');
    expect(m.t.calls, isNot(contains('POST /v1/follow/olive')), reason: 'the server is not told');
    final v = await m.s.person('olive');
    expect(v.relation, Relation.requested);
    expect(await m.s.following(), isEmpty);
  });

  test('signing out forgets what was held for that account', () async {
    final m = make();
    final f = m.s.follows!;
    f.moved = true;
    f.gone.add('acc-gone');
    m.s.clear();
    expect(f.moved, isFalse, reason: 'the next account runs its own move-over');
    expect(f.gone, isEmpty);
    expect(await f.passFor('acc-olive'), isNull, reason: 'no feed pass kept from before');
  });

  test('someone whose account is gone leaves your lists', () async {
    final m = make();
    m.c.list['following:acc-gone'] = {'direction': 'following', 'account_id': 'acc-gone', 'username': 'gonebob', 'mailbox': '', 'state': 'accepted', 'changed_ms': 1};
    m.c.list['following:acc-olive'] = {'direction': 'following', 'account_id': 'acc-olive', 'username': 'olive', 'mailbox': '', 'state': 'accepted', 'changed_ms': 1};
    expect((await m.s.following()).map((p) => p.username), ['olive']);
    expect(m.c.list['following:acc-gone']!['state'], 'removed');
  });

  test('your own counts come from the list on this phone, not the server', () async {
    final m = make();
    m.c.list['follower:acc-fern'] = {'direction': 'follower', 'account_id': 'acc-fern', 'username': 'fern', 'mailbox': 'f' * 64, 'state': 'requested', 'changed_ms': 1};
    m.t.replies['GET /v1/audience'] = const ServerReply(200, {'epoch': 1, 'missing': [], 'needs_rotation': false});
    m.t.replies['PUT /v1/profile/counts'] = const ServerReply(204, {});
    final mine = await m.s.refresh();
    expect(mine?.requests, 1, reason: 'the server says 0: it no longer sees requests');
    expect(m.t.calls, contains('PUT /v1/profile/counts'));
  });

  test('approving a request hands the key to their mailbox; removing them starts a new key they do not get', () async {
    final m = make();
    m.c.list['follower:acc-fern'] = {'direction': 'follower', 'account_id': 'acc-fern', 'username': 'fern', 'mailbox': 'f' * 64, 'state': 'requested', 'changed_ms': 1};
    m.t.replies['GET /v1/audience'] = const ServerReply(200, {'epoch': 1, 'missing': [], 'needs_rotation': false});
    expect((await m.s.requests()).single.username, 'fern');
    await m.s.ensureIdentity();
    await m.s.approve('fern');
    expect((await m.s.followers()).map((p) => p.shownName), ['FERN']);
    expect(m.c.sealedFor, contains('fern#1'));
    expect(m.t.calls, contains('PUT /v1/mailboxes/${'f' * 64}'));
    expect(m.t.calls, contains('PUT /v1/feed-token'));
    expect((await m.s.person('fern')).followsYou, isTrue);

    // Removed: a new epoch sealed on the server only to your own devices, and their mailbox goes.
    // (Approving also refreshes the profile in the background; let that finish first.)
    await pumpEventQueue();
    m.c.sealedFor.clear();
    m.t.replies['GET /v1/mailboxes'] = ServerReply(200, {
      'mailboxes': [
        {'mailbox': 'f' * 64, 'epoch': 1},
      ],
    });
    m.t.replies['POST /v1/audience/epochs'] = const ServerReply(201, {});
    await m.s.removeFollower('fern');
    await pumpEventQueue();
    expect(m.c.sealedFor.toSet(), {'maria#2'});
    expect(m.t.calls, contains('DELETE /v1/mailboxes/${'f' * 64}'));
    expect(await m.s.followers(), isEmpty);
  });

  test('a new key after a removal goes past one another phone made at the same time', () async {
    // Full review 2026-11-17: on a 409 the flag was cleared and no newer key was made, so a
    // removed follower handed the other phone's key kept reading.
    final m = make();
    m.c.list['follower:acc-fern'] = {'direction': 'follower', 'account_id': 'acc-fern', 'username': 'fern', 'mailbox': 'f' * 64, 'state': 'accepted', 'changed_ms': 1};
    m.t.replies['GET /v1/audience'] = const ServerReply(200, {'epoch': 1, 'missing': [], 'needs_rotation': false});
    await m.s.ensureIdentity();
    await pumpEventQueue();
    m.c.sealedFor.clear();
    // The first new key clashes with one another phone just made (epoch 2).
    m.t.replies['POST /v1/audience/epochs'] = const ServerReply(409, {});
    m.t.onCall = (method, path) {
      if (method == 'POST' && path == '/v1/audience/epochs') {
        m.t.replies['GET /v1/audience'] = const ServerReply(200, {'epoch': 2, 'missing': [], 'needs_rotation': false});
        m.t.replies['POST /v1/audience/epochs'] = const ServerReply(201, {});
        m.t.onCall = null;
      }
    };
    await m.s.removeFollower('fern');
    await pumpEventQueue();
    expect(m.c.sealedFor, contains('maria#3'), reason: 'a key past the other phone\'s');
    final posts = m.t.calls.where((c) => c == 'POST /v1/audience/epochs').length;
    expect(posts, 2);
    expect(m.c.sealedFor.where((x) => x.startsWith('fern')), isEmpty);
  });

  test('the move-over copies the old lists once and gives each follower a mailbox', () async {
    final m = make();
    m.t.replies['GET /v1/audience'] = const ServerReply(200, {'epoch': 1, 'missing': [], 'needs_rotation': false});
    m.t.replies['GET /v1/followers'] = const ServerReply(200, {
      'people': [
        {'username': 'fern', 'display_name': 'Fern', 'public': false, 'since_ms': 5},
      ],
    });
    m.t.replies['GET /v1/following'] = const ServerReply(200, {
      'people': [
        {'username': 'olive', 'display_name': 'Olive', 'public': true, 'since_ms': 6},
      ],
    });
    m.t.replies['GET /v1/requests'] = const ServerReply(200, {'people': []});
    await m.s.refresh();
    await pumpEventQueue();
    expect((await m.s.followers()).map((p) => p.username), ['fern']);
    expect((await m.s.following()).map((p) => p.username), ['olive']);
    // Fern was handed a mailbox (a sealed note, without sign-in), then her key.
    expect(m.anon.calls, contains('POST /v1/inbox/fern'));
    expect(m.t.calls.where((c) => c.startsWith('PUT /v1/mailboxes/')), isNotEmpty);
    // Only once.
    m.anon.calls.clear();
    m.t.calls.clear();
    await m.s.refresh();
    await pumpEventQueue();
    expect(m.t.calls, isNot(contains('GET /v1/followers')));
    expect(m.anon.calls, isNot(contains('POST /v1/inbox/fern')));
  });
}
