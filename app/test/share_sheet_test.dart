import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/share_actions.dart';
import 'package:waypoint_app/share_files.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

/// The share sheet: which rows each kind gets, what each row asks of the Backend, the notices
/// after Copy and Save, a calm error, large text, dark mode and screen-reader labels.
class _Broken extends FakeBackend {
  @override
  Future<ShareOutcome> deliver(ShareFile file, ShareAction action) =>
      throw StateError('boom');
}

void main() {
  Future<FakeBackend> open(
    WidgetTester t,
    Future<void> Function(BuildContext c, FakeBackend b) show, {
    double scale = 1.0,
    bool dark = false,
  }) async {
    t.view.physicalSize = const Size(360, 800);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final b = FakeBackend();
    await t.pumpWidget(
      MaterialApp(
        theme: dark
            ? buildTheme(WaypointColors.dark, Brightness.dark)
            : buildTheme(WaypointColors.light, Brightness.light),
        builder: (c, child) => MediaQuery(
          data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
        home: Builder(
          builder: (c) => Scaffold(
            body: Center(
              child: GestureDetector(
                onTap: () => show(c, b),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    return b;
  }

  Future<FakeBackend> openFile(
    WidgetTester t,
    String format, {
    double scale = 1.0,
    bool dark = false,
  }) => open(
    t,
    (c, b) => showShareActivityFile(c, b, 'a1', format),
    scale: scale,
    dark: dark,
  );

  Future<FakeBackend> openPicture(WidgetTester t, {double scale = 1.0}) => open(
    t,
    (c, b) => showSharePicture(c, b, Uint8List.fromList([1, 2, 3]), 'Streak'),
    scale: scale,
  );

  const warning = 'Other apps on this phone can read what you copy.';

  group('rows by kind', () {
    for (final f in ['gpx', 'tcx', 'fit']) {
      testWidgets('a $f file: share, save, open and copy, no Photos', (
        t,
      ) async {
        await openFile(t, f);
        expect(find.text('Share ${f.toUpperCase()} file'), findsOneWidget);
        expect(find.text('Share to an app'), findsOneWidget);
        expect(find.text('Save to Files'), findsOneWidget);
        expect(find.text('Open in'), findsOneWidget);
        expect(find.text('Copy'), findsOneWidget);
        expect(find.text('Save to Photos'), findsNothing);
        expect(find.text(warning), findsOneWidget);
      });
    }

    testWidgets('a GPX copies as text, a FIT says it copies the file', (
      t,
    ) async {
      await openFile(t, 'gpx');
      expect(find.text('Copies the track as text'), findsOneWidget);
    });

    testWidgets('a FIT says it is copied as a file, not text', (t) async {
      await openFile(t, 'fit');
      expect(find.text('Copies the file, not text'), findsOneWidget);
      expect(find.text('Copies the track as text'), findsNothing);
    });

    testWidgets('a picture also gets Save to Photos and copies the picture', (
      t,
    ) async {
      await openPicture(t);
      expect(find.text('Share picture'), findsOneWidget);
      expect(find.text('Save to Photos'), findsOneWidget);
      expect(find.text('Copies the picture'), findsOneWidget);
      expect(find.text('Share to an app'), findsOneWidget);
      expect(find.text('Save to Files'), findsOneWidget);
      expect(find.text('Open in'), findsOneWidget);
    });

    testWidgets('a route file has its own title', (t) async {
      await open(t, (c, b) => showShareRouteFile(c, b, 'r1'));
      expect(find.text('Share route file'), findsOneWidget);
    });
  });

  group('rows call the Backend', () {
    testWidgets('nothing is made until a row is tapped', (t) async {
      final b = await openFile(t, 'gpx');
      expect(b.calls.where((c) => c.startsWith('prepare')), isEmpty);
      expect(b.prepareCount, 0);
    });

    testWidgets('Share makes the file and hands it to the chooser', (t) async {
      final b = await openFile(t, 'tcx');
      await t.tap(find.text('Share to an app'));
      await t.pumpAndSettle();
      expect(b.calls, contains('prepareActivityFile:a1:tcx'));
      expect(b.calls, contains('deliver:Morning run.tcx:share'));
      expect(
        find.text('Share to an app'),
        findsNothing,
        reason: 'sheet closed',
      );
    });

    testWidgets('Save to Files says Saved', (t) async {
      final b = await openFile(t, 'fit');
      await t.tap(find.text('Save to Files'));
      await t.pumpAndSettle();
      expect(b.calls, contains('deliver:Morning run.fit:save'));
      expect(find.text('Saved'), findsOneWidget);
      expect(find.text('Save to Files'), findsNothing);
    });

    testWidgets('closing the save picker keeps the sheet and says nothing', (
      t,
    ) async {
      final b = await openFile(t, 'fit');
      b.deliverOutcome = ShareOutcome.cancelled;
      await t.tap(find.text('Save to Files'));
      await t.pumpAndSettle();
      expect(find.text('Saved'), findsNothing);
      expect(find.text('Save to Files'), findsOneWidget);
    });

    testWidgets('Copy says Copied', (t) async {
      final b = await openFile(t, 'gpx');
      await t.tap(find.text('Copy'));
      await t.pumpAndSettle();
      expect(b.calls, contains('deliver:Morning run.gpx:copy'));
      expect(find.text('Copied'), findsOneWidget);
    });

    testWidgets('a copied FIT says it was copied as a file', (t) async {
      final b = await openFile(t, 'fit');
      await t.tap(find.text('Copy'));
      await t.pumpAndSettle();
      expect(b.calls, contains('deliver:Morning run.fit:copy'));
      expect(find.text('Copied as a file'), findsOneWidget);
    });

    testWidgets('Open in hands the file to the chooser', (t) async {
      final b = await openFile(t, 'gpx');
      await t.tap(find.text('Open in'));
      await t.pumpAndSettle();
      expect(b.calls, contains('deliver:Morning run.gpx:open'));
    });

    testWidgets('Save to Photos for a picture', (t) async {
      final b = await openPicture(t);
      await t.tap(find.text('Save to Photos'));
      await t.pumpAndSettle();
      expect(b.calls, contains('preparePicture:Streak:3'));
      expect(b.calls, contains('deliver:Streak.png:photos'));
      expect(find.text('Saved to Photos'), findsOneWidget);
    });

    testWidgets('the file is made once for several tries', (t) async {
      final b = await openFile(t, 'gpx');
      b.deliverOutcome = ShareOutcome.cancelled;
      await t.tap(find.text('Save to Files'));
      await t.pumpAndSettle();
      await t.tap(find.text('Copy'));
      await t.pumpAndSettle();
      expect(b.prepareCount, 1);
    });

    testWidgets('rows are inert while one is working', (t) async {
      final b = await openFile(t, 'gpx');
      b.deliverGate = Completer<void>();
      await t.tap(find.text('Save to Files'));
      await t.pump();
      await t.tap(find.text('Copy'));
      await t.pump();
      expect(b.calls.where((c) => c.endsWith(':copy')), isEmpty);
      b.deliverGate!.complete();
      await t.pumpAndSettle();
    });
  });

  group('failure', () {
    testWidgets('shows the calm message and keeps the sheet', (t) async {
      final b = await openFile(t, 'gpx');
      b.deliverError = BackendError('No app on this phone can open this file.');
      await t.tap(find.text('Open in'));
      await t.pumpAndSettle();
      expect(
        find.text('No app on this phone can open this file.'),
        findsOneWidget,
      );
      expect(find.text('Open in'), findsOneWidget);
    });

    testWidgets('an unexpected error gives a plain line, no trace', (t) async {
      await open(
        t,
        (c, b) => showSharePicture(c, _Broken(), Uint8List(1), 'x'),
      );
      await t.tap(find.text('Copy'));
      await t.pumpAndSettle();
      expect(find.text('That did not work. Try again.'), findsOneWidget);
      expect(find.textContaining('Exception'), findsNothing);
    });
  });

  group('look and access', () {
    testWidgets('large text (2x) does not overflow', (t) async {
      await openPicture(t, scale: 2.0);
      expect(t.takeException(), isNull);
      expect(find.text('Save to Photos'), findsOneWidget);
    });

    testWidgets('dark mode shows the same rows', (t) async {
      await openFile(t, 'gpx', dark: true);
      expect(find.text('Share to an app'), findsOneWidget);
      expect(find.text(warning), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('every row is a labelled button for a screen reader', (
      t,
    ) async {
      final h = t.ensureSemantics();
      await openPicture(t);
      for (final label in [
        'Share to an app. Choose an app to send it to',
        'Save to Files. Choose a folder, an SD card or a cloud drive',
        'Save to Photos. Adds it to a Waypoint album',
        'Open in. Open it in one app you choose',
        'Copy. Copies the picture. $warning',
      ]) {
        final node = t.getSemantics(find.bySemanticsLabel(label));
        expect(
          node.flagsCollection.isButton,
          isTrue,
          reason: '$label is a button',
        );
        expect(node.flagsCollection.isEnabled, Tristate.isTrue);
      }
      h.dispose();
    });

    testWidgets('the title is a heading', (t) async {
      final h = t.ensureSemantics();
      await openPicture(t);
      final node = t.getSemantics(find.text('Share picture'));
      expect(node.flagsCollection.isHeader, isTrue);
      h.dispose();
    });
  });
}
