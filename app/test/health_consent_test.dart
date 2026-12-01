import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/health_consent.dart';
import 'package:waypoint_app/main.dart';
import 'package:waypoint_app/suspended_page.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';
import 'support/fake_sync.dart';

/// Health data is backed up only after the member says yes (approved mock-up 2,
/// docs/health-data.md).
Future<(AppDeps, FakeSync)> open(
  WidgetTester t, {
  bool backup = true,
  bool suspended = false,
  Map<String, String> saved = const {},
}) async {
  // A tall phone, so both answers fit with the page's words (they scroll on smaller ones).
  t.view.physicalSize = const Size(412, 1100);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final sync = FakeSync(available: backup);
  final b = FakeBackend()..prefs.addAll(saved);
  final deps = AppDeps(
    backend: b,
    sync: sync,
    account: FakeAccount(
      session: const AccountSession(
        token: 'tok',
        accountId: 'acc1',
        username: 'maria',
      ),
    )..suspendedNow = suspended,
  );
  await t.pumpWidget(WaypointApp(deps: deps));
  await t.pumpAndSettle();
  return (deps, sync);
}

void main() {
  testWidgets('signed in and not asked yet: asked once, and the answer is kept', (t) async {
    final (d, sync) = await open(t);
    expect(find.byType(HealthConsentPage), findsOneWidget);
    expect(find.text('Back up your workouts and heart rate?'), findsOneWidget);
    await t.scrollUntilVisible(find.text('Keep them on this phone only'), 200, scrollable: find.byType(Scrollable).first);
    await t.tap(find.text('Keep them on this phone only'));
    await t.pumpAndSettle();
    expect(find.byType(HealthConsentPage), findsNothing);
    expect(d.settings.healthBackup, isFalse);
    expect(d.settings.healthBackupSent, isFalse, reason: 'sent at the next backup');
    expect(sync.syncCalls, greaterThan(0));
  });

  testWidgets('a yes is kept too', (t) async {
    final (d, _) = await open(t);
    await t.scrollUntilVisible(find.text('Yes, back them up'), 200, scrollable: find.byType(Scrollable).first);
    await t.tap(find.text('Yes, back them up'));
    await t.pumpAndSettle();
    expect(d.settings.healthBackup, isTrue);
  });

  testWidgets('already answered, or no backup on this build: not asked', (t) async {
    await open(t, saved: {'healthbackup': '1'});
    expect(find.byType(HealthConsentPage), findsNothing);
    await open(t, backup: false);
    expect(find.byType(HealthConsentPage), findsNothing);
  });

  testWidgets('a suspended account sees why and how to appeal, and can go back to its activities', (t) async {
    await open(t, backup: false, suspended: true);
    expect(find.byType(SuspendedPage), findsOneWidget);
    expect(find.textContaining('You can still record'), findsOneWidget);
    await t.ensureVisible(find.text('Back to your activities'));
    await t.tap(find.text('Back to your activities'));
    await t.pumpAndSettle();
    expect(find.byType(SuspendedPage), findsNothing);
  });
}
