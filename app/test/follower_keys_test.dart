import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/profile_service.dart';

import 'profile_service_test.dart' show ProfileTransport, profileJson;
import 'support/fake_account.dart';
import 'support/fake_backend.dart';

/// The follower key kept up to date in the background (ServerProfileService.syncFollowerKeys).
/// The core's group steps are stand-ins here; the real ones are tested in Rust
/// (ffi/tests/account_flow.rs) with real keys and a real server.

final myFp = 'aa' * 32;

({
  ServerProfileService s,
  ProfileTransport t,
  FakeBackend b,
  Map<String, String> fps,
})
signedIn() {
  final t = ProfileTransport();
  final b = FakeBackend();
  final a = FakeAccount(
    session: const AccountSession(
      token: 'tok',
      accountId: 'acc1',
      username: 'maria',
    ),
  );
  // What each person's keys fingerprint to, as the core would say.
  final fps = <String, String>{};
  b.accountHandler = (method, args) {
    b.calls.add('$method${args['epoch'] != null ? ':${args['epoch']}' : ''}');
    switch (method) {
      case 'account_identity_open':
        return {'fingerprint': myFp, 'words': 'W'};
      case 'account_identity_mine':
        return {'account_id': 'acc1', 'public': 'MYPUB', 'claim': 'MYCLAIM'};
      case 'account_identity_check':
        final fp = fps[args['username']];
        if (fp == null) throw BackendError('bad_identity');
        return {'fingerprint': fp, 'words': 'W'};
      case 'account_group_new':
      case 'account_group_open':
        return {};
      case 'account_group_has':
        return {'has': false};
      case 'account_group_seal':
        final list = (args['recipients'] as List).cast<Map<String, Object?>>();
        return {
          'envelopes': [
            for (final r in list)
              {'username': r['username'], 'envelope': 'E-${r['username']}'},
          ],
          'refused': <String>[],
        };
    }
    throw BackendError('unknown $method');
  };
  t.replies['GET /v1/profile'] = ServerReply(200, profileJson());
  t.replies['GET /v1/me/identity'] = const ServerReply(200, {
    'public': 'MYPUB',
    'claim': 'MYCLAIM',
    'sealed': 'S',
  });
  return (
    s: ServerProfileService(b, t, a, '127.0.0.1:8787'),
    t: t,
    b: b,
    fps: fps,
  );
}

void follower(
  ProfileTransport t,
  Map<String, String> fps,
  String name,
  String fp,
) {
  fps[name] = fp;
  t.replies['GET /v1/people/$name/identity'] = ServerReply(200, {
    'account_id': 'acc-$name',
    'public': 'P-$name',
    'claim': 'C-$name',
  });
}

void followers(ProfileTransport t, List<String> names) {
  t.replies['GET /v1/followers'] = ServerReply(200, {
    'people': [
      for (final n in names)
        {'username': n, 'display_name': '', 'public': true, 'since_ms': 1},
    ],
  });
}

Map<String, Object?>? sent(ProfileTransport t, String call) {
  final i = t.calls.lastIndexOf(call);
  return i < 0 ? null : t.bodies[i];
}

