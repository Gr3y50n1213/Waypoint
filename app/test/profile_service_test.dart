import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/ledger_join.dart';
import 'package:waypoint_app/profile_service.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';

/// Answers like the server for a few routes and remembers what was asked.
class ProfileTransport implements AccountTransport {
  final calls = <String>[];
  final bodies = <Map<String, Object?>?>[];
  final tokens = <String?>[];
  final replies = <String, ServerReply>{};
  Object? failWith;

  /// Called after each request is answered (to change later answers).
  void Function(String method, String path)? onCall;

  @override
  Future<ServerReply> send(
    String method,
    String path, {
    Map<String, Object?>? body,
    String? token,
    Map<String, String>? headers,
  }) async {
    calls.add('$method $path');
    bodies.add(body);
    tokens.add(token);
    final f = failWith;
    if (f != null) throw f;
    final reply = replies['$method $path'] ?? const ServerReply(200, {});
    onCall?.call(method, path);
    return reply;
  }
}

Map<String, Object?> profileJson({
  bool public = false,
  bool findable = false,
  bool avatar = false,
  bool cover = false,
  int rev = 0,
  int requests = 0,
}) => {
  'username': 'maria',
  'display_name': 'Maria Reyes',
  'bio': 'Early runs.',
  'public': public,
  'findable': findable,
  'followers': 12,
  'following': 31,
  'requests': requests,
  'has_avatar': avatar,
  'has_cover': cover,
  'photo_rev': rev,
};

({ServerProfileService s, ProfileTransport t, FakeBackend b, FakeAccount a})
make() {
  final t = ProfileTransport();
  final b = FakeBackend();
  final a = FakeAccount(
    session: const AccountSession(
      token: 'tok',
      accountId: 'acc1',
      username: 'maria',
    ),
  );
  return (s: ServerProfileService(b, t, a, '127.0.0.1:8787'), t: t, b: b, a: a);
}

Matcher problem(ProfileProblem p) =>
    throwsA(isA<ProfileException>().having((e) => e.problem, 'problem', p));

/// Seals and opens like the core for the tests: "S:" and the text.
Map<String, dynamic> ownSteps(String method, Map<String, Object?> args) {
  if (method == 'account_own_seal') {
    expect(args['purpose'], 'profile-bio');
    final text = utf8.decode(base64Decode(args['body'] as String));
    return {'sealed': base64Encode(utf8.encode('S:$text'))};
  }
  if (method == 'account_own_open') {
    final s = utf8.decode(base64Decode(args['sealed'] as String));
    return {'body': base64Encode(utf8.encode(s.substring(2)))};
  }
  throw BackendError('not here: $method');
}

