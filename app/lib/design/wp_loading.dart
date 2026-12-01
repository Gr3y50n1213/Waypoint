import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../theme.dart';
import 'motion.dart';

/// The Material 3 Expressive loading indicator (ADR 0014, rule 9): a soft shape that eases from
/// one form to the next (a burst, a nine-point cookie, a pentagon, a pill, a sun, a four-point
/// cookie, an oval) while it turns, in the accent. For waits of unknown length; a wait with a known
/// end shows its progress instead. With reduce motion it holds still in its first shape, as the
/// system's own indicators do.
///
/// Each shape is a radius for every direction, so any two blend smoothly into each other.
class WpLoading extends StatefulWidget {
  const WpLoading({super.key, this.size = 40, this.color, this.label});
  final double size;

  /// The accent unless given (white over a photo or video).
  final Color? color;

  /// What is loading, for a screen reader ("Loading your activities").
  final String? label;

  /// How long each shape holds and blends into the next.
  static const step = Duration(milliseconds: 650);

  @override
  State<WpLoading> createState() => _WpLoadingState();
}

/// The shapes in order: a radius (about 1) for a direction [a] in radians.
final List<double Function(double a)> _shapes = [
  (a) => 1 + 0.07 * math.cos(10 * a), // soft burst
  (a) => 1 + 0.065 * math.cos(9 * a), // nine-point cookie
  (a) => 1 + 0.07 * math.cos(5 * a), // pentagon
  (a) => _oval(a, 0.62), // pill
  (a) => 1 + 0.05 * math.cos(8 * a), // sun
  (a) => 1 + 0.11 * math.cos(4 * a), // four-point cookie
  (a) => _oval(a, 0.82), // oval
];

/// An ellipse as wide as 1 and as tall as [aspect], a little larger so it matches the others.
double _oval(double a, double aspect) {
  final x = aspect * math.cos(a), y = math.sin(a);
  return aspect / math.sqrt(x * x + y * y) * 1.04;
}

class _WpLoadingState extends State<WpLoading>
    with SingleTickerProviderStateMixin {
  late final AnimationController _t = AnimationController(
    vsync: this,
    duration: WpLoading.step * _shapes.length,
  );
  bool _still = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
    if (_still) {
      _t.stop();
      _t.value = 0;
    } else if (!_t.isAnimating) {
      _t.repeat();
    }
  }

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.color ?? context.wp.primary;
    return Semantics(
      label: widget.label ?? 'Loading',
      liveRegion: true,
      child: SizedBox.square(
        dimension: widget.size,
        child: RepaintBoundary(
          child: AnimatedBuilder(
            animation: _t,
            builder: (context, _) =>
                CustomPaint(painter: _ShapePainter(_t.value, color)),
          ),
        ),
      ),
    );
  }
}

class _ShapePainter extends CustomPainter {
  _ShapePainter(this.t, this.color);

  /// 0 to 1 through the whole round of shapes.
  final double t;
  final Color color;

  static final _spring = WpMotion.spatialDefault.curve;

  @override
  void paint(Canvas canvas, Size size) {
    final n = _shapes.length;
    final at = t * n;
    final i = at.floor() % n;
    // Each step: hold a little, then blend into the next shape on a spring.
    final local = at - at.floor();
    final blend = local < 0.35 ? 0.0 : _spring.transform((local - 0.35) / 0.65);
    final from = _shapes[i], to = _shapes[(i + 1) % n];
    // A steady turn, a little faster while blending, as the Material indicator does.
    final turn = t * math.pi * 2 * 1.5 + blend * math.pi / 4 + i * math.pi / 4;
    final c = size.center(Offset.zero);
    final base = size.shortestSide / 2 / 1.12;
    final path = Path();
    const steps = 72;
    for (var k = 0; k <= steps; k++) {
      final a = k / steps * math.pi * 2;
      final r = base * (from(a) + (to(a) - from(a)) * blend);
      final p = c + Offset(math.cos(a + turn), math.sin(a + turn)) * r;
      if (k == 0) {
        path.moveTo(p.dx, p.dy);
      } else {
        path.lineTo(p.dx, p.dy);
      }
    }
    canvas.drawPath(path..close(), Paint()..color = color);
  }

  @override
  bool shouldRepaint(_ShapePainter old) => old.t != t || old.color != color;
}
