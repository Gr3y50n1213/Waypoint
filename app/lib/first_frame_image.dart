import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// A picture file shown as its first frame only, decoded no larger than [maxWidth] by
/// [maxHeight] (its shape kept, never enlarged). So an animated file shows only the frame the
/// photo check looked at (safety review 2026-11-17, M5), and a hand-made huge picture cannot use
/// up the phone's memory (L8).
@immutable
class FirstFrameImage extends ImageProvider<FirstFrameImage> {
  const FirstFrameImage(this.file, {this.maxWidth, this.maxHeight});
  final File file;

  /// The largest decoded width and height, in pixels; null: no limit on that side.
  final int? maxWidth;
  final int? maxHeight;

  @override
  Future<FirstFrameImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<FirstFrameImage>(this);

  @override
  ImageStreamCompleter loadImage(
    FirstFrameImage key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(
    _load(key, decode),
    informationCollector: () => [
      DiagnosticsProperty<ImageProvider>('Image provider', this),
    ],
  );

  Future<ImageInfo> _load(
    FirstFrameImage key,
    ImageDecoderCallback decode,
  ) async {
    final bytes = await key.file.readAsBytes();
    if (bytes.isEmpty) {
      PaintingBinding.instance.imageCache.evict(key);
      throw StateError('${key.file.path} is empty');
    }
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final codec = await decode(buffer, getTargetSize: key.fit);
    try {
      final frame = await codec.getNextFrame();
      return ImageInfo(image: frame.image);
    } finally {
      codec.dispose();
    }
  }

  /// The size to decode a [width] by [height] picture at: within the limits, its shape kept.
  ui.TargetImageSize fit(int width, int height) {
    var s = 1.0;
    final w = maxWidth, h = maxHeight;
    if (w != null && width > w) s = math.min(s, w / width);
    if (h != null && height > h) s = math.min(s, h / height);
    if (s >= 1) return const ui.TargetImageSize();
    return ui.TargetImageSize(
      width: math.max(1, (width * s).round()),
      height: math.max(1, (height * s).round()),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is FirstFrameImage &&
      other.file.path == file.path &&
      other.maxWidth == maxWidth &&
      other.maxHeight == maxHeight;

  @override
  int get hashCode => Object.hash(file.path, maxWidth, maxHeight);

  @override
  String toString() =>
      'FirstFrameImage("${file.path}", maxWidth: $maxWidth, maxHeight: $maxHeight)';
}
