import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'backend.dart' show PhotoCrop;
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'profile_service.dart' show PhotoKind;
import 'theme.dart';

/// Place a profile picture or cover photo before it is used (polish pass 1.10): pinch or slide to
/// zoom, drag to move, turn a quarter at a time. Guides show exactly what is kept: a circle for
/// the profile picture; for the cover, the 3 to 1 band with where the profile picture covers it.
/// Pops with the [PhotoCrop] to keep, or null on Cancel. Everything happens on the phone; the
/// phone then cuts and re-encodes the picture (ProfilePhotos.crop).
class PhotoCropPage extends StatefulWidget {
  const PhotoCropPage({
    super.key,
    required this.bytes,
    required this.kind,
    this.name = '',
  });
  final Uint8List bytes;
  final PhotoKind kind;

  /// Shown on the preview of how it will look.
  final String name;

  /// Opens the crop screen over [context]'s navigator.
  static Future<PhotoCrop?> show(
    BuildContext context,
    Uint8List bytes,
    PhotoKind kind, {
    String name = '',
  }) => Navigator.of(context).push<PhotoCrop>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => PhotoCropPage(bytes: bytes, kind: kind, name: name),
    ),
  );

  /// Zoom from just covering the frame up to this many times closer.
  static const maxZoom = 5.0;

  @override
  State<PhotoCropPage> createState() => _PhotoCropPageState();
}

class _PhotoCropPageState extends State<PhotoCropPage> {
  ui.Image? _image;
  Object? _error;
  double _zoom = 1;
  int _turns = 0;

  /// Where the picture's middle sits, from the frame's middle, in screen points.
  Offset _offset = Offset.zero;
  bool _moving = false;
  double _startZoom = 1;
  Size _frame = Size.zero;

  bool get _avatar => widget.kind == PhotoKind.avatar;

