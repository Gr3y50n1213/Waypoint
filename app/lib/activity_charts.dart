import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'charts.dart';
import 'design/components.dart';
import 'design/wp_haptics.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'format.dart';
import 'models.dart';
import 'training_load.dart' show HeartZones;
import 'training_load_view.dart' show zoneColor;
import 'theme.dart';

/// One line the activity can draw: its samples, how to word a value, its average and colour.
class ChartSeries {
  const ChartSeries({
    required this.key,
    required this.title,
    required this.values,
    required this.format,
    required this.headline,
    required this.headlineUnit,
    required this.color,
    this.average,
    this.extra,
    this.colorAt,
    this.legend = const [],
  });

  /// 'pace', 'speed', 'hr', 'elevation' or 'power'.
  final String key;
  final String title;
  final List<double?> values;

  /// A value with its unit: "5:52 /km", "151 bpm".
  final String Function(double) format;
  final String headline;
  final String headlineUnit;
  final Color color;

  /// Drawn as a dashed line when known.
  final double? average;

  /// More about a value, shown in the bubble: the heart-rate zone.
  final String? Function(double)? extra;

  /// The line's colour at a value (heart rate by zone); null for one colour.
  final Color Function(double)? colorAt;

  /// What the colours mean, shown under the chart.
  final List<(Color, String)> legend;
}

/// The charts this activity has data for, in the order they are shown: pace (or speed), heart
/// rate, elevation, power. One accent and two companions, as everywhere in the app.
List<ChartSeries> activitySeries(
  BuildContext context,
  ActivitySummary s,
  bool imp, {
  HeartZones? zones,
}) {
  final c = s.charts;
  if (c.isEmpty) return const [];
  final col = context.wp;
  final unit = distanceUnit(imp);
  final avgSpeed = s.movingS > 0 ? s.distanceM / s.movingS : null;
  // Heart rate is coloured by your zones (light, easy, moderate, hard), as on Training load.
  String zoneName(int z) => const ['light', 'easy', 'moderate', 'hard'][z];
  final out = <ChartSeries>[
    if (c.speedMs.length > 1)
      s.usesPace
          ? ChartSeries(
              key: 'pace',
              title: 'Pace',
              // Stopped moments are gaps: "no pace" is not a very slow pace.
              values: [for (final v in c.speedMs) v < 0.3 ? null : v],
              format: (v) => '${paceFromSpeed(v, imp)} /$unit',
              headline: pace(
                s.distanceM,
                s.movingS,
                imp,
              ).replaceAll(RegExp(r' /.*'), ''),
              headlineUnit: 'avg /$unit',
              color: col.primary,
              average: avgSpeed,
            )
          : ChartSeries(
              key: 'speed',
              title: 'Speed',
              values: c.speedMs,
              format: (v) => '${speedValue(v, imp)} ${imp ? 'mph' : 'km/h'}',
              headline: speed(s.distanceM, s.movingS, imp).split(' ').first,
              headlineUnit: 'avg ${imp ? 'mph' : 'km/h'}',
              color: col.primary,
              average: avgSpeed,
            ),
    if (c.hrBpm.whereType<double>().length > 1)
      ChartSeries(
        key: 'hr',
        title: 'Heart rate',
        values: c.hrBpm,
        format: (v) => '${v.round()} bpm',
        headline: s.avgHr == null ? '--' : '${s.avgHr!.round()}',
        headlineUnit: 'avg bpm',
        color: col.danger,
        average: s.avgHr,
        extra: zones == null ? null : (v) => zoneName(zones.zoneOf(v)),
        colorAt: zones == null
            ? null
            : (v) => zoneColor(context, zones.zoneOf(v)),
        legend: zones == null
            ? const []
            : [
                for (var z = 1; z <= 3; z++)
                  (
                    zoneColor(context, z),
                    zoneName(z)[0].toUpperCase() + zoneName(z).substring(1),
                  ),
              ],
      ),
    if (c.elevationM.whereType<double>().length > 1)
      ChartSeries(
        key: 'elevation',
        title: 'Elevation',
        values: c.elevationM,
        format: (v) => elevation(v, imp),
        headline: elevation(s.elevationGainM, imp).split(' ').first,
        headlineUnit: '${imp ? 'ft' : 'm'} up',
        color: col.positive,
      ),
    if (c.powerW.whereType<double>().length > 1)
      ChartSeries(
        key: 'power',
        title: 'Power',
        values: c.powerW,
        format: (v) => '${v.round()} W',
        headline: s.avgPower == null ? '--' : '${s.avgPower!.round()}',
        headlineUnit: 'avg W',
        color: col.warning,
        average: s.avgPower,
      ),
  ];
  return out;
}

