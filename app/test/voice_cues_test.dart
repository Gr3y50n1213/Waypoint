import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/route_follow.dart';
import 'package:waypoint_app/settings_page.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/voice_cues.dart';

import 'phone_link_test.dart' show FakePhone;
import 'support/fake_backend.dart';

void main() {
  test('voice settings round-trip, and the phone reads the same string', () {
    const v = VoiceSettings(often: 3, rate: 2, flags: 7);
    expect(v.encode(), 'o3;r2;f7');
    expect(VoiceSettings.decode('o3;r2;f7'), v);
    expect(VoiceSettings.decode(null), const VoiceSettings());
    expect(VoiceSettings.decode('o9;rX;f99999').often, 4);
    expect(
      const VoiceSettings()
          .turned(VoiceSettings.hr, false)
          .has(VoiceSettings.hr),
      isFalse,
    );
    expect(const VoiceSettings().when(true), 'Every mile');
    expect(const VoiceSettings(often: 0).when(false), 'Every half kilometre');
    expect(
      const VoiceSettings().sample(true),
      'Mile 3 in 27 minutes 40. Last mile, 9 minutes 5. Average pace, 9 13 a mile. Heart rate 148.',
    );
    expect(
      const VoiceSettings(flags: 0).sample(true),
      startsWith('Nothing is said'),
    );
  });

  test('the GPS tile in words, never a place', () {
    expect(
      const GpsState(enabled: false, permitted: true).words,
      'Location off',
    );
    expect(
      const GpsState(enabled: true, permitted: false).words,
      'Not allowed',
    );
    expect(const GpsState(enabled: true, permitted: true).words, 'Searching');
    expect(
      const GpsState(
        enabled: true,
        permitted: true,
        accuracyM: 4.6,
        ageMs: 900,
      ).words,
      'Ready, 5 m',
    );
    expect(
      const GpsState(
        enabled: true,
        permitted: true,
        accuracyM: 80,
        ageMs: 900,
      ).ready,
      isFalse,
    );
    expect(
      const GpsState(
        enabled: true,
        permitted: true,
        accuracyM: 5,
        ageMs: 60000,
      ).ready,
      isFalse,
    );
  });

  test('how far is left of a followed route', () {
    // About 1112 m due north, in two halves.
    const pts = [(0.0, 0.0), (0.005, 0.0), (0.01, 0.0)];
    expect(routeLeftM(pts, 0, 0), closeTo(1112, 2));
    expect(routeLeftM(pts, 0.005, 0.0001), closeTo(556, 2));
    expect(routeLeftM(pts, 0.01, 0), closeTo(0, 0.5));
    expect(routeLeftM(const [(0.0, 0.0)], 0, 0), isNull);
  });

  testWidgets(
    'Settings, Voice cues: choices are kept, and the sample plays the phone voice',
    (t) async {
      t.view.physicalSize = const Size(412, 2600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final phone = FakePhone();
      final deps = AppDeps(backend: FakeBackend(), phone: phone);
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: SettingsPage(deps: deps),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Voice cues'), findsOneWidget);
      expect(find.text('Every kilometre'), findsOneWidget);
      await t.tap(find.text('Voice cues'));
      await t.pumpAndSettle();
      expect(find.text('English (US), high quality'), findsOneWidget);
      // The stand-in test font is wider than the real one: here the row may scroll.
      await t.ensureVisible(find.text('5 min'));
      await t.pumpAndSettle();
      await t.tap(find.text('5 min'));
      await t.pumpAndSettle();
      expect(deps.settings.voice.often, 3);
      expect(find.text('Every 5 minutes'), findsOneWidget);
      await t.tap(find.text('Heart rate'));
      await t.pumpAndSettle();
      expect(deps.settings.voice.has(VoiceSettings.hr), isFalse);
      await t.tap(find.text('Faster'));
      await t.pumpAndSettle();
      await t.tap(find.text('Hear a sample'));
      await t.pumpAndSettle();
      expect(phone.samples.single.$2, 2);
      expect(phone.samples.single.$1, startsWith('25 minutes.'));
      expect(phone.samples.single.$1, isNot(contains('Heart rate')));
      expect(t.takeException(), isNull);
    },
  );
}
