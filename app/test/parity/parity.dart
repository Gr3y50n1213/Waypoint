import 'dart:io';
import 'dart:typed_data' show ByteData;
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Parity pictures: the built screens drawn at the size of the approved prototype's phone
/// screen (276 by 588 prototype pixels, which is a 360 by 766.6 dp phone), so they can be set
/// beside the prototype's own pictures. Set `WP_PARITY_OUT` to a folder to write them; without
/// it the parity tests do nothing, so the normal suite is unaffected.
final String? parityOut = Platform.environment['WP_PARITY_OUT'];

/// 360 dp wide, drawn 3.0667 times (1104 pixels), the same pixel size as the reference pictures.
const parityRatio = 1104 / 360;
const paritySize = Size(360, 2352 / parityRatio);

/// A fake status-bar height, matching the prototype's drawn bar.
const parityStatusBar = 34.0;

void parityView(WidgetTester t) {
  WidgetsApp.debugAllowBannerOverride = false;
  t.view.devicePixelRatio = parityRatio;
  t.view.physicalSize = Size(
    paritySize.width * parityRatio,
    paritySize.height * parityRatio,
  );
  t.view.padding = const FakeViewPadding(top: parityStatusBar * parityRatio);
  t.view.viewPadding = t.view.padding;
  addTearDown(() {
    t.view.reset();
  });
}

/// Draws the screen under [key] to `<out>/<name>.png`.
Future<void> parityShot(WidgetTester t, GlobalKey key, String name) async {
  final out = parityOut!;
  await t.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: parityRatio);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(out).create(recursive: true);
    await File('$out/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
  });
}

/// The app's own typeface and icon fonts; the test engine otherwise draws every letter as a box.
Future<void> loadParityFonts() async {
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final f in files) {
      loader.addFont(
        File('assets/fonts/$f')
            .readAsBytes()
            .then((b) => ByteData.view(b.buffer)),
      );
    }
    await loader.load();
  }

  await load('GoogleSansFlex', [
    for (final w in [400, 500, 600, 700, 800]) 'GoogleSansFlex-$w.ttf',
  ]);
  await load('Phosphor', ['Phosphor.ttf']);
  await load('PhosphorFill', ['Phosphor-Fill.ttf']);
  await load('PhosphorBold', ['Phosphor-Bold.ttf']);
  await load('WaypointSport', ['WaypointSport.ttf']);
  await load('WaypointSportBold', ['WaypointSport-Bold.ttf']);
}
