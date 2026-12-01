// Passkeys (docs/adr/0012-passkeys.md): adding one seals the master key with the passkey's PRF
// secret; signing in with one opens it again. The secret itself never goes to the server.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/account_screens.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/components.dart';
import 'package:waypoint_app/design/wp_overlays.dart';
import 'package:waypoint_app/device_screens.dart';
import 'package:waypoint_app/passkey_screens.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';

/// Opens [page] on a phone-sized screen, pushed over a plain one as the app does.
Future<(FakeAccount, FakeBackend, AppDeps)> openWith(
  WidgetTester t,
  Widget Function(AppDeps) page, {
  FakeAccount? account,
}) async {
  t.view.physicalSize = const Size(412, 915);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  final a = account ?? FakeAccount();
  final b = FakeBackend();
  final deps = AppDeps(backend: b, account: a);
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: Builder(
        builder: (c) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => Navigator.of(c)
                  .push(MaterialPageRoute<void>(builder: (_) => page(deps))),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
  return (a, b, deps);
}

/// The phone's answer to "make a passkey", as Credential Manager writes it.
String created({String? prf}) => jsonEncode({
  'id': 'cred1',
  'rawId': 'cred1',
  'type': 'public-key',
  'response': {'clientDataJSON': 'cd', 'attestationObject': 'ao'},
  'clientExtensionResults': {
    'prf': {
      'enabled': true,
      if (prf != null) 'results': {'first': prf},
    },
  },
});

/// The phone's answer to "use a passkey".
String used({String? prf = 'prfsecret'}) => jsonEncode({
  'id': 'cred1',
  'rawId': 'cred1',
  'type': 'public-key',
  'response': {
    'clientDataJSON': 'cd',
    'authenticatorData': 'ad',
    'signature': 'sig',
    'userHandle': 'YWNj',
  },
  'clientExtensionResults': {
    if (prf != null)
      'prf': {
        'results': {'first': prf},
      },
  },
});

AccountSession signedIn() =>
    const AccountSession(token: 'tok', accountId: 'acc', username: 'maria');

/// Everything the phone sent to the server, as text, to look for the secret in.
String everythingSent(FakeTransport t) => jsonEncode(t.bodies);

void main() {
  group('the answer is split before anything is sent', () {
    test('the PRF secret is taken out and the rest kept', () {
      final s = splitPasskeyAnswer(used());
      expect(s.prf, 'prfsecret');
      expect(s.credential.containsKey('clientExtensionResults'), isFalse);
      expect(s.credential['rawId'], 'cred1');
      expect(jsonEncode(s.credential), isNot(contains('prfsecret')));
    });

    test('an answer without a secret says so', () {
      expect(splitPasskeyAnswer(used(prf: null)).prf, isNull);
      expect(splitPasskeyAnswer(created()).prf, isNull);
      expect(splitPasskeyAnswer('{"rawId": "x"}').prf, isNull);
    });
  });

  group('adding a passkey', () {
    Future<(ServerAccountService, FakeBackend, FakeTransport)> setUp() async {
      final b = accountBackend();
      final t = FakeTransport()..keyBundleExists = true;
      final a = ServerAccountService(b, t);
      await a.logIn('maria', 'pw');
      t.calls.clear();
      t.bodies.clear();
      return (a, b, t);
    }

    test('seals the master key with the secret given at creation', () async {
      final (a, b, t) = await setUp();
      b.passkeyCreateAnswers.add(created(prf: 'prfsecret'));
      final p = await a.addPasskey();
      expect(p.name, 'Test phone');
      expect(t.calls, ['POST /v1/passkeys/options', 'POST /v1/passkeys']);
      // The phone was given the server's options, untouched.
      expect(b.passkeyRequests.single.$1, 'create');
      expect(b.passkeyRequests.single.$2['challenge'], 'regchallenge');
      final sent = t.bodies.last!;
      expect(sent['bundle'], 'pkbundle');
      expect(sent['name'], 'Test phone');
      expect(
        (sent['credential'] as Map).containsKey('clientExtensionResults'),
        isFalse,
      );
      expect(everythingSent(t), isNot(contains('prfsecret')));
      expect(b.accountSteps.last, 'account_passkey_wrap');
    });

    test(
      'uses the passkey once on the phone when the secret comes only then',
      () async {
        final (a, b, t) = await setUp();
        b.passkeyCreateAnswers.add(created());
        b.passkeyGetAnswers.add(used());
        await a.addPasskey();
        expect(b.passkeyRequests.map((r) => r.$1), ['create', 'get']);
        final get = b.passkeyRequests.last.$2;
        expect(get['rpId'], 'waypoint.test');
        expect((get['allowCredentials'] as List).single['id'], 'cred1');
        expect(get['extensions'], isNotNull);
        // That challenge is made on the phone and never sent anywhere.
        expect(everythingSent(t), isNot(contains(get['challenge'] as String)));
        expect(everythingSent(t), isNot(contains('prfsecret')));
        expect(t.calls.last, 'POST /v1/passkeys');
      },
    );

    test(
      'a password manager without the secret is refused, nothing stored',
      () async {
        final (a, b, t) = await setUp();
        b.passkeyCreateAnswers.add(created());
        b.passkeyGetAnswers.add(used(prf: null));
        await expectLater(
          a.addPasskey(),
          throwsA(
            isA<AccountException>().having(
              (e) => e.problem,
              'problem',
              AccountProblem.passkeyCannotUnlock,
            ),
          ),
        );
        expect(t.calls, isNot(contains('POST /v1/passkeys')));
      },
    );

    test('closing the sheet is quiet and sends nothing more', () async {
      final (a, b, t) = await setUp();
      b.passkeyFails = 'cancelled';
      await expectLater(
        a.addPasskey(),
        throwsA(
          isA<AccountException>().having(
            (e) => e.problem,
            'problem',
            AccountProblem.passkeyCancelled,
          ),
        ),
      );
      expect(t.calls, ['POST /v1/passkeys/options']);
    });

    test('needs the key open on this phone', () async {
      final b = accountBackend()..keyRestorable = false;
      final t = FakeTransport();
      b.savedAccount = jsonEncode(signedIn().toJson());
      final a = ServerAccountService(b, t);
      await a.restore();
      expect(a.canSync, isFalse);
      await expectLater(
        a.addPasskey(),
        throwsA(
          isA<AccountException>().having(
            (e) => e.problem,
            'problem',
            AccountProblem.signInAgain,
          ),
        ),
      );
      expect(b.passkeyRequests, isEmpty);
    });
  });

  group('signing in with a passkey', () {
    test('opens the account and its data with no password', () async {
      final b = accountBackend();
      final t = FakeTransport()..recoverySet = true;
      final a = ServerAccountService(b, t);
      b.passkeyGetAnswers.add(used());
      await a.logInWithPasskey();
      expect(a.session!.username, 'maria');
      expect(a.session!.token, 'pktok');
      expect(a.session!.recoverySet, isTrue);
      expect(a.canSync, isTrue);
      expect(b.accountSteps, ['account_passkey_unlock']);
      expect(t.calls.take(2), [
        'POST /v1/passkeys/login/start',
        'POST /v1/passkeys/login/finish',
      ]);
      final finish = t.bodies[1]!;
      expect(finish['device_name'], 'Test phone');
      expect(everythingSent(t), isNot(contains('prfsecret')));
      expect(b.savedAccount, contains('pktok'));
    });

    test('a passkey that cannot open the data ends the new session', () async {
      final b = accountBackend();
      final t = FakeTransport();
      final a = ServerAccountService(b, t);
      b.passkeyGetAnswers.add(used(prf: 'another'));
      await expectLater(
        a.logInWithPasskey(),
        throwsA(
          isA<AccountException>().having(
            (e) => e.problem,
            'problem',
            AccountProblem.unlockFailed,
          ),
        ),
      );
      expect(t.calls.last, 'POST /v1/auth/logout');
      expect(a.session, isNull);
      expect(a.canSync, isFalse);
    });

    test(
      'no secret in the answer: refused before the server is asked',
      () async {
        final b = accountBackend();
        final t = FakeTransport();
        b.passkeyGetAnswers.add(used(prf: null));
        await expectLater(
          ServerAccountService(b, t).logInWithPasskey(),
          throwsA(
            isA<AccountException>().having(
              (e) => e.problem,
              'problem',
              AccountProblem.passkeyCannotUnlock,
            ),
          ),
        );
        expect(t.calls, ['POST /v1/passkeys/login/start']);
      },
    );

    test('no passkey on the phone says what to do', () async {
      final b = accountBackend()..passkeyFails = 'none';
      await expectLater(
        ServerAccountService(b, FakeTransport()).logInWithPasskey(),
        throwsA(
          isA<AccountException>()
              .having(
                (e) => e.problem,
                'problem',
                AccountProblem.passkeyMissing,
              )
              .having((e) => e.message, 'message', contains('Passkeys')),
        ),
      );
    });

    test('a passkey the server refuses', () async {
      final b = accountBackend();
      final t = FakeTransport()
        ..statusFor = (c) => c == 'POST /v1/passkeys/login/finish' ? 401 : null;
      b.passkeyGetAnswers.add(used());
      await expectLater(
        ServerAccountService(b, t).logInWithPasskey(),
        throwsA(
          isA<AccountException>().having(
            (e) => e.problem,
            'problem',
            AccountProblem.passkeyMissing,
          ),
        ),
      );
      expect(b.accountSteps, isEmpty);
    });
  });

  group('whether passkeys are offered', () {
    test('needs both the phone and the server', () async {
      final b = accountBackend();
      final t = FakeTransport();
      expect(await ServerAccountService(b, t).passkeysSupported(), isTrue);
      t.passkeysOnServer = false;
      expect(await ServerAccountService(b, t).passkeysSupported(), isFalse);
      t.passkeysOnServer = true;
      b.passkeyPhone = false;
      expect(await ServerAccountService(b, t).passkeysSupported(), isFalse);
    });

    test('the list and removal', () async {
      final b = accountBackend();
      final t = FakeTransport()..keyBundleExists = true;
      final a = ServerAccountService(b, t);
      await a.logIn('maria', 'pw');
      final l = await a.passkeys();
      expect(l.single.name, 'Pixel');
      expect(l.single.lastUsedMs, 9);
      await a.removePasskey('cred/1');
      expect(t.calls.last, 'DELETE /v1/passkeys/cred%2F1');
    });
  });

  group('screens', () {
    testWidgets('sign in with a passkey, when offered', (t) async {
      final (a, _, _) = await openWith(t, (d) => SignInPage(deps: d));
      expect(find.text('Continue with Google'), findsNothing);
      await t.scrollUntilVisible(
        find.text('Sign in with a passkey'),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await t.tap(find.text('Sign in with a passkey'));
      await t.pumpAndSettle();
      expect(a.log, ['loginPasskey']);
    });

    testWidgets('no passkey button when the phone or server cannot', (t) async {
      final (_, _, _) = await openWith(
        t,
        (d) => SignInPage(deps: d),
        account: FakeAccount()..passkeyPhone = false,
      );
      expect(find.text('Sign in with a passkey'), findsNothing);
    });

    testWidgets('a closed passkey sheet shows nothing', (t) async {
      final account = FakeAccount()
        ..failNext = AccountException(AccountProblem.passkeyCancelled, '');
      await openWith(t, (d) => SignInPage(deps: d), account: account);
      await t.scrollUntilVisible(
        find.text('Sign in with a passkey'),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await t.tap(find.text('Sign in with a passkey'));
      await t.pumpAndSettle();
      expect(find.byType(NoticeBanner), findsNothing);
      expect(find.text('Sign in with a passkey'), findsOneWidget);
    });

    testWidgets('the Passkeys page lists, adds and removes', (t) async {
      final account = FakeAccount(session: signedIn());
      final (a, _, _) = await openWith(
        t,
        (d) => PasskeysPage(deps: d),
        account: account,
      );
      expect(find.text('No passkeys yet.'), findsOneWidget);
      await t.tap(find.text('Add a passkey'));
      await t.pumpAndSettle();
      expect(a.log, contains('addPasskey'));
      expect(find.text('Test phone'), findsOneWidget);
      expect(find.textContaining('Not used to sign in yet'), findsOneWidget);
      await t.tap(find.text('Test phone'));
      await t.pumpAndSettle();
      await t.tap(find.text('Remove passkey'));
      await t.pumpAndSettle();
      expect(a.log, contains('removePasskey:pk1'));
      expect(find.text('No passkeys yet.'), findsOneWidget);
    });

    testWidgets('adding or removing after a while asks for the password first', (t) async {
      final account = FakeAccount(session: signedIn())..fresh = false;
      final (a, _, _) = await openWith(t, (d) => PasskeysPage(deps: d), account: account);
      await t.tap(find.text('Add a passkey'));
      await t.pumpAndSettle();
      expect(find.text('Enter your password'), findsOneWidget, reason: 'a phone picked up cannot add one');
      await t.enterText(find.byType(TextField).first, 'pw');
      await t.pump();
      await t.tap(find.widgetWithText(FilledButton, 'Continue'));
      await t.pumpAndSettle();
      expect(a.log, containsAllInOrder(['reopen:pw', 'addPasskey']));
      await t.tap(find.text('Test phone'));
      await t.pumpAndSettle();
      await t.tap(find.text('Remove passkey'));
      await t.pumpAndSettle();
      expect(find.text('Enter your password'), findsOneWidget);
    });

    testWidgets('adding asks for the password first when the key is closed', (
      t,
    ) async {
      final account = FakeAccount(session: signedIn())..keyOpen = false;
      final (a, _, _) = await openWith(
        t,
        (d) => PasskeysPage(deps: d),
        account: account,
      );
      await t.tap(find.text('Add a passkey'));
      await t.pumpAndSettle();
      expect(find.text('Enter your password'), findsOneWidget);
      await t.enterText(find.byType(TextField).first, 'pw');
      await t.pump();
      await t.tap(find.widgetWithText(FilledButton, 'Continue'));
      await t.pumpAndSettle();
      expect(a.log, ['passkeys', 'reopen:pw', 'addPasskey', 'passkeys']);
    });

    testWidgets(
      'the Account page links to Passkeys and drops Google and Apple',
      (t) async {
        await openWith(
          t,
          (d) => AccountPage(deps: d),
          account: FakeAccount(session: signedIn()),
        );
        expect(find.text('Passkeys'), findsOneWidget);
        expect(find.text('Linked sign-in'), findsNothing);
      },
    );

    testWidgets('a new device can sign in with a passkey instead of the code', (
      t,
    ) async {
      final account = FakeAccount()..joinGate = Completer<bool>();
      final (a, _, _) = await openWith(
        t,
        (d) => PairShowPage(deps: d),
        account: account,
      );
      expect(
        find.textContaining('Your passkey is already here'),
        findsOneWidget,
      );
      await t.tap(find.text('Sign in with a passkey instead'));
      await t.pumpAndSettle();
      expect(a.log, ['startPairing', 'completePairing', 'loginPasskey']);
      expect(a.session, isNotNull);
      expect(
        find.byType(PairShowPage),
        findsNothing,
        reason: 'back to the start',
      );
      account.joinGate!.complete(false);
    });

    testWidgets('the pairing code is kept off screenshots while it is shown', (
      t,
    ) async {
      final account = FakeAccount()..joinGate = Completer<bool>();
      final (_, b, _) = await openWith(
        t,
        (d) => PairShowPage(deps: d),
        account: account,
      );
      expect(b.secureScreens, [true]);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(b.secureScreens, [true, false]);
      account.joinGate!.complete(false);
    });

    testWidgets('no passkey offer on the code page when passkeys are off', (
      t,
    ) async {
      final account = FakeAccount()
        ..joinGate = Completer<bool>()
        ..passkeyPhone = false;
      await openWith(t, (d) => PairShowPage(deps: d), account: account);
      expect(find.text('Sign in with a passkey instead'), findsNothing);
      account.joinGate!.complete(false);
    });

    testWidgets('the password sheet can use a passkey instead', (t) async {
      var used = 0;
      await openWith(
        t,
        (d) => Builder(
          builder: (c) => Center(
            child: TextButton(
              onPressed: () => showWpSheet<bool>(
                c,
                builder: (_) => PasswordSheet(
                  title: 'Enter your password',
                  body: 'Needed to add a device.',
                  button: 'Add device',
                  busy: 'Checking',
                  onSubmit: (_) async => true,
                  onPasskey: () async {
                    used++;
                    return true;
                  },
                ),
              ),
              child: const Text('ask'),
            ),
          ),
        ),
      );
      await t.tap(find.text('ask'));
      await t.pumpAndSettle();
      await t.tap(find.text('Use a passkey instead'));
      await t.pumpAndSettle();
      expect(used, 1);
      expect(find.text('Enter your password'), findsNothing, reason: 'closed');
    });
  });
}