/// A chart card. Drag across it (or hold, then move) and a line follows your finger on every
/// chart and the map; the reading shows only on the chart you touch. Lifting your finger clears
/// it. A tap opens [onOpen], the chart's analysis.
class ActivityChart extends StatelessWidget {
  const ActivityChart({
    super.key,
    required this.series,
    required this.cursor,
    required this.distances,
    required this.imperial,
    this.onOpen,
    this.height = 96,
    this.axis = false,
    this.yLabels = false,
    this.framed = true,
  });

  final ChartSeries series;
  final ChartCursor cursor;

  /// Distance in metres at each sample, for the bubble and the axis.
  final List<double> distances;
  final bool imperial;
  final VoidCallback? onOpen;
  final double height;
  final bool axis;
  final bool yLabels;
  final bool framed;

  double get _gutter => yLabels ? 44 : 0;

  String _km(double m) {
    final v = imperial ? m / 1609.344 : m / 1000;
    final n = v < 1
        ? v.toStringAsFixed(2)
        : v < 10
        ? v.toStringAsFixed(1)
        : '${v.round()}';
    return '$n ${distanceUnit(imperial)}';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final t = Theme.of(context);
    final s = series;
    final real = s.values.whereType<double>().toList();
    if (real.length < 2) return const SizedBox.shrink();
    final lo = real.reduce(math.min), hi = real.reduce(math.max);
    final head = Row(
      children: [
        Container(
          width: 8,
          height: 8,
          margin: const EdgeInsets.only(right: Sp.s),
          decoration: BoxDecoration(color: s.color, shape: BoxShape.circle),
        ),
        Expanded(
          child: Text(
            s.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: t.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        Text(
          s.headline,
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w900,
            color: c.ink,
            fontFeatures: wpTabular,
          ),
        ),
        const SizedBox(width: 4),
        Text(
          s.headlineUnit,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: c.inkMuted,
          ),
        ),
      ],
    );
    void touch(double dx, double w) {
      final f = (dx / w).clamp(0.0, 1.0);
      cursor.touch(f, s.key);
    }

    final plot = LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth - _gutter;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onOpen == null
              ? null
              : () {
                  WpHaptics.play(WpHaptic.tap);
                  onOpen!();
                },
          onHorizontalDragStart: (d) {
            WpHaptics.play(WpHaptic.select);
            touch(d.localPosition.dx, w);
          },
          onHorizontalDragUpdate: (d) => touch(d.localPosition.dx, w),
          onHorizontalDragEnd: (_) => cursor.release(),
          onHorizontalDragCancel: cursor.release,
          onLongPressStart: (d) {
            WpHaptics.play(WpHaptic.select);
            touch(d.localPosition.dx, w);
          },
          onLongPressMoveUpdate: (d) => touch(d.localPosition.dx, w),
          onLongPressEnd: (_) => cursor.release(),
          child: SizedBox(
            height: height + 30,
            width: double.infinity,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  left: 0,
                  right: _gutter,
                  top: 30,
                  height: height,
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(
                      begin: MediaQuery.disableAnimationsOf(context) ? 1 : 0,
                      end: 1,
                    ),
                    duration: const Duration(milliseconds: 700),
                    curve: Curves.easeOutCubic,
                    builder: (context, t, _) => CustomPaint(
                      painter: _AreaPainter(
                        values: s.values,
                        lo: lo,
                        hi: hi,
                        color: s.color,
                        colorAt: s.colorAt,
                        grid: c.contour,
                        average: s.average,
                        cursor: cursor,
                        cursorColor: c.ink,
                        surface: c.surface,
                        t: t,
                      ),
                    ),
                  ),
                ),
                if (yLabels)
                  Positioned(
                    right: 0,
                    top: 30,
                    height: height,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        _Tick(s.format(hi).split(' ').first),
                        _Tick(s.format(lo).split(' ').first),
                      ],
                    ),
                  ),
                // The bubble: only on the chart under the finger, kept inside the card.
                ValueListenableBuilder<double?>(
                  valueListenable: cursor,
                  builder: (context, f, _) {
                    if (f == null || cursor.owner != s.key) {
                      return const SizedBox.shrink();
                    }
                    final i = (f * (s.values.length - 1)).round().clamp(
                      0,
                      s.values.length - 1,
                    );
                    final v = s.values[i];
                    final more = v == null ? null : s.extra?.call(v);
                    final at = i < distances.length ? _km(distances[i]) : null;
                    final label = [
                      v == null ? 'no data' : s.format(v),
                      ?more,
                      ?at,
                    ].join(' · ');
                    return _Bubble(
                      x: f * w,
                      width: box.maxWidth,
                      color: s.color,
                      text: label,
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
    final total = distances.isEmpty ? 0.0 : distances.last;
    final legend = s.legend.isEmpty
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: Sp.xs),
            child: Wrap(
              spacing: Sp.m,
              runSpacing: 4,
              children: [
                for (final (col, label) in s.legend)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 10,
                        height: 3,
                        decoration: BoxDecoration(
                          color: col,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      const SizedBox(width: 4),
                      _Tick(label),
                    ],
                  ),
              ],
            ),
          );
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The title row opens the analysis too, so the whole card answers a tap.
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: onOpen == null
              ? null
              : () {
                  WpHaptics.play(WpHaptic.tap);
                  onOpen!();
                },
          child: head,
        ),
        plot,
        ?legend,
        if (axis && total > 0)
          Padding(
            padding: EdgeInsets.only(top: Sp.xs, right: _gutter),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                // The chart runs by sample, not by distance: each mark says the distance at
                // that point of the line, so on a slow climb the marks still match the line.
                for (var k = 0; k <= 4; k++)
                  _Tick(
                    k == 4
                        ? _km(total)
                        : _km(
                            distances[((distances.length - 1) * k / 4)
                                .round()
                                .clamp(0, distances.length - 1)],
                          ).split(' ').first,
                  ),
              ],
            ),
          ),
      ],
    );
    return Semantics(
      label:
          '${s.title} chart, ${s.format(lo)} to ${s.format(hi)}. ${onOpen == null ? '' : 'Double tap for its analysis.'}',
      child: framed
          ? Container(
              padding: const EdgeInsets.fromLTRB(Sp.l, Sp.m, Sp.l, Sp.m),
              decoration: c.card(),
              child: body,
            )
          : body,
    );
  }
}

