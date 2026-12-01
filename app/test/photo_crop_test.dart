import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/backend.dart' show PhotoCrop;
import 'package:waypoint_app/profile_service.dart' show PhotoKind;
import 'package:waypoint_app/photo_crop_page.dart';
import 'package:waypoint_app/theme.dart';

import 'support/test_png.dart';

/// The crop screen over a page with one button; returns what it popped with.
Future<List<PhotoCrop?>> open(
  WidgetTester t,
  Uint8List png,
  PhotoKind kind, {
  double text = 1,
}) async {
  t.view.physicalSize = const Size(412, 915);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final got = <PhotoCrop?>[];
  await t.pumpWidget(
    MediaQuery(
      data: MediaQueryData(
        size: const Size(412, 915),
        textScaler: TextScaler.linear(text),
      ),
      child: MaterialApp(
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: Builder(
          builder: (c) => Scaffold(
            body: Center(
              child: GestureDetector(
                onTap: () async =>
                    got.add(await PhotoCropPage.show(c, png, kind)),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('open'));
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
  await letDecode(t);
  await t.pumpAndSettle();
  return got;
}

void main() {
  testWidgets(
    'a wide picture in the circle: the middle, then a quarter turn, then closer',
    (t) async {
      final png = await testPng(t, 400, 200);
      final got = await open(t, png, PhotoKind.avatar);
      expect(find.text('Profile picture'), findsOneWidget);
      expect(find.textContaining('Pinch or use the slider'), findsOneWidget);
      final state = t.state(find.byType(PhotoCropPage)) as dynamic;
      PhotoCrop c = state.crop as PhotoCrop;
      expect(c.w, closeTo(0.5, 0.001));
      expect(c.h, closeTo(1, 0.001));
      expect(c.x, closeTo(0.25, 0.001));
      expect(c.y, closeTo(0, 0.001));
      // A quarter turn: now tall, so the whole width and the middle half of the height.
      await t.tap(find.byTooltip('Turn a quarter'));
      await t.pump();
      c = state.crop as PhotoCrop;
      expect(c.turns, 1);
      expect(c.w, closeTo(1, 0.001));
      expect(c.h, closeTo(0.5, 0.001));
      expect(c.y, closeTo(0.25, 0.001));
      // Dragging cannot uncover the frame: at zoom 1 across, nothing moves sideways.
      await t.drag(find.byType(PhotoCropPage), const Offset(300, 0));
      await t.pump();
      expect((state.crop as PhotoCrop).x, closeTo(0, 0.001));
      // Down as far as it goes: the top of the picture.
      await t.drag(find.byType(PhotoCropPage), const Offset(0, 2000));
      await t.pumpAndSettle();
      expect((state.crop as PhotoCrop).y, closeTo(0, 0.001));
      await t.tap(find.text('Use photo'));
      await t.pumpAndSettle();
      expect(got.single!.turns, 1);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'the cover band is three to one, with where the profile picture covers it',
    (t) async {
      final png = await testPng(t, 400, 200);
      final got = await open(t, png, PhotoKind.cover);
      expect(find.text('Cover photo'), findsOneWidget);
      expect(
        find.textContaining('where your profile picture covers it'),
        findsOneWidget,
      );
      final c =
          (t.state(find.byType(PhotoCropPage)) as dynamic).crop as PhotoCrop;
      // The whole width; a third of it tall is two thirds of this picture's height, in the middle.
      expect(c.w, closeTo(1, 0.001));
      expect(c.h, closeTo(2 / 3, 0.001));
      expect(c.y, closeTo(1 / 6, 0.001));
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(got, [null]);
    },
  );

  testWidgets('a file that is not a picture says so, and cannot be used', (
    t,
  ) async {
    await open(t, Uint8List.fromList([1, 2, 3]), PhotoKind.avatar);
    expect(find.textContaining('could not show that picture'), findsOneWidget);
  });

  testWidgets('at double text size nothing spills over', (t) async {
    final png = await testPng(t, 300, 500);
    await open(t, png, PhotoKind.cover, text: 2);
    expect(t.takeException(), isNull);
  });
}
