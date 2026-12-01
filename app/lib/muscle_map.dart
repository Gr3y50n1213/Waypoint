import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'workout.dart';

/// Our own drawing of the body, front and back (Stage 5, plan section 6: no photos, no borrowed
/// art): simple rounded shapes, the main muscles in the accent colour and the helpers in a
/// lighter tint. Each shape belongs to one of the library's 18 muscles.
class MuscleMap extends StatelessWidget {
  const MuscleMap({
    super.key,
    required this.primary,
    this.secondary = const [],
    this.height = 240,
  });
  final List<String> primary;
  final List<String> secondary;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final words = [
      if (primary.isNotEmpty)
        'Works ${primary.map(muscleName).join(', ').toLowerCase()}',
      if (secondary.isNotEmpty)
        'helped by ${secondary.map(muscleName).join(', ').toLowerCase()}',
    ].join(', ');
    return Semantics(
      image: true,
      label: words.isEmpty ? 'Body drawing' : '$words.',
      child: SizedBox(
        height: height,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (final back in [false, true])
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: AspectRatio(
                  aspectRatio: 0.5,
                  child: CustomPaint(
                    painter: _BodyPainter(
                      back: back,
                      primary: primary.toSet(),
                      secondary: secondary.toSet(),
                      base: c.surfaceAlt,
                      line: c.contour,
                      main: c.primary,
                      help: Color.alphaBlend(
                        c.primary.withValues(alpha: 0.35),
                        c.surfaceAlt,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One shape on the 100 × 200 figure: a rounded rectangle, the muscle it shows, and whether it
/// is drawn on both sides (mirrored).
class _Part {
  const _Part(
    this.muscle,
    this.l,
    this.t,
    this.w,
    this.h, {
    this.r = 6,
    this.pair = true,
  });
  final String? muscle;
  final double l, t, w, h, r;
  final bool pair;
}

// The silhouette both views share (no muscle): head, neck, trunk, arms, hands, legs, feet.
const _outline = <_Part>[
  _Part(null, 41, 2, 18, 22, r: 9, pair: false),
  _Part(null, 45, 22, 10, 8, r: 3, pair: false),
  _Part(null, 30, 29, 40, 62, r: 12, pair: false),
  _Part(null, 17, 32, 13, 34, r: 6),
  _Part(null, 13, 64, 12, 32, r: 5),
  _Part(null, 11, 95, 11, 12, r: 5),
  _Part(null, 31, 88, 18, 58, r: 8),
  _Part(null, 33, 145, 14, 46, r: 6),
  _Part(null, 31, 189, 16, 8, r: 4),
];

const _front = <_Part>[
  _Part('front_shoulders', 26, 30, 11, 12, r: 6),
  _Part('side_shoulders', 18, 32, 8, 12, r: 4),
  _Part('chest', 37, 35, 12, 15, r: 5),
  _Part('biceps', 18, 45, 10, 18, r: 5),
  _Part('forearms', 14, 67, 10, 26, r: 5),
  _Part('abs', 43, 52, 14, 30, r: 4, pair: false),
  _Part('obliques', 33, 55, 9, 24, r: 4),
  _Part('outer_hips', 30, 84, 6, 12, r: 3),
  _Part('quads', 35, 98, 13, 42, r: 6),
  _Part('inner_thighs', 45, 96, 4, 26, r: 2),
  _Part('calves', 35, 150, 10, 30, r: 5),
];

const _backView = <_Part>[
  _Part('upper_back', 37, 31, 26, 14, r: 5, pair: false),
  _Part('rear_shoulders', 26, 31, 10, 11, r: 5),
  _Part('side_shoulders', 18, 32, 8, 12, r: 4),
  _Part('triceps', 18, 44, 10, 19, r: 5),
  _Part('forearms', 14, 67, 10, 26, r: 5),
  _Part('lats', 32, 46, 14, 24, r: 6),
  _Part('lower_back', 42, 70, 16, 14, r: 4, pair: false),
  _Part('glutes', 33, 86, 16, 16, r: 7),
  _Part('outer_hips', 30, 84, 5, 12, r: 3),
  _Part('hamstrings', 34, 105, 14, 36, r: 6),
  _Part('calves', 34, 148, 12, 32, r: 6),
];

class _BodyPainter extends CustomPainter {
  _BodyPainter({
    required this.back,
    required this.primary,
    required this.secondary,
    required this.base,
    required this.line,
    required this.main,
    required this.help,
  });
  final bool back;
  final Set<String> primary;
  final Set<String> secondary;
  final Color base, line, main, help;

  @override
  void paint(Canvas canvas, Size size) {
    final k = size.width / 100;
    void draw(_Part p, Paint fill, {Paint? stroke}) {
      for (final mirror in p.pair ? [false, true] : [false]) {
        final left = mirror ? 100 - p.l - p.w : p.l;
        final rr = RRect.fromRectAndRadius(
          Rect.fromLTWH(left * k, p.t * k, p.w * k, p.h * k),
          Radius.circular(p.r * k),
        );
        canvas.drawRRect(rr, fill);
        if (stroke != null) canvas.drawRRect(rr, stroke);
      }
    }

    final body = Paint()..color = base;
    final edge = Paint()
      ..color = line
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final p in _outline) {
      draw(p, body, stroke: edge);
    }
    for (final p in back ? _backView : _front) {
      final m = p.muscle!;
      final Color? col = primary.contains(m)
          ? main
          : secondary.contains(m)
          ? help
          : null;
      // Unworked muscles stay as faint outlines, so the figure still reads as a body.
      draw(
        p,
        Paint()..color = col ?? base,
        stroke: Paint()
          ..color = line.withValues(alpha: 0.6)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8,
      );
    }
  }

  @override
  bool shouldRepaint(_BodyPainter o) =>
      o.back != back ||
      o.primary != primary ||
      o.secondary != secondary ||
      o.main != main ||
      o.base != base;
}
