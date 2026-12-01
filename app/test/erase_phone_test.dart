import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/erase_phone.dart';
import 'package:waypoint_app/format.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';
import 'support/fake_sync.dart';

const signedInSession = AccountSession(
  token: 't',
  accountId: 'acc',
  username: 'maria.runs',
  recoverySet: true,
);

/// A page with one button that asks to delete the data on this phone.
Future<AppDeps> show(
  WidgetTester t, {
  FakeAccount? account,
  FakeSync? sync,
  FakeBackend? backend,
  Settings? settings,
  bool settle = true,
}) async {
  t.view.physicalSize = const Size(412, 915);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final deps = AppDeps(
    backend: backend ?? FakeBackend(),
    account: account ?? FakeAccount(),
    sync: sync,
    settings: settings ?? (Settings()..healthBackup = true),
  );
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: Builder(
        builder: (c) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => deleteDataOnThisPhone(c, deps),
              child: const Text('ask'),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('ask'));
  if (settle) {
    await t.pumpAndSettle();
  } else {
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }
  return deps;
}

FakeBackend backend(AppDeps d) => d.backend as FakeBackend;

Finder deleteButton() =>
    find.widgetWithText(FilledButton, 'Delete data on this phone');

bool enabled(WidgetTester t) =>
    t.widget<FilledButton>(deleteButton()).onPressed != null;

