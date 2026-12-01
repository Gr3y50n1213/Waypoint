import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/privacy_page.dart';

import 'support/fake_backend.dart';
import 'support/fake_sync.dart';

/// The way out when the places copy in the backup cannot be opened (ADR 0032 follow-up; mock-up
/// docs/design/wireframes/places-replace.html): a banner on Privacy zones, a confirmation, then
/// this phone's list replaces the copy. Nothing is shared meanwhile, and shares say where to fix
/// it.
void main() {
  Future<FakeSync> open(
    WidgetTester t, {
    bool broken = true,
    bool works = true,
    bool replaceable = true,
  }) async {
    final sync = FakeSync()
      ..placesBroken = broken
      ..replaceWorks = works
      ..placesReplaceable = replaceable;
    final d = AppDeps(backend: FakeBackend(), sync: sync);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PrivacyZonesPage(deps: d))));
    await t.pumpAndSettle();
    return sync;
  }

  testWidgets('no banner while the copy opens', (t) async {
    await open(t, broken: false);
    expect(find.text('Sharing is paused'), findsNothing);
    expect(find.text("Use this phone's list"), findsNothing);
  });

  testWidgets('a phone that never had the list says where to fix it, with no button', (t) async {
    await open(t, replaceable: false);
    expect(find.text('Sharing is paused'), findsOneWidget);
    expect(find.textContaining('open Privacy zones on a phone that has'), findsOneWidget);
    expect(find.text("Use this phone's list"), findsNothing);
  });

  testWidgets('the banner, the confirmation, then the copy is replaced', (t) async {
    final sync = await open(t);
    expect(find.text('Sharing is paused'), findsOneWidget);
    await t.tap(find.text("Use this phone's list"));
    await t.pumpAndSettle();
    expect(find.text("Replace your backup's copy?"), findsOneWidget);
    // Cancel changes nothing.
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(sync.replaceCalls, 0);
    await t.tap(find.text("Use this phone's list"));
    await t.pumpAndSettle();
    await t.tap(find.text('Replace'));
    await t.pumpAndSettle();
    expect(sync.replaceCalls, 1);
    expect(find.text('Replaced. Sharing works again.'), findsOneWidget);
    expect(find.text('Sharing is paused'), findsNothing, reason: 'gone once replaced');
  });

  testWidgets('a replace that fails says so and keeps the banner', (t) async {
    final sync = await open(t, works: false);
    sync.problem = 'The server gave an unexpected answer (500).';
    await t.tap(find.text("Use this phone's list"));
    await t.pumpAndSettle();
    await t.tap(find.text('Replace'));
    await t.pumpAndSettle();
    expect(find.text('Nothing was changed. The server gave an unexpected answer (500).'), findsOneWidget);
    expect(find.text('Sharing is paused'), findsOneWidget);
  });

  test('a share held back says where to fix it only when the copy cannot be opened', () {
    final d = AppDeps(backend: FakeBackend(), sync: FakeSync());
    expect(
      d.privacy.sharePaused('nothing was shared'),
      'Your privacy zones could not be brought up to date, so nothing was shared. Try again in a moment.',
    );
    (d.sync as FakeSync).placesBroken = true;
    expect(d.privacy.sharePaused('nothing was shared'), contains('Fix it under You, Settings, Privacy center, Privacy zones.'));
  });
}
