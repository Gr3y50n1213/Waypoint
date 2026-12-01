import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/account_screens.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_qr.dart';
import 'package:waypoint_app/device_screens.dart';
import 'package:waypoint_app/ledger_join.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';

/// A camera stand-in: a button that "reads" a code.
Widget fakeScanner(BuildContext context, ValueChanged<String> onCode) => Center(
  child: ElevatedButton(
    onPressed: () => onCode('waypoint-pair:1:abc'),
    child: const Text('Fake scan'),
  ),
);

const signedInSession = AccountSession(
  token: 't',
  accountId: 'acc',
  username: 'maria.runs',
  recoverySet: true,
);

Future<(FakeAccount, FakeBackend, AppDeps)> open(
  WidgetTester t,
  Widget Function(AppDeps) page, {
  FakeAccount? account,
  FakeBackend? backend,
}) async {
  t.view.physicalSize = const Size(412, 915);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  final a = account ?? FakeAccount(session: signedInSession);
  final b = backend ?? FakeBackend();
  final deps = AppDeps(backend: b, account: a, scanner: fakeScanner);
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

bool enabled(WidgetTester t, String label, {Type type = FilledButton}) {
  final b = find.widgetWithText(type, label);
  expect(b, findsOneWidget, reason: 'a "$label" button');
  return switch (t.widget(b)) {
    FilledButton w => w.onPressed != null,
    OutlinedButton w => w.onPressed != null,
    _ => false,
  };
}

void main() {
  group('Devices', () {
    testWidgets('lists this phone and the others, with when each was used', (
      t,
    ) async {
      final a = FakeAccount(session: signedInSession)
        ..deviceList = [
          DeviceInfo(
            id: 'a' * 32,
            name: 'Galaxy A13',
            createdMs: 1,
            lastSeenMs: DateTime.now().millisecondsSinceEpoch,
            current: true,
          ),
          DeviceInfo(
            id: 'b' * 32,
            name: 'Tab S11+',
            createdMs: 1,
            lastSeenMs: DateTime.now()
                .subtract(const Duration(hours: 2))
                .millisecondsSinceEpoch,
            current: false,
          ),
        ];
      await open(t, (d) => LinkedDevicesPage(deps: d), account: a);
      expect(find.text('THIS PHONE'), findsOneWidget);
      expect(find.text('Galaxy A13'), findsOneWidget);
      expect(find.text('This phone'), findsOneWidget, reason: 'the pill');
      expect(find.text('SIGNED IN ELSEWHERE'), findsOneWidget);
      expect(find.text('Tab S11+'), findsOneWidget);
      expect(find.text('active 2 h ago'), findsOneWidget);
      expect(find.text('Just now'), findsOneWidget);
    });

    LedgerJoin recordOf(List<LedgerDevice> devices) =>
        LedgerJoin(FakeBackend(), _NoNet(), 'example.org')
          ..record = LedgerRecord(checkedAt: DateTime.now(), devices: devices);
    // 13 Nov 2026 as days since 1970.
    final nov13 = DateTime.utc(2026, 11, 13).millisecondsSinceEpoch ~/ 86400000;

    testWidgets('shows the account record: checks out, since when, and a device to remove', (t) async {
      final a = FakeAccount(session: signedInSession)
        ..ledgerJoin = recordOf([
          LedgerDevice(device: 'MINE', code: 'AAAA', sinceDay: nov13, isThis: true),
          LedgerDevice(device: 'TAB', code: 'BBBB', sinceDay: nov13, isThis: false),
          LedgerDevice(device: 'OLD', code: '7Q2K', sinceDay: nov13 - 41, isThis: false),
        ])
        ..deviceList = [
          DeviceInfo(id: 'a' * 32, name: 'Galaxy A13', createdMs: 1, lastSeenMs: 2, current: true, device: 'MINE'),
          DeviceInfo(id: 'b' * 32, name: 'Galaxy S20 FE', createdMs: 1, lastSeenMs: 2, current: false, device: 'TAB'),
          DeviceInfo(id: 'c' * 32, name: 'Galaxy Tab A7 Lite', createdMs: 1, lastSeenMs: 2, current: false),
        ];
      await open(t, (d) => LinkedDevicesPage(deps: d), account: a);
      expect(find.textContaining('Your account record checks out. Checked today at'), findsOneWidget);
      expect(find.text('In your record since 13 Nov'), findsOneWidget);
      expect(find.textContaining('In your record · active'), findsOneWidget);
      expect(find.text('Joins your record at its next sign-in'), findsOneWidget);
      expect(find.text('IN YOUR RECORD, NOT SIGNED IN'), findsOneWidget);
      expect(find.text('Key ending 7Q2K · in your record since 3 Oct'), findsOneWidget);
      expect(find.text('Remove'), findsOneWidget, reason: 'only the device with no session');
      await t.tap(find.text('Remove'));
      await t.pumpAndSettle();
      expect(find.text('Remove key ending 7Q2K?'), findsOneWidget);
    });

    testWidgets('a record that does not check out says so and opens what it means', (t) async {
      final l = recordOf(const [])..lastProblem = 'ledger_rollback';
      final a = FakeAccount(session: signedInSession)..ledgerJoin = l;
      await open(t, (d) => LinkedDevicesPage(deps: d), account: a);
      expect(l.doesNotCheckOut, isTrue);
      expect(find.textContaining('does not check out'), findsOneWidget);
      expect(find.textContaining('checks out. Checked'), findsNothing);
      await t.tap(find.textContaining('does not check out'));
      await t.pumpAndSettle();
      expect(find.text('Your account record does not check out'), findsOneWidget);
      expect(find.text('Check again'), findsOneWidget);
      expect(find.text("Copy details for the server's owner"), findsOneWidget);
    });

    testWidgets('out of reach is not the same as wrong', (t) async {
      final l = recordOf(const [])..lastProblem = 'offline';
      final a = FakeAccount(session: signedInSession)..ledgerJoin = l;
      await open(t, (d) => LinkedDevicesPage(deps: d), account: a);
      expect(find.textContaining('could not be checked just now'), findsOneWidget);
      expect(find.textContaining('does not check out'), findsNothing);
    });

    testWidgets('says so when no other device is signed in', (t) async {
      await open(t, (d) => LinkedDevicesPage(deps: d));
      expect(find.text('No other devices are signed in.'), findsOneWidget);
    });

    testWidgets('signing another device out asks first, then does it', (
      t,
    ) async {
      final a = FakeAccount(session: signedInSession)
        ..deviceList = [
          DeviceInfo(
            id: 'a' * 32,
            name: 'Galaxy A13',
            createdMs: 1,
            lastSeenMs: 2,
            current: true,
          ),
          DeviceInfo(
            id: 'b' * 32,
            name: 'Tab S11+',
            createdMs: 1,
            lastSeenMs: 2,
            current: false,
          ),
        ];
      await open(t, (d) => LinkedDevicesPage(deps: d), account: a);
      await t.tap(find.text('Tab S11+'));
      await t.pumpAndSettle();
      expect(find.text('Sign out Tab S11+?'), findsOneWidget);
      expect(a.log, ['devices'], reason: 'nothing yet');
      await t.tap(find.widgetWithText(FilledButton, 'Sign out device'));
      await t.pumpAndSettle();
      expect(a.log, contains('revoke:${'b' * 32}'));
      expect(find.text('Tab S11+'), findsNothing, reason: 'the list refreshed');
      expect(find.text('Signed out Tab S11+.'), findsOneWidget);
    });

    testWidgets('cancelling leaves the device signed in', (t) async {
      final a = FakeAccount(session: signedInSession)
        ..deviceList = [
          DeviceInfo(
            id: 'a' * 32,
            name: 'Galaxy A13',
            createdMs: 1,
            lastSeenMs: 2,
            current: true,
          ),
          DeviceInfo(
            id: 'b' * 32,
            name: 'Tab S11+',
            createdMs: 1,
            lastSeenMs: 2,
            current: false,
          ),
        ];
      await open(t, (d) => LinkedDevicesPage(deps: d), account: a);
      await t.tap(find.text('Tab S11+'));
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
      await t.pumpAndSettle();
      expect(a.log.where((l) => l.startsWith('revoke')), isEmpty);
    });

    testWidgets('a problem loading the list is shown in words', (t) async {
      final a = FakeAccount(session: signedInSession)
        ..failNext = AccountException(
          AccountProblem.offline,
          'Cannot reach the server. Check your connection and try again.',
        );
      await open(t, (d) => LinkedDevicesPage(deps: d), account: a);
      expect(find.textContaining('Cannot reach the server'), findsOneWidget);
      expect(
        enabled(t, 'Add a device'),
        isFalse,
        reason: 'nothing to add to until the list loads',
      );
    });

    testWidgets('Add a device opens the scanner', (t) async {
      await open(t, (d) => LinkedDevicesPage(deps: d));
      await t.tap(find.widgetWithText(FilledButton, 'Add a device'));
      await t.pumpAndSettle();
      expect(find.text('Scan a code'), findsOneWidget);
    });
  });

  group('the new device shows a code', () {
    testWidgets('makes a code, shows it with the time left, and waits', (
      t,
    ) async {
      final a = FakeAccount()..joinGate = Completer<bool>();
      await open(t, (d) => PairShowPage(deps: d), account: a);
      expect(a.log, ['startPairing', 'completePairing']);
      expect(find.byType(WpQrCode), findsOneWidget);
      expect(find.textContaining('Waiting for approval'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);
      a.joinGate!.complete(false);
      await t.pump();
    });

    testWidgets('when approved the sign-in is complete and the screen closes', (
      t,
    ) async {
      final a = FakeAccount();
      await open(t, (d) => PairShowPage(deps: d), account: a);
      expect(a.session, isNotNull);
      expect(find.text('Sign in with another device'), findsNothing);
    });

    testWidgets('a refusal is explained and a new code can be shown', (
      t,
    ) async {
      final a = FakeAccount()
        ..failNext = AccountException(
          AccountProblem.pairingDenied,
          'The other device did not approve this one.',
        );
      await open(t, (d) => PairShowPage(deps: d), account: a);
      expect(
        find.text('The other device did not approve this one.'),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(FilledButton, 'Show a new code'),
        findsOneWidget,
      );
      a.joinGate = Completer<bool>();
      await t.tap(find.widgetWithText(FilledButton, 'Show a new code'));
      await t.pump();
      await t.pump();
      expect(a.log.where((l) => l == 'startPairing').length, 2);
      expect(find.byType(WpQrCode), findsOneWidget);
      a.joinGate!.complete(false);
      await t.pump();
    });

    testWidgets('leaving the screen stops the waiting', (t) async {
      final a = FakeAccount()..joinGate = Completer<bool>();
      await open(t, (d) => PairShowPage(deps: d), account: a);
      final handle = a.lastHandle!;
      await t.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
      await t.pumpAndSettle();
      expect(handle.cancelled, isTrue);
      a.joinGate!.complete(false);
      await t.pump();
    });

    testWidgets('the code can be copied as text', (t) async {
      final a = FakeAccount()..joinGate = Completer<bool>();
      final (_, b, _) = await open(t, (d) => PairShowPage(deps: d), account: a);
      await t.tap(find.text('Copy the code as text'));
      await t.pump();
      expect(b.copiedSensitive, startsWith('waypoint-pair:1:'));
      a.joinGate!.complete(false);
      await t.pump();
    });
  });

  group('the signed-in device scans and approves', () {
    testWidgets(
      'a code that is read shows who is asking and adds them on approval',
      (t) async {
        final (a, _, _) = await open(t, (d) => ScanPage(deps: d));
        await t.tap(find.text('Fake scan'));
        await t.pumpAndSettle();
        expect(find.text('Add Tab S11+?'), findsOneWidget);
        expect(
          find.textContaining('Only add a device you are holding'),
          findsOneWidget,
        );
        await t.tap(find.widgetWithText(FilledButton, 'Add device'));
        await t.pumpAndSettle();
        expect(a.log, ['inspect:waypoint-pair:1:abc', 'approve:Tab S11+']);
        expect(
          find.text('Scan a code'),
          findsNothing,
          reason: 'back to the list',
        );
      },
    );

    testWidgets('refusing sends a refusal and stays on the camera', (t) async {
      final (a, _, _) = await open(t, (d) => ScanPage(deps: d));
      await t.tap(find.text('Fake scan'));
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(OutlinedButton, 'Do not add'));
      await t.pumpAndSettle();
      expect(a.log, ['inspect:waypoint-pair:1:abc', 'deny:Tab S11+']);
      expect(find.text('Scan a code'), findsOneWidget);
    });

    testWidgets(
      'a login that is too old asks for the password and then adds the device',
      (t) async {
        final (a, _, _) = await open(t, (d) => ScanPage(deps: d));
        await t.tap(find.text('Fake scan'));
        await t.pumpAndSettle();
        a.log.clear();
        a.failNext = AccountException(
          AccountProblem.freshLogin,
          'Enter your password again to add a device.',
        );
        await t.tap(find.widgetWithText(FilledButton, 'Add device'));
        await t.pumpAndSettle();
        expect(find.text('Enter your password'), findsOneWidget);
        await t.enterText(find.byType(TextField), 'my password');
        await t.pump();
        await t.tap(find.widgetWithText(FilledButton, 'Add device'));
        await t.pumpAndSettle();
        expect(a.log, [
          'approve:Tab S11+',
          'reopen:my password',
          'approve:Tab S11+',
        ]);
        expect(find.text('Scan a code'), findsNothing);
      },
    );

    testWidgets('something that is not a pairing code is explained', (t) async {
      final a = FakeAccount(session: signedInSession)
        ..failNext = AccountException(
          AccountProblem.notAPairingCode,
          'That is not a Waypoint pairing code.',
        );
      await open(t, (d) => ScanPage(deps: d), account: a);
      await t.tap(find.text('Fake scan'));
      await t.pumpAndSettle();
      expect(find.text('That is not a Waypoint pairing code.'), findsOneWidget);
      expect(find.text('Add Tab S11+?'), findsNothing);
    });

    testWidgets('an expired code is explained', (t) async {
      final a = FakeAccount(session: signedInSession)
        ..failNext = AccountException(
          AccountProblem.pairingExpired,
          'This code has expired or was already used. Start again on the new device.',
        );
      await open(t, (d) => ScanPage(deps: d), account: a);
      await t.tap(find.text('Fake scan'));
      await t.pumpAndSettle();
      expect(find.textContaining('has expired'), findsOneWidget);
    });

    testWidgets('without camera permission it asks, with the reason first', (
      t,
    ) async {
      final b = FakeBackend()..cameraAllowed = false;
      await open(t, (d) => ScanPage(deps: d), backend: b);
      expect(find.text('Fake scan'), findsNothing);
      expect(find.textContaining('only on this screen'), findsOneWidget);
      await t.tap(find.text('Allow camera'));
      await t.pumpAndSettle();
      expect(b.calls, contains('requestCameraPermission'));
      expect(find.text('Fake scan'), findsOneWidget);
    });

    testWidgets('a refused permission says what to do instead', (t) async {
      final b = FakeBackend()
        ..cameraAllowed = false
        ..cameraAllowedAfterAsking = false;
      await open(t, (d) => ScanPage(deps: d), backend: b);
      await t.tap(find.text('Allow camera'));
      await t.pumpAndSettle();
      expect(find.textContaining('enter the code instead'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
    });

    testWidgets('the code can be pasted instead', (t) async {
      final b = FakeBackend()..cameraAllowed = false;
      final (a, _, _) = await open(t, (d) => ScanPage(deps: d), backend: b);
      await t.tap(
        find.widgetWithText(OutlinedButton, 'Enter the code instead'),
      );
      await t.pumpAndSettle();
      expect(enabled(t, 'Continue'), isFalse);
      await t.enterText(find.byType(TextField), '  waypoint-pair:1:pasted  ');
      await t.pump();
      await t.tap(find.widgetWithText(FilledButton, 'Continue'));
      await t.pumpAndSettle();
      expect(
        a.log.first,
        'inspect:waypoint-pair:1:pasted',
        reason: 'stray spaces are dropped',
      );
      expect(find.text('Add Tab S11+?'), findsOneWidget);
    });
  });

  group('deleting the account', () {
    Future<(FakeAccount, AppDeps)> account(WidgetTester t) async {
      final (a, _, d) = await open(t, (d) => AccountPage(deps: d));
      return (a, d);
    }

    testWidgets('asks for the password with the plain consequences, in red', (
      t,
    ) async {
      await account(t);
      await t.tap(find.text('Delete account'));
      await t.pumpAndSettle();
      expect(find.text('Delete your account?'), findsOneWidget);
      expect(find.textContaining('every backup on the server'), findsOneWidget);
      expect(
        find.textContaining('Next you choose whether to keep your activities'),
        findsOneWidget,
      );
      expect(
        enabled(t, 'Delete account'),
        isFalse,
        reason: 'until a password is typed',
      );
    });

    Future<void> deleteWithPassword(WidgetTester t) async {
      await t.tap(find.text('Delete account'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'my password');
      await t.pump();
      await t.tap(find.widgetWithText(FilledButton, 'Delete account'));
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 250));
      }
    }

    testWidgets(
      'with the password it deletes, asks about this phone, keeps it by default and says so',
      (t) async {
        final (a, d) = await account(t);
        await deleteWithPassword(t);
        expect(a.log, ['delete:my password']);
        expect(a.session, isNull);
        // Then: keep the activities on this phone, or delete them too.
        expect(
          find.text(
            'Your account is deleted. Keep your activities on this phone?',
          ),
          findsOneWidget,
        );
        await t.tap(find.text('Keep them on this phone'));
        // Not pumpAndSettle: it would run the clock past the message's four seconds.
        for (var i = 0; i < 6; i++) {
          await t.pump(const Duration(milliseconds: 250));
        }
        expect(
          find.text(
            'Account deleted. Your activities are still on this phone.',
          ),
          findsOneWidget,
        );
        expect((d.backend as FakeBackend).erased, 0);
      },
    );

    testWidgets(
      'choosing to delete them too asks once more, then clears the phone',
      (t) async {
        final (_, d) = await account(t);
        await deleteWithPassword(t);
        await t.tap(find.text('Delete them from this phone too'));
        await t.pumpAndSettle();
        expect(find.text('Delete everything on this phone?'), findsOneWidget);
        expect(find.textContaining('cannot be undone'), findsOneWidget);
        await t.tap(find.text('Delete everything'));
        await t.pumpAndSettle();
        expect((d.backend as FakeBackend).erased, 1);
      },
    );

    testWidgets('closing the question keeps everything on this phone', (
      t,
    ) async {
      final (_, d) = await account(t);
      await deleteWithPassword(t);
      await t.tapAt(const Offset(200, 40));
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 250));
      }
      expect((d.backend as FakeBackend).erased, 0);
    });

    testWidgets('a wrong password deletes nothing and says so', (t) async {
      final (a, _) = await account(t);
      await t.tap(find.text('Delete account'));
      await t.pumpAndSettle();
      a.failNext = AccountException(
        AccountProblem.wrongLogin,
        'Incorrect username or password.',
      );
      await t.enterText(find.byType(TextField), 'wrong');
      await t.pump();
      await t.tap(find.widgetWithText(FilledButton, 'Delete account'));
      await t.pumpAndSettle();
      expect(find.text('Incorrect password.'), findsOneWidget);
      expect(a.session, isNotNull);
    });

    testWidgets('Sign out and Delete account sit together', (t) async {
      await account(t);
      expect(find.text('Sign out'), findsOneWidget);
      expect(find.text('Delete account'), findsOneWidget);
    });
  });

  group('Sign in', () {
    testWidgets('has a way to sign in with another device', (t) async {
      final a = FakeAccount()..joinGate = Completer<bool>();
      await open(t, (d) => SignInPage(deps: d), account: a);
      await t.tap(find.text('Sign in with another device'));
      await t.pumpAndSettle();
      expect(find.byType(WpQrCode), findsOneWidget);
      a.joinGate!.complete(false);
      await t.pump();
    });

    testWidgets('and not on the Create account tab', (t) async {
      await open(t, (d) => SignInPage(deps: d));
      await t.tap(find.text('Create account').first);
      await t.pumpAndSettle();
      expect(find.text('Sign in with another device'), findsNothing);
    });
  });

  group('the code drawing', () {
    testWidgets('draws on white with dark squares in either theme', (t) async {
      for (final dark in [false, true]) {
        await t.pumpWidget(
          MaterialApp(
            theme: buildTheme(
              dark ? WaypointColors.dark : WaypointColors.light,
              dark ? Brightness.dark : Brightness.light,
            ),
            home: const Scaffold(
              body: Center(child: WpQrCode(data: 'waypoint-pair:1:test')),
            ),
          ),
        );
        final box = t.widget<Container>(
          find
              .descendant(
                of: find.byType(WpQrCode),
                matching: find.byType(Container),
              )
              .first,
        );
        expect(
          (box.decoration as BoxDecoration).color,
          const Color(0xFFFFFFFF),
        );
      }
    });
  });
}

/// A transport for a ledger the tests never run.
class _NoNet implements AccountTransport {
  @override
  Future<ServerReply> send(
    String method,
    String path, {
    Map<String, Object?>? body,
    String? token,
    Map<String, String>? headers,
  }) async => const ServerReply(404, {});
}
