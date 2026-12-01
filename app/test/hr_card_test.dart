import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/hr_card.dart';
import 'package:waypoint_app/models.dart';

import 'support/fake_backend.dart';

Widget host(Widget c) => MaterialApp(
  home: Scaffold(body: SingleChildScrollView(child: c)),
);

void main() {
  const pollOff = Duration(hours: 1);

  testWidgets('finds a strap, connects, shows live heart rate, disconnects', (
    t,
  ) async {
    final b = FakeBackend()
      ..hrDevices = const [HrDevice('Polar H10', 'AA:BB:CC:DD:EE:FF', -48)];
    await t.pumpWidget(host(HeartRateCard(backend: b, pollEvery: pollOff)));
    await t.pumpAndSettle();
    expect(find.textContaining('Optional'), findsOneWidget);
    await t.tap(find.text('Find a strap'));
    await t.pumpAndSettle();
    expect(find.text('Polar H10'), findsOneWidget);
    await t.tap(find.text('Connect'));
    await t.pumpAndSettle();
    expect(b.calls, contains('hrConnect:AA:BB:CC:DD:EE:FF:Polar H10'));
    expect(find.textContaining('Polar H10 connected, 71 bpm'), findsOneWidget);
    await t.tap(find.text('Disconnect'));
    await t.pumpAndSettle();
    expect(
      find.textContaining('reconnects when you start recording'),
      findsOneWidget,
    );
  });

  testWidgets('no strap found gives advice', (t) async {
    await t.pumpWidget(
      host(HeartRateCard(backend: FakeBackend(), pollEvery: pollOff)),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('Find a strap'));
    await t.pumpAndSettle();
    expect(find.textContaining('No strap found'), findsOneWidget);
  });

  testWidgets(
    'denied Bluetooth permission is explained and nothing is scanned',
    (t) async {
      final b = FakeBackend()
        ..btPermission = false
        ..btPermissionAfterRequest = false;
      await t.pumpWidget(host(HeartRateCard(backend: b, pollEvery: pollOff)));
      await t.pumpAndSettle();
      await t.tap(find.text('Find a strap'));
      await t.pumpAndSettle();
      expect(find.textContaining('Bluetooth access is off'), findsOneWidget);
      expect(b.calls, isNot(contains('hrScan')));
    },
  );
}