class _Tick extends StatelessWidget {
  const _Tick(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      fontSize: 10,
      fontWeight: FontWeight.w700,
      color: context.wp.inkMuted,
      fontFeatures: wpTabular,
    ),
  );
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.x,
    required this.width,
    required this.color,
    required this.text,
  });
  final double x;
  final double width;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    // Centred over the finger, but moved in so it never leaves the card.
    final style = TextStyle(
      fontFamily: wpFontFamily,
      fontSize: 11,
      fontWeight: FontWeight.w800,
      color: Colors.white,
      fontFeatures: wpTabular,
    );
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final bw = tp.width + 20;
    final left = (x - bw / 2).clamp(0.0, math.max(0.0, width - bw)).toDouble();
    return Positioned(
      left: left,
      top: 0,
      child: Container(
        height: 24,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(Rad.pill),
        ),
        child: Text(text, maxLines: 1, style: style),
      ),
    );
  }
}

class _AreaPainter extends CustomPainter {
  _AreaPainter({
    required this.values,
    required this.lo,
    required this.hi,
    required this.color,
    required this.grid,
    required this.average,
    required this.cursor,
    required this.cursorColor,
    required this.surface,
    this.colorAt,
    this.t = 1,
  }) : super(repaint: cursor);

  final List<double?> values;
  final double lo, hi;
  final Color color, grid, cursorColor, surface;
  final Color Function(double)? colorAt;

  /// How much of the line is drawn, 0 to 1 (it draws in once).
  final double t;
  final double? average;
  final ChartCursor cursor;

