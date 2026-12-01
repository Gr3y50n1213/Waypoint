import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'backend.dart';
import 'design/wp_share_sheet.dart';
import 'share_files.dart';

/// One-line ways to open the share sheet (design/wp_share_sheet.dart) for what the app makes.
/// Each one makes the file only when a row is tapped.

/// An activity as a GPX, TCX or FIT file ([format] is `gpx`, `tcx` or `fit`).
Future<void> showShareActivityFile(
  BuildContext context,
  Backend backend,
  String id,
  String format,
) => showWpShareSheet(
  context,
  kind: ShareKind.forFormat(format),
  prepare: () => backend.prepareActivityFile(id, format),
  deliver: backend.deliver,
);

/// A saved route as a GPX file.
Future<void> showShareRouteFile(
  BuildContext context,
  Backend backend,
  String id,
) => showWpShareSheet(
  context,
  kind: ShareKind.gpx,
  title: 'Share route file',
  prepare: () => backend.prepareRouteFile(id),
  deliver: backend.deliver,
);

/// A picture made by the app (a share card, the streak picture). [name] becomes the file name.
Future<void> showSharePicture(
  BuildContext context,
  Backend backend,
  Uint8List png,
  String name,
) => showWpShareSheet(
  context,
  kind: ShareKind.picture,
  prepare: () => backend.preparePicture(png, name),
  deliver: backend.deliver,
);
