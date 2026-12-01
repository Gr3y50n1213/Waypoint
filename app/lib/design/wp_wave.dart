import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../theme.dart';

/// Wavy progress, drawn the Material 3 Expressive way (ADR 0007): a sine wave with round ends for
/// the part that is done (flattening near 0 and 100 percent), a gap, a flat round-capped track
/// and a stop dot at the end. Used sparingly: the weekly goal (still) and work that is really
/// happening, like an upload ([live], moving). Everything else is a flat bar. Reduce Motion
/// stops the movement.
class WpWaveBar extends StatefulWidget {
  const WpWaveBar({
    super.key,
    required this.fraction,
    this.color,
    this.trackColor,
    this.live = false,
    this.semanticsLabel,
  });

  /// 0 to 1.
  final double fraction;
  final Color? color;
  final Color? trackColor;

  /// Moves the wave along. Only for work that is really in progress.
  final bool live;
  final String? semanticsLabel;

  static const height = 14.0;

  @override
  State<WpWaveBar> createState() => _WpWaveBarState();
}

class _WpWaveBarState extends State<WpWaveBar>
    with SingleTickerProviderStateMixin {
  late final _phase = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1250),
  );

  bool get _moving =>
      widget.live &&
      widget.fraction > 0.005 &&
      !MediaQuery.disableAnimationsOf(context);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(WpWaveBar old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (_moving) {
      if (!_phase.isAnimating) _phase.repeat();
    } else {
      _phase.stop();
    }
  }

  @override
  void dispose() {
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final p = widget.fraction.clamp(0.0, 1.0);
    return Semantics(
      label: widget.semanticsLabel,
      value: '${(p * 100).round()} percent',
      child: SizedBox(
        height: WpWaveBar.height,
        width: double.infinity,
        child: AnimatedBuilder(
          animation: _phase,
          builder: (_, _) => CustomPaint(
            painter: _WavePainter(
              p,
              widget.color ?? c.primary,
              widget.trackColor ?? c.surfaceHigh,
              _phase.value,
            ),
          ),
        ),
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter(this.p, this.color, this.track, this.phase);
  final double p;
  final Color color, track;
  final double phase;

  // The prototype's numbers (11 px high there) scaled to dp.
  static const _stroke = 4.0, _cap = 2.0, _wave = 39.0, _gap = 4.0;
  static const _amp = 3.0, _dot = 1.8;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, c = size.height / 2;
    final env = p < .1 ? p / .1 : (p > .95 ? (1 - p) / .05 : 1.0);
    final amp = _amp * env;
    final xe = p >= .995 ? w - _cap : math.max(_cap, w * p - _gap / 2 - _cap);
    final xs = math.min(w - _cap, w * p + _gap / 2 + _cap);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    if (p < .995) {
      canvas.drawLine(Offset(xs, c), Offset(w - _cap, c), line..color = track);
      canvas.drawCircle(Offset(w - _cap - .1, c), _dot, Paint()..color = color);
    }
    if (p > .005) {
      final path = Path();
      for (var x = _cap; x <= xe + .01; x += 1) {
        final y = c + amp * math.sin((x / _wave - phase) * math.pi * 2);
        x == _cap ? path.moveTo(x, y) : path.lineTo(x, y);
      }
      canvas.drawPath(path, line..color = color);
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.p != p ||
      old.color != color ||
      old.track != track ||
      old.phase != phase;
}
