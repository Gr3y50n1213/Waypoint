import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/backend.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';

Future<({ServerAccountService a, FakeBackend b, FakeTransport t})>
signedIn() async {
  final b = accountBackend();
  final t = FakeTransport()..keyBundleExists = true;
  final a = ServerAccountService(b, t, pairPoll: Duration.zero);
  await a.logIn('maria', 'pw');
  t.calls.clear();
  t.bodies.clear();
  t.sentHeaders.clear();
  return (a: a, b: b, t: t);
}

Matcher problem(AccountProblem p) =>
    throwsA(isA<AccountException>().having((e) => e.problem, 'problem', p));

void main() {
  group('naming this phone', () {
    test('the login tells the server what the phone is called', () async {
      final b = accountBackend()..deviceNameResult = 'Galaxy A13';
      final t = FakeTransport()..keyBundleExists = true;
      await ServerAccountService(b, t).logIn('maria', 'pw');
      final finish = t.bodies[t.calls.indexOf('POST /v1/auth/login/finish')]!;
      expect(finish['device_name'], 'Galaxy A13');
    });
  });

  group('the device list', () {
    test('shows each device and which one is this phone', () async {
      final s = await signedIn();
      final list = await s.a.devices();
      expect(list.map((d) => d.name), ['Galaxy A13', 'Tab S11+']);
      expect(list.map((d) => d.current), [true, false]);
      expect(s.t.calls, ['GET /v1/devices']);
    });

    test(
      'signing a device out sends one request, and "already gone" is fine',
      () async {
        final s = await signedIn();
        await s.a.revokeDevice('bbbb');
        expect(s.t.calls, ['DELETE /v1/devices/bbbb']);
        s.t.statusFor = (c) => 404;
        await s.a.revokeDevice('bbbb');
      },
    );

    test('an ended sign-in is reported as such', () async {
      final s = await signedIn();
      s.t.statusFor = (c) => 401;
      await expectLater(
        s.a.revokeDevice('bbbb'),
        problem(AccountProblem.signInAgain),
      );
    });

    test('all of it needs a sign-in', () async {
      final a = ServerAccountService(accountBackend(), FakeTransport());
      await expectLater(a.devices(), problem(AccountProblem.signInAgain));
      await expectLater(
        a.revokeDevice('x'),
        problem(AccountProblem.signInAgain),
      );
    });
  });

  group('the new device', () {
    test('starts with fresh keys and a code the server is never sent', () async {
      final b = accountBackend()..deviceNameResult = 'Tab S11+';
      final t = FakeTransport();
      final a = ServerAccountService(b, t, pairPoll: Duration.zero);
      final h = await a.startPairing();
      expect(b.accountSteps, ['account_pair_begin', 'account_pair_qr']);
      expect(t.calls, ['POST /v1/pair/start']);
      expect(t.bodies.single, {'device_name': 'Tab S11+', 'bundle': 'bundle'});
      expect(
        h.qrText,
        startsWith('waypoint-pair:2:ffeeddccbbaa99887766554433221100:'),
      );
      expect(
        t.bodies.toString(),
        isNot(contains('5e' * 16)),
        reason: "the code's secret goes by camera only",
      );
      expect(
        h.qrText,
        isNot(contains(h.pollToken)),
        reason: 'the poll token never goes in the code',
      );
    });

    test('waits, then joins when approved, and is then signed in with the key open', () async {
      final b = accountBackend();
      final t = FakeTransport()
        ..pairResults.addAll([
          const ServerReply(200, {'status': 'pending'}),
          const ServerReply(200, {
            'status': 'approved',
            'account_id': 'acc',
            'username': 'maria',
            'session_token': 'newtok',
            'expires_ms': 1,
            'eph_pub': 'e',
            'pq_ct': 'p',
            'sealed': 's',
          }),
        ]);
      final a = ServerAccountService(b, t, pairPoll: Duration.zero);
      final h = await a.startPairing();
      expect(await a.completePairing(h), isTrue);
      expect(t.calls.where((c) => c.endsWith('/result')).length, 2);
      expect(
        t.sentHeaders.whereType<Map<String, String>>().every(
          (x) => x['x-pair-token'] == 'poll',
        ),
        isTrue,
        reason: 'every poll proves it is the new device',
      );
      expect(b.accountSteps, contains('account_pair_finish'));
      expect(a.session!.token, 'newtok');
      expect(a.session!.username, 'maria');
      expect(a.canSync, isTrue);
      expect(AccountSession.tryParse(b.savedAccount)!.token, 'newtok');
      // Another device's approval counts as a fresh sign-in, so this phone joins the ledger.
      expect(a.freshSignIn, isTrue);
    });

    test('a refusal says so and signs nothing in', () async {
      final t = FakeTransport()
        ..pairResults.add(const ServerReply(200, {'status': 'denied'}));
      final a = ServerAccountService(
        accountBackend(),
        t,
        pairPoll: Duration.zero,
      );
      final h = await a.startPairing();
      await expectLater(
        a.completePairing(h),
        problem(AccountProblem.pairingDenied),
      );
      expect(a.session, isNull);
    });

    test(
      'a dropped request while making the code is tried once more',
      () async {
        final t = FakeTransport()..pairStartDrops = 1;
        final a = ServerAccountService(
          accountBackend(),
          t,
          pairPoll: Duration.zero,
        );
        final h = await a.startPairing();
        expect(h.pairId, 'ffeeddccbbaa99887766554433221100');
        expect(t.calls.where((c) => c == 'POST /v1/pair/start').length, 2);
      },
    );

    test('two dropped requests while making the code say the server cannot be reached', () async {
      final t = FakeTransport()..pairStartDrops = 2;
      final a = ServerAccountService(
        accountBackend(),
        t,
        pairPoll: Duration.zero,
      );
      await expectLater(a.startPairing(), problem(AccountProblem.offline));
    });

    test('polls that do not get through are tried again, and the device still joins', () async {
      final b = accountBackend();
      final t = FakeTransport()
        ..pairExpiresMs = DateTime.now().millisecondsSinceEpoch + 600000
        ..pairPollDrops = 2
        ..pairResults.add(
          const ServerReply(200, {
            'status': 'approved',
            'account_id': 'acc',
            'username': 'maria',
            'session_token': 'newtok',
            'expires_ms': 1,
            'eph_pub': 'e',
            'pq_ct': 'p',
            'sealed': 's',
          }),
        );
      final a = ServerAccountService(b, t, pairPoll: Duration.zero);
      final h = await a.startPairing();
      expect(await a.completePairing(h), isTrue);
      expect(t.calls.where((c) => c.endsWith('/result')).length, 3);
      expect(a.session!.token, 'newtok');
    });

    test(
      'a lost connection and then an unknown code says the connection dropped',
      () async {
        final t = FakeTransport()
          ..pairExpiresMs = DateTime.now().millisecondsSinceEpoch + 600000
          ..pairPollDrops = 1
          ..pairResults.add(const ServerReply(404, {}));
        final a = ServerAccountService(
          accountBackend(),
          t,
          pairPoll: Duration.zero,
        );
        final h = await a.startPairing();
        await expectLater(
          a.completePairing(h),
          throwsA(
            isA<AccountException>()
                .having(
                  (e) => e.problem,
                  'problem',
                  AccountProblem.pairingExpired,
                )
                .having(
                  (e) => e.message,
                  'message',
                  contains('lost its connection'),
                ),
          ),
        );
      },
    );

    test('a dropped poll after the code ran out ends the wait', () async {
      final t = FakeTransport()..pairPollDrops = 1;
      final a = ServerAccountService(
        accountBackend(),
        t,
        pairPoll: Duration.zero,
      );
      final h = await a.startPairing();
      await expectLater(a.completePairing(h), problem(AccountProblem.offline));
    });

    test('a code that ran out of time says so', () async {
      final t = FakeTransport()..pairResults.add(const ServerReply(404, {}));
      final a = ServerAccountService(
        accountBackend(),
        t,
        pairPoll: Duration.zero,
      );
      final h = await a.startPairing();
      await expectLater(
        a.completePairing(h),
        problem(AccountProblem.pairingExpired),
      );
    });

    test('leaving the screen stops the waiting without joining', () async {
      final t = FakeTransport();
      final a = ServerAccountService(
        accountBackend(),
        t,
        pairPoll: Duration.zero,
      );
      final h = await a.startPairing();
      h.cancelled = true;
      expect(await a.completePairing(h), isFalse);
      expect(t.calls.where((c) => c.endsWith('/result')), isEmpty);
      expect(a.session, isNull);
    });

    test(
      'an answer that cannot be opened leaves the phone signed out',
      () async {
        final b = accountBackend();
        final real = b.accountHandler!;
        b.accountHandler = (m, a) => m == 'account_pair_finish'
            ? throw BackendError('pairing_unreadable')
            : real(m, a);
        final t = FakeTransport()
          ..pairResults.add(
            const ServerReply(200, {
              'status': 'approved',
              'account_id': 'acc',
              'username': 'maria',
              'session_token': 't',
              'expires_ms': 1,
              'eph_pub': 'e',
              'pq_ct': 'p',
              'sealed': 's',
            }),
          );
        final a = ServerAccountService(b, t, pairPoll: Duration.zero);
        final h = await a.startPairing();
        await expectLater(
          a.completePairing(h),
          problem(AccountProblem.pairingFailed),
        );
        expect(a.session, isNull);
        expect(a.canSync, isFalse);
      },
    );

    test(
      'a server that is unreachable stops the waiting with a plain message',
      () async {
        final t = FakeTransport();
        final a = ServerAccountService(
          accountBackend(),
          t,
          pairPoll: Duration.zero,
        );
        final h = await a.startPairing();
        t.failWith = AccountException(
          AccountProblem.offline,
          'Cannot reach the server. Check your connection and try again.',
        );
        await expectLater(
          a.completePairing(h),
          problem(AccountProblem.offline),
        );
      },
    );
  });

  group('approving a new device', () {
    test('reads the code, shows who is asking, and approves with what the core sealed', () async {
      final s = await signedIn();
      final r = await s.a.inspectPairing('waypoint-pair:1:x');
      expect(r.deviceName, 'Tab S11+');
      expect(s.t.calls, ['GET /v1/pair/ffeeddccbbaa99887766554433221100']);
      await s.a.approvePairing(r);
      expect(
        s.t.calls.last,
        'POST /v1/pair/ffeeddccbbaa99887766554433221100/approve',
      );
      expect(s.t.bodies.last, {'eph_pub': 'e', 'pq_ct': 'p', 'sealed': 's'});
      expect(
        s.b.accountSteps,
        containsAll(['account_pair_parse', 'account_pair_approve']),
      );
    });

    test("the code's secret goes to the core and never to the server", () async {
      final s = await signedIn();
      final real = s.b.accountHandler!;
      Map<String, Object?>? sealedWith;
      s.b.accountHandler = (m, a) {
        if (m == 'account_pair_approve') sealedWith = a;
        return real(m, a);
      };
      final r = await s.a.inspectPairing('waypoint-pair:2:x');
      await s.a.approvePairing(r);
      expect(sealedWith!['secret'], '5e' * 16);
      expect(s.t.bodies.toString(), isNot(contains('5e' * 16)));
      expect(s.t.calls.join(' '), isNot(contains('5e' * 16)));
    });

    test('something that is not a pairing code is refused before the server is asked', () async {
      final s = await signedIn();
      final real = s.b.accountHandler!;
      s.b.accountHandler = (m, a) => m == 'account_pair_parse'
          ? throw BackendError('bad_pairing')
          : real(m, a);
      await expectLater(
        s.a.inspectPairing('hello'),
        problem(AccountProblem.notAPairingCode),
      );
      expect(s.t.calls, isEmpty);
    });

    test('a code that has expired says so', () async {
      final s = await signedIn();
      s.t.statusFor = (c) => 404;
      await expectLater(
        s.a.inspectPairing('waypoint-pair:1:x'),
        problem(AccountProblem.pairingExpired),
      );
    });

    test(
      'keys that do not match the code stop everything and nothing is sent',
      () async {
        final s = await signedIn();
        final r = await s.a.inspectPairing('waypoint-pair:1:x');
        s.t.calls.clear();
        final real = s.b.accountHandler!;
        s.b.accountHandler = (m, a) => m == 'account_pair_approve'
            ? throw BackendError('commitment_mismatch')
            : real(m, a);
        await expectLater(
          s.a.approvePairing(r),
          problem(AccountProblem.pairingFailed),
        );
        expect(s.t.calls, isEmpty);
      },
    );

    test('a login that is too old asks for the password again', () async {
      final s = await signedIn();
      final r = await s.a.inspectPairing('waypoint-pair:1:x');
      s.t.statusFor = (c) => c.endsWith('/approve') ? 403 : null;
      await expectLater(
        s.a.approvePairing(r),
        problem(AccountProblem.freshLogin),
      );
    });

    test('without the key in memory it asks for the password first', () async {
      final b = accountBackend()..keyRestorable = false;
      final t = FakeTransport();
      b.savedAccount = const AccountSession(
        token: 't',
        accountId: 'acc',
        username: 'maria',
      ).toJson();
      final a = ServerAccountService(b, t);
      await a.restore();
      await expectLater(
        a.approvePairing(
          const PairingRequest(
            pairId: 'p',
            commitment: 'c',
            deviceName: 'x',
            bundle: 'b',
          ),
        ),
        problem(AccountProblem.signInAgain),
      );
    });

    test('refusing sends a refusal', () async {
      final s = await signedIn();
      final r = await s.a.inspectPairing('waypoint-pair:1:x');
      await s.a.denyPairing(r);
      expect(
        s.t.calls.last,
        'POST /v1/pair/ffeeddccbbaa99887766554433221100/deny',
      );
    });
  });

  group('deleting the account', () {
    test('proves the password with a fresh login, deletes, and leaves nothing signed in', () async {
      final s = await signedIn();
      await s.a.deleteAccount('pw');
      final order = s.t.calls;
      expect(
        order.indexOf('POST /v1/auth/login/finish'),
        lessThan(order.indexOf('DELETE /v1/me')),
      );
      expect(s.a.session, isNull);
      expect(s.a.canSync, isFalse);
      expect(s.b.savedAccount, isNull);
      expect(s.b.accountSteps.last, 'account_forget');
    });

    test('a wrong password deletes nothing', () async {
      final s = await signedIn();
      final real = s.b.accountHandler!;
      s.b.accountHandler = (m, a) => m == 'account_login_finish'
          ? throw BackendError('login_failed')
          : real(m, a);
      await expectLater(
        s.a.deleteAccount('wrong'),
        problem(AccountProblem.wrongLogin),
      );
      expect(s.t.calls, isNot(contains('DELETE /v1/me')));
      expect(s.a.session, isNotNull);
    });

    test('needs a sign-in', () async {
      final a = ServerAccountService(accountBackend(), FakeTransport());
      await expectLater(
        a.deleteAccount('pw'),
        problem(AccountProblem.signInAgain),
      );
    });
  });
}
