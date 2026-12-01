import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Position along the activity, 0..1, shared by the route and every chart so that touching
/// one moves the marker on all of them.
class ChartCursor extends ValueNotifier<double?> {
  ChartCursor() : super(null);

  /// Which chart the finger is on, so only that one shows its reading.
  Object? owner;

  /// The finger is at [f] (0..1) on the chart [who].
  void touch(double f, Object who) {
    final changed = owner != who;
    owner = who;
    if (value == f && changed) {
      notifyListeners();
    } else {
      value = f;
    }
  }

  /// The finger lifted: the line and the reading go.
  void release() {
    owner = null;
    value = null;
  }
}

const tabularFigures = [FontFeature.tabularFigures()];

class LineChart extends StatelessWidget {
  const LineChart({
    super.key,
    required this.title,
    required this.values,
    required this.format,
    required this.color,
    required this.cursor,
    this.height = 120,
  });

  final String title;
  final List<double?> values;
  final String Function(double) format;
  final Color color;
  final ChartCursor cursor;
  final double height;

  @override
  Widget build(BuildContext context) {
    final real = values.whereType<double>().toList();
    if (real.length < 2) return const SizedBox.shrink();
    final lo = real.reduce(math.min), hi = real.reduce(math.max);
    final theme = Theme.of(context);
    final range = '${format(lo)} to ${format(hi)}';

    return Semantics(
      label: '$title chart, $range',
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ValueListenableBuilder<double?>(
              valueListenable: cursor,
              builder: (_, f, _) {
                String at = range;
                if (f != null) {
                  final i = (f * (values.length - 1)).round().clamp(
                    0,
                    values.length - 1,
                  );
                  final v = values[i];
                  at = v == null ? 'no data' : format(v);
                }
                return Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: theme.textTheme.titleSmall,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        at,
                        textAlign: TextAlign.end,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontFeatures: tabularFigures,
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 4),
            LayoutBuilder(
              builder: (context, c) => GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) => cursor.value =
                    (d.localPosition.dx / c.maxWidth).clamp(0.0, 1.0),
                onHorizontalDragUpdate: (d) => cursor.value =
                    (d.localPosition.dx / c.maxWidth).clamp(0.0, 1.0),
                onDoubleTap: () => cursor.value = null,
                child: SizedBox(
                  height: height,
                  width: double.infinity,
                  child: CustomPaint(
                    painter: _LinePainter(
                      values: values,
                      lo: lo,
                      hi: hi,
                      color: color,
                      grid: theme.dividerColor,
                      cursor: cursor,
                      cursorColor: theme.colorScheme.onSurface,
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

class _LinePainter extends CustomPainter {
  _LinePainter({
    required this.values,
    required this.lo,
    required this.hi,
    required this.color,
    required this.grid,
    required this.cursor,
    required this.cursorColor,
  }) : super(repaint: cursor);

  final List<double?> values;
  final double lo, hi;
  final Color color, grid, cursorColor;
  final ChartCursor cursor;

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (var i = 0; i <= 3; i++) {
      final y = size.height * i / 3;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }
    final span = (hi - lo).abs() < 1e-9 ? 1.0 : hi - lo;
    final n = values.length;
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeJoin = StrokeJoin.round;
    final path = Path();
    var pen = false;
    for (var i = 0; i < n; i++) {
      final v = values[i];
      if (v == null) {
        pen = false;
        continue;
      }
      final p = Offset(
        size.width * i / (n - 1),
        size.height - (v - lo) / span * (size.height - 4) - 2,
      );
      if (pen) {
        path.lineTo(p.dx, p.dy);
      } else {
        path.moveTo(p.dx, p.dy);
        pen = true;
      }
    }
    canvas.drawPath(path, line);
    final f = cursor.value;
    if (f != null) {
      final x = size.width * f;
      canvas.drawLine(
        Offset(x, 0),
        Offset(x, size.height),
        Paint()
          ..color = cursorColor
          ..strokeWidth = 1.5,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _LinePainter old) =>
      old.values != values ||
      old.color != color ||
      old.lo != lo ||
      old.hi != hi;
}

/// Route drawn as a plain shape (no map tiles yet). North is up; longitude is scaled by the
/// cosine of latitude so the shape is not stretched.
class RouteView extends StatelessWidget {
  const RouteView({
    super.key,
    required this.track,
    required this.cursor,
    this.height = 240,
  });

  final List<(double, double)> track;
  final ChartCursor cursor;
  final double height;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      label: 'Route shape of the activity',
      child: Container(
        height: height,
        width: double.infinity,
        decoration: BoxDecoration(
          border: Border.all(color: theme.dividerColor),
          borderRadius: BorderRadius.circular(Rad.mark),
        ),
        child: CustomPaint(
          painter: _RoutePainter(
            track: track,
            line: context.wp.route,
            start: theme.colorScheme.onSurface,
            contour: theme.dividerColor,
            marker: theme.colorScheme.onSurface,
            cursor: cursor,
          ),
        ),
      ),
    );
  }
}

class _RoutePainter extends CustomPainter {
  _RoutePainter({
    required this.track,
    required this.line,
    required this.start,
    required this.contour,
    required this.marker,
    required this.cursor,
  }) : super(repaint: cursor);

  final List<(double, double)> track;
  final Color line, start, contour, marker;
  final ChartCursor cursor;

  @override
  void paint(Canvas canvas, Size size) {
    if (track.length < 2) return;
    var minLat = 90.0, maxLat = -90.0, minLon = 180.0, maxLon = -180.0;
    for (final (la, lo) in track) {
      minLat = math.min(minLat, la);
      maxLat = math.max(maxLat, la);
      minLon = math.min(minLon, lo);
      maxLon = math.max(maxLon, lo);
    }
    final midLat = (minLat + maxLat) / 2;
    final kx = math.cos(midLat * math.pi / 180);
    final w = math.max((maxLon - minLon) * kx, 1e-7);
    final h = math.max(maxLat - minLat, 1e-7);
    const pad = 16.0;
    final scale = math.min(
      (size.width - 2 * pad) / w,
      (size.height - 2 * pad) / h,
    );
    final ox = (size.width - w * scale) / 2, oy = (size.height - h * scale) / 2;
    Offset pt((double, double) p) =>
        Offset(ox + (p.$2 - minLon) * kx * scale, oy + (maxLat - p.$1) * scale);

    final grid = Paint()
      ..color = contour
      ..strokeWidth = 1;
    for (var i = 1; i < 4; i++) {
      canvas.drawLine(
        Offset(0, size.height * i / 4),
        Offset(size.width, size.height * i / 4),
        grid,
      );
      canvas.drawLine(
        Offset(size.width * i / 4, 0),
        Offset(size.width * i / 4, size.height),
        grid,
      );
    }
    final path = Path()..moveTo(pt(track.first).dx, pt(track.first).dy);
    for (final p in track.skip(1)) {
      final o = pt(p);
      path.lineTo(o.dx, o.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(pt(track.first), 6, Paint()..color = start);
    canvas.drawCircle(
      pt(track.last),
      6,
      Paint()
        ..color = line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
    final f = cursor.value;
    if (f != null) {
      final i = (f * (track.length - 1)).round().clamp(0, track.length - 1);
      final o = pt(track[i]);
      canvas.drawCircle(o, 7, Paint()..color = marker);
      canvas.drawCircle(o, 4, Paint()..color = line);
    }
  }

  @override
  bool shouldRepaint(covariant _RoutePainter old) =>
      old.track != track || old.line != line;
}
