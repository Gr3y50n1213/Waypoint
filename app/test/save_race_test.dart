import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/main.dart';

import 'support/fake_backend.dart';

void setSize(WidgetTester t, Size s) {
  t.view.physicalSize = s;
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
}

void main() {
  testWidgets('opening the Log tab always reloads the list', (t) async {
    setSize(t, const Size(412, 915));
    final b = FakeBackend();
    await t.pumpWidget(WaypointApp(deps: AppDeps(backend: b)));
    await t.pumpAndSettle();
    expect(find.text('Morning run'), findsNothing);

    // An activity appears behind the UI's back (for example saved by the service).
    b.items['x'] = sampleSummary();
    await t.tap(find.text('Log'));
    await t.pumpAndSettle();
    await t.tap(find.bySemanticsLabel('List'));
    await t.pumpAndSettle();
    expect(find.text('Morning run'), findsOneWidget);
  });
}