void main() {
  test(
    'the first epoch is made for you and every follower whose keys check out',
    () async {
      final m = signedIn();
      m.t.replies['GET /v1/audience'] = const ServerReply(200, {
        'epoch': 0,
        'needs_rotation': false,
        'missing': ['maria', 'sam', 'tia'],
      });
      followers(m.t, ['sam', 'tia', 'uno']);
      follower(m.t, m.fps, 'sam', 'ff' * 32);
      follower(m.t, m.fps, 'tia', 'ee' * 32);
      // uno has no keys yet.
      m.t.replies['GET /v1/people/uno/identity'] = const ServerReply(404, {});
      m.t.replies['POST /v1/audience/epochs'] = const ServerReply(201, {});
      await m.s.refresh();
      expect(m.b.calls, contains('account_group_new:1'));
      final body = sent(m.t, 'POST /v1/audience/epochs')!;
      expect(body['epoch'], 1);
      final names = [
        for (final e in body['envelopes']! as List) (e as Map)['username'],
      ];
      expect(names, [
        'maria',
        'sam',
        'tia',
      ], reason: 'uno is sealed once they have keys');
      // Their keys are now remembered on this phone.
      expect(m.b.prefs['keys:127.0.0.1:8787:sam'], 'ff' * 32);
    },
  );

  test('a follower whose keys changed is left out and reported', () async {
    final m = signedIn();
    m.b.prefs['keys:127.0.0.1:8787:sam'] = 'aa' * 32;
    m.t.replies['GET /v1/audience'] = const ServerReply(200, {
      'epoch': 0,
      'needs_rotation': false,
      'missing': ['maria', 'sam'],
    });
    followers(m.t, ['sam']);
    follower(m.t, m.fps, 'sam', 'bb' * 32);
    m.t.replies['POST /v1/audience/epochs'] = const ServerReply(201, {});
    await m.s.refresh();
    final result = await m.s.syncFollowerKeys();
    expect(result.leftOut, ['sam']);
    final names = [
      for (final e
          in sent(m.t, 'POST /v1/audience/epochs')!['envelopes']! as List)
        (e as Map)['username'],
    ];
    expect(names, [
      'maria',
    ], reason: 'never sealed to keys the phone does not trust');
  });

  test(
    'a new follower gets the current key, opened from your own envelope',
    () async {
      final m = signedIn();
      m.t.replies['GET /v1/audience'] = const ServerReply(200, {
        'epoch': 3,
        'needs_rotation': false,
        'missing': ['vic'],
      });
      follower(m.t, m.fps, 'vic', 'cc' * 32);
      m.t.replies['GET /v1/people/maria/audience-keys'] = const ServerReply(
        200,
        {
          'owner_account_id': 'acc1',
          'keys': [
            {'epoch': 2, 'envelope': 'OLD'},
            {'epoch': 3, 'envelope': 'MINE3'},
          ],
        },
      );
      m.t.replies['PUT /v1/audience/epochs/3/keys'] = const ServerReply(
        204,
        {},
      );
      await m.s.refresh();
      expect(
        m.b.calls,
        containsAllInOrder([
          'account_group_has:3',
          'account_group_open:3',
          'account_group_seal:3',
        ]),
      );
      expect(sent(m.t, 'PUT /v1/audience/epochs/3/keys'), {
        'envelopes': [
          {'username': 'vic', 'envelope': 'E-vic'},
        ],
      });
      expect(m.t.calls, isNot(contains('POST /v1/audience/epochs')));
    },
  );

  test('after someone leaves, a new epoch goes to those who remain', () async {
    final m = signedIn();
    m.t.replies['GET /v1/audience'] = const ServerReply(200, {
      'epoch': 3,
      'needs_rotation': true,
      'missing': <String>[],
    });
    followers(m.t, ['vic']);
    follower(m.t, m.fps, 'vic', 'cc' * 32);
    m.t.replies['POST /v1/audience/epochs'] = const ServerReply(201, {});
    await m.s.refresh();
    expect(m.b.calls, contains('account_group_new:4'));
    expect(sent(m.t, 'POST /v1/audience/epochs')!['epoch'], 4);
  });

  test('another device getting there first is fine', () async {
    final m = signedIn();
    m.t.replies['GET /v1/audience'] = const ServerReply(200, {
      'epoch': 0,
      'needs_rotation': false,
      'missing': ['maria'],
    });
    followers(m.t, []);
    m.t.replies['POST /v1/audience/epochs'] = const ServerReply(409, {});
    expect(await m.s.refresh(), isNotNull);
  });

  test('nothing to do sends nothing', () async {
    final m = signedIn();
    m.t.replies['GET /v1/audience'] = const ServerReply(200, {
      'epoch': 2,
      'needs_rotation': false,
      'missing': <String>[],
    });
    await m.s.refresh();
    expect(m.b.calls.where((c) => c.startsWith('account_group')), isEmpty);
    expect(m.t.calls.where((c) => c.contains('/v1/audience/epochs')), isEmpty);
  });

  test('without identity keys open nothing is attempted', () async {
    final m = signedIn();
    m.t.replies['GET /v1/me/identity'] = const ServerReply(500, {});
    await m.s.refresh();
    expect(m.t.calls, isNot(contains('GET /v1/audience')));
  });
}
