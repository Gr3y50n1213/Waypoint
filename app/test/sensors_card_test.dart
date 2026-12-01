import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/sensors_card.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

Future<void> show(WidgetTester t, FakeBackend b) async {
  t.view.physicalSize = const Size(412, 1400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: Scaffold(
        body: SingleChildScrollView(
          child: SensorsCard(backend: b, pollEvery: Duration.zero),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  testWidgets('nothing paired: says which sensors work, whatever the brand', (
    t,
  ) async {
    await show(t, FakeBackend());
    expect(find.textContaining('Any brand'), findsOneWidget);
    expect(find.text('Find a sensor'), findsOneWidget);
  });

  testWidgets('finding sensors of every kind and pairing one', (t) async {
    final b = FakeBackend()
      ..btPermission = true
      ..sensorsNearby = const [
        FoundSensor('Stryd', 'AA:01', -60, ['footpod', 'power']),
        FoundSensor('Treadmill T5', 'AA:02', -70, ['machine']),
      ];
    await show(t, b);
    await t.tap(find.text('Find a sensor'));
    await t.pumpAndSettle();
    expect(find.text('Running speed and cadence · Power'), findsOneWidget);
    expect(find.text('Fitness machine'), findsOneWidget);
    await t.tap(find.text('Pair').last);
    await t.pumpAndSettle();
    expect(b.calls, contains('sensorsConnect:Treadmill T5'));
    expect(find.textContaining('Connecting'), findsOneWidget);
  });

  testWidgets(
    'a paired sensor found again is connected, not hidden behind "Nothing found"',
    (t) async {
      // The S20 FE: the Charge 6 was paired, sharing came back on, and looking found it, then hid
      // it and said nothing was found.
      final b = FakeBackend()
        ..btPermission = true
        ..sensorsNearby = const [
          FoundSensor('Charge 6', 'AA:03', -55, ['hr']),
        ];
      b.sensorsPaired.add(
        const PairedSensor('Charge 6', 'AA:03', ['hr'], 'disconnected', {}),
      );
      await show(t, b);
      await t.tap(find.text('Find a sensor'));
      await t.pumpAndSettle();
      expect(b.calls, contains('sensorsConnect:Charge 6'));
      expect(find.text('Pair'), findsNothing);
      expect(find.textContaining('Nothing found'), findsNothing);
      expect(find.textContaining('Found Charge 6 again'), findsOneWidget);
      expect(find.textContaining('Connecting'), findsOneWidget);
      // Already connected and sending: left alone.
      b.calls.clear();
      b.sensorsPaired[0] = const PairedSensor(
        'Charge 6',
        'AA:03',
        ['hr'],
        'connected',
        {'heart_bpm': 120},
      );
      await t.tap(find.text('Find a sensor'));
      await t.pumpAndSettle();
      expect(b.calls, isNot(contains('sensorsConnect:Charge 6')));
    },
  );

  testWidgets(
    'each state says what is happening, and a tap connects a paired sensor now',
    (t) async {
      final b = FakeBackend()..btPermission = true;
      b.sensorsPaired.addAll(const [
        PairedSensor('Charge 6', 'AA:06', ['hr'], 'waiting', {}),
        PairedSensor('Stryd', 'AA:07', ['footpod'], 'away', {}),
        PairedSensor('Lamp', 'AA:08', [], 'unsupported', {}),
        PairedSensor('HRM-Dual', 'AA:09', ['hr'], 'disconnected', {}),
      ]);
      await show(t, b);
      expect(
        find.textContaining('Turn on heart-rate sharing on the watch or band'),
        findsOneWidget,
      );
      expect(find.textContaining('Out of reach'), findsOneWidget);
      expect(
        find.textContaining('Sends nothing Waypoint can read'),
        findsOneWidget,
      );
      expect(find.textContaining('Tap to connect now'), findsOneWidget);
      await t.tap(find.text('HRM-Dual'));
      await t.pumpAndSettle();
      expect(b.calls, contains('sensorsConnect:HRM-Dual'));
      // A band with sharing off: a tap looks at it again.
      await t.tap(find.text('Charge 6'));
      await t.pumpAndSettle();
      expect(b.calls, contains('sensorsConnect:Charge 6'));
      // Nothing to do for one that sends nothing Waypoint reads.
      b.calls.clear();
      await t.tap(find.text('Lamp'));
      await t.pumpAndSettle();
      expect(b.calls, isEmpty);
    },
  );

  testWidgets(
    'a connected sensor says what it measures now, and can be forgotten',
    (t) async {
      final b = FakeBackend();
      b.sensorsPaired.add(
        const PairedSensor(
          'Charge 6',
          'AA:04',
          ['hr'],
          'connected',
          {'heart_bpm': 148},
        ),
      );
      b.sensorsPaired.add(
        const PairedSensor(
          'KICKR',
          'AA:05',
          ['bike', 'power'],
          'disconnected',
          {},
        ),
      );
      await show(t, b);
      expect(find.textContaining('Connected: 148 bpm'), findsOneWidget);
      expect(find.textContaining('Connects when you record'), findsOneWidget);
      expect(find.textContaining('Tap to connect now'), findsOneWidget);
      await t.tap(find.byTooltip('Forget KICKR'));
      await t.pumpAndSettle();
      await t.tap(find.text('Forget'));
      await t.pumpAndSettle();
      expect(b.calls, contains('sensorsForget:AA:05'));
      expect(find.text('KICKR'), findsNothing);
    },
  );
}
