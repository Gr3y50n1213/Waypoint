import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/account_screens.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/you_screen.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';
import 'support/fake_sync.dart';

/// Opens [page] on top of a home page so Back and "return to the start" can be seen.
Future<(FakeAccount, FakeBackend, AppDeps)> open(
  WidgetTester t,
  Widget Function(AppDeps) page, {
  FakeAccount? account,
  FakeSync? sync,
}) async {
  t.view.physicalSize = const Size(412, 915);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  final a = account ?? FakeAccount();
  final b = FakeBackend();
  final deps = AppDeps(backend: b, account: a, sync: sync);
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

Finder field(int i) => find.byType(TextField).at(i);

Future<void> typeInto(WidgetTester t, int i, String text) async {
  await t.enterText(field(i), text);
  await t.pump();
}

bool enabled(WidgetTester t, String label) {
  final b = find.widgetWithText(FilledButton, label);
  expect(b, findsOneWidget, reason: 'a "$label" button');
  return t.widget<FilledButton>(b).onPressed != null;
}

void main() {
  group('Sign in', () {
    testWidgets('Sign in is unavailable until both fields are filled', (
      t,
    ) async {
      await open(t, (d) => SignInPage(deps: d));
      expect(enabled(t, 'Sign in'), isFalse);
      await typeInto(t, 0, 'maria');
      expect(enabled(t, 'Sign in'), isFalse);
      await typeInto(t, 1, 'long password');
      expect(enabled(t, 'Sign in'), isTrue);
    });

    testWidgets('logging in sends what was typed and closes the page', (
      t,
    ) async {
      final (a, _, _) = await open(t, (d) => SignInPage(deps: d));
      await typeInto(t, 0, 'Maria.Runs');
      await typeInto(t, 1, 'long password');
      await t.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await t.pumpAndSettle();
      expect(a.log, ['login:Maria.Runs:long password']);
      expect(
        find.text('Sign in'),
        findsNothing,
        reason: 'back on the page below',
      );
    });

    testWidgets('a wrong password is explained under the password box', (
      t,
    ) async {
      final (a, _, _) = await open(t, (d) => SignInPage(deps: d));
      a.failNext = AccountException(
        AccountProblem.wrongLogin,
        'Incorrect username or password.',
      );
      await typeInto(t, 0, 'maria');
      await typeInto(t, 1, 'nope');
      await t.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await t.pumpAndSettle();
      expect(find.text('Incorrect username or password.'), findsOneWidget);
      expect(
        find.widgetWithText(FilledButton, 'Sign in'),
        findsOneWidget,
        reason: 'still on the sign-in page',
      );
      // Editing the field clears the message.
      await typeInto(t, 1, 'nope2');
      expect(find.text('Incorrect username or password.'), findsNothing);
    });

    testWidgets(
      'too many tries counts down in the button and then allows another try',
      (t) async {
        final (a, _, _) = await open(t, (d) => SignInPage(deps: d));
        a.failNext = AccountException(
          AccountProblem.tooMany,
          'Too many attempts. Try again in 0:03.',
          retryAfterS: 3,
        );
        await typeInto(t, 0, 'maria');
        await typeInto(t, 1, 'nope');
        await t.tap(find.widgetWithText(FilledButton, 'Sign in'));
        await t.pump();
        await t.pump();
        expect(find.text('Try again in 0:03'), findsOneWidget);
        expect(enabled(t, 'Try again in 0:03'), isFalse);
        expect(
          find.byType(TextField),
          findsNWidgets(2),
          reason: 'what was typed stays',
        );
        await t.pump(const Duration(seconds: 1));
        expect(find.text('Try again in 0:02'), findsOneWidget);
        await t.pump(const Duration(seconds: 3));
        expect(find.text('Sign in'), findsWidgets);
        expect(enabled(t, 'Sign in'), isTrue);
      },
    );

    testWidgets('a connection problem is a banner, not a field error', (
      t,
    ) async {
      final (a, _, _) = await open(t, (d) => SignInPage(deps: d));
      a.failNext = AccountException(
        AccountProblem.offline,
        'Cannot reach the server. Check your connection and try again.',
      );
      await typeInto(t, 0, 'maria');
      await typeInto(t, 1, 'pw');
      await t.tap(find.widgetWithText(FilledButton, 'Sign in'));
      await t.pumpAndSettle();
      expect(find.textContaining('Cannot reach the server'), findsOneWidget);
    });

    testWidgets(
      'while it works the fields lock and the button shows progress',
      (t) async {
        final (a, _, _) = await open(t, (d) => SignInPage(deps: d));
        var release = () {};
        a.hold = () async {
          final gate = Future<void>.delayed(const Duration(seconds: 5));
          release = () {};
          await gate;
        };
        await typeInto(t, 0, 'maria');
        await typeInto(t, 1, 'pw');
        await t.tap(find.widgetWithText(FilledButton, 'Sign in'));
        await t.pump();
        expect(find.text('Logging in'), findsOneWidget);
        expect(t.widget<TextField>(field(0)).enabled, isFalse);
        expect(t.widget<TextField>(field(1)).enabled, isFalse);
        release();
        await t.pumpAndSettle(const Duration(seconds: 6));
      },
    );

    /// Picks a year of birth on the sign-up form and agrees to the rules.
    Future<void> beforeJoining(WidgetTester t, {String year = '1990', bool agree = true}) async {
      await t.scrollUntilVisible(find.text('Choose a year'), 100, scrollable: find.byType(Scrollable).first);
      await t.tap(find.text('Choose a year'));
      await t.pumpAndSettle();
      await t.scrollUntilVisible(find.text(year), 300, scrollable: find.byType(Scrollable).last);
      await t.tap(find.text(year));
      await t.pumpAndSettle();
      if (agree) {
        await t.tap(find.byType(Checkbox));
        await t.pump();
      }
    }

    testWidgets('making an account needs a year of birth and the rules agreed to', (t) async {
      final (a, _, _) = await open(t, (d) => SignInPage(deps: d));
      await t.tap(find.text('Create account').first);
      await t.pumpAndSettle();
      await typeInto(t, 0, 'maria');
      await typeInto(t, 1, 'long password');
      FilledButton button() => t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Create account'));
      expect(button().onPressed, isNull, reason: 'no year, no rules yet');
      expect(find.textContaining('never sent or kept'), findsOneWidget);
      await beforeJoining(t, agree: false);
      expect(button().onPressed, isNull, reason: 'rules not agreed yet');
      await t.tap(find.byType(Checkbox));
      await t.pump();
      expect(button().onPressed, isNotNull);
      expect(a.log, isEmpty);
    });

    testWidgets('the terms are agreed to at sign-up and open from their link', (t) async {
      // Google Play asks members to accept terms before posting (compliance review, mock-up 1).
      await open(t, (d) => SignInPage(deps: d));
      await t.tap(find.text('Create account').first);
      await t.pumpAndSettle();
      await beforeJoining(t, agree: false);
      expect(find.text('I agree to the '), findsOneWidget);
      await t.ensureVisible(find.widgetWithText(TextButton, 'terms'));
      await t.tap(find.widgetWithText(TextButton, 'terms'));
      await t.pumpAndSettle();
      expect(find.text('Terms'), findsOneWidget);
      expect(find.text('The short version'), findsOneWidget);
      // The website's links read as plain words in the app.
      expect(find.textContaining('](rules.md)'), findsNothing);
    });

    testWidgets('someone too young is told so and nothing is sent', (t) async {
      final (a, _, _) = await open(t, (d) => SignInPage(deps: d));
      await t.tap(find.text('Create account').first);
      await t.pumpAndSettle();
      await typeInto(t, 0, 'maria');
      await typeInto(t, 1, 'long password');
      // Born this many years ago: eighteen this year at most, so not surely eighteen yet.
      await beforeJoining(t, year: '${DateTime.now().year - 18}');
      await t.tap(find.widgetWithText(FilledButton, 'Create account'));
      await t.pumpAndSettle();
      expect(
        find.text('Waypoint is for people 18 and older. You cannot make an account yet.'),
        findsOneWidget,
      );
      expect(a.log, isEmpty);
      expect(
        t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Create account')).onPressed,
        isNull,
        reason: 'it stays so while the page is open',
      );
    });

    testWidgets('create account checks the name and password before sending', (
      t,
    ) async {
      final (a, _, _) = await open(t, (d) => SignInPage(deps: d));
      await t.tap(find.text('Create account').first);
      await t.pumpAndSettle();
      await typeInto(t, 0, 'no spaces');
      await typeInto(t, 1, 'long password');
      await beforeJoining(t);
      await t.tap(find.widgetWithText(FilledButton, 'Create account'));
      await t.pumpAndSettle();
      expect(find.text(usernameRule), findsWidgets);
      await typeInto(t, 0, 'maria');
      await typeInto(t, 1, 'short');
      await t.tap(find.widgetWithText(FilledButton, 'Create account'));
      await t.pumpAndSettle();
      expect(find.textContaining('Too short'), findsWidgets);
      expect(a.log, isEmpty, reason: 'nothing was sent');
    });

    testWidgets('create account leads to the recovery key', (t) async {
      final (a, _, _) = await open(t, (d) => SignInPage(deps: d));
      await t.tap(find.text('Create account').first);
      await t.pumpAndSettle();
      await typeInto(t, 0, 'maria');
      await typeInto(t, 1, 'long password');
      await beforeJoining(t);
      await t.tap(find.widgetWithText(FilledButton, 'Create account'));
      await t.pumpAndSettle();
      expect(a.log, ['create:maria:long password']);
      expect(find.text('Recovery key'), findsOneWidget);
      expect(find.text('7Q4MZ'), findsOneWidget);
    });

    testWidgets('Forgot password opens Recover account', (t) async {
      await open(t, (d) => SignInPage(deps: d));
      await t.tap(find.text('Forgot password?'));
      await t.pumpAndSettle();
      expect(find.text('Recover account'), findsWidgets);
    });

    testWidgets('what the server can see is one tap away', (t) async {
      await open(t, (d) => SignInPage(deps: d));
      await t.scrollUntilVisible(
        find.text('What the server can see'),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await t.tap(find.text('What the server can see'));
      await t.pumpAndSettle();
      expect(find.textContaining('cannot see your password'), findsOneWidget);
    });
  });

  group('Recovery key', () {
    const offer = RecoveryOffer(text: sampleKey, stored: false);
    Future<(FakeAccount, FakeBackend, List<int>)> show(WidgetTester t) async {
      final a = FakeAccount(
        session: const AccountSession(
          token: 't',
          accountId: 'acc',
          username: 'maria',
        ),
      );
      final (acc, b, _) = await open(
        t,
        (d) => RecoveryKeyPage(
          deps: d,
          offer: offer,
          title: 'Recovery key',
          intro: 'intro',
          random: Random(7),
        ),
        account: a,
      );
      final label = t.widget<Text>(find.textContaining('CONFIRM GROUPS')).data!;
      final asked = RegExp(r'\d+')
          .allMatches(label)
          .map((m) => int.parse(m.group(0)!))
          .toList();
      return (acc, b, asked);
    }

    Future<void> typeGroups(
      WidgetTester t,
      List<int> asked, {
      String? wrongFirst,
    }) async {
      final groups = sampleKey.split('-');
      for (var i = 0; i < 3; i++) {
        await typeInto(
          t,
          i,
          i == 0 && wrongFirst != null ? wrongFirst : groups[asked[i] - 1],
        );
      }
    }

    testWidgets('the key is kept off screenshots while it is shown', (t) async {
      final (_, b, _) = await show(t);
      expect(b.secureScreens, [true]);
      t.state<NavigatorState>(find.byType(Navigator).first).pop();
      await t.pumpAndSettle();
      expect(b.secureScreens, [true, false]);
    });

    testWidgets('shows all eleven groups and asks for three of them', (
      t,
    ) async {
      final (_, _, asked) = await show(t);
      for (final g in sampleKey.split('-')) {
        expect(find.text(g), findsOneWidget);
      }
      expect(asked.length, 3);
      expect(asked.toSet().length, 3, reason: 'three different groups');
      expect(asked, [...asked]..sort());
    });

    testWidgets('Done stays unavailable until all three groups match', (
      t,
    ) async {
      final (_, _, asked) = await show(t);
      expect(enabled(t, 'Done'), isFalse);
      await typeGroups(t, asked, wrongFirst: 'AAAAA');
      expect(enabled(t, 'Done'), isFalse);
      await typeGroups(t, asked);
      expect(enabled(t, 'Done'), isTrue);
    });

    testWidgets(
      'case, and look-alike letters, are accepted when typing a group back',
      (t) async {
        final (_, _, asked) = await show(t);
        final groups = sampleKey.split('-');
        await typeInto(t, 0, groups[asked[0] - 1].toLowerCase());
        await typeInto(t, 1, groups[asked[1] - 1].replaceAll('0', 'O'));
        await typeInto(t, 2, groups[asked[2] - 1]);
        expect(enabled(t, 'Done'), isTrue);
      },
    );

    testWidgets('Done stores the key as confirmed and leaves', (t) async {
      final (a, _, asked) = await show(t);
      await typeGroups(t, asked);
      await t.tap(find.widgetWithText(FilledButton, 'Done'));
      await t.pumpAndSettle();
      expect(a.log, ['keep:true']);
      expect(find.text('Recovery key'), findsNothing);
    });

    testWidgets(
      'Skip needs the acknowledgement and then stores the key as not confirmed',
      (t) async {
        final (a, _, _) = await show(t);
        await t.tap(find.text('Skip'));
        await t.pumpAndSettle();
        expect(find.text('Skip confirmation?'), findsOneWidget);
        expect(
          t
              .widget<OutlinedButton>(
                find.widgetWithText(OutlinedButton, 'Skip'),
              )
              .onPressed,
          isNull,
        );
        await t.tap(find.byType(Checkbox));
        await t.pump();
        expect(
          t
              .widget<OutlinedButton>(
                find.widgetWithText(OutlinedButton, 'Skip'),
              )
              .onPressed,
          isNotNull,
        );
        await t.tap(find.widgetWithText(OutlinedButton, 'Skip'));
        await t.pumpAndSettle();
        expect(a.log, ['keep:false']);
      },
    );

    testWidgets('Return to key closes the sheet and keeps the screen', (
      t,
    ) async {
      final (a, _, _) = await show(t);
      await t.tap(find.text('Skip'));
      await t.pumpAndSettle();
      await t.tap(find.text('Return to key'));
      await t.pumpAndSettle();
      expect(find.text('Skip confirmation?'), findsNothing);
      expect(find.text('Recovery key'), findsOneWidget);
      expect(a.log, isEmpty);
    });

    testWidgets(
      'Copy uses the sensitive clipboard and Save to file writes the key',
      (t) async {
        final (_, b, _) = await show(t);
        await t.tap(find.text('Copy'));
        await t.pump();
        expect(b.copiedSensitive, sampleKey);
        await t.tap(find.text('Save to file'));
        await t.pump();
        expect(b.savedText, contains(sampleKey));
      },
    );

    testWidgets(
      'a failed store is shown and the screen stays so the key is not lost',
      (t) async {
        final (a, _, asked) = await show(t);
        a.failNext = AccountException(
          AccountProblem.offline,
          'Cannot reach the server. Check your connection and try again.',
        );
        await typeGroups(t, asked);
        await t.tap(find.widgetWithText(FilledButton, 'Done'));
        await t.pumpAndSettle();
        expect(find.textContaining('Cannot reach the server'), findsOneWidget);
        expect(find.byType(RecoveryKeyPage), findsOneWidget);
        expect(enabled(t, 'Done'), isTrue, reason: 'can try again');
      },
    );

    testWidgets('the system Back is blocked until the key is dealt with', (
      t,
    ) async {
      await show(t);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('Recovery key'), findsOneWidget);
    });
  });

  group('the key formatter', () {
    test('groups, upper-cases and drops everything else', () {
      expect(
        RecoveryKeyFormatter.tidy('7q4mz k2d9r-hx3tb'),
        '7Q4MZ-K2D9R-HX3TB',
      );
      expect(RecoveryKeyFormatter.tidy('  '), '');
      expect(RecoveryKeyFormatter.tidy('abcde'), 'ABCDE');
      expect(RecoveryKeyFormatter.tidy('abcdef'), 'ABCDE-F');
    });

    test('stops at eleven groups', () {
      final long = 'A' * 80;
      final out = RecoveryKeyFormatter.tidy(long);
      expect(out.replaceAll('-', '').length, 55);
      expect(out.split('-').length, 11);
    });

    test('a pasted key becomes the key', () {
      expect(
        RecoveryKeyFormatter.tidy(sampleKey.toLowerCase().replaceAll('-', ' ')),
        sampleKey,
      );
    });

    test('as an input formatter it keeps the cursor at the end', () {
      final v = RecoveryKeyFormatter().formatEditUpdate(
        TextEditingValue.empty,
        const TextEditingValue(
          text: 'abcdefg',
          selection: TextSelection.collapsed(offset: 7),
        ),
      );
      expect(v.text, 'ABCDE-FG');
      expect(v.selection.baseOffset, v.text.length);
    });
  });

  group('Recover account', () {
    testWidgets('the key is kept off screenshots while it is typed', (t) async {
      final (_, b, _) = await open(t, (d) => RecoverPage(deps: d));
      expect(b.secureScreens, [true]);
      t.state<NavigatorState>(find.byType(Navigator).first).pop();
      await t.pumpAndSettle();
      expect(b.secureScreens, [true, false]);
    });

    testWidgets('the key box tidies what is typed', (t) async {
      await open(t, (d) => RecoverPage(deps: d));
      await typeInto(t, 1, sampleKey.toLowerCase().replaceAll('-', ' '));
      expect(t.widget<TextField>(field(1)).controller!.text, sampleKey);
    });

    testWidgets('Recover stays unavailable until all three fields are filled', (
      t,
    ) async {
      await open(t, (d) => RecoverPage(deps: d));
      expect(enabled(t, 'Recover account'), isFalse);
      await typeInto(t, 0, 'maria');
      await typeInto(t, 1, sampleKey);
      expect(enabled(t, 'Recover account'), isFalse);
      await typeInto(t, 2, 'a new password');
      expect(enabled(t, 'Recover account'), isTrue);
    });

    testWidgets('success leads to the new recovery key', (t) async {
      final (a, _, _) = await open(t, (d) => RecoverPage(deps: d));
      await typeInto(t, 0, 'maria');
      await typeInto(t, 1, sampleKey);
      await typeInto(t, 2, 'a new password');
      await t.tap(find.widgetWithText(FilledButton, 'Recover account'));
      await t.pumpAndSettle();
      expect(a.log.single, startsWith('recover:maria:$sampleKey:'));
      expect(find.text('New recovery key'), findsOneWidget);
      expect(
        find.textContaining('Your old key no longer works'),
        findsOneWidget,
      );
    });

    testWidgets('a typo in the key is explained under the key box', (t) async {
      final (a, _, _) = await open(t, (d) => RecoverPage(deps: d));
      a.failNext = AccountException(
        AccountProblem.recoveryKeyTypo,
        'This key contains a typo. Check each group against your saved copy.',
      );
      await typeInto(t, 0, 'maria');
      await typeInto(t, 1, sampleKey);
      await typeInto(t, 2, 'a new password');
      await t.tap(find.widgetWithText(FilledButton, 'Recover account'));
      await t.pumpAndSettle();
      expect(find.textContaining('contains a typo'), findsOneWidget);
      expect(find.text('Recover account'), findsWidgets);
    });

    testWidgets('a short new password is refused before anything is sent', (
      t,
    ) async {
      final (a, _, _) = await open(t, (d) => RecoverPage(deps: d));
      await typeInto(t, 0, 'maria');
      await typeInto(t, 1, sampleKey);
      await typeInto(t, 2, 'short');
      await t.tap(find.widgetWithText(FilledButton, 'Recover account'));
      await t.pumpAndSettle();
      expect(find.textContaining('Too short'), findsWidgets);
      expect(a.log, isEmpty);
    });
  });

  group('Account page', () {
    AccountSession session({bool set = true, bool skipped = false}) =>
        AccountSession(
          token: 't',
          accountId: 'acc',
          username: 'maria.runs',
          recoverySet: set,
          confirmationSkipped: skipped,
        );

    testWidgets('shows who is signed in and how the recovery key stands', (
      t,
    ) async {
      await open(
        t,
        (d) => AccountPage(deps: d),
        account: FakeAccount(session: session()),
      );
      expect(find.text('maria.runs'), findsOneWidget);
      expect(find.text('Set up'), findsOneWidget);
    });

    testWidgets('says when the key was not confirmed', (t) async {
      await open(
        t,
        (d) => AccountPage(deps: d),
        account: FakeAccount(session: session(skipped: true)),
      );
      expect(find.text('Not confirmed'), findsOneWidget);
    });

    testWidgets('says when no key was ever set up', (t) async {
      await open(
        t,
        (d) => AccountPage(deps: d),
        account: FakeAccount(session: session(set: false)),
      );
      expect(find.text('Not set up'), findsOneWidget);
    });

    testWidgets('no placeholder rows: passkeys replace Google and Apple', (
      t,
    ) async {
      await open(
        t,
        (d) => AccountPage(deps: d),
        account: FakeAccount(session: session()),
      );
      expect(find.text('Later'), findsNothing);
      expect(find.text('Passkeys'), findsOneWidget);
    });

    testWidgets('signing out asks first and then goes back', (t) async {
      final a = FakeAccount(session: session());
      await open(t, (d) => AccountPage(deps: d), account: a);
      await t.tap(find.text('Sign out'));
      await t.pumpAndSettle();
      expect(find.text('Sign out?'), findsOneWidget);
      expect(find.textContaining('Nothing is deleted'), findsOneWidget);
      await t.tap(find.widgetWithText(FilledButton, 'Sign out'));
      await t.pumpAndSettle();
      expect(a.log, ['signout']);
      expect(find.text('Account'), findsNothing, reason: 'the page closed');
    });

    testWidgets('cancelling the sign-out changes nothing', (t) async {
      final a = FakeAccount(session: session());
      await open(t, (d) => AccountPage(deps: d), account: a);
      await t.tap(find.text('Sign out'));
      await t.pumpAndSettle();
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(a.log, isEmpty);
      expect(a.session, isNotNull);
    });

    testWidgets(
      'changing the password asks for the current one and confirms in words',
      (t) async {
        final a = FakeAccount(session: session());
        await open(t, (d) => AccountPage(deps: d), account: a);
        await t.tap(find.text('Change password'));
        await t.pumpAndSettle();
        await typeInto(t, 0, 'old password');
        await typeInto(t, 1, 'a brand new password');
        await t.tap(find.widgetWithText(FilledButton, 'Change password'));
        await t.pumpAndSettle();
        expect(a.log, ['change:old password:a brand new password']);
        expect(
          find.text(
            'Password changed. Other devices are signed out and passkeys are removed.',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'a wrong current password is explained and the sheet stays open',
      (t) async {
        final a = FakeAccount(session: session());
        await open(t, (d) => AccountPage(deps: d), account: a);
        await t.tap(find.text('Change password'));
        await t.pumpAndSettle();
        a.failNext = AccountException(
          AccountProblem.wrongLogin,
          'Incorrect username or password.',
        );
        await typeInto(t, 0, 'wrong');
        await typeInto(t, 1, 'a brand new password');
        await t.tap(find.widgetWithText(FilledButton, 'Change password'));
        await t.pumpAndSettle();
        expect(find.text('Incorrect password.'), findsOneWidget);
      },
    );

    testWidgets(
      'replacing the recovery key needs the password and shows the new key',
      (t) async {
        final a = FakeAccount(session: session());
        await open(t, (d) => AccountPage(deps: d), account: a);
        await t.tap(find.text('Recovery key'));
        await t.pumpAndSettle();
        expect(find.text('Replace recovery key'), findsOneWidget);
        await typeInto(t, 0, 'my password');
        await t.tap(find.widgetWithText(FilledButton, 'Make new key'));
        await t.pumpAndSettle();
        expect(a.log, ['newkey:my password']);
        expect(find.text('New recovery key'), findsOneWidget);
      },
    );
  });

  group('Backup on the Account page', () {
    FakeAccount signedIn({bool keyOpen = true}) => FakeAccount(
      session: const AccountSession(
        token: 't',
        accountId: 'acc',
        username: 'maria.runs',
        recoverySet: true,
      ),
    )..keyOpen = keyOpen;

    testWidgets('is not shown when the build has no sync', (t) async {
      await open(t, (d) => AccountPage(deps: d), account: signedIn());
      expect(find.text('BACKUP'), findsNothing);
      expect(find.text('Back up now'), findsNothing);
    });

    testWidgets('says when it has never run and starts one when tapped', (
      t,
    ) async {
      final sync = FakeSync();
      await open(
        t,
        (d) => AccountPage(deps: d),
        account: signedIn(),
        sync: sync,
      );
      expect(find.text('BACKUP'), findsOneWidget);
      expect(find.text('Not yet'), findsOneWidget);
      await t.tap(find.text('Back up now'));
      await t.pump();
      expect(sync.syncCalls, 1);
    });

    testWidgets('shows how long ago it last worked', (t) async {
      final sync = FakeSync()
        ..lastSynced = DateTime.now().subtract(const Duration(minutes: 5));
      await open(
        t,
        (d) => AccountPage(deps: d),
        account: signedIn(),
        sync: sync,
      );
      expect(find.text('5 min ago'), findsOneWidget);
    });

    testWidgets('shows a run in progress and ignores taps meanwhile', (
      t,
    ) async {
      final sync = FakeSync()..running = true;
      await open(
        t,
        (d) => AccountPage(deps: d),
        account: signedIn(),
        sync: sync,
      );
      expect(find.text('Syncing'), findsOneWidget);
      await t.tap(find.text('Back up now'));
      await t.pump();
      expect(sync.syncCalls, 0);
    });

    testWidgets('explains a problem in words under the row', (t) async {
      final sync = FakeSync()
        ..problem =
            'Cannot reach the server. Check your connection and try again.';
      await open(
        t,
        (d) => AccountPage(deps: d),
        account: signedIn(),
        sync: sync,
      );
      expect(find.text('Problem'), findsOneWidget);
      expect(find.textContaining('Cannot reach the server'), findsOneWidget);
    });

    testWidgets('says how many items could not be backed up', (t) async {
      final sync = FakeSync()
        ..skipped = 2
        ..lastSynced = DateTime.now();
      await open(
        t,
        (d) => AccountPage(deps: d),
        account: signedIn(),
        sync: sync,
      );
      expect(find.text('2 items could not be backed up.'), findsOneWidget);
    });

    testWidgets('the row updates while the page is open', (t) async {
      final sync = FakeSync();
      await open(
        t,
        (d) => AccountPage(deps: d),
        account: signedIn(),
        sync: sync,
      );
      expect(find.text('Not yet'), findsOneWidget);
      sync.set(running: true);
      await t.pump();
      expect(find.text('Syncing'), findsOneWidget);
      sync.set(running: false, last: DateTime.now());
      await t.pump();
      expect(find.text('Just now'), findsOneWidget);
    });

    testWidgets(
      'without the key it asks for the password, then turns backup on and syncs',
      (t) async {
        final sync = FakeSync();
        final a = signedIn(keyOpen: false);
        await open(
          t,
          (d) => AccountPage(deps: d),
          account: a,
          sync: sync,
        );
        expect(find.text('Off'), findsOneWidget);
        expect(
          find.text('Enter your password to turn backup on.'),
          findsOneWidget,
        );
        await t.tap(find.text('Backup').last);
        await t.pumpAndSettle();
        expect(find.text('Turn on backup'), findsWidgets);
        await typeInto(t, 0, 'my password');
        await t.tap(find.widgetWithText(FilledButton, 'Turn on backup'));
        await t.pumpAndSettle();
        expect(a.log, ['reopen:my password']);
        expect(sync.syncCalls, 1);
      },
    );

    testWidgets('a wrong password leaves backup off and says so', (t) async {
      final sync = FakeSync();
      final a = signedIn(keyOpen: false);
      await open(
        t,
        (d) => AccountPage(deps: d),
        account: a,
        sync: sync,
      );
      await t.tap(find.text('Backup').last);
      await t.pumpAndSettle();
      a.failNext = AccountException(
        AccountProblem.wrongLogin,
        'Incorrect username or password.',
      );
      await typeInto(t, 0, 'nope');
      await t.tap(find.widgetWithText(FilledButton, 'Turn on backup'));
      await t.pumpAndSettle();
      expect(find.text('Incorrect password.'), findsOneWidget);
      expect(sync.syncCalls, 0);
    });
  });

  group('sync wiring in the app', () {
    testWidgets('starts a sync at launch and when something changes', (
      t,
    ) async {
      final sync = FakeSync();
      final a = FakeAccount(
        session: const AccountSession(
          token: 't',
          accountId: 'acc',
          username: 'm',
        ),
      );
      final deps = AppDeps(backend: FakeBackend(), account: a, sync: sync);
      await deps.init();
      await t.pump();
      expect(sync.syncCalls, 1, reason: 'at launch');
      deps.logRevision.value++;
      deps.routesRevision.value++;
      expect(sync.changedCalls, 2);
    });

    testWidgets(
      'refreshes the lists after a sync changed things, without starting another sync',
      (t) async {
        final sync = FakeSync();
        final a = FakeAccount(
          session: const AccountSession(
            token: 't',
            accountId: 'acc',
            username: 'm',
          ),
        );
        final deps = AppDeps(backend: FakeBackend(), account: a, sync: sync);
        await deps.init();
        await t.pump();
        final log = deps.logRevision.value;
        final routes = deps.routesRevision.value;
        sync.onDataChanged!();
        expect(deps.logRevision.value, log + 1);
        expect(deps.routesRevision.value, routes + 1);
        expect(
          sync.changedCalls,
          0,
          reason: 'a refresh caused by a sync is not a reason to sync again',
        );
        deps.logRevision.value++;
        expect(
          sync.changedCalls,
          1,
          reason: 'a change made on this phone still is',
        );
      },
    );

    testWidgets('starts a sync when the key comes back after a login', (
      t,
    ) async {
      final sync = FakeSync();
      final a = FakeAccount(
        session: const AccountSession(
          token: 't',
          accountId: 'acc',
          username: 'm',
        ),
      )..keyOpen = false;
      final deps = AppDeps(backend: FakeBackend(), account: a, sync: sync);
      await deps.init();
      await t.pump();
      expect(sync.syncCalls, 0, reason: 'the key is not open yet');
      await a.reopenKey('pw');
      expect(sync.syncCalls, 1);
    });
  });

  group('You tab', () {
    Future<void> pumpYou(WidgetTester t, FakeAccount a) async {
      t.view.physicalSize = const Size(412, 915);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      final deps = AppDeps(backend: FakeBackend(), account: a);
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: Scaffold(body: YouScreen(deps: deps)),
        ),
      );
      await t.pumpAndSettle();
    }

    testWidgets('has no account row when the build has no server', (t) async {
      await pumpYou(t, FakeAccount(available: false));
      expect(find.text('Sign in or create an account'), findsNothing);
      await t.tap(find.byTooltip('Settings'));
      await t.pumpAndSettle();
      expect(find.text('Account'), findsNothing);
      await t.tap(find.byTooltip('Back'));
      await t.pumpAndSettle();
      expect(find.text('Stored on this phone, no account yet'), findsOneWidget);
    });

    testWidgets('offers sign in when signed out', (t) async {
      await pumpYou(t, FakeAccount());
      await t.tap(find.text('Sign in or create an account'));
      await t.pumpAndSettle();
      expect(find.text('Sign in'), findsWidgets);
      // And in Settings, as the Account row.
      await t.tap(find.byTooltip('Back'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Settings'));
      await t.pumpAndSettle();
      expect(find.text('Not signed in'), findsOneWidget);
      await t.tap(find.text('Not signed in'));
      await t.pumpAndSettle();
      expect(find.text('Sign in'), findsWidgets);
    });

    testWidgets('shows the account when signed in', (t) async {
      await pumpYou(
        t,
        FakeAccount(
          session: const AccountSession(
            token: 't',
            accountId: 'a',
            username: 'maria.runs',
            recoverySet: true,
          ),
        ),
      );
      expect(find.text('Signed in as maria.runs'), findsOneWidget);
      await t.tap(find.byTooltip('Settings'));
      await t.pumpAndSettle();
      await t.tap(find.text('maria.runs'));
      await t.pumpAndSettle();
      expect(find.text('Security'.toUpperCase()), findsOneWidget);
    });
  });
}
