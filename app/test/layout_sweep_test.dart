import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_map_tiles_pmtiles/vector_map_tiles_pmtiles.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/main.dart';
import 'package:waypoint_app/profile_service.dart';
import 'package:waypoint_app/track_map.dart';

import 'parity/parity.dart';
import 'parity/seed.dart';
import 'support/fake_account.dart';
import 'support/fake_profile.dart';
import 'support/fake_social.dart';

/// Every tab and a few sub-screens, at phone, small phone, tablet and landscape sizes and at
/// 100, 150 and 200 percent text, with the app's real fonts (the test font draws every letter as
/// a wide box and overflows where real text does not). Any layout error is collected, so one run
/// lists every place that breaks rather than stopping at the first.
const sizes = {
  'small phone': Size(320, 640),
  'A13': Size(360, 800),
  'S20 FE': Size(412, 915),
  'tablet': Size(800, 1280),
  'tablet landscape': Size(1280, 800),
};
const scales = [1.0, 1.5, 2.0];

Future<void> tapIfThere(WidgetTester t, String label) async {
  final f = find.text(label);
  if (f.evaluate().isEmpty) return;
  await t.tap(f.last, warnIfMissed: false);
  await t.pumpAndSettle();
}

void main() {
  setUpAll(loadParityFonts);
  setUp(() => OfflineMap.loader = (_) => Future.error('no map file in tests'));
  tearDown(() => OfflineMap.loader = PmTilesVectorTileProvider.fromSource);

  for (final MapEntry(key: name, value: size) in sizes.entries) {
    for (final scale in scales) {
      testWidgets('$name at ${(scale * 100).round()}% text', (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1.0;
        t.view.padding = const FakeViewPadding(top: 24, bottom: 16);
        t.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(() {
          t.view.reset();
          t.platformDispatcher.clearTextScaleFactorTestValue();
        });

        final errors = <String>[];
        var where = 'start';
        final old = FlutterError.onError;
        FlutterError.onError = (d) {
          final first = d.exceptionAsString().split('\n').first;
          // Where in the app's own code: the first lib/ location in the report.
          final at =
              RegExp(r'lib/[\w/]+\.dart:\d+')
                  .firstMatch(d.toString())
                  ?.group(0) ??
              '';
          final line = '$where: $first $at';
          if (!errors.contains(line)) errors.add(line);
        };
        try {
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
                bio: 'Early runs, slow rides.',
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
          await t.pumpWidget(WaypointApp(deps: deps));
          await t.pumpAndSettle();
          where = 'Record';
          await t.pump();
          for (final tab in ['Feed', 'Maps', 'Log', 'You', 'Record']) {
            where = tab;
            await tapIfThere(t, tab);
          }
          where = 'Log, Progress';
          await tapIfThere(t, 'Log');
          await tapIfThere(t, 'Progress');
          where = 'Log, Records';
          await tapIfThere(t, 'Records');
          where = 'You, Appearance';
          await tapIfThere(t, 'You');
          final appearance = find.text('Appearance');
          if (appearance.evaluate().isNotEmpty) {
            await t.scrollUntilVisible(
              appearance,
              300,
              scrollable: find.byType(Scrollable).first,
            );
            await t.pumpAndSettle();
            await tapIfThere(t, 'Appearance');
          }
        } finally {
          FlutterError.onError = old;
        }
        if (errors.isNotEmpty) {
          debugPrint('LAYOUT $name ${(scale * 100).round()}%:');
          for (final e in errors) {
            debugPrint('  $e');
          }
        }
        expect(errors, isEmpty);
      });
    }
  }
}
