import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// A real PNG of [width] x [height]: a red left half and a blue right half, so a crop can be
/// told apart.
Future<Uint8List> testPng(WidgetTester t, int width, int height) async {
  final bytes = await t.runAsync(() async {
    final r = ui.PictureRecorder();
    final c = Canvas(r);
    c.drawRect(
      Rect.fromLTWH(0, 0, width / 2, height.toDouble()),
      Paint()..color = const Color(0xFFFF0000),
    );
    c.drawRect(
      Rect.fromLTWH(width / 2, 0, width / 2, height.toDouble()),
      Paint()..color = const Color(0xFF0000FF),
    );
    final image = await r.endRecording().toImage(width, height);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    return data!.buffer.asUint8List();
  });
  return bytes!;
}

/// Lets a picture decode (real work, outside the test clock), then draws.
Future<void> letDecode(WidgetTester t) async {
  for (var i = 0; i < 20; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await t.pump();
  }
}
