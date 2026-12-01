// A photo's check is never reused for another photo (full review 2026-11-17): a frame redrawn
// with new media checks the new picture, and "Tap to show" stays with the post that was shown.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/content_checks.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/media_widgets.dart';
import 'package:waypoint_app/post_media.dart';
import 'package:waypoint_app/theme.dart';

import 'media_posts_test.dart' show FakeMediaNative;
import 'support/fake_backend.dart';

PostMediaItem item(String id) =>
    PostMediaItem(id: id, key: 'k', kind: MediaKind.photo, width: 4, height: 3);

void main() {
  testWidgets('a frame redrawn with another photo checks that photo', (t) async {
    final dir = Directory.systemTemp.createTempSync('wp-check-');
    // Windows keeps a decoded file open for a while; the tools' tmp folder is swept anyway.
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException catch (_) {}
    });
    final clean = 'a' * 32, explicit = 'b' * 32;
    await t.runAsync(() async {
      await File('${dir.path}/$clean').writeAsBytes([1, 2, 3]);
      await File('${dir.path}/$explicit').writeAsBytes([4, 5, 6, 7]);
    });
    final backend = FakeBackend()..explicitPaths.add('${dir.path}/$explicit');
    final d = AppDeps(backend: backend, mediaNative: FakeMediaNative(dir.path));
    Widget page(String id) => MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: Scaffold(
        body: SizedBox(
          width: 400,
          height: 300,
          child: MediaPicture(deps: d, slot: MediaSlot.item(item(id))),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 5; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await t.pump();
      }
    }

    await t.pumpWidget(page(clean));
    await settle();
    expect(find.byType(BlurredPhoto), findsNothing);
    expect(backend.checkedPaths, ['${dir.path}/$clean']);

    // The same place in the tree, another photo: it is checked itself and blurred.
    await t.pumpWidget(page(explicit));
    await settle();
    expect(backend.checkedPaths, contains('${dir.path}/$explicit'));
    expect(find.byType(BlurredPhoto), findsOneWidget);
  });
}
