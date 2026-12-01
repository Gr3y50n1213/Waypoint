import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/main.dart';

import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/profile_service.dart';

import '../support/fake_account.dart';
import '../support/fake_backend.dart';
import '../support/fake_profile.dart';
import '../support/fake_social.dart';
import 'parity.dart';
import 'seed.dart';

/// Opens [tab] with the seeded log and draws it as `<name>`; [then] can tap into a sub-screen.
Future<void> shootTab(
  WidgetTester t,
  String tab,
  String name, {
  AppDeps? with_,
  bool dark = false,
  Future<void> Function(WidgetTester t)? then,
}) async {
  final deps = with_ ?? await seededDeps();
  if (dark) (deps.backend as FakeBackend).prefs['theme'] = 'dark';
  parityView(t);
  final key = GlobalKey();
  await t.pumpWidget(
    RepaintBoundary(
      key: key,
      child: WaypointApp(deps: deps),
    ),
  );
  await t.pumpAndSettle();
  await t.tap(find.text(tab).last);
  await t.pumpAndSettle();
  if (then != null) await then(t);
  await parityShot(t, key, name);
}

void main() {
  if (parityOut == null) return;
  setUpAll(loadParityFonts);
  final only = const String.fromEnvironment('WP_PARITY_ONLY');

  bool want(String n) => only.isEmpty || n.startsWith(only);

  if (want('log')) {
    testWidgets('Log, calendar', (t) => shootTab(t, 'Log', 'log_01'));
    testWidgets(
      'Log, calendar end',
      (t) => shootTab(
        t,
        'Log',
        'log_01b',
        then: (t) async {
          await t.drag(find.byType(Scrollable).first, const Offset(0, -900));
          await t.pumpAndSettle();
        },
      ),
    );
    testWidgets(
      'Log, list',
      (t) => shootTab(
        t,
        'Log',
        'log_03',
        then: (t) async {
          await t.tap(find.text('List'));
          await t.pumpAndSettle();
        },
      ),
    );
    testWidgets(
      'Log, progress scrolled',
      (t) => shootTab(
        t,
        'Log',
        'log_07',
        then: (t) async {
          await t.tap(find.text('Progress'));
          await t.pumpAndSettle();
          await t.drag(find.byType(Scrollable).last, const Offset(0, -560));
          await t.pumpAndSettle();
        },
      ),
    );
    for (final (n, tab) in [('log_06', 'Progress'), ('log_09', 'Records')]) {
      testWidgets(
        'Log, ',
        (t) => shootTab(
          t,
          'Log',
          n,
          then: (t) async {
            await t.tap(find.text(tab));
            await t.pumpAndSettle();
          },
        ),
      );
    }
  }
  if (want('act')) {
    for (final (n, tab) in [
      ('act_01', null),
      ('act_03', 'Charts'),
      ('act_05', 'Splits'),
    ]) {
      testWidgets(
        'Activity detail',
        (t) => shootTab(
          t,
          'Log',
          n,
          then: (t) async {
            await t.tap(find.bySemanticsLabel('List'));
            await t.pumpAndSettle();
            await t.tap(find.text('Afternoon run').first);
            await t.pumpAndSettle();
            if (tab != null) {
              await t.tap(find.text(tab));
              await t.pumpAndSettle();
            }
          },
        ),
      );
    }
  }
  if (want('dark')) {
    for (final (tab, n) in [
      ('You', 'dark_you'),
      ('Feed', 'dark_feed'),
      ('Log', 'dark_log'),
    ]) {
      testWidgets('Dark, $tab', (t) => shootTab(t, tab, n, dark: true));
    }
    testWidgets(
      'Dark, Appearance',
      (t) => shootTab(
        t,
        'You',
        'dark_appearance',
        dark: true,
        then: (t) async {
          await t.scrollUntilVisible(
            find.text('Appearance'),
            300,
            scrollable: find.byType(Scrollable).first,
          );
          await t.tap(find.text('Appearance'));
          await t.pumpAndSettle();
        },
      ),
    );
  }
  if (want('you')) {
    testWidgets('You, signed in', (t) async {
      final deps = await seededDeps(
        account: FakeAccount(
          session: const AccountSession(
            token: 'tok',
            accountId: 'acc1',
            username: 'sam',
          ),
        ),
        profile: FakeProfile(
          mine: const MyProfile(
            username: 'sam@waypoint.example.org',
            displayName: 'Sam Carter',
            bio: 'Early runs, slow rides. Training for a spring half marathon.',
            isPublic: false,
            findable: false,
            followers: 42,
            following: 38,
            requests: 0,
            hasAvatar: false,
            hasCover: false,
            photoRev: 0,
          ),
        ),
        social: FakeSocial(),
      );
      await shootTab(t, 'You', 'you_signed', with_: deps);
    });
    testWidgets('You', (t) => shootTab(t, 'You', 'you_01'));
    testWidgets(
      'You, Appearance',
      (t) => shootTab(
        t,
        'You',
        'you_appearance',
        then: (t) async {
          await t.scrollUntilVisible(
            find.text('Appearance'),
            300,
            scrollable: find.byType(Scrollable).first,
          );
          await t.pumpAndSettle();
          await t.tap(find.text('Appearance'));
          await t.pumpAndSettle();
        },
      ),
    );
  }
  if (want('feed')) {
    testWidgets('Feed', (t) => shootTab(t, 'Feed', 'feed_01'));
  }
  if (want('maps')) {
    testWidgets('Maps', (t) => shootTab(t, 'Maps', 'maps_01'));
  }
}