void main() {
  testWidgets(
    'no account: says it is gone for good, and asks for a tick first',
    (t) async {
      final d = await show(t);
      expect(find.text('Delete data on this phone?'), findsOneWidget);
      expect(find.textContaining('gone for good'), findsWidgets);
      expect(
        find.textContaining('use Export all activities in Settings first'),
        findsOneWidget,
      );
      expect(find.textContaining('Health Connect stay there'), findsOneWidget);
      expect(enabled(t), isFalse);
      await t.tap(find.text('I understand they are gone for good'));
      await t.pumpAndSettle();
      expect(enabled(t), isTrue);
      await t.tap(deleteButton());
      await t.pumpAndSettle();
      expect(backend(d).erased, 1);
      // The steps screen, not a vanishing app: no sign-out step without an account.
      expect(find.text('Deleting data on this phone'), findsOneWidget);
      expect(find.text('Signed out'), findsNothing);
      expect(find.text('This phone is cleared'), findsOneWidget);
    },
  );

  testWidgets(
    'signed in: backs up first, then shows each step while it signs out and clears',
    (t) async {
      final a = FakeAccount(session: signedInSession)..keyOpen = true;
      final sync = FakeSync();
      final d = await show(t, account: a, sync: sync);
      expect(sync.syncCalls, 1);
      expect(find.text('Everything is backed up.'), findsOneWidget);
      expect(
        find.textContaining('Your account and its backup stay on the server'),
        findsOneWidget,
      );
      // Backed up: nothing to tick.
      expect(find.byType(Switch), findsNothing);
      expect(enabled(t), isTrue);
      await t.tap(deleteButton());
      await t.pumpAndSettle();
      expect(a.log, contains('signout'));
      expect(backend(d).erased, 1);
      expect(find.text('Backed up'), findsOneWidget);
      expect(find.text('Signed out'), findsOneWidget);
      expect(find.text('This phone is cleared'), findsOneWidget);
    },
  );

  testWidgets(
    'health backup off: never says everything is backed up, and asks for a tick',
    (t) async {
      for (final choice in [false, null]) {
        final a = FakeAccount(session: signedInSession)..keyOpen = true;
        await show(t, account: a, sync: FakeSync(), settings: Settings()..healthBackup = choice);
        expect(find.text('Everything is backed up.'), findsNothing);
        expect(find.textContaining('Health backup is off'), findsOneWidget);
        expect(enabled(t), isFalse);
        await t.pumpWidget(const SizedBox());
      }
    },
  );

  testWidgets(
    'the backup is still running: Delete waits, and offers not to wait after a while',
    (t) async {
      final a = FakeAccount(session: signedInSession)..keyOpen = true;
      final hold = Completer<void>();
      final sync = FakeSync()..hold = hold.future;
      final d = await show(t, account: a, sync: sync, settle: false);
      expect(find.textContaining('Backing up first'), findsOneWidget);
      expect(enabled(t), isFalse, reason: 'never "backed up" while it runs');
      expect(find.text('Delete without waiting'), findsNothing);
      await t.pump(eraseBackupPatience);
      await t.pump();
      expect(find.text('Delete without waiting'), findsOneWidget);
      await t.tap(find.text('Delete without waiting'));
      await t.pump();
      expect(find.textContaining('Not waiting for the backup'), findsOneWidget);
      expect(enabled(t), isFalse, reason: 'a tick first');
      await t.tap(find.text('I understand recent activities may be lost'));
      await t.pump();
      expect(enabled(t), isTrue);
      // The backup ending late does not turn this into "backed up".
      hold.complete();
      await t.pump();
      expect(find.text('Everything is backed up.'), findsNothing);
      expect(backend(d).erased, 0);
    },
  );

  testWidgets(
    'signed in, but the backup did not finish: says what would be lost',
    (t) async {
      final a = FakeAccount(session: signedInSession)..keyOpen = true;
      final sync = FakeSync()..problem = 'The server could not be reached.';
      final d = await show(t, account: a, sync: sync);
      expect(find.textContaining('The backup did not finish'), findsOneWidget);
      expect(
        find.textContaining('since the last backup would be lost'),
        findsOneWidget,
      );
      expect(enabled(t), isFalse);
      await t.tap(find.text('I understand recent activities may be lost'));
      await t.pumpAndSettle();
      expect(enabled(t), isTrue);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(backend(d).erased, 0);
      expect(a.session, isNotNull);
    },
  );

  testWidgets('backup off on this phone: says so, and asks for a tick', (
    t,
  ) async {
    final a = FakeAccount(session: signedInSession)..keyOpen = false;
    final sync = FakeSync();
    await show(t, account: a, sync: sync);
    expect(sync.syncCalls, 0);
    expect(find.textContaining('Backup is off on this phone'), findsOneWidget);
    expect(enabled(t), isFalse);
  });

  testWidgets(
    'clearing fails: it is said, with Try again and a way out, never swallowed',
    (t) async {
      final b = FakeBackend()..eraseError = BackendError('storage is busy');
      final d = await show(t, backend: b);
      await t.tap(find.text('I understand they are gone for good'));
      await t.pumpAndSettle();
      await t.tap(deleteButton());
      await t.pumpAndSettle();
      expect(find.textContaining('could not be cleared'), findsOneWidget);
      // The technical reason goes to the app log, not the screen (full review 2026-11-17).
      expect(find.textContaining('storage is busy'), findsNothing);
      expect(find.textContaining('Clear storage'), findsOneWidget);
      expect(b.erased, 0);
      b.eraseError = null;
      await t.tap(find.text('Try again'));
      await t.pumpAndSettle();
      expect(backend(d).erased, 1);
      expect(find.text('This phone is cleared'), findsOneWidget);
    },
  );

  group('opening Waypoint after its data was cleared', () {
    final old = DateTime.now()
        .subtract(const Duration(days: 30))
        .millisecondsSinceEpoch;

    Future<void> settle(AppDeps d) async {
      for (var i = 0; i < 10; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    test('an old install with nothing saved: the phone was cleared', () async {
      final d = AppDeps(backend: FakeBackend()..installedAt = old);
      await d.init();
      await settle(d);
      expect(d.phoneCleared.value, isTrue);
      d.clearedSeen();
      expect(d.phoneCleared.value, isFalse);
      expect((d.backend as FakeBackend).prefs[AppDeps.clearedSeenKey], '1');
    });

    test('a new install: just opens', () async {
      final d = AppDeps(backend: FakeBackend());
      await d.init();
      await settle(d);
      expect(d.phoneCleared.value, isFalse);
    });

    test(
      'updating an old version with activities but no settings: just opens',
      () async {
        final b = FakeBackend()..installedAt = old;
        b.items['a'] = sampleSummary();
        final d = AppDeps(backend: b);
        await d.init();
        await settle(d);
        expect(d.phoneCleared.value, isFalse);
      },
    );

    test('settings saved: never asks', () async {
      final b = FakeBackend()
        ..installedAt = old
        ..prefs = {'imperial': '1'};
      final d = AppDeps(backend: b);
      await d.init();
      await settle(d);
      expect(d.phoneCleared.value, isFalse);
    });

    testWidgets('the welcome offers sign in, or starting without an account', (
      t,
    ) async {
      final d = AppDeps(backend: FakeBackend(), account: FakeAccount());
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: ClearedWelcomePage(deps: d),
        ),
      );
      expect(find.text('This phone is cleared'), findsOneWidget);
      expect(find.text('Sign in'), findsOneWidget);
      expect(find.text('Start without an account'), findsOneWidget);
    });
  });
}
