import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/main.dart';
import 'package:waypoint_app/profile_service.dart';

import '../support/fake_account.dart';
import '../support/fake_backend.dart';
import '../support/fake_profile.dart';
import '../support/fake_social.dart';
import 'parity.dart';
import 'seed.dart';

/// Phone screenshots for the store listings (fastlane/metadata/android/en-US/images), drawn from
/// the seeded sample log (simulated places only). 1080 by 2160 pixels: Google Play allows at
/// most twice as long as wide. Does nothing unless `WP_PARITY_OUT` is set.
const _ratio = 3.0;
const _size = Size(360, 720);

Future<AppDeps> _signedIn() => seededDeps(
  account: FakeAccount(
    session: const AccountSession(
      token: 'tok',
      accountId: 'acc1',
      username: 'sam',
    ),
  ),
  profile: FakeProfile(
    mine: const MyProfile(
      username: 'sam',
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

Future<void> _shoot(
  WidgetTester t,
  String tab,
  String name, {
  bool dark = false,
  Future<void> Function(WidgetTester t)? then,
}) async {
  final deps = await _signedIn();
  if (dark) (deps.backend as FakeBackend).prefs['theme'] = 'dark';
  WidgetsApp.debugAllowBannerOverride = false;
  t.view.devicePixelRatio = _ratio;
  t.view.physicalSize = _size * _ratio;
  t.view.padding = const FakeViewPadding(top: 24 * _ratio);
  t.view.viewPadding = t.view.padding;
  addTearDown(t.view.reset);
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

  testWidgets('Record', (t) => _shoot(t, 'Record', 'store_1_record'));
  testWidgets('Log', (t) => _shoot(t, 'Log', 'store_2_log'));
  testWidgets(
    'Activity',
    (t) => _shoot(
      t,
      'Log',
      'store_3_activity',
      then: (t) async {
        await t.tap(find.text('List'));
        await t.pumpAndSettle();
        await t.tap(find.textContaining('run').first);
        await t.pumpAndSettle();
      },
    ),
  );
  testWidgets('You', (t) => _shoot(t, 'You', 'store_4_you'));
  testWidgets('Feed', (t) => _shoot(t, 'Feed', 'store_5_feed'));
  testWidgets(
    'Record, dark',
    (t) => _shoot(t, 'Record', 'store_6_record_dark', dark: true),
  );
}
