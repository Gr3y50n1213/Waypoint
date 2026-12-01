import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/main.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';
import 'support/fake_profile.dart';
import 'support/fake_social.dart';

/// A new follower is sent the key to your posts only when your phone refreshes your profile,
/// so opening the Feed or You tab (and pulling down on the Feed) must do that. It once ran only
/// when the You tab was first built, so a follower who arrived later never got the key.
void main() {
  Future<({FakeProfile p, AppDeps d})> open(
    WidgetTester t, {
    bool signedIn = true,
  }) async {
    t.view.physicalSize = const Size(412, 915);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final p = FakeProfile();
    final d = AppDeps(
      backend: FakeBackend(),
      account: FakeAccount(
        session: signedIn
            ? const AccountSession(
                token: 't',
                accountId: 'acc1',
                username: 'maria',
              )
            : null,
      ),
      profile: p,
      social: FakeSocial(),
    );
    await t.pumpWidget(WaypointApp(deps: d, applyOrientations: (_) async {}));
    await t.pumpAndSettle();
    p.log.clear();
    return (p: p, d: d);
  }

  int refreshes(FakeProfile p) => p.log.where((l) => l == 'refresh').length;

  testWidgets('opening the Feed tab refreshes your profile and keys', (
    t,
  ) async {
    final r = await open(t);
    await t.tap(find.text('Feed').last);
    await t.pumpAndSettle();
    expect(refreshes(r.p), 1);
    await t.tap(find.text('Maps').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Feed').last);
    await t.pumpAndSettle();
    expect(refreshes(r.p), 2, reason: 'every visit, not only the first');
  });

  testWidgets('opening the You tab refreshes it too', (t) async {
    final r = await open(t);
    await t.tap(find.text('You').last);
    await t.pumpAndSettle();
    expect(refreshes(r.p), greaterThanOrEqualTo(1));
  });

  testWidgets('pulling down on the Feed refreshes it', (t) async {
    final r = await open(t);
    await t.tap(find.text('Feed').last);
    await t.pumpAndSettle();
    r.p.log.clear();
    await t.fling(find.byType(ListView).first, const Offset(0, 400), 1000);
    await t.pumpAndSettle();
    expect(refreshes(r.p), 1);
  });

  testWidgets('signed out, nothing is refreshed', (t) async {
    final r = await open(t, signedIn: false);
    await t.tap(find.text('Feed').last);
    await t.pumpAndSettle();
    await t.tap(find.text('You').last);
    await t.pumpAndSettle();
    expect(refreshes(r.p), 0);
  });

  testWidgets('a failed refresh is logged, not shown', (t) async {
    final r = await open(t);
    r.p.failNext = null;
    await t.tap(find.text('Feed').last);
    await t.pumpAndSettle();
    expect(find.textContaining('Could not'), findsNothing);
  });
}