  @override
  void paint(Canvas canvas, Size size) {
    final span = (hi - lo).abs() < 1e-9 ? 1.0 : hi - lo;
    final n = values.length;
    double yOf(double v) =>
        size.height - (v - lo) / span * (size.height - 6) - 3;
    double xOf(int i) => n < 2 ? 0 : size.width * i / (n - 1);

    // A faint baseline only; the shape carries the reading.
    canvas.drawLine(
      Offset(0, size.height),
      Offset(size.width, size.height),
      Paint()
        ..color = grid
        ..strokeWidth = 1,
    );

    final line = Path();
    final fill = Path();
    var pen = false;
    double? firstX;
    double lastX = 0;
    void closeFill() {
      if (firstX != null) {
        fill
          ..lineTo(lastX, size.height)
          ..lineTo(firstX!, size.height)
          ..close();
      }
      firstX = null;
    }

    for (var i = 0; i < n; i++) {
      final v = values[i];
      if (v == null) {
        if (pen) closeFill();
        pen = false;
        continue;
      }
      final p = Offset(xOf(i), yOf(v));
      if (pen) {
        line.lineTo(p.dx, p.dy);
        fill.lineTo(p.dx, p.dy);
      } else {
        line.moveTo(p.dx, p.dy);
        fill.moveTo(p.dx, size.height);
        fill.lineTo(p.dx, p.dy);
        firstX = p.dx;
        pen = true;
      }
      lastX = p.dx;
    }
    if (pen) closeFill();
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, -30, size.width * t, size.height + 30));
    canvas.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            color.withValues(alpha: 0.28),
            color.withValues(alpha: 0.02),
          ],
        ).createShader(Offset.zero & size),
    );
    final zone = colorAt;
    if (zone == null) {
      canvas.drawPath(
        line,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeJoin = StrokeJoin.round,
      );
    } else {
      // Each step of the line in the colour of its zone.
      final seg = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round;
      for (var i = 1; i < n; i++) {
        final a = values[i - 1], b = values[i];
        if (a == null || b == null) continue;
        seg.color = zone((a + b) / 2);
        canvas.drawLine(
          Offset(xOf(i - 1), yOf(a)),
          Offset(xOf(i), yOf(b)),
          seg,
        );
      }
    }
    canvas.restore();

    final avg = average;
    if (avg != null && avg >= lo && avg <= hi) {
      final y = yOf(avg);
      final dash = Paint()
        ..color = cursorColor.withValues(alpha: 0.45)
        ..strokeWidth = 1;
      for (var x = 0.0; x < size.width; x += 8) {
        canvas.drawLine(
          Offset(x, y),
          Offset(math.min(x + 4, size.width), y),
          dash,
        );
      }
    }

    final f = cursor.value;
    if (f != null) {
      final x = size.width * f;
      canvas.drawLine(
        Offset(x, -24),
        Offset(x, size.height),
        Paint()
          ..color = cursorColor.withValues(alpha: 0.7)
          ..strokeWidth = 1.5,
      );
      final i = (f * (n - 1)).round().clamp(0, n - 1);
      final v = values[i];
      if (v != null) {
        final p = Offset(x, yOf(v));
        canvas.drawCircle(p, 5.5, Paint()..color = surface);
        canvas.drawCircle(p, 4, Paint()..color = color);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _AreaPainter old) =>
      old.values != values ||
      old.color != color ||
      old.lo != lo ||
      old.hi != hi ||
      old.average != average ||
      old.t != t;
}

/// The charts of an activity, linked: one line across all of them, the reading on the one you
/// touch. Each opens its analysis.
class LinkedCharts extends StatelessWidget {
  const LinkedCharts({
    super.key,
    required this.summary,
    required this.cursor,
    required this.imperial,
    required this.onOpen,
    this.heartZones,
  });
  final ActivitySummary summary;
  final ChartCursor cursor;
  final bool imperial;
  final void Function(ChartSeries series) onOpen;

  /// Your zones, for colouring heart rate; none: plain.
  final HeartZones? heartZones;

  @override
  Widget build(BuildContext context) {
    final list = activitySeries(context, summary, imperial, zones: heartZones);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < list.length; i++) ...[
          if (i > 0) const SizedBox(height: Sp.m),
          ActivityChart(
            series: list[i],
            cursor: cursor,
            distances: summary.charts.distanceM,
            imperial: imperial,
            axis: i == list.length - 1,
            yLabels: true,
            onOpen: () => onOpen(list[i]),
          ),
        ],
      ],
    );
  }
}

/// One chart in detail: the full chart, its numbers, each kilometre as a bar, and a plain
/// sentence about it. Heart rate also shows time in each zone.
class ChartAnalysisPage extends StatefulWidget {
  const ChartAnalysisPage({
    super.key,
    required this.summary,
    required this.seriesKey,
    required this.imperial,
    this.zones,
    this.heartZones,
  });
  final ActivitySummary summary;
  final String seriesKey;
  final bool imperial;

  /// The heart-rate zones card, built by the activity page.
  final Widget? zones;

  /// Your zones, for colouring heart rate.
  final HeartZones? heartZones;

