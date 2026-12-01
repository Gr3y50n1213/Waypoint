import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/ledger_join.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';

ServerAccountService make(FakeBackend b, FakeTransport t) =>
    ServerAccountService(b, t);

void main() {
  group('rules', () {
    test('names are tidied and checked like the core does', () {
      expect(normalizeUsername('  Maria.Runs '), 'maria.runs');
      expect(normalizeUsername('a_b-c.9'), 'a_b-c.9');
      expect(normalizeUsername('ab'), isNull, reason: 'too short');
      expect(normalizeUsername('a' * 33), isNull, reason: 'too long');
      expect(normalizeUsername('a' * 32), isNotNull);
      expect(normalizeUsername('bad name'), isNull);
      expect(normalizeUsername('maria!'), isNull);
      expect(normalizeUsername('émile'), isNull);
    });

    test('password strength follows length', () {
      expect(passwordStrength(''), 0);
      expect(passwordStrength('1234567'), 1);
      expect(passwordStrength('12345678'), 2);
      expect(passwordStrength('1234567890ab'), 3);
      expect(passwordStrength('1234567890abcdef'), 4);
    });

    test('plain http is accepted only for a server on this phone', () {
      expect(serverAddress(''), isNull);
      expect(serverAddress('not a url'), isNull);
      expect(serverAddress('https://sync.example.org'), isNotNull);
      expect(serverAddress('http://127.0.0.1:8787'), isNotNull);
      expect(serverAddress('http://localhost:8787'), isNotNull);
      expect(serverAddress('http://sync.example.org'), isNull);
      expect(serverAddress('http://192.168.1.5:8787'), isNull);
      expect(serverAddress('ftp://127.0.0.1'), isNull);
    });
  });

  group('creating an account', () {
    test('runs the steps in order and keeps the key unsent until the person is done', () async {
      final b = accountBackend();
      final t = FakeTransport();
      final a = make(b, t);
      final offer = await a.createAccount('  Maria.Runs ', 'long password');

      expect(t.calls, [
        'POST /v1/auth/register/start',
        'GET /v1/auth/pow',
        'POST /v1/auth/register/finish',
        'POST /v1/auth/login/start',
        'POST /v1/auth/login/finish',
        'GET /v1/me/key-bundle',
        'PUT /v1/me/key-bundle',
        'GET /v1/me',
      ]);
      expect(t.bodies[0], {'username': 'maria.runs', 'message': 'c1'});
      expect(t.bodies[2], {'username': 'maria.runs', 'message': 'c2'}, reason: 'no work asked, none sent');
      expect(t.bodies[6], {
        'bundle': 'newbundle',
      }, reason: 'a new account uploads its key bundle');
      expect(offer.text, sampleKey);
      expect(offer.stored, isFalse);
      expect(
        t.calls,
        isNot(contains('PUT /v1/me/recovery')),
        reason: 'not sent yet',
      );
      expect(a.session!.username, 'maria.runs');
      expect(a.session!.recoverySet, isFalse);
      expect(
        AccountSession.tryParse(b.savedAccount)!.token,
        'tok',
        reason: 'saved on the phone',
      );
    });

    test('the work the server asks is done on the phone and sent with the last step', () async {
      final t = FakeTransport()..powBits = 20;
      await make(accountBackend(), t).createAccount('maria', 'long password');
      final finish = t.bodies[t.calls.indexOf('POST /v1/auth/register/finish')]!;
      expect(finish['pow'], {'challenge': 'CHALLENGE', 'nonce': 4242});
    });

    test('the password goes only to the core, never to the server', () async {
      final b = accountBackend();
      final t = FakeTransport();
      await make(b, t).createAccount('maria', 'a distinctive password 91');
      expect(t.bodies.map((x) => '$x').join(), isNot(contains('distinctive')));
    });

    test('a name that is not allowed stops before anything is sent', () async {
      final t = FakeTransport();
      final a = make(accountBackend(), t);
      await expectLater(
        a.createAccount('no spaces', 'long password'),
        throwsA(
          isA<AccountException>().having(
            (e) => e.problem,
            'problem',
            AccountProblem.badUsername,
          ),
        ),
      );
      expect(t.calls, isEmpty);
    });

    test('says when the name is taken or registration is closed', () async {
      final t = FakeTransport()
        ..statusFor = (c) => c == 'POST /v1/auth/register/start' ? 409 : null;
      await expectLater(
        make(accountBackend(), t).createAccount('maria', 'long password'),
        throwsA(
          isA<AccountException>().having(
            (e) => e.problem,
            'problem',
            AccountProblem.nameTaken,
          ),
        ),
      );
      final closed = FakeTransport()
        ..statusFor = (c) => c == 'POST /v1/auth/register/start' ? 403 : null;
      await expectLater(
        make(accountBackend(), closed).createAccount('maria', 'long password'),
        throwsA(
          isA<AccountException>().having(
            (e) => e.problem,
            'problem',
            AccountProblem.registrationClosed,
          ),
        ),
      );
    });
  });

  group('logging in', () {
    for (final status in [429, 500, 502, 503]) {
      test('a $status for the key bundle stops sign-in and never makes a new key', () async {
        final b = accountBackend();
        final t = FakeTransport()
          ..keyBundleExists = true
          ..keyBundleStatus = status;
        final a = make(b, t);
        await expectLater(
          a.logIn('Maria.Runs', 'pw'),
          throwsA(isA<AccountException>()),
        );
        expect(b.accountSteps, isNot(contains('account_unlock')));
        expect(t.calls, isNot(contains('PUT /v1/me/key-bundle')));
        expect(a.session, isNull);
      });
    }

    test(
      'an existing account opens its stored key bundle and uploads nothing',
      () async {
        final b = accountBackend();
        final t = FakeTransport()
          ..keyBundleExists = true
          ..recoverySet = true;
        final a = make(b, t);
        expect(a.freshSignIn, isFalse);
        await a.logIn('Maria.Runs', 'pw');
        expect(t.calls, isNot(contains('PUT /v1/me/key-bundle')));
        expect(a.session!.recoverySet, isTrue);
        expect(a.freshSignIn, isTrue);
        expect(b.accountSteps, [
          'account_login_begin',
          'account_login_finish',
          'account_unlock',
        ]);
        await a.signOut();
        expect(a.freshSignIn, isFalse);
      },
    );

    test(
      'a wrong password is found by the core and nothing more is sent',
      () async {
        final b = accountBackend();
        final real = b.accountHandler!;
        b.accountHandler = (m, a) => m == 'account_login_finish'
            ? throw BackendError('login_failed')
            : real(m, a);
        final t = FakeTransport();
        await expectLater(
          make(b, t).logIn('maria', 'wrong'),
          throwsA(
            isA<AccountException>()
                .having((e) => e.problem, 'problem', AccountProblem.wrongLogin)
                .having(
                  (e) => e.message,
                  'message',
                  'Incorrect username or password.',
                ),
          ),
        );
        expect(t.calls, ['POST /v1/auth/login/start']);
      },
    );

    test('too many tries carries the wait the server asked for', () async {
      final t = FakeTransport()
        ..retryAfter = 28
        ..statusFor = (c) => c == 'POST /v1/auth/login/start' ? 429 : null;
      await expectLater(
        make(accountBackend(), t).logIn('maria', 'pw'),
        throwsA(
          isA<AccountException>()
              .having((e) => e.problem, 'problem', AccountProblem.tooMany)
              .having((e) => e.retryAfterS, 'seconds', 28)
              .having(
                (e) => e.message,
                'message',
                'Too many attempts. Try again in 0:28.',
              ),
        ),
      );
    });

    test('no connection is reported in words, not as a crash', () async {
      final t = FakeTransport()
        ..failWith = AccountException(
          AccountProblem.offline,
          'Cannot reach the server. Check your connection and try again.',
        );
      await expectLater(
        make(accountBackend(), t).logIn('maria', 'pw'),
        throwsA(
          isA<AccountException>().having(
            (e) => e.problem,
            'problem',
            AccountProblem.offline,
          ),
        ),
      );
    });

    test('a skipped confirmation is remembered across a new login', () async {
      final b = accountBackend();
      final t = FakeTransport()..keyBundleExists = true;
      final a = make(b, t);
      await a.logIn('maria', 'pw');
      await a.keepRecoveryKey(
        const RecoveryOffer(
          text: sampleKey,
          stored: false,
          bundle: 'rb',
          check: 'rc',
        ),
        confirmed: false,
      );
      expect(a.session!.confirmationSkipped, isTrue);
      await a.logIn('maria', 'pw');
      expect(a.session!.confirmationSkipped, isTrue);
    });
  });

  group('recovery key', () {
    test('is stored when the person finishes, and only then', () async {
      final b = accountBackend();
      final t = FakeTransport()..keyBundleExists = true;
      final a = make(b, t);
      await a.logIn('maria', 'pw');
      final offer = const RecoveryOffer(
        text: sampleKey,
        stored: false,
        bundle: 'rb',
        check: 'rc',
      );
      await a.keepRecoveryKey(offer, confirmed: true);
      expect(t.calls.last, 'PUT /v1/me/recovery');
      expect(t.bodies.last, {'bundle': 'rb', 'check': 'rc'});
      expect(a.session!.recoverySet, isTrue);
      expect(a.session!.confirmationSkipped, isFalse);
    });

    test('a key the server already has is not sent again', () async {
      final t = FakeTransport()..keyBundleExists = true;
      final a = make(accountBackend(), t);
      await a.logIn('maria', 'pw');
      final before = t.calls.length;
      await a.keepRecoveryKey(
        const RecoveryOffer(text: sampleKey, stored: true),
        confirmed: true,
      );
      expect(t.calls.length, before);
    });

    test('recovering signs in again with the new password and hands back the new key', () async {
      final b = accountBackend();
      final t = FakeTransport()..keyBundleExists = true;
      final a = make(b, t);
      final offer = await a.recover('Maria', sampleKey, 'new password');
      expect(t.calls.take(3), [
        'POST /v1/auth/recover/start',
        'POST /v1/auth/recover/finish',
        'POST /v1/auth/login/start',
      ]);
      expect(t.bodies[0], {'username': 'maria', 'auth': 'au', 'message': 'c5'});
      expect(
        offer.stored,
        isTrue,
        reason: 'recovery already stored the new key',
      );
      expect(offer.text, startsWith('NEW00'));
      expect(a.session, isNotNull);
    });

    test('a refused key is one clear problem', () async {
      final t = FakeTransport()
        ..statusFor = (c) => c == 'POST /v1/auth/recover/start' ? 401 : null;
      await expectLater(
        make(accountBackend(), t).recover('maria', sampleKey, 'new password'),
        throwsA(
          isA<AccountException>().having(
            (e) => e.problem,
            'problem',
            AccountProblem.recoveryRefused,
          ),
        ),
      );
    });

    test(
      'a typo in the key is caught by the core before any request',
      () async {
        final b = accountBackend();
        final real = b.accountHandler!;
        b.accountHandler = (m, a) => m == 'account_recover_begin'
            ? throw BackendError('bad_recovery_text')
            : real(m, a);
        final t = FakeTransport();
        await expectLater(
          make(b, t).recover('maria', sampleKey, 'new password'),
          throwsA(
            isA<AccountException>().having(
              (e) => e.problem,
              'problem',
              AccountProblem.recoveryKeyTypo,
            ),
          ),
        );
        expect(t.calls, isEmpty);
      },
    );
  });

  group('changing the password and signing out', () {
    test('logs in with the current password first, then changes it', () async {
      final t = FakeTransport()..keyBundleExists = true;
      final a = make(accountBackend(), t);
      await a.logIn('maria', 'old');
      t.calls.clear();
      await a.changePassword('old', 'a new password');
      expect(
        t.calls.indexOf('POST /v1/auth/login/finish'),
        lessThan(t.calls.indexOf('POST /v1/me/password/start')),
      );
      expect(t.calls.last, 'POST /v1/me/password/finish');
      expect(t.bodies.last, {'message': 'c2', 'key_bundle': 'kb'});
    });

    test('a wrong current password changes nothing', () async {
      final b = accountBackend();
      final t = FakeTransport()..keyBundleExists = true;
      final a = make(b, t);
      await a.logIn('maria', 'old');
      final real = b.accountHandler!;
      b.accountHandler = (m, x) => m == 'account_login_finish'
          ? throw BackendError('login_failed')
          : real(m, x);
      t.calls.clear();
      await expectLater(
        a.changePassword('wrong', 'a new password'),
        throwsA(isA<AccountException>()),
      );
      expect(t.calls, isNot(contains('POST /v1/me/password/finish')));
    });

    test('signing out forgets the key, ends the server session and clears the phone', () async {
      final b = accountBackend();
      final t = FakeTransport()..keyBundleExists = true;
      final a = make(b, t);
      await a.logIn('maria', 'pw');
      await a.signOut();
      expect(b.accountSteps.last, 'account_forget');
      expect(t.calls.last, 'POST /v1/auth/logout');
      expect(a.session, isNull);
      expect(b.savedAccount, isNull);
    });

    test('signing out works with no connection', () async {
      final b = accountBackend();
      final t = FakeTransport()..keyBundleExists = true;
      final a = make(b, t);
      await a.logIn('maria', 'pw');
      t.failWith = AccountException(AccountProblem.offline, 'offline');
      await a.signOut();
      expect(a.session, isNull);
      expect(b.savedAccount, isNull);
    });
  });

  group('starting the app', () {
    AccountSession saved() => const AccountSession(
      token: 'tok',
      accountId: 'acc',
      username: 'maria.runs',
    );

    test('restores the saved sign-in and refreshes it', () async {
      final b = accountBackend()..savedAccount = saved().toJson();
      final t = FakeTransport()..recoverySet = true;
      final a = make(b, t);
      await a.restore();
      expect(a.session!.username, 'maria.runs');
      expect(a.session!.recoverySet, isTrue);
    });

    test('a refusal from the server ends the sign-in', () async {
      final b = accountBackend()..savedAccount = saved().toJson();
      final t = FakeTransport()
        ..statusFor = (c) => c == 'GET /v1/me' ? 401 : null;
      final a = make(b, t);
      await a.restore();
      expect(a.session, isNull);
      expect(b.savedAccount, isNull);
    });

    test('a sign-in that ran out comes back through the device key, if the node agrees', () async {
      final b = accountBackend()
        ..savedAccount = saved().toJson()
        ..keyRestorable = true;
      final t = FakeTransport()..statusFor = (c) => c == 'GET /v1/me' ? 401 : null;
      final l = _DeviceLedger(b, t)..answer = (token: 'tok2', expiresMs: 1);
      final a = ServerAccountService(b, t, ledger: l);
      await a.restore();
      expect(l.asked, ['acc']);
      expect(a.session!.token, 'tok2');
      expect(a.session!.username, 'maria.runs');
      expect(b.savedAccount, contains('tok2'));
      // Signed out from another device (or the password changed): the node says no.
      l.answer = null;
      final a2 = ServerAccountService(b, t, ledger: l);
      await a2.restore();
      expect(a2.session, isNull);
      // With the keys still closed, the device key is not tried at all.
      b
        ..savedAccount = saved().toJson()
        ..keyRestorable = false;
      l.asked.clear();
      await ServerAccountService(b, t, ledger: l).restore();
      expect(l.asked, isEmpty);
    });

    test('a sign-in refused while the app runs is renewed with the device key, once for calls at the same time', () async {
      // Full review 2026-11-17: it used to sign out and forget the key.
      final b = accountBackend()
        ..savedAccount = saved().toJson()
        ..keyRestorable = true;
      final t = FakeTransport();
      final l = _DeviceLedger(b, t)..answer = (token: 'tok2', expiresMs: 1);
      final a = ServerAccountService(b, t, ledger: l);
      await a.restore();
      final old = a.session!.token;
      final both = await Future.wait([
        a.endExpiredSession(failedToken: old),
        a.endExpiredSession(failedToken: old),
      ]);
      expect(both, [true, true]);
      expect(l.asked, ['acc'], reason: 'one renewal for both');
      expect(a.session!.token, 'tok2');
      expect(a.canSync, isTrue, reason: 'the key stays open');
      // A late refusal of the old sign-in changes nothing.
      expect(await a.endExpiredSession(failedToken: old), isTrue);
      expect(l.asked, ['acc']);
      // The node says no: signed out as before.
      l.answer = null;
      expect(await a.endExpiredSession(failedToken: 'tok2'), isFalse);
      expect(a.session, isNull);
    });

    test('no connection or a busy node during renewal keeps the phone signed in', () async {
      final b = accountBackend()
        ..savedAccount = saved().toJson()
        ..keyRestorable = true;
      final t = FakeTransport();
      final l = _DeviceLedger(b, t)..later = true;
      final a = ServerAccountService(b, t, ledger: l);
      await a.restore();
      final old = a.session!.token;
      expect(await a.endExpiredSession(failedToken: old), isFalse);
      expect(a.session?.token, old, reason: 'still signed in; a later call renews');
      // Back online: the next refusal renews as usual.
      l
        ..later = false
        ..answer = (token: 'tok2', expiresMs: 1);
      expect(await a.endExpiredSession(failedToken: old), isTrue);
      expect(a.session!.token, 'tok2');
    });

    test('a renewal that finishes after Sign out does not sign the phone back in (review A7)', () async {
      final b = accountBackend()
        ..savedAccount = saved().toJson()
        ..keyRestorable = true;
      final t = FakeTransport();
      final l = _DeviceLedger(b, t)..answer = (token: 'tok2', expiresMs: 1);
      final a = ServerAccountService(b, t, ledger: l);
      await a.restore();
      final gate = l.gate = Completer<void>();
      final renewing = a.endExpiredSession(failedToken: a.session!.token);
      await a.signOut();
      gate.complete();
      expect(await renewing, isFalse);
      expect(a.session, isNull, reason: 'still signed out');
      expect(b.savedAccount, isNot(contains('tok2')));
    });

    test("a refusal of one account's sign-in is never retried as another account (review A7)", () async {
      final b = accountBackend()
        ..savedAccount = saved().toJson()
        ..keyRestorable = true;
      final t = FakeTransport();
      final l = _DeviceLedger(b, t)..answer = (token: 'tok2', expiresMs: 1);
      final a = ServerAccountService(b, t, ledger: l);
      await a.restore();
      final first = a.session!.token;
      // Renewed for the same account: a late refusal of the old token may try again.
      expect(await a.endExpiredSession(failedToken: first), isTrue);
      expect(await a.endExpiredSession(failedToken: first), isTrue);
      // A token that was never this account's (another account was signed in then): no.
      expect(await a.endExpiredSession(failedToken: 'someone-elses-token'), isFalse);
      expect(a.session, isNotNull, reason: 'the current sign-in stays');
    });

    test('no connection keeps the saved sign-in', () async {
      final b = accountBackend()..savedAccount = saved().toJson();
      final t = FakeTransport()
        ..failWith = AccountException(AccountProblem.offline, 'offline');
      final a = make(b, t);
      await a.restore();
      expect(a.session, isNotNull);
    });

    test('a damaged saved sign-in is ignored', () async {
      final b = accountBackend()..savedAccount = '{not json';
      final a = make(b, FakeTransport());
      await a.restore();
      expect(a.session, isNull);
    });
  });

  group('the real transport', () {
    late HttpServer server;
    late HttpTransport net;
    final seen = <String>[];

    setUp(() async {
      seen.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final body = await req.fold<List<int>>([], (a, b) => a..addAll(b));
        seen.add(
          '${req.method} ${req.uri.path} auth=${req.headers.value('authorization')} body=${String.fromCharCodes(body)}',
        );
        if (req.uri.path == '/limited') {
          req.response
            ..statusCode = 429
            ..headers.set('retry-after', '45');
        } else if (req.uri.path == '/empty') {
          req.response.statusCode = 204;
        } else if (req.uri.path.contains('/big') || req.uri.path == '/v1/feed') {
          // A 3 MB answer, as a long activity's backup item is.
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write('{"data":"${'A' * (3 << 20)}"}');
        } else {
          req.response
            ..statusCode = 200
            ..headers.contentType = ContentType.json
            ..write('{"ok":true}');
        }
        await req.response.close();
      });
      net = HttpTransport(
        Uri.parse('http://127.0.0.1:${server.port}'),
        timeout: const Duration(seconds: 5),
      );
    });

    tearDown(() => server.close(force: true));

    test('sends JSON with the bearer token and reads JSON back', () async {
      final r = await net.send('POST', '/v1/x', body: {'a': 1}, token: 'tok');
      expect(r.status, 200);
      expect(r.body, {'ok': true});
      expect(seen.single, 'POST /v1/x auth=Bearer tok body={"a":1}');
    });


    test('brings down a large backup item, and nothing that large elsewhere', () async {
      final r = await net.send('GET', '/v1/blobs/big');
      expect(r.status, 200);
      expect((r.body['data'] as String).length, 3 << 20);
      await expectLater(
        net.send('GET', '/v1/me/big'),
        throwsA(isA<AccountException>()),
      );
    });

    test('brings down a large page of posts or lines, and nothing that large elsewhere',
        () async {
      for (final path in [
        '/v1/feed?before=5',
        '/v1/posts/big',
        '/v1/people/big/posts',
        '/v1/clubs/big/posts?before=1',
      ]) {
        final r = await net.send('GET', path);
        expect(r.status, 200, reason: path);
      }
      for (final path in ['/v1/me/big', '/v1/people/big', '/v1/clubs/big']) {
        await expectLater(
          net.send('GET', path),
          throwsA(isA<AccountException>()),
          reason: path,
        );
      }
    });

    test('reads the wait from a 429 and copes with empty answers', () async {
      final limited = await net.send('GET', '/limited');
      expect((limited.status, limited.retryAfterS), (429, 45));
      final empty = await net.send('GET', '/empty');
      expect(empty.status, 204);
      expect(empty.body, isEmpty);
    });

    test('a server that is not there is reported as offline', () async {
      await server.close(force: true);
      await expectLater(
        net.send('GET', '/v1/health'),
        throwsA(
          isA<AccountException>().having(
            (e) => e.problem,
            'problem',
            AccountProblem.offline,
          ),
        ),
      );
    });
  });
}

/// A ledger whose device sign-in answer the test sets.
class _DeviceLedger extends LedgerJoin {
  _DeviceLedger(FakeBackend b, FakeTransport t) : super(b, t, 'example.org');
  ({String token, int expiresMs})? answer;
  final asked = <String>[];

  /// While set, the device sign-in waits for it (to sign out meanwhile).
  Completer<void>? gate;

  /// While true, the device sign-in cannot be tried now (no connection).
  bool later = false;
  @override
  Future<({String token, int expiresMs})?> signInWithDevice(String accountId, {String? deviceName}) async {
    asked.add(accountId);
    await gate?.future;
    if (later) throw RenewLater('Cannot reach the server.');
    return answer;
  }
}
