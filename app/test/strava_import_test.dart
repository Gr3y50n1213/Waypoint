import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/strava_import_page.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

Future<AppDeps> show(WidgetTester t, FakeBackend b) async {
  t.view.physicalSize = const Size(412, 1400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final d = AppDeps(backend: b);
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: StravaImportPage(deps: d),
    ),
  );
  await t.pumpAndSettle();
  return d;
}

void main() {
  testWidgets('says how to get the archive before anything else', (t) async {
    await show(t, FakeBackend());
    expect(find.textContaining('Request your archive'), findsOneWidget);
    expect(find.text('Download the ZIP'), findsOneWidget);
    expect(find.textContaining('not added twice'), findsOneWidget);
    expect(find.text('Choose the archive'), findsOneWidget);
  });

  testWidgets(
    'choosing an archive, then bringing it in, in steps, to a plain summary',
    (t) async {
      final b = FakeBackend()
        ..archive = (path: '/proc/self/fd/9', name: 'export_123.zip')
        ..archiveTotal = 60
        ..archiveFails = 1;
      final d = await show(t, b);
      final before = d.logRevision.value;
      await t.tap(find.text('Choose the archive'));
      await t.pumpAndSettle();
      expect(find.text('export_123.zip'), findsOneWidget);
      expect(find.text('60 activities found'), findsOneWidget);
      await t.tap(find.text('Bring in 60 activities'));
      await t.pumpAndSettle();
      expect(b.calls.where((c) => c.startsWith('archiveImport:')), [
        'archiveImport:0',
        'archiveImport:25',
        'archiveImport:50',
      ]);
      expect(find.text('60 of 60'), findsOneWidget);
      expect(find.textContaining('Added 59 to your Log.'), findsOneWidget);
      expect(find.textContaining('1 could not be read.'), findsOneWidget);
      expect(find.textContaining('Lost run'), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);
      expect(d.logRevision.value, greaterThan(before));
    },
  );

  testWidgets('cancelling the choice changes nothing', (t) async {
    final b = FakeBackend();
    await show(t, b);
    await t.tap(find.text('Choose the archive'));
    await t.pumpAndSettle();
    expect(b.calls, contains('archivePick'));
    expect(find.text('Choose the archive'), findsOneWidget);
  });
}