  @override
  State<ChartAnalysisPage> createState() => _ChartAnalysisPageState();
}

class _ChartAnalysisPageState extends State<ChartAnalysisPage> {
  final _cursor = ChartCursor();

  @override
  void dispose() {
    _cursor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.summary;
    final imp = widget.imperial;
    final all = activitySeries(context, s, imp, zones: widget.heartZones);
    final series = all.where((x) => x.key == widget.seriesKey).firstOrNull;
    if (series == null) {
      return const WpPage(
        title: 'Chart',
        children: [EmptyState('No data for this chart.')],
      );
    }
    final bars = kmBars(s, series, imp);
    final stats = chartStats(s, series, imp);
    final note = chartNote(s, series, imp);
    return WpPage(
      title: series.title,
      children: [
        ActivityChart(
          series: series,
          cursor: _cursor,
          distances: s.charts.distanceM,
          imperial: imp,
          height: 180,
          axis: true,
          yLabels: true,
        ),
        const SizedBox(height: Sp.m),
        Container(
          padding: const EdgeInsets.all(Sp.l),
          decoration: context.wp.card(),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (label, value, unit) in stats)
                Expanded(child: StatTile(label, value, unit: unit)),
            ],
          ),
        ),
        if (bars.length > 1) ...[
          SectionHeader(imp ? 'Each mile' : 'Each kilometre'),
          KmBars(
            bars: bars,
            color: series.color,
            higherIsBetter: series.key != 'hr',
          ),
        ],
        if (series.key == 'hr' && widget.zones != null) ...[
          const SectionHeader('Time in each zone'),
          widget.zones!,
        ],
        if (note != null) ...[
          const SizedBox(height: Sp.l),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(WpIcons.chart, size: 18, color: context.wp.positive),
              const SizedBox(width: Sp.s),
              Expanded(child: Text(note)),
            ],
          ),
        ],
        const SizedBox(height: Sp.l),
        Text(
          'Drag across the chart to read any moment.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}

/// One bar per kilometre (or mile): the average of the series over it, and how it reads.
class KmBar {
  const KmBar(this.index, this.value, this.label);
  final int index;
  final double value;
  final String label;
}

/// The series averaged over each whole kilometre (mile) of distance, from the chart samples
/// (pace uses each split's own time, which is exact).
List<KmBar> kmBars(ActivitySummary s, ChartSeries series, bool imp) {
  final step = imp ? 1609.344 : 1000.0;
  if ((series.key == 'pace' || series.key == 'speed') &&
      !imp &&
      s.splitsKm.isNotEmpty) {
    return [
      for (final sp in s.splitsKm)
        if (sp.distanceM >= 900 && sp.timeS > 0)
          KmBar(
            sp.index,
            sp.distanceM / sp.timeS,
            series.format(sp.distanceM / sp.timeS),
          ),
    ];
  }
  final d = s.charts.distanceM;
  final v = series.values;
  if (d.length != v.length || d.isEmpty) return const [];
  final sums = <int, (double, int)>{};
  for (var i = 0; i < d.length; i++) {
    final x = v[i];
    if (x == null) continue;
    final k = (d[i] / step).floor();
    final (sum, n) = sums[k] ?? (0.0, 0);
    sums[k] = (sum + x, n + 1);
  }
  final full = (d.last / step).floor();
  return [
    for (var k = 0; k < full; k++)
      if (sums[k] != null)
        KmBar(
          k + 1,
          sums[k]!.$1 / sums[k]!.$2,
          series.format(sums[k]!.$1 / sums[k]!.$2),
        ),
  ];
}

/// The three numbers under the big chart.
List<(String, String, String?)> chartStats(
  ActivitySummary s,
  ChartSeries series,
  bool imp,
) {
  final real = series.values.whereType<double>().toList();
  final hi = real.reduce(math.max), lo = real.reduce(math.min);
  (String, String?) split(String t) {
    final parts = t.split(' ');
    return (parts.first, parts.length > 1 ? parts.sublist(1).join(' ') : null);
  }

  switch (series.key) {
    case 'pace':
    case 'speed':
      final bars = kmBars(s, series, imp);
      if (bars.length > 1) {
        final fast = bars.reduce((a, b) => a.value >= b.value ? a : b);
        final slow = bars.reduce((a, b) => a.value <= b.value ? a : b);
        final f = split(fast.label), w = split(slow.label);
        final u = imp ? 'mile' : 'km';
        return [
          (
            'Average',
            series.headline,
            series.headlineUnit.replaceFirst('avg ', ''),
          ),
          ('Fastest $u', f.$1, f.$2),
          ('Slowest $u', w.$1, w.$2),
        ];
      }
      final top = split(series.format(hi));
      return [
        (
          'Average',
          series.headline,
          series.headlineUnit.replaceFirst('avg ', ''),
        ),
        ('Best', top.$1, top.$2),
        ('Moving', clock(s.movingS), null),
      ];
    case 'elevation':
      final h = split(elevation(hi, imp));
      final down = split(elevation(s.elevationLossM, imp));
      return [
        ('Climb', series.headline, imp ? 'ft' : 'm'),
        ('Descent', down.$1, down.$2),
        ('Highest', h.$1, h.$2),
      ];
    default:
      final a = series.average == null
          ? null
          : split(series.format(series.average!));
      final h = split(series.format(hi)), l = split(series.format(lo));
      return [
        ('Average', a?.$1 ?? '--', a?.$2),
        ('Highest', h.$1, h.$2),
        ('Lowest', l.$1, l.$2),
      ];
  }
}

/// One plain sentence about the chart, only when it says something true and useful.
String? chartNote(ActivitySummary s, ChartSeries series, bool imp) {
  final v = series.values;
  final d = s.charts.distanceM;
  if (v.length < 4 || d.length != v.length) return null;
  final mid = d.last / 2;
  double? avg(bool first) {
    var sum = 0.0, n = 0;
    for (var i = 0; i < v.length; i++) {
      final x = v[i];
      if (x == null || (d[i] < mid) != first) continue;
      sum += x;
      n++;
    }
    return n == 0 ? null : sum / n;
  }

  final a = avg(true), b = avg(false);
  if (a == null || b == null) return null;
  switch (series.key) {
    case 'pace':
      final unitM = imp ? 1609.344 : 1000.0;
      final secs = (unitM / a - unitM / b).round();
      if (secs.abs() < 3) return 'You kept an even pace through both halves.';
      final per = imp ? 'mile' : 'km';
      return secs > 0
          ? 'The second half was $secs s per $per faster than the first.'
          : 'The second half was ${-secs} s per $per slower than the first.';
    case 'hr':
      final diff = (b - a).round();
      if (diff.abs() < 3) {
        return 'Your heart rate held steady from start to finish.';
      }
      return diff > 0
          ? 'Your heart rate was $diff bpm higher in the second half.'
          : 'Your heart rate was ${-diff} bpm lower in the second half.';
    case 'elevation':
      var at = 0;
      for (var i = 1; i < v.length; i++) {
        if ((v[i] ?? -1e9) > (v[at] ?? -1e9)) at = i;
      }
      final km = imp ? d[at] / 1609.344 : d[at] / 1000;
      return 'The highest point was at ${km.toStringAsFixed(1)} ${distanceUnit(imp)}.';
    default:
      return null;
  }
}

/// Bars for each kilometre, the best one in full colour.
class KmBars extends StatelessWidget {
  const KmBars({
    super.key,
    required this.bars,
    required this.color,
    this.higherIsBetter = true,
  });
  final List<KmBar> bars;
  final Color color;
  final bool higherIsBetter;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final values = bars.map((b) => b.value).toList();
    final hi = values.reduce(math.max), lo = values.reduce(math.min);
    final best = higherIsBetter ? hi : lo;
    // Bars start a little below the lowest value so differences show.
    final floor = lo - (hi - lo) * 0.6 - 1e-9;
    return Container(
      padding: const EdgeInsets.fromLTRB(Sp.m, Sp.l, Sp.m, Sp.s),
      decoration: c.card(),
      child: SizedBox(
        height: 120,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (final b in bars)
              Expanded(
                child: Semantics(
                  label: '${b.index}: ${b.label}',
                  excludeSemantics: true,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Flexible(
                          child: FractionallySizedBox(
                            heightFactor: hi == floor
                                ? 1
                                : ((b.value - floor) / (hi - floor)).clamp(
                                    0.05,
                                    1.0,
                                  ),
                            child: Container(
                              decoration: BoxDecoration(
                                color: b.value == best
                                    ? color
                                    : color.withValues(alpha: 0.4),
                                borderRadius: const BorderRadius.vertical(
                                  top: Radius.circular(6),
                                  bottom: Radius.circular(3),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '${b.index}',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: c.inkMuted,
                            fontFeatures: wpTabular,
                          ),
                        ),
                      ],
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
