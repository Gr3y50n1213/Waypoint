import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'motion.dart';
import 'wp_icons.dart';
import '../weeks.dart';

// Health-style fitness numbers (style guide "Health-style fitness numbers"): each metric has
// its own icon, shown in a round tonal chip; progress is a ring. Since 2026-11-05 every metric
// uses the one accent colour (the visionary chose one accent for consistency); the icon and
// the label or unit tell metrics apart. The hue each metric once had is kept for reference only.

enum WpMetric {
  distance(211, WpIcons.distance, 'Distance'),
  time(172, WpIcons.timer, 'Time'),
  activeTime(172, WpIcons.time, 'Active time'),
  pace(24, WpIcons.pace, 'Pace'),
  speed(24, WpIcons.pace, 'Speed'),
  climb(142, WpIcons.climb, 'Climb'),
  heartRate(352, WpIcons.heartRate, 'Heart rate'),
  activities(24, WpIcons.activities, 'Activities');

  const WpMetric(this.hue, this.icon, this.label);
  final double hue;
  final IconData icon;
  final String label;
}

/// The light tint behind a metric's icon or tile: the accent, faint.
Color metricTint(BuildContext context, double hue, {bool tile = false}) {
  final c = context.wp;
  return Color.alphaBlend(
    c.primary.withValues(alpha: tile ? 0.07 : 0.14),
    c.surface,
  );
}

/// The strong colour of a metric (its icon, ring and bars): the accent.
Color metricInk(BuildContext context, double hue) => context.wp.primary;

/// A metric's icon in its round tonal chip.
class WpMetricChip extends StatelessWidget {
  const WpMetricChip(this.metric, {super.key, this.size = 28});
  final WpMetric metric;
  final double size;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: metricTint(context, metric.hue),
        shape: BoxShape.circle,
      ),
      child: Icon(
        WpIcons.filled(metric.icon),
        size: size * 0.54,
        color: metricInk(context, metric.hue),
      ),
    ),
  );
}

/// Chip, number and unit stacked and centred: the metrics on a Feed card, one per column.
/// A long number shrinks to fit its column rather than running into the next one.
class WpMetricInline extends StatelessWidget {
  const WpMetricInline(this.metric, this.value, {super.key, this.unit = ''});
  final WpMetric metric;
  final String value;
  final String unit;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Semantics(
      label: '${metric.label} $value $unit'.trim(),
      excludeSemantics: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          WpMetricChip(metric, size: 24),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              maxLines: 1,
              style: const TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                height: 1.1,
                fontFeatures: wpTabular,
              ),
            ),
          ),
          if (unit.isNotEmpty)
            Text(
              unit,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: c.inkMuted),
            ),
        ],
      ),
    );
  }
}

/// A tonal tile with chip, label, big number and unit: the metrics on a detail screen.
class WpMetricTile extends StatelessWidget {
  const WpMetricTile(this.metric, this.value, {super.key, this.unit = ''});
  final WpMetric metric;
  final String value;
  final String unit;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Semantics(
      label: '${metric.label} $value $unit'.trim(),
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.all(Sp.m),
        decoration: BoxDecoration(
          color: metricTint(context, metric.hue, tile: true),
          borderRadius: BorderRadius.circular(Rad.inner),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            WpMetricChip(metric),
            const SizedBox(height: Sp.s),
            Text(
              metric.label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: c.inkMuted,
              ),
            ),
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: value,
                    style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (unit.isNotEmpty)
                    TextSpan(
                      text: ' $unit',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: c.inkMuted,
                      ),
                    ),
                ],
              ),
              style: const TextStyle(fontFeatures: wpTabular),
            ),
          ],
        ),
      ),
    );
  }
}

/// A two-column grid of [WpMetricTile]s.
class WpMetricGrid extends StatelessWidget {
  const WpMetricGrid(this.tiles, {super.key});
  final List<Widget> tiles;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final w = (box.maxWidth - Sp.s) / 2;
      return Wrap(
        spacing: Sp.s,
        runSpacing: Sp.s,
        children: [for (final t in tiles) SizedBox(width: w, child: t)],
      );
    },
  );
}

/// Progress toward a goal as a ring, filled with a spring when it first shows or changes.
/// [progress] is clamped to 0..1; [child] sits in the middle.
class WpRing extends StatelessWidget {
  const WpRing({
    super.key,
    required this.progress,
    required this.hue,
    this.size = 92,
    this.stroke = 9,
    this.child,
    this.animate = true,
  });
  final double progress;
  final double hue;
  final double size;
  final double stroke;
  final Widget? child;