void main() {
  group('a private bio (security audit H1)', () {
    test('is sent only sealed; a public one is plain text', () async {
      final m = make();
      m.b.accountHandler = ownSteps;
      m.t.replies['PUT /v1/profile'] = ServerReply(200, {
        ...profileJson(),
        'bio': '',
        'bio_sealed': base64Encode(utf8.encode('S:Early runs.')),
      });
      final p = await m.s.save(
        displayName: 'Maria Reyes',
        bio: 'Early runs.',
        isPublic: false,
        findable: false,
      );
      final sent = m.t.bodies.last!;
      expect(sent['bio'], '');
      expect(
        utf8.decode(base64Decode(sent['bio_sealed'] as String)),
        'S:Early runs.',
      );
      expect(p.bio, 'Early runs.', reason: 'opened on the phone');

      m.t.replies['PUT /v1/profile'] = ServerReply(
        200,
        profileJson(public: true),
      );
      await m.s.save(
        displayName: 'Maria Reyes',
        bio: 'Early runs.',
        isPublic: true,
        findable: false,
      );
      expect(m.t.bodies.last!['bio'], 'Early runs.');
      expect(m.t.bodies.last!.containsKey('bio_sealed'), isFalse);
    });

    test('an old readable private bio is locked on the next refresh', () async {
      final m = make();
      m.b.accountHandler = (method, args) {
        if (method.startsWith('account_own')) return ownSteps(method, args);
        throw BackendError('not here');
      };
      m.t.replies['GET /v1/profile'] = ServerReply(200, profileJson());
      m.t.replies['PUT /v1/profile'] = ServerReply(200, {
        ...profileJson(),
        'bio': '',
        'bio_sealed': base64Encode(utf8.encode('S:Early runs.')),
      });
      await m.s.refresh();
      final put = m.t.calls.indexOf('PUT /v1/profile');
      expect(put, isNot(-1), reason: 'saved again, sealed');
      expect(m.t.bodies[put]!['bio'], '');
      expect(m.s.mine!.bio, 'Early runs.');
    });

    test('a bio that cannot be locked is not sent at all', () async {
      final m = make();
      m.b.accountHandler = (method, args) =>
          throw BackendError('no_master_key');
      await expectLater(
        m.s.save(
          displayName: 'Maria Reyes',
          bio: 'Early runs.',
          isPublic: false,
          findable: false,
        ),
        problem(ProfileProblem.other),
      );
      expect(m.t.calls.where((c) => c == 'PUT /v1/profile'), isEmpty);
    });
  });

  group('profile codes', () {
    test('write and read back', () {
      final code = profileCodeFor('maria', 'waypoint.example.org');
      expect(code, 'waypoint-profile:1:maria@waypoint.example.org');
      expect(parseProfileCode(code, 'waypoint.example.org')!.username, 'maria');
      expect(
        parseProfileCode('  $code\n', 'waypoint.example.org')!.username,
        'maria',
      );
      expect(parseProfileCode(code, 'waypoint.example.org')!.fingerprint, null);
    });

    test('version 2 carries the key fingerprint', () {
      final fp = 'ab' * 32;
      final code = profileCodeFor('maria', '127.0.0.1:8787', fingerprint: fp);
      expect(code, 'waypoint-profile:2:$fp:maria@127.0.0.1:8787');
      final back = parseProfileCode(code, '127.0.0.1:8787')!;
      expect(back.username, 'maria');
      expect(back.fingerprint, fp);
      // Upper-case hex is read the same.
      expect(
        parseProfileCode(
          code.replaceAll('ab', 'AB'),
          '127.0.0.1:8787',
        )!.fingerprint,
        fp,
      );
    });

    test('a port in the server address is kept', () {
      expect(
        parseProfileCode(
          'waypoint-profile:1:maria@127.0.0.1:8787',
          '127.0.0.1:8787',
        )!.username,
        'maria',
      );
    });

    test('other text, other servers and bad names are refused', () {
      const s = 'waypoint.example.org';
      final fp = 'cd' * 32;
      expect(parseProfileCode('hello', s), isNull);
      expect(parseProfileCode('waypoint-pair:1:abc:def', s), isNull);
      expect(parseProfileCode('waypoint-profile:2:maria@$s', s), isNull);
      expect(parseProfileCode('waypoint-profile:3:$fp:maria@$s', s), isNull);
      expect(
        parseProfileCode('waypoint-profile:2:${'zz' * 32}:maria@$s', s),
        isNull,
      );
      expect(
        parseProfileCode('waypoint-profile:2:${fp.substring(2)}:maria@$s', s),
        isNull,
        reason: 'a short fingerprint',
      );
      expect(
        parseProfileCode('waypoint-profile:2:$fp:maria@other.org', s),
        isNull,
      );
      expect(parseProfileCode('waypoint-profile:1:maria@other.org', s), isNull);
      expect(parseProfileCode('waypoint-profile:1:maria', s), isNull);
      expect(parseProfileCode('waypoint-profile:1:a@$s', s), isNull);
      expect(parseProfileCode('waypoint-profile:1:ma ria@$s', s), isNull);
      expect(parseProfileCode('waypoint-profile:1:../etc@$s', s), isNull);
    });

    test('the service tells the person what went wrong', () {
      final m = make();
      expect(
        () => m.s.readCode('nope'),
        problem(ProfileProblem.notAProfileCode),
      );
      expect(
        m.s.readCode('waypoint-profile:1:Sam.O@127.0.0.1:8787').username,
        'sam.o',
      );
      expect(m.s.myCode, 'waypoint-profile:1:maria@127.0.0.1:8787');
    });
  });

  group('your profile', () {
    test('is read with the session token and kept', () async {
      final m = make();
      m.t.replies['GET /v1/profile'] = ServerReply(
        200,
        profileJson(requests: 2),
      );
      var told = 0;
      m.s.addListener(() => told++);
      final p = await m.s.refresh();
      expect(p!.displayName, 'Maria Reyes');
      expect(p.requests, 2);
      expect(p.isPublic, false);
      expect(m.s.mine, same(p));
      expect(m.t.tokens, everyElement('tok'));
      expect(m.t.calls.first, 'GET /v1/profile');
      expect(told, greaterThan(0));
    });

    test('signed out: nothing is asked and nothing is kept', () async {
      final m = make();
      await m.a.endExpiredSession();
      expect(await m.s.refresh(), isNull);
      expect(m.t.calls, isEmpty);
      expect(m.s.myCode, isNull);
      expect(m.s.mine, isNull);
    });

    test('an ended session signs the app out and says so', () async {
      final m = make();
      m.t.replies['GET /v1/profile'] = const ServerReply(401, {});
      await expectLater(m.s.refresh(), problem(ProfileProblem.signedOut));
      expect(m.a.session, isNull);
    });

    test('offline is reported plainly', () async {
      final m = make();
      m.t.failWith = AccountException(AccountProblem.offline, 'no network');
      await expectLater(m.s.refresh(), problem(ProfileProblem.offline));
    });

    test('saving sends the text and both switches', () async {
      final m = make();
      m.t.replies['PUT /v1/profile'] = ServerReply(
        200,
        profileJson(public: true, findable: true),
      );
      final p = await m.s.save(
        displayName: 'Maria Reyes',
        bio: 'Early runs.',
        isPublic: true,
        findable: true,
      );
      expect(p.isPublic, true);
      expect(m.t.bodies.first, {
        'display_name': 'Maria Reyes',
        'bio': 'Early runs.',
        'public': true,
        'findable': true,
      });
    });

    test('going public sends the photos kept on this phone', () async {
      final m = make();
      m.b.keptPhotos['acc1/avatar'] = Uint8List.fromList([1, 2, 3]);
      m.t.replies['PUT /v1/profile'] = ServerReply(
        200,
        profileJson(public: true),
      );
      m.t.replies['PUT /v1/profile/photo/avatar'] = ServerReply(
        200,
        profileJson(public: true, avatar: true, rev: 1),
      );
      await m.s.save(
        displayName: 'M',
        bio: '',
        isPublic: true,
        findable: false,
      );
      expect(m.t.calls, ['PUT /v1/profile', 'PUT /v1/profile/photo/avatar']);
      expect(m.t.bodies.last, {
        'data': base64Encode([1, 2, 3]),
      });
      expect(m.s.mine!.hasAvatar, true);
    });

    test('a private profile sends no photos', () async {
      final m = make();
      m.b.keptPhotos['acc1/cover'] = Uint8List.fromList([9]);
      m.t.replies['PUT /v1/profile'] = ServerReply(200, profileJson());
      await m.s.save(
        displayName: 'M',
        bio: '',
        isPublic: false,
        findable: false,
      );
      expect(m.t.calls, ['PUT /v1/profile']);
    });

    test('a photo that cannot be sent stays on the phone', () async {
      final m = make();
      m.b.keptPhotos['acc1/avatar'] = Uint8List.fromList([1]);
      m.t.replies['PUT /v1/profile'] = ServerReply(
        200,
        profileJson(public: true),
      );
      m.t.replies['PUT /v1/profile/photo/avatar'] = const ServerReply(422, {});
      await m.s.save(
        displayName: 'M',
        bio: '',
        isPublic: true,
        findable: false,
      );
      expect(m.b.keptPhotos['acc1/avatar'], isNotNull);
      expect(m.s.mine!.hasAvatar, false);
    });
  });

  group('choosing a photo', () {
    test(
      'keeps the made-small picture on the phone and sends it when public',
      () async {
        final m = make();
        m.t.replies['GET /v1/profile'] = ServerReply(
          200,
          profileJson(public: true),
        );
        await m.s.refresh();
        m.t.calls.clear();
        m.b.pickedPhoto = Uint8List.fromList([7, 7]);
        m.t.replies['PUT /v1/profile/photo/cover'] = ServerReply(
          200,
          profileJson(public: true, cover: true, rev: 1),
        );
        expect(await m.s.choosePhoto(PhotoKind.cover), true);
        expect(m.b.calls, contains('profilePhotoPick:cover'));
        expect(m.b.keptPhotos['acc1/cover'], [7, 7]);
        expect(m.t.calls, ['PUT /v1/profile/photo/cover']);
        expect(await m.s.myPhoto(PhotoKind.cover), [7, 7]);
      },
    );

    test('on a private profile it stays only on the phone', () async {
      final m = make();
      m.t.replies['GET /v1/profile'] = ServerReply(200, profileJson());
      await m.s.refresh();
      m.t.calls.clear();
      m.b.pickedPhoto = Uint8List.fromList([5]);
      expect(await m.s.choosePhoto(PhotoKind.avatar), true);
      expect(m.t.calls, isEmpty);
      expect(await m.s.myPhoto(PhotoKind.avatar), [5]);
    });

    test('a photo the check flags cannot be your picture, and is not kept', () async {
      // Safety review 2026-11-17, H5: a profile picture shows beside everything you do.
      final m = make();
      m.t.replies['GET /v1/profile'] = ServerReply(200, profileJson());
      await m.s.refresh();
      m.t.calls.clear();
      m.b.pickedPhoto = Uint8List.fromList([5]);
      m.s.photoCheck = (_, _) async => true;
      await expectLater(
        m.s.choosePhoto(PhotoKind.avatar),
        throwsA(isA<ProfileException>().having((e) => e.message, 'message', contains('Choose another'))),
      );
      expect(m.b.keptPhotos, isEmpty);
      expect(m.t.calls, isEmpty);
    });

    test('cancelling changes nothing', () async {
      final m = make();
      m.b.pickedPhoto = null;
      expect(await m.s.choosePhoto(PhotoKind.avatar), false);
      expect(m.b.keptPhotos, isEmpty);
      expect(m.t.calls, isEmpty);
    });

    test('removing deletes the copy here and on the server', () async {
      final m = make();
      m.t.replies['GET /v1/profile'] = ServerReply(
        200,
        profileJson(public: true, avatar: true),
      );
      await m.s.refresh();
      m.b.keptPhotos['acc1/avatar'] = Uint8List.fromList([1]);
      m.t.replies['DELETE /v1/profile/photo/avatar'] = ServerReply(
        200,
        profileJson(public: true),
      );
      m.t.calls.clear();
      await m.s.removePhoto(PhotoKind.avatar);
      expect(m.b.keptPhotos, isEmpty);
      expect(m.t.calls, ['DELETE /v1/profile/photo/avatar']);
      expect(m.s.mine!.hasAvatar, false);
    });

    test('forgetting local photos clears both', () async {
      final m = make();
      m.b.keptPhotos['acc1/avatar'] = Uint8List.fromList([1]);
      m.b.keptPhotos['acc1/cover'] = Uint8List.fromList([2]);
      await m.s.forgetLocalPhotos('acc1');
      expect(m.b.keptPhotos, isEmpty);
    });
  });

  group('other people', () {
    test('a private profile reads as locked, a public one in full', () async {
      final m = make();
      m.t.replies['GET /v1/people/tara'] = const ServerReply(200, {
        'username': 'tara',
        'display_name': 'Tara T',
        'public': false,
        'relation': 'none',
        'follows_you': false,
      });
      m.t.replies['GET /v1/people/ugo'] = const ServerReply(200, {
        'username': 'ugo',
        'display_name': '',
        'public': true,
        'relation': 'following',
        'follows_you': true,
        'bio': 'Hi',
        'followers': 4,
        'following': 5,
      });
      final tara = await m.s.person('tara');
      expect(tara.locked, true);
      expect(tara.bio, isNull);
      expect(tara.relation, Relation.none);
      final ugo = await m.s.person('ugo');
      expect(ugo.locked, false);
      expect(ugo.shownName, 'ugo', reason: 'no display name: the username');
      expect(ugo.relation, Relation.following);
      expect(ugo.followsYou, true);
      expect(ugo.followers, 4);
    });

    test('a missing or blocked person is not found', () async {
      final m = make();
      m.t.replies['GET /v1/people/ghost'] = const ServerReply(404, {});
      await expectLater(m.s.person('ghost'), problem(ProfileProblem.notFound));
    });

    test('names are encoded in the path', () async {
      final m = make();
      await m.s.person('a/b').then((_) {}, onError: (_) {});
      expect(m.t.calls.single, 'GET /v1/people/a%2Fb');
    });

    test('searching sends the text and lists the matches', () async {
      final m = make();
      m.t.replies['GET /v1/search?q=ca+r'] = const ServerReply(200, {
        'people': [
          {
            'username': 'carl',
            'display_name': 'Carl',
            'public': true,
            'since_ms': 1,
          },
        ],
      });
      final r = await m.s.search('  ca r ');
      expect(r.single.username, 'carl');
      expect(r.single.isPublic, true);
    });

    test('too many searches says how long to wait', () async {
      final m = make();
      m.t.replies['GET /v1/search?q=abc'] = const ServerReply(
        429,
        {},
        retryAfterS: 12,
      );
      await expectLater(
        m.s.search('abc'),
        throwsA(
          isA<ProfileException>()
              .having((e) => e.problem, 'problem', ProfileProblem.tooMany)
              .having((e) => e.message, 'message', contains('12 seconds')),
        ),
      );
    });

    test('following answers with where you now stand', () async {
      final m = make();
      m.t.replies['POST /v1/follow/wren'] = const ServerReply(200, {
        'state': 'following',
      });
      m.t.replies['POST /v1/follow/xena'] = const ServerReply(200, {
        'state': 'requested',
      });
      expect(await m.s.follow('wren'), Relation.following);
      expect(await m.s.follow('xena'), Relation.requested);
      await m.s.unfollow('xena');
      expect(m.t.calls.last, 'DELETE /v1/follow/xena');
    });

    test('lists and actions use the right routes', () async {
      final m = make();
      m.t.replies['GET /v1/requests'] = const ServerReply(200, {
        'people': [
          {
            'username': 'yuri',
            'display_name': '',
            'public': false,
            'since_ms': 5,
          },
        ],
      });
      for (final path in ['followers', 'following', 'blocks']) {
        m.t.replies['GET /v1/$path'] = const ServerReply(200, {'people': []});
      }
      expect((await m.s.requests()).single.shownName, 'yuri');
      await m.s.followers();
      await m.s.following();
      await m.s.blocked();
      await m.s.approve('yuri');
      await m.s.decline('yuri');
      await m.s.removeFollower('yuri');
      await m.s.block('yuri');
      await m.s.unblock('yuri');
      expect(
        m.t.calls,
        containsAllInOrder([
          'GET /v1/requests',
          'GET /v1/followers',
          'GET /v1/following',
          'GET /v1/blocks',
          'POST /v1/requests/yuri/approve',
          'POST /v1/requests/yuri/decline',
          'DELETE /v1/followers/yuri',
          'POST /v1/blocks/yuri',
          'DELETE /v1/blocks/yuri',
        ]),
      );
    });

    test("someone's public photo is fetched once and kept", () async {
      final m = make();
      m.t.replies['GET /v1/people/ugo/photo/avatar'] = ServerReply(200, {
        'data': base64Encode([4, 5, 6]),
        'rev': 3,
      });
      const ugo = PersonView(
        username: 'ugo',
        displayName: 'Ugo',
        isPublic: true,
        relation: Relation.none,
        followsYou: false,
        hasAvatar: true,
        photoRev: 3,
      );
      expect(await m.s.photoOf(ugo, PhotoKind.avatar), [4, 5, 6]);
      expect(await m.s.photoOf(ugo, PhotoKind.avatar), [4, 5, 6]);
      expect(m.t.calls.length, 1, reason: 'the second look uses the copy');
      expect(
        await m.s.photoOf(ugo, PhotoKind.cover),
        isNull,
        reason: 'none set',
      );
      expect(m.t.calls.length, 1);
    });

    test("someone's photo the check flags is not shown, and is checked once", () async {
      final m = make();
      m.t.replies['GET /v1/people/ugo/photo/avatar'] = ServerReply(200, {
        'data': base64Encode([4, 5, 6]),
        'rev': 3,
      });
      var checks = 0;
      m.s.photoCheck = (key, bytes) async {
        checks++;
        expect(bytes, [4, 5, 6]);
        return true;
      };
      const ugo = PersonView(
        username: 'ugo',
        displayName: 'Ugo',
        isPublic: true,
        relation: Relation.none,
        followsYou: false,
        hasAvatar: true,
        photoRev: 3,
      );
      expect(await m.s.photoOf(ugo, PhotoKind.avatar), isNull);
      expect(await m.s.photoOf(ugo, PhotoKind.avatar), isNull);
      expect(checks, 1);
      expect(m.t.calls.length, 1);
    });

    test('a locked profile has no photos to fetch', () async {
      final m = make();
      const tara = PersonView(
        username: 'tara',
        displayName: 'Tara',
        isPublic: false,
        relation: Relation.none,
        followsYou: false,
      );
      expect(await m.s.photoOf(tara, PhotoKind.avatar), isNull);
      expect(m.t.calls, isEmpty);
    });
  });

  group('identity keys', () {
    final myFp = 'aa' * 32;
    final theirFp = 'bb' * 32;

    /// Core answers for the identity steps; [check] decides what someone's keys fingerprint to.
    void core(FakeBackend b, {String Function()? check, bool bad = false}) {
      b.accountHandler = (method, args) {
        b.calls.add(method);
        switch (method) {
          case 'account_identity_create':
            return {
              'public': 'PUB',
              'claim': 'CLAIM',
              'sealed': 'SEALED',
              'fingerprint': myFp,
              'words': 'AAAA BBBB CCCC DDDD EEEE FFFF GGGG HHHH',
            };
          case 'account_identity_open':
            return {
              'fingerprint': myFp,
              'words': 'OPEN ED00 0000 0000 0000 0000 0000 0000',
            };
          case 'account_identity_mine':
            return {'account_id': 'acc1', 'public': 'PUB', 'claim': 'CLAIM'};
          case 'account_identity_check':
            if (bad) throw BackendError('bad_identity');
            return {
              'fingerprint': check?.call() ?? theirFp,
              'words': 'THEM 0000 0000 0000 0000 0000 0000 0000',
            };
        }
        throw BackendError('unknown $method');
      };
    }

    test('the first refresh makes the keys, publishes them, and the code carries them', () async {
      final m = make();
      core(m.b);
      m.t.replies['GET /v1/profile'] = ServerReply(200, profileJson());
      m.t.replies['GET /v1/me/identity'] = const ServerReply(404, {});
      m.t.replies['PUT /v1/me/identity'] = const ServerReply(201, {});
      await m.s.refresh();
      expect(m.b.calls, contains('account_identity_create'));
      final put = m.t.bodies[m.t.calls.indexOf('PUT /v1/me/identity')]!;
      expect(put, {'public': 'PUB', 'claim': 'CLAIM', 'sealed': 'SEALED'});
      expect(m.s.myCode, 'waypoint-profile:2:$myFp:maria@127.0.0.1:8787');
      expect(m.s.mySafetyWords, startsWith('AAAA'));
      // Once made, a later refresh does not make or open them again.
      m.t.calls.clear();
      m.b.calls.clear();
      await m.s.refresh();
      expect(m.t.calls, isNot(contains('GET /v1/me/identity')));
      expect(m.b.calls, isNot(contains('account_identity_create')));
    });

    test('two key setups at once make one set of keys', () async {
      final m = make();
      core(m.b);
      m.t.replies['GET /v1/me/identity'] = const ServerReply(404, {});
      m.t.replies['PUT /v1/me/identity'] = const ServerReply(201, {});
      await Future.wait([m.s.ensureIdentity(), m.s.ensureIdentity()]);
      expect(m.b.calls.where((c) => c == 'account_identity_create').length, 1);
    });

    test('keys the server refused are dropped for the ones it has', () async {
      final m = make();
      core(m.b);
      m.t.replies['GET /v1/me/identity'] = const ServerReply(404, {});
      m.t.replies['PUT /v1/me/identity'] = const ServerReply(409, {});
      // After the refusal the published keys are read and opened.
      m.t.onCall = (method, path) {
        if (method == 'PUT' && path == '/v1/me/identity') {
          m.t.replies['GET /v1/me/identity'] = const ServerReply(200, {'public': 'PUB2', 'claim': 'C2', 'sealed': 'S2'});
        }
      };
      await m.s.ensureIdentity();
      expect(m.b.calls, containsAllInOrder(['account_identity_create', 'account_identity_open']));
    });

    test('keys made on another device are opened, not made again', () async {
      final m = make();
      core(m.b);
      m.t.replies['GET /v1/profile'] = ServerReply(200, profileJson());
      m.t.replies['GET /v1/me/identity'] = const ServerReply(200, {
        'public': 'PUB',
        'claim': 'CLAIM',
        'sealed': 'SEALED',
      });
      await m.s.refresh();
      expect(m.b.calls, contains('account_identity_open'));
      expect(m.b.calls, isNot(contains('account_identity_create')));
      expect(m.t.calls, isNot(contains('PUT /v1/me/identity')));
      expect(m.s.myCode, contains(myFp));
    });

    test('without the master key the profile still works and the code stays at version 1', () async {
      final m = make();
      core(m.b);
      m.a.keyOpen = false;
      m.t.replies['GET /v1/profile'] = ServerReply(200, profileJson());
      await m.s.refresh();
      expect(m.t.calls, ['GET /v1/profile']);
      expect(m.s.myCode, startsWith('waypoint-profile:1:'));
    });

    test('a failure making the keys does not break the profile', () async {
      final m = make();
      core(m.b);
      m.t.replies['GET /v1/profile'] = ServerReply(200, profileJson());
      m.t.replies['GET /v1/me/identity'] = const ServerReply(404, {});
      m.t.replies['PUT /v1/me/identity'] = const ServerReply(409, {});
      expect(await m.s.refresh(), isNotNull);
      expect(
        m.s.myCode,
        startsWith('waypoint-profile:1:'),
        reason: 'not published, not used',
      );
    });

    Map<String, Object?> person(String user) => {
      'username': user,
      'display_name': '',
      'public': true,
      'relation': 'none',
      'follows_you': false,
    };

    void someone(ProfileTransport t, {bool keys = true}) {
      t.replies['GET /v1/people/sam'] = ServerReply(200, person('sam'));
      t.replies['GET /v1/people/sam/identity'] = keys
          ? const ServerReply(200, {
              'account_id': 'acc-sam',
              'public': 'P',
              'claim': 'C',
            })
          : const ServerReply(404, {});
    }

    test('someone seen for the first time is remembered; the same keys later are fine', () async {
      final m = make();
      core(m.b);
      someone(m.t);
      final first = await m.s.person('sam');
      expect(first.keyCheck, KeyCheck.firstSeen);
      expect(first.safetyWords, startsWith('THEM'));
      expect(m.b.prefs['keys:127.0.0.1:8787:sam'], theirFp);
      expect((await m.s.person('sam')).keyCheck, KeyCheck.same);
      expect(first.keysWarn, false);
    });

    test(
      'changed keys are flagged until the person trusts the new ones',
      () async {
        final m = make();
        var fp = theirFp;
        core(m.b, check: () => fp);
        someone(m.t);
        await m.s.person('sam');
        fp = 'cc' * 32;
        final changed = await m.s.person('sam');
        expect(changed.keyCheck, KeyCheck.changed);
        expect(changed.keysWarn, true);
        expect(
          m.b.prefs['keys:127.0.0.1:8787:sam'],
          theirFp,
          reason: 'not replaced silently',
        );
        await m.s.trustKeys('sam', changed.fingerprint!);
        expect((await m.s.person('sam')).keyCheck, KeyCheck.same);
      },
    );

    test(
      'a scanned code must match the keys, and a match replaces an old memory',
      () async {
        final m = make();
        core(m.b);
        someone(m.t);
        final ok = await m.s.person('sam', expectedFingerprint: theirFp);
        expect(ok.keyCheck, KeyCheck.matchesCode);
        final wrong = await m.s.person('sam', expectedFingerprint: 'dd' * 32);
        expect(wrong.keyCheck, KeyCheck.codeMismatch);
        expect(wrong.keysWarn, true);
        // An old remembered key is replaced by one proven by a scanned code.
        m.b.prefs['keys:127.0.0.1:8787:sam'] = 'ee' * 32;
        expect(
          (await m.s.person('sam', expectedFingerprint: theirFp)).keyCheck,
          KeyCheck.matchesCode,
        );
        expect(m.b.prefs['keys:127.0.0.1:8787:sam'], theirFp);
      },
    );

    test('keys whose claim does not check out are flagged', () async {
      final m = make();
      core(m.b, bad: true);
      someone(m.t);
      final p = await m.s.person('sam');
      expect(p.keyCheck, KeyCheck.invalid);
      expect(p.keysWarn, true);
      expect(m.b.prefs, isEmpty, reason: 'nothing remembered');
    });

    test('keys the ledger contradicts are flagged and never remembered; out of reach is not wrong', () async {
      final m = make();
      core(m.b);
      someone(m.t);
      final l = _Ledger(m.b, m.t);
      final s = ServerProfileService(m.b, m.t, m.a, '127.0.0.1:8787', ledger: l);
      l.status = 'mismatch';
      final p = await s.person('sam');
      expect(p.keyCheck, KeyCheck.invalid);
      expect(p.keysWarn, true);
      expect(m.b.prefs['keys:127.0.0.1:8787:sam'], isNull, reason: 'nothing remembered');
      // Asked once while the app runs, for the same keys.
      await s.person('sam');
      expect(l.asked, 1);
      // A code scanned from their own screen outweighs it.
      expect((await s.person('sam', expectedFingerprint: theirFp)).keyCheck, KeyCheck.matchesCode);
      // A ledger that cannot be reached leaves the usual checks to decide, but the keys are not
      // remembered until it has answered, and it is asked again.
      s.clear();
      l.status = 'unknown';
      m.b.prefs.remove('keys:127.0.0.1:8787:sam');
      expect((await s.person('sam')).keyCheck, KeyCheck.firstSeen);
      expect(m.b.prefs['keys:127.0.0.1:8787:sam'], isNull, reason: 'not remembered yet');
      await s.person('sam');
      expect(l.asked, 3);
      l.status = 'matches';
      expect((await s.person('sam')).keyCheck, KeyCheck.firstSeen);
      expect(m.b.prefs['keys:127.0.0.1:8787:sam'], theirFp, reason: 'remembered once known');
    });

    test('keys that came from a reset by credential warn until trusted', () async {
      // Full review 2026-11-17: one node can sign a reset alone, so new keys from one are not
      // taken on first sight.
      final m = make();
      core(m.b);
      someone(m.t);
      final l = _Ledger(m.b, m.t);
      final s = ServerProfileService(m.b, m.t, m.a, '127.0.0.1:8787', ledger: l);
      l.status = 'reset';
      final p = await s.person('sam');
      expect(p.keyCheck, KeyCheck.changed);
      expect(p.keysWarn, true);
      expect(m.b.prefs['keys:127.0.0.1:8787:sam'], isNull, reason: 'not remembered on its own');
      // Once the member chooses to trust them, they are the remembered keys.
      m.b.prefs['keys:127.0.0.1:8787:sam'] = theirFp;
      s.clear();
      expect((await s.person('sam')).keyCheck, KeyCheck.same);
    });

    test(
      'someone without keys yet shows no warning, unless a code promised keys',
      () async {
        final m = make();
        core(m.b);
        someone(m.t, keys: false);
        expect((await m.s.person('sam')).keyCheck, KeyCheck.none);
        expect(
          (await m.s.person('sam', expectedFingerprint: theirFp)).keyCheck,
          KeyCheck.codeMismatch,
        );
      },
    );
  });
}

/// A ledger whose answer about other people's keys the test sets.
class _Ledger extends LedgerJoin {
  _Ledger(FakeBackend b, ProfileTransport t) : super(b, t, '127.0.0.1:8787');
  String status = 'matches';
  int asked = 0;
  @override
  Future<String> checkOther(
    AccountSession s, {
    required String username,
    required String accountId,
    required String public,
  }) async {
    asked++;
    return status;
  }
}
