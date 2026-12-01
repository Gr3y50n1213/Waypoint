import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'design/components.dart';
import 'design/wp_controls.dart';

import 'charts.dart' show tabularFigures;
import 'format.dart';
import 'models.dart';
import 'theme.dart';
import 'route_filters.dart';

/// A small drawing of a route's shape on a paper-and-contour background, for cards.
class RouteThumb extends StatelessWidget {
  const RouteThumb({super.key, required this.shape, this.size = 92});
  final List<(double, double)> shape;
  final double size;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        border: Border.all(color: t.dividerColor),
        borderRadius: BorderRadius.circular(Rad.inner),
      ),
      clipBehavior: Clip.antiAlias,
      child: CustomPaint(
        painter: _ThumbPainter(
          shape,
          context.wp.route,
          t.colorScheme.onSurface,
          t.dividerColor,
        ),
      ),
    );
  }
}

class _ThumbPainter extends CustomPainter {
  _ThumbPainter(this.shape, this.line, this.start, this.grid);
  final List<(double, double)> shape;
  final Color line, start, grid;

  @override
  void paint(Canvas canvas, Size size) {
    final g = Paint()
      ..color = grid.withValues(alpha: 0.6)
      ..strokeWidth = 1;
    for (var i = 1; i < 3; i++) {
      canvas.drawLine(
        Offset(0, size.height * i / 3),
        Offset(size.width, size.height * i / 3),
        g,
      );
      canvas.drawLine(
        Offset(size.width * i / 3, 0),
        Offset(size.width * i / 3, size.height),
        g,
      );
    }
    if (shape.length < 2) return;
    var minLat = 90.0, maxLat = -90.0, minLon = 180.0, maxLon = -180.0;
    for (final (la, lo) in shape) {
      minLat = math.min(minLat, la);
      maxLat = math.max(maxLat, la);
      minLon = math.min(minLon, lo);
      maxLon = math.max(maxLon, lo);
    }
    final kx = math.cos((minLat + maxLat) / 2 * math.pi / 180);
    final w = math.max((maxLon - minLon) * kx, 1e-7),
        h = math.max(maxLat - minLat, 1e-7);
    const pad = 10.0;
    final scale = math.min(
      (size.width - 2 * pad) / w,
      (size.height - 2 * pad) / h,
    );
    final ox = (size.width - w * scale) / 2, oy = (size.height - h * scale) / 2;
    Offset pt((double, double) p) =>
        Offset(ox + (p.$2 - minLon) * kx * scale, oy + (maxLat - p.$1) * scale);
    final path = Path()..moveTo(pt(shape.first).dx, pt(shape.first).dy);
    for (final p in shape.skip(1)) {
      final o = pt(p);
      path.lineTo(o.dx, o.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(pt(shape.first), 4, Paint()..color = start);
  }

  @override
  bool shouldRepaint(covariant _ThumbPainter old) =>
      old.shape != shape || old.line != line;
}

/// Easy / Moderate / Hard, always as words (colour is never the only signal).
class DifficultyBadge extends StatelessWidget {
  const DifficultyBadge(this.difficulty, {super.key});
  final Difficulty difficulty;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = switch (difficulty) {
      Difficulty.easy => cs.secondary,
      Difficulty.moderate => context.wp.warning,
      Difficulty.hard => cs.error,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        border: Border.all(color: color, width: 1.5),
        borderRadius: BorderRadius.circular(Rad.pill),
      ),
      child: Text(
        difficultyLabel(difficulty),
        style: Theme.of(context).textTheme.labelMedium
            ?.copyWith(color: color, fontWeight: FontWeight.w700),
      ),
    );
  }
}

String routeSourceText(RouteSource s) => switch (s) {
  RouteSource.drawn => 'Drawn by you',
  RouteSource.fromActivity => 'From one of your activities',
  RouteSource.imported => 'Imported file',
};

/// Distance, climb and time on one line, in the user's units.
String routeStatsLine(RouteSummary r, bool imperial) {
  final climb = r.ascentM == null
      ? 'climb unknown'
      : '${elevation(r.ascentM!, imperial)} climb';
  return '${distance(r.distanceM, imperial)}  |  $climb  |  ${estimateText(r.estTimeS)}';
}

/// One route in a list: preview shape, name, badge and numbers.
class RouteCard extends StatelessWidget {
  const RouteCard({
    super.key,
    required this.item,
    required this.imperial,
    required this.selected,
    required this.onTap,
    this.onOpen,
  });
  final RouteItem item;
  final bool imperial;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final r = item.summary;
    return Semantics(
      button: true,
      selected: selected,
      label:
          '${r.name}, ${difficultyLabel(r.difficulty)}, ${routeStatsLine(r, imperial)}',
      child: WpCard(
        margin: const EdgeInsets.only(bottom: 8),
        selected: selected,
        padding: EdgeInsets.zero,
        child: InkWell(
          borderRadius: BorderRadius.circular(Rad.card),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 108),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  RouteThumb(shape: r.shape),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          r.name,
                          style: t.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          routeSourceText(r.source),
                          style: t.textTheme.bodySmall,
                        ),
                        const SizedBox(height: 6),
                        Row(children: [DifficultyBadge(r.difficulty)]),
                        const SizedBox(height: 6),
                        Text(
                          routeStatsLine(r, imperial),
                          style: t.textTheme.bodySmall?.copyWith(
                            fontFeatures: tabularFigures,
                          ),
                        ),
                        if (selected && onOpen != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: WpButton.secondary(
                              onPressed: onOpen,
                              child: const Text('Route details'),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