  /// False paints the arc at its final length at once, with no run from empty. The Hero flight
  /// uses this so the ring does not restart while it flies.
  final bool animate;

  /// This same ring, drawn full at once.
  WpRing still() => WpRing(
    progress: progress,
    hue: hue,
    size: size,
    stroke: stroke,
    animate: false,
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    final (curve, duration) = WpMotion.curve(context, WpMotion.spatialSlow);
    // Grows a little with large text; whatever still does not fit inside is scaled down.
    final grow = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.4);
    return SizedBox.square(
      dimension: size * grow,
      child: TweenAnimationBuilder<double>(
        tween: Tween(
          begin: animate ? 0 : progress.clamp(0, 1).toDouble(),
          end: progress.clamp(0, 1).toDouble(),
        ),
        duration: animate ? duration : Duration.zero,
        curve: curve,
        builder: (context, p, child) => CustomPaint(
          painter: _RingPainter(
            p,
            metricTint(context, hue),
            metricInk(context, hue),
            stroke,
          ),
          child: child,
        ),
        child: Padding(
          padding: EdgeInsets.all(stroke * 1.6),
          child: Center(
            child: FittedBox(fit: BoxFit.scaleDown, child: child),
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.p, this.track, this.ink, this.stroke);
  final double p;
  final Color track, ink;
  final double stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final r = (math.min(size.width, size.height) - stroke) / 2;
    final centre = size.center(Offset.zero);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(centre, r, paint..color = track);
    // A spring may overshoot a little past full; the ring stops at full.
    final sweep = 2 * math.pi * p.clamp(0, 1);
    if (sweep <= 0) return;
    canvas.drawArc(
      Rect.fromCircle(center: centre, radius: r),
      -math.pi / 2,
      sweep,
      false,
      paint..color = ink,
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.p != p || old.track != track || old.ink != ink;
}

/// Seven rounded day bars, Monday first; [today] is drawn in the strong colour.
class WpWeekBars extends StatelessWidget {
  const WpWeekBars({
    super.key,
    required this.values,
    required this.today,
    required this.hue,
    this.height = 44,
  });
  final List<double> values;
  final int today;
  final double hue;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final top = values.fold<double>(0, math.max);
    final (curve, duration) = WpMotion.curve(context, WpMotion.spatialDefault);
    return ExcludeSemantics(
      child: SizedBox(
        // Room for the tallest bar, the gap and a label at the reader's text size.
        height: height + 10 + MediaQuery.textScalerOf(context).scale(14),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (var i = 0; i < 7; i++)
              Column(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  AnimatedContainer(
                    duration: duration,
                    curve: curve,
                    width: 10,
                    height: top <= 0 || values[i] <= 0
                        ? 4
                        : math.max(6, height * values[i] / top),
                    decoration: BoxDecoration(
                      color: i == today
                          ? metricInk(context, hue)
                          : values[i] > 0
                          ? metricInk(context, hue).withValues(alpha: 0.45)
                          : c.surfaceAlt,
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    Weeks.letters[i],
                    style: TextStyle(
                      fontSize: 10,
                      height: 1.4,
                      color: i == today ? c.ink : c.inkMuted,
                      fontWeight: i == today
                          ? FontWeight.w800
                          : FontWeight.w500,
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// A small flame with a count of weeks, in a warm colour that passes contrast in both themes.
class WpStreak extends StatelessWidget {
  const WpStreak(this.weeks, {super.key});
  final int weeks;

  @override
  Widget build(BuildContext context) {
    final color = context.wp.primary;
    return Semantics(
      label: '$weeks-week streak',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(WpIcons.filled(WpIcons.streak), size: 15, color: color),
          const SizedBox(width: 3),
          Text(
            '$weeks-week streak',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

/// A badge for an achievement in the accent ("2 best efforts", "3rd on River climb").
class WpAchievement extends StatelessWidget {
  const WpAchievement(this.label, {super.key, this.icon = WpIcons.medal});
  final String label;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final ink = c.primary;
    final bg = Color.alphaBlend(c.primary.withValues(alpha: 0.12), c.surface);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(WpIcons.filled(icon), size: 14, color: ink),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: ink,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