  @override
  void initState() {
    super.initState();
    ui
        .instantiateImageCodec(widget.bytes)
        .then((codec) => codec.getNextFrame())
        .then(
          (f) {
            if (mounted) {
              setState(() => _image = f.image);
            } else {
              f.image.dispose();
            }
          },
          onError: (Object e) {
            if (mounted) setState(() => _error = e);
          },
        );
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  /// The picture's size once turned.
  Size get _turned {
    final i = _image!;
    return _turns.isOdd
        ? Size(i.height.toDouble(), i.width.toDouble())
        : Size(i.width.toDouble(), i.height.toDouble());
  }

  /// The picture's size on screen: just covering the frame at zoom 1.
  Size get _shown {
    final t = _turned;
    final cover = math.max(_frame.width / t.width, _frame.height / t.height);
    return t * cover * _zoom;
  }

  /// Keeps the frame covered: the picture can move only as far as its edges allow.
  Offset _clamp(Offset o) {
    final s = _shown;
    final mx = math.max(0.0, (s.width - _frame.width) / 2);
    final my = math.max(0.0, (s.height - _frame.height) / 2);
    return Offset(o.dx.clamp(-mx, mx), o.dy.clamp(-my, my));
  }

  void _setZoom(double z) => setState(() {
    _zoom = z.clamp(1.0, PhotoCropPage.maxZoom);
    _offset = _clamp(_offset);
  });

  void _turn() => setState(() {
    _turns = (_turns + 1) % 4;
    _zoom = 1;
    _offset = Offset.zero;
  });

  /// What is kept, in fractions of the turned picture.
  PhotoCrop get crop {
    final s = _shown;
    final left = (s.width - _frame.width) / 2 - _offset.dx;
    final top = (s.height - _frame.height) / 2 - _offset.dy;
    return PhotoCrop(
      (left / s.width).clamp(0.0, 1.0),
      (top / s.height).clamp(0.0, 1.0),
      (_frame.width / s.width).clamp(0.0, 1.0),
      (_frame.height / s.height).clamp(0.0, 1.0),
      turns: _turns,
    );
  }

  @override
  Widget build(BuildContext context) {
    // A dark room for the picture, in both themes, with light text on it.
    const room = Color(0xFF0B0D0C);
    const onRoom = Color(0xFFF2F4F3);
    const muted = Color(0xFFB4BBB8);
    final image = _image;
    return Theme(
      data: Theme.of(context).copyWith(
        brightness: Brightness.dark,
        colorScheme: Theme.of(context).colorScheme.copyWith(
          brightness: Brightness.dark,
          surface: room,
          onSurface: onRoom,
        ),
      ),
      child: Scaffold(
        backgroundColor: room,
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(Sp.s, Sp.s, Sp.m, Sp.s),
                // At large text the two buttons wrap onto two lines rather than spill over.
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: Sp.s,
                  runSpacing: Sp.xs,
                  children: [
                    WpButton.text(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text(
                        'Cancel',
                        style: TextStyle(color: onRoom),
                      ),
                    ),
                    WpButton.primary(
                      onPressed: image == null
                          ? null
                          : () => Navigator.of(context).pop(crop),
                      child: const Text('Use photo'),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Sp.l),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _avatar ? 'Profile picture' : 'Cover photo',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: onRoom,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(Sp.l),
                          child: Text(
                            'Waypoint could not show that picture. Try another.',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: onRoom, fontSize: 16),
                          ),
                        ),
                      )
                    : image == null
                    ? const Center(child: CircularProgressIndicator())
                    : LayoutBuilder(
                        builder: (context, box) => _stage(box, image),
                      ),
              ),
              if (image != null) ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, 0),
                  child: Row(
                    children: [
                      const Icon(WpIcons.remove, color: muted, size: 20),
                      Expanded(
                        child: WpSlider(
                          value: _zoom,
                          min: 1,
                          max: PhotoCropPage.maxZoom,
                          semanticFormatterCallback: (v) =>
                              'Zoom ${v.toStringAsFixed(1)} times',
                          onChanged: _setZoom,
                        ),
                      ),
                      const Icon(WpIcons.add, color: muted, size: 20),
                      const SizedBox(width: Sp.s),
                      WpIconButton(
                        icon: const Icon(WpIcons.rotate, color: onRoom),
                        tooltip: 'Turn a quarter',
                        onPressed: _turn,
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.s),
                  child: Text(
                    'Pinch or use the slider to zoom. Drag to move.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 13, color: muted),
                  ),
                ),
                if (!_frame.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.m),
                    child: ExcludeSemantics(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox(
                            width: _avatar ? 56 : 168,
                            height: 56,
                            child: CustomPaint(
                              painter: _PreviewPainter(
                                image: image,
                                crop: crop,
                                circle: _avatar,
                              ),
                            ),
                          ),
                          const SizedBox(width: Sp.m),
                          Flexible(
                            child: Text(
                              _avatar
                                  ? 'How it will look on your profile, posts and comments'
                                  : 'How it will look across the top of your profile',
                              style: const TextStyle(
                                fontSize: 13,
                                color: muted,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// The picture, the dimmed area outside what is kept, the guide, and (while moving) thirds.
  Widget _stage(BoxConstraints box, ui.Image image) {
    final w = box.maxWidth - 2 * Sp.l;
    final frame = _avatar
        ? Size.square(math.min(w, box.maxHeight - 2 * Sp.l))
        : Size(w, w / 3);
    if (frame != _frame) {
      // The frame follows the space (a turned phone, a tablet); keep the picture covering it.
      _frame = frame;
      _offset = _clamp(_offset);
    }
    final shown = _shown;
    final centre = Offset(box.maxWidth / 2, box.maxHeight / 2) + _offset;
    return Semantics(
      label: _avatar
          ? 'Profile picture. Pinch to zoom, drag to move. The circle is what is kept.'
          : 'Cover photo. Pinch to zoom, drag to move. The band is what is kept.',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onScaleStart: (_) {
          _startZoom = _zoom;
          setState(() => _moving = true);
        },
        onScaleUpdate: (d) => setState(() {
          _zoom = (_startZoom * d.scale).clamp(1.0, PhotoCropPage.maxZoom);
          _offset = _clamp(_offset + d.focalPointDelta);
        }),
        onScaleEnd: (_) => setState(() => _moving = false),
        onDoubleTap: () => _setZoom(_zoom > 1.5 ? 1 : 2.5),
        child: Stack(
          children: [
            Positioned(
              left: centre.dx - shown.width / 2,
              top: centre.dy - shown.height / 2,
              width: shown.width,
              height: shown.height,
              child: RotatedBox(
                quarterTurns: _turns,
                child: RawImage(image: image, fit: BoxFit.fill),
              ),
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: CustomPaint(
                  painter: _GuidePainter(
                    frame: frame,
                    circle: _avatar,
                    grid: _moving,
                  ),
                ),
              ),
            ),
            if (!_avatar)
              Positioned(
                left: (box.maxWidth - frame.width) / 2,
                top: (box.maxHeight + frame.height) / 2 + Sp.s,
                right: Sp.l,
                child: const Text(
                  'The circle at the lower left is where your profile picture covers it.',
                  style: TextStyle(fontSize: 13, color: Color(0xFFB4BBB8)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Dims everything but the frame, draws its edge, the thirds while moving, and for a cover the
/// circle where the profile picture sits over it (lower left, half over the edge).
class _GuidePainter extends CustomPainter {
  _GuidePainter({
    required this.frame,
    required this.circle,
    required this.grid,
  });
  final Size frame;
  final bool circle;
  final bool grid;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: frame.width,
      height: frame.height,
    );
    final hole = circle
        ? (Path()..addOval(r))
        : (Path()
            ..addRRect(RRect.fromRectAndRadius(r, const Radius.circular(12))));
    final dim = Path.combine(
      PathOperation.difference,
      Path()..addRect(Offset.zero & size),
      hole,
    );
    canvas.drawPath(dim, Paint()..color = const Color(0xB3000000));
    canvas.drawPath(
      hole,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = const Color(0xFFFFFFFF),
    );
    if (grid) {
      canvas.save();
      canvas.clipPath(hole);
      final line = Paint()
        ..color = const Color(0x80FFFFFF)
        ..strokeWidth = 1;
      for (var i = 1; i < 3; i++) {
        final x = r.left + r.width * i / 3;
        final y = r.top + r.height * i / 3;
        canvas.drawLine(Offset(x, r.top), Offset(x, r.bottom), line);
        canvas.drawLine(Offset(r.left, y), Offset(r.right, y), line);
      }
      canvas.restore();
    }
    if (!circle) {
      // The profile picture as on a profile (WpProfileHeader): near the left, half over the
      // cover's lower edge.
      final d = r.height * 0.62;
      final c = Offset(r.left + r.width * 0.06 + d / 2, r.bottom);
      canvas.drawCircle(
        c,
        d / 2,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = const Color(0xCCFFFFFF),
      );
    }
  }

  @override
  bool shouldRepaint(_GuidePainter old) =>
      old.frame != frame || old.circle != circle || old.grid != grid;
}

/// The kept part, as it will show: [crop] of [image], turned, in a circle or a rounded band.
class _PreviewPainter extends CustomPainter {
  _PreviewPainter({
    required this.image,
    required this.crop,
    required this.circle,
  });
  final ui.Image image;
  final PhotoCrop crop;
  final bool circle;

  @override
  void paint(Canvas canvas, Size size) {
    final w = image.width.toDouble(), h = image.height.toDouble();
    final turned = crop.turns.isOdd ? Size(h, w) : Size(w, h);
    final dest = Offset.zero & size;
    canvas.save();
    canvas.clipPath(
      circle
          ? (Path()..addOval(dest))
          : (Path()..addRRect(
              RRect.fromRectAndRadius(dest, const Radius.circular(8)),
            )),
    );
    // Into the kept part of the turned picture, then the picture turned into place.
    canvas.scale(
      size.width / (crop.w * turned.width),
      size.height / (crop.h * turned.height),
    );
    canvas.translate(-crop.x * turned.width, -crop.y * turned.height);
    switch (crop.turns % 4) {
      case 1:
        canvas.translate(turned.width, 0);
        canvas.rotate(math.pi / 2);
      case 2:
        canvas.translate(turned.width, turned.height);
        canvas.rotate(math.pi);
      case 3:
        canvas.translate(0, turned.height);
        canvas.rotate(-math.pi / 2);
    }
    canvas.drawImage(
      image,
      Offset.zero,
      Paint()..filterQuality = FilterQuality.medium,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PreviewPainter old) =>
      old.crop != crop || old.image != image || old.circle != circle;
}
