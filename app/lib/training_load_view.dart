import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;

import 'package:material_ui/material_ui.dart';

import 'body_sheet.dart';
import 'deps.dart';
import 'design/components.dart';
import 'design/motion.dart';
import 'design/wp_layout.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_overlays.dart';
import 'design/wp_stats.dart';
import 'detail.dart' show DetailPage;
import 'models.dart';
import 'theme.dart';
import 'training_load.dart';
import 'weeks.dart';

// Training load in plain words (ADR 0022, after ADR 0016 and 0018): the word and a sentence in
// easy time, your weeks as bars against your usual range, the five-step scale, and, folded away,
// the fitness and fatigue lines and how it is all worked out.

/// Training load on Progress: the word, the sentence, your last six weeks against your usual
/// range, and three numbers in time. Tapping it opens [TrainingLoadPage].
class TrainingLoadCard extends StatelessWidget {
  const TrainingLoadCard({super.key, required this.load, required this.onTap});
  final TrainingLoad load;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final t = load.today;
    final state = LoadState.forDay(t);
    final weeks = loadWeeks(load, count: 6);
    return Semantics(
      button: true,
      label:
          'Training load. ${load.learning ? 'Still settling' : state.word}. ${loadLine(load)} Last 7 days ${easyTime(t.fatigue * 7)}, your usual week ${easyTime(math.max(t.fitness, LoadDay.baseLoad) * 7)}, against usual ${changeText(load)}.',
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: c.surface,
        shape: RoundedRectangleBorder(
          side: BorderSide(color: c.contour),
          borderRadius: BorderRadius.circular(Rad.card),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  load.learning ? 'Still settling' : state.word,
                  style: TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                    color: c.ink,
                  ),
                ),
                Text(
                  loadLine(load),
                  style: TextStyle(fontSize: 15, color: c.inkMuted),
                ),
                if (load.mostlyEstimated && !load.learning) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Mostly estimated: few workouts had heart rate.',
                    style: TextStyle(fontSize: 13, color: c.inkMuted),
                  ),
                ],
                if (weeks.length >= 2) ...[
                  const SizedBox(height: 14),
                  // No usual range until there is a usual to speak of.
                  LoadWeekBars(weeks: weeks, height: 72, band: !load.learning),
                ],
                const SizedBox(height: 12),
                _numbers(load),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The three numbers, in time: the last 7 days, your usual week, and the change.
Widget _numbers(TrainingLoad load) => WpStatRow(rule: true, [
  WpStat('Last 7 days', easyTime(load.today.fatigue * 7)),
  // Under 2 h 20 a week, the usual week is counted as 2 h 20 (as "vs usual" is).
  WpStat(
    'Usual week',
    easyTime(math.max(load.today.fitness, LoadDay.baseLoad) * 7),
  ),
  WpStat('vs usual', changeText(load)),
]);

/// Recent against your usual, with its sign (plus is more) and a real minus sign: "+21%", "0%",
/// "−12%"; ">+200%" past that (the word already says a big jump); a dash while settling or
/// light.
String changeText(TrainingLoad load) {
  final p = load.changeShown;
  if (p == null) return '–';
  final r = p.round();
  if (r > 200) return '>+200%';
  return r > 0 ? '+$r%' : (r < 0 ? '−${-r}%' : '0%');
}

/// The sentence under the word, in easy time, then what to do: "About 4 h 10 of effort in the
/// last 7 days. Your usual week is 3 h 50, so this is 9% more. Training and rest in balance."
String loadLine(TrainingLoad load) {
  if (load.learning) return load.settlingHint;
  final t = load.today;
  final state = LoadState.forDay(t);
  final recent =
      'About ${easyTime(t.fatigue * 7)} of effort in the last 7 days.';
  final p = load.changeShown;
  if (p == null) return '$recent ${state.hint}';
  final usual = 'Your usual week is ${easyTime(t.fitness * 7)}';
  final r = p.round();
  // Under the base, the change is counted from 2 h 20 a week, not from the usual shown.
  final String compare;
  if (t.fitness < LoadDay.baseLoad) {
    // Under the base the change is measured from 2 h 20, the least a usual week counts as. Say
    // that instead of the smaller usual, so the words, the number and the chart agree.
    compare = r.abs() <= 2
        ? 'That is about the same as 2 h 20, the least a usual week counts as.'
        : 'That is ${r.abs()}% ${r > 0 ? 'more' : 'less'} than 2 h 20, the least a usual week counts as.';
  } else if (r >= 100) {
    compare = '$usual, so this is ${_one((p + 100) / 100)} times as much.';
  } else if (r.abs() <= 2) {
    compare = '$usual, so this is about the same.';
  } else {
    compare = '$usual, so this is ${r.abs()}% ${r > 0 ? 'more' : 'less'}.';
  }
  return '$recent $compare ${state.hint}';
}

/// One decimal, without a trailing ".0": "2.4", "3".
String _one(double v) {
  final t = v.toStringAsFixed(1);
  return t.endsWith('.0') ? t.substring(0, t.length - 2) : t;
}

/// Points a day as time a week, in easy minutes: "about 1.5 easy hours a week".
String weeklyWords(double perDay) {
  final minutes = perDay * 7;
  if (minutes < 55) {
    final m = (minutes / 5).round() * 5;
    return m == 0 ? 'no time a week' : 'about $m easy minutes a week';
  }
  final h = (minutes / 30).round() / 2;
  return 'about ${_one(h)} easy ${h == 1 ? 'hour' : 'hours'} a week';
}

/// An activity's load in words: "Load 64, about 1 easy hour".
String activityLoadWords(ActivityLoad l) {
  final v = l.value.round();
  final m = (l.value / 5).round() * 5;
  final time = m < 55
      ? 'about ${math.max(5, m)} easy minutes'
      : weeklyWords(l.value / 7).replaceAll(' a week', '');
  return 'Load $v, $time';
}

/// Where a workout's load came from, in words.
String basisWords(ActivityLoad l, int? effort) => switch (l.basis) {
  LoadBasis.heartRate => 'from heart rate',
  LoadBasis.effort => 'from how hard you said (${effort ?? '-'} of 10)',
  LoadBasis.estimate =>
    l.paced ? 'estimated from time and pace' : 'estimated from time and sport',
};

const _short = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', //
  'Nov', 'Dec',
];

/// "Oct 28".
String _dayWords(DateTime d) => '${_short[d.month - 1]} ${d.day}';

/// "This week so far", "Last week" or "Week of Oct 27".
String loadWeekTitle(LoadWeek w, DateTime today) {
  if (w.current) return 'This week so far';
  final last = Weeks.start(DateTime(today.year, today.month, today.day - 7));
  if (w.start == last) return 'Last week';
  return 'Week of ${_dayWords(w.start)}';
}

/// What a week was, in a sentence: "4 h 10 of easy effort, 9% more than your usual 3 h 50."
String loadWeekLine(LoadWeek w) {
  final done = easyTime(w.load);
  final floor = w.fitness < LoadDay.baseLoad;
  if (w.current) {
    return floor
        ? '$done so far. A usual week counts as at least 2 h 20.'
        : '$done so far. Your usual week is ${easyTime(w.usual)}.';
  }
  final c = w.changePercent!.round();
  if (w.state == LoadState.light) {
    return '$done of easy effort. Under 2 h 20 a week counts as light.';
  }
  final how = c.abs() <= 2
      ? 'about the same as'
      : '${c.abs()}% ${c > 0 ? 'more than' : 'less than'}';
  return floor
      ? '$done of easy effort, $how 2 h 20, the least a usual week counts as.'
      : '$done of easy effort, $how your usual ${easyTime(w.usual)}.';
}

/// Your weeks as bars of easy time, with your usual week as a dashed line across them. Dates
/// sit under the bars and the line is named, with its time, at its right end, so the chart reads
/// on its own. With [onSelect], each bar can be tapped and the picked week's time shows above
/// it; [axis] adds hour lines.
class LoadWeekBars extends StatelessWidget {
  const LoadWeekBars({
    super.key,
    required this.weeks,
    this.selected,
    this.onSelect,
    this.height = 180,
    this.axis = false,
    this.today,
    this.band = true,
  });
  final List<LoadWeek> weeks;

  /// Draws your usual week as a line, named at its end.
  final bool band;
  final int? selected;
  final ValueChanged<int>? onSelect;
  final double height;
  final bool axis;
  final DateTime? today;

  /// The hour lines: every 1, 2, 5 or 10 hours, at most four of them.
  static double step(double topHours) {
    for (final s in [1.0, 2.0, 5.0, 10.0, 20.0]) {
      if (topHours / s <= 4) return s;
    }
    return 50;
  }

  /// Under a bar: "This week" for the week under way, else the Monday it began ("Oct 6").
  static String dateLabel(LoadWeek w) =>
      w.current ? 'This week' : _dayWords(w.start);

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final n = weeks.length;
    final topPoints = weeks.fold<double>(
      60,
      (m, w) => math.max(m, math.max(w.load, band ? w.usedTo : 0)),
    );
    // Head room over the tallest bar, for the picked week's time.
    final topHours = topPoints / 60 * (onSelect != null ? 1.25 : 1.15);
    final s = step(topHours);
    final scale = (topHours / s).ceil() * s * 60;
    final labelStyle = TextStyle(
      fontSize: 11,
      color: c.inkMuted,
      fontFeatures: wpTabular,
    );
    // Solid, not see-through: what is behind (the card or the page) mixed in once, so nothing
    // drawn over the bars changes their colour.
    final back = axis ? c.paper : c.surface;
    final dim = Color.alphaBlend(c.primary.withValues(alpha: 0.38), back);
    final now = today ?? DateTime.now();
    final left = axis ? 34.0 : 0.0;
    final right = band && n > 0 ? 56.0 : 0.0;
    double barTop(LoadWeek w) =>
        height - (w.load / scale).clamp(0.0, 1.0) * height;

    Widget bar(int i) {
      final w = weeks[i];
      // The week picked (on the card, this week) in the full colour, the rest softer. No words
      // or outlines on the bars.
      final strong = onSelect == null ? w.current : selected == i;
      return Align(
        alignment: Alignment.bottomCenter,
        child: LayoutBuilder(
          builder: (context, box) => Container(
            width: math.min(box.maxWidth, 44),
            height: math.max(w.load > 0 ? 3 : 0, height - barTop(w)),
            decoration: BoxDecoration(
              color: strong ? c.primary : dim,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(6),
                bottom: Radius.circular(2),
              ),
            ),
          ),
        ),
      );
    }

    final barRow = Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < n; i++)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: onSelect == null
                  ? bar(i)
                  : Semantics(
                      button: true,
                      selected: selected == i,
                      label:
                          '${loadWeekTitle(weeks[i], now)}. ${loadWeekLine(weeks[i])}${weeks[i].state == null ? '' : ' ${weeks[i].state!.word}.'}',
                      excludeSemantics: true,
                      onTap: () => onSelect!(i),
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onSelect!(i),
                        child: bar(i),
                      ),
                    ),
            ),
          ),
      ],
    );

    return ExcludeSemantics(
      excluding: onSelect == null,
      child: LayoutBuilder(
        builder: (context, box) {
          final width = box.maxWidth;
          final slot = n == 0 ? 0.0 : (width - left - right) / n;
          double mid(int i) => left + (i + 0.5) * slot;
          final pick = onSelect != null ? selected : null;
          final usualY = n == 0
              ? 0.0
              : height - (weeks.last.usedTo / scale).clamp(0.0, 1.0) * height;
          final chart = SizedBox(
            height: height,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                if (axis)
                  for (var v = 0.0; v <= scale + 1; v += s * 60)
                    Positioned(
                      left: 0,
                      right: right,
                      bottom: v / scale * height - 7,
                      child: ExcludeSemantics(
                        child: Row(
                          children: [
                            SizedBox(
                              width: left - 6,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerRight,
                                child: Text(
                                  v == 0 ? '0' : '${(v / 60).round()} h',
                                  style: labelStyle,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Container(height: 1, color: c.contour),
                            ),
                          ],
                        ),
                      ),
                    )
                else
                  Positioned(
                    left: 0,
                    right: right,
                    bottom: 0,
                    child: Container(height: 1, color: c.contour),
                  ),
                Positioned(
                  left: left,
                  right: right,
                  top: 0,
                  bottom: 0,
                  child: barRow,
                ),
                if (band && n > 0) ...[
                  Positioned(
                    left: left,
                    right: right,
                    top: 0,
                    bottom: 0,
                    child: IgnorePointer(
                      child: ExcludeSemantics(
                        child: CustomPaint(
                          painter: _UsualLinePainter(
                            [for (final w in weeks) w.usedTo],
                            scale: scale,
                            color: c.ink.withValues(alpha: 0.75),
                            onBar: back,
                            loads: [for (final w in weeks) w.load],
                            strong: onSelect == null
                                ? weeks.lastIndexWhere((w) => w.current)
                                : selected,
                          ),
                        ),
                      ),
                    ),
                  ),
                  // The line's name and time at its end, beside the bars, never over them.
                  Positioned(
                    right: 0,
                    width: right - 6,
                    top: (usualY - 15).clamp(-6.0, math.max(-6.0, height - 24)),
                    child: ExcludeSemantics(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Usual',
                              style: labelStyle.copyWith(
                                fontWeight: FontWeight.w700,
                                color: c.ink,
                              ),
                            ),
                            Text(
                              easyTime(weeks.last.usedTo),
                              style: labelStyle,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
                // The picked week's time, just above its bar.
                if (pick != null && pick >= 0 && pick < n)
                  Positioned(
                    left: mid(pick) - 40,
                    width: 80,
                    bottom: height - barTop(weeks[pick]) + 6,
                    child: ExcludeSemantics(
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: c.ink,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            easyTime(weeks[pick].load),
                            maxLines: 1,
                            style: labelStyle.copyWith(
                              fontWeight: FontWeight.w700,
                              color: back,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          );
          // Dates under the bars: every week when there is room, else every second or third,
          // counted back from this week so it is always named.
          final every = slot <= 0 ? 1 : math.max(1, (58 / slot).ceil());
          final labelHeight = MediaQuery.textScalerOf(context).scale(11) * 1.5;
          final dates = SizedBox(
            height: labelHeight,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                for (var i = n - 1; i >= 0; i -= every)
                  Builder(
                    builder: (context) {
                      final room = every * slot;
                      final from = (mid(i) - room / 2).clamp(0.0, width);
                      final to = (mid(i) + room / 2).clamp(0.0, width);
                      final on = pick == i;
                      return Positioned(
                        left: from,
                        width: math.max(0.0, to - from),
                        top: 0,
                        bottom: 0,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            dateLabel(weeks[i]),
                            maxLines: 1,
                            style: labelStyle.copyWith(
                              fontWeight: on
                                  ? FontWeight.w700
                                  : FontWeight.w400,
                              color: on ? c.ink : c.inkMuted,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [chart, const SizedBox(height: 6), dates],
          );
        },
      ),
    );
  }
}

/// The days a chart shows: the last [most], or since the first activity when that is more
/// recent (never under two weeks), so a new log is not a long flat line.
List<LoadDay> _shown(TrainingLoad load, int most) {
  final n = math.min(most, math.max(14, load.historyDays));
  return load.days.sublist(math.max(0, load.days.length - n));
}

/// Fitness (green) and fatigue (ink) over [days], with today at the right end. With [readable],
/// point lines with numbers, the lines named at their ends, and a drag reads any day.
class LoadChart extends StatefulWidget {
  const LoadChart({super.key, required this.days, this.readable = false});
  final List<LoadDay> days;
  final bool readable;

  @override
  State<LoadChart> createState() => _LoadChartState();
}

class _LoadChartState extends State<LoadChart> {
  int? _at;

  void _read(Offset p, double width) {
    final n = widget.days.length;
    if (n < 2) return;
    final i =
        ((p.dx - _LoadPainter.gutter) /
                (width - _LoadPainter.gutter - _LoadPainter.ends) *
                (n - 1))
            .round()
            .clamp(0, n - 1);
    if (i != _at) setState(() => _at = i);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final days = widget.days;
    final painter = _LoadPainter(
      days,
      fitness: c.primary,
      fatigue: c.inkMuted,
      grid: c.contour,
      label: c.inkMuted,
      readable: widget.readable,
      at: _at,
      cursor: c.ink,
    );
    if (!widget.readable) {
      return ExcludeSemantics(
        child: CustomPaint(size: Size.infinite, painter: painter),
      );
    }
    final d = _at == null || days.isEmpty ? null : days[_at!];
    final last = days.isEmpty ? null : days.last;
    final read = d == null
        ? last == null
              ? ''
              : 'Today · Fitness ${last.fitness.round()} · Fatigue ${last.fatigue.round()}'
        : '${_dayWords(d.day)} · Fitness ${d.fitness.round()} · Fatigue ${d.fatigue.round()}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          liveRegion: true,
          child: Text(
            read,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: c.ink,
              fontFeatures: wpTabular,
            ),
          ),
        ),
        const SizedBox(height: Sp.s),
        LayoutBuilder(
          builder: (context, box) => GestureDetector(
            onHorizontalDragStart: (e) => _read(e.localPosition, box.maxWidth),
            onHorizontalDragUpdate: (e) => _read(e.localPosition, box.maxWidth),
            onHorizontalDragEnd: (_) => setState(() => _at = null),
            onTapDown: (e) => _read(e.localPosition, box.maxWidth),
            child: Semantics(
              label:
                  'Fitness and fatigue over ${days.length} days. Today fitness ${last?.fitness.round() ?? 0}, fatigue ${last?.fatigue.round() ?? 0}.',
              excludeSemantics: true,
              child: CustomPaint(
                size: Size(box.maxWidth, 180),
                painter: painter,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _LoadPainter extends CustomPainter {
  _LoadPainter(
    this.days, {
    required this.fitness,
    required this.fatigue,
    required this.grid,
    required this.label,
    required this.cursor,
    this.readable = false,
    this.at,
  });
  final List<LoadDay> days;
  final Color fitness;
  final Color fatigue;
  final Color grid;
  final Color label;
  final Color cursor;
  final bool readable;
  final int? at;

  /// Room for the point numbers on the left and the line names on the right.
  static const gutter = 26.0;
  static const ends = 58.0;

  void _text(
    Canvas canvas,
    String s,
    Offset at,
    Color color, {
    bool right = false,
    FontWeight w = FontWeight.w400,
  }) {
    final tp = TextPainter(
      text: TextSpan(
        text: s,
        style: TextStyle(fontSize: 11, color: color, fontWeight: w),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(
      canvas,
      Offset(right ? at.dx - tp.width : at.dx, at.dy - tp.height / 2),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (days.length < 2) return;
    final top = days.fold(
      1.0,
      (m, d) => math.max(m, math.max(d.fitness, d.fatigue)),
    );
    final left = readable ? gutter : 0.0;
    final right = readable ? size.width - ends : size.width;
    final stepV = top <= 40 ? 10.0 : (top <= 100 ? 20.0 : 50.0);
    final scale = readable ? (top * 1.08 / stepV).ceil() * stepV : top * 1.08;
    double x(int i) => left + (right - left) * i / (days.length - 1);
    double y(double v) => size.height - 3 - (size.height - 6) * v / scale;
    final line = Paint()
      ..color = grid
      ..strokeWidth = 1;
    if (readable) {
      for (var v = 0.0; v <= scale + 0.1; v += stepV) {
        canvas.drawLine(Offset(left, y(v)), Offset(right, y(v)), line);
        _text(
          canvas,
          '${v.round()}',
          Offset(left - 6, y(v)),
          label,
          right: true,
        );
      }
    } else {
      canvas.drawLine(
        Offset(0, size.height - 1),
        Offset(size.width, size.height - 1),
        line,
      );
    }
    Path path(double Function(LoadDay) v) {
      final p = Path()..moveTo(x(0), y(v(days.first)));
      for (var i = 1; i < days.length; i++) {
        p.lineTo(x(i), y(v(days[i])));
      }
      return p;
    }

    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(path((d) => d.fatigue), stroke..color = fatigue);
    canvas.drawPath(
      path((d) => d.fitness),
      stroke
        ..color = fitness
        ..strokeWidth = 3,
    );
    // Today.
    canvas.drawCircle(
      Offset(x(days.length - 1), y(days.last.fitness)),
      4.5,
      Paint()..color = fitness,
    );
    if (readable) {
      // The names at the line ends, kept apart when the lines end close together.
      var fy = y(days.last.fitness), ay = y(days.last.fatigue);
      if ((fy - ay).abs() < 14) {
        if (fy <= ay) {
          fy -= 7;
          ay += 7;
        } else {
          fy += 7;
          ay -= 7;
        }
      }
      _text(
        canvas,
        'Fitness',
        Offset(right + 8, fy),
        fitness,
        w: FontWeight.w700,
      );
      _text(
        canvas,
        'Fatigue',
        Offset(right + 8, ay),
        label,
        w: FontWeight.w700,
      );
      final i = at;
      if (i != null) {
        canvas.drawLine(
          Offset(x(i), 0),
          Offset(x(i), size.height),
          Paint()
            ..color = cursor.withValues(alpha: 0.6)
            ..strokeWidth = 1.5,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_LoadPainter old) =>
      old.days != days ||
      old.fitness != fitness ||
      old.fatigue != fatigue ||
      old.grid != grid ||
      old.at != at ||
      old.readable != readable;
}

/// Training load in full: the word and sentence, where you are on the scale, your weeks (tap one
/// to see it), your usual week, what the words mean, and folded away the lines and how it is
/// worked out.
class TrainingLoadPage extends StatefulWidget {
  const TrainingLoadPage({
    super.key,
    required this.deps,
    required this.items,
    required this.now,
  });
  final AppDeps deps;
  final List<LogItem> items;
  final DateTime now;

  static String sourceWords(MaxHr m) => switch (m.source) {
    MaxHrSource.yours => 'Set by you',
    MaxHrSource.recorded => 'The highest you recorded this year',
    MaxHrSource.age => 'Estimated from your age',
    MaxHrSource.standard => 'A standard value until you record with heart rate',
  };

  @override
  State<TrainingLoadPage> createState() => _TrainingLoadPageState();
}

class _TrainingLoadPageState extends State<TrainingLoadPage> {
  int? _week;
  bool _lines = false;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.deps.settings,
    builder: (context, _) {
      final c = context.wp;
      final now = widget.now;
      final load = TrainingLoad.of(
        widget.items,
        now,
        widget.deps.settings.body,
      );
      final t = load.today;
      final state = LoadState.forDay(t);
      final weeks = loadWeeks(load);
      final int pick = (_week ?? weeks.length - 1)
          .clamp(0, math.max(0, weeks.length - 1))
          .toInt();
      final week = weeks.isEmpty ? null : weeks[pick];
      final inWeek = week == null
          ? const <LogItem>[]
          : ([
              for (final i in widget.items)
                if (load.loads[i.id] != null &&
                    !DateTime.fromMillisecondsSinceEpoch(i.summary.startMs)
                        .isBefore(week.start) &&
                    DateTime.fromMillisecondsSinceEpoch(i.summary.startMs)
                        .isBefore(
                          DateTime(
                            week.start.year,
                            week.start.month,
                            week.start.day + 7,
                          ),
                        ))
                  i,
            ]..sort((a, b) => b.summary.startMs.compareTo(a.summary.startMs)));
      final body = TextStyle(fontSize: 15, height: 1.4, color: c.inkMuted);
      final caption = TextStyle(fontSize: 13, height: 1.35, color: c.inkMuted);
      final cardTitle = TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w700,
        color: c.ink,
      );
      return WpPage(
        title: 'Training load',
        children: [
          Text(
            load.learning ? 'Still settling' : state.word,
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w700,
              color: c.ink,
            ),
          ),
          const SizedBox(height: Sp.xs),
          Text(loadLine(load), style: body),
          if (load.mostlyEstimated && !load.learning) ...[
            const SizedBox(height: Sp.s),
            Text(
              'Mostly estimated: few workouts had heart rate. A heart-rate sensor makes it closer.',
              style: caption,
            ),
          ],
          if (load.changeShown != null) ...[
            const SizedBox(height: Sp.l),
            Text(
              'You are here: ${_hereWords(load)}',
              style: body.copyWith(fontWeight: FontWeight.w700, color: c.ink),
            ),
            const SizedBox(height: Sp.s),
            LoadScale(state: state),
          ],
          if (weeks.length >= 2) ...[
            const WpGroupLabel('Your weeks'),
            Text(
              'Each bar is one week. The taller it is, the more effort you put in, counted in easy hours: an hour run hard counts as about three. Tap a bar to see that week.',
              style: caption,
            ),
            const SizedBox(height: Sp.m),
            LoadWeekBars(
              weeks: weeks,
              selected: pick,
              onSelect: (i) => setState(() => _week = i),
              axis: true,
              today: now,
              band: !load.learning,
            ),
            if (week != null) ...[
              const SizedBox(height: Sp.m),
              _WeekCard(
                deps: widget.deps,
                week: week,
                now: now,
                items: inWeek,
                load: load,
              ),
            ],
          ],
          const SizedBox(height: Sp.l),
          WpCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Your usual week: ${easyTime(math.max(t.fitness, LoadDay.baseLoad) * 7)}',
                  style: cardTitle,
                ),
                const SizedBox(height: Sp.xs),
                Text(
                  'Your average over the last six weeks, with harder minutes counting more: a hard minute counts as three easy ones. It changes slowly, and higher means fitter.',
                  style: body,
                ),
                if (t.fitness < LoadDay.baseLoad) ...[
                  const SizedBox(height: Sp.s),
                  Text(
                    'Your average is ${easyTime(t.fitness * 7)}, but a usual week counts as at least 2 h 20, so a few short sessions never read as a big jump.',
                    style: body,
                  ),
                ],
              ],
            ),
          ),
          const WpGroupLabel('More about it'),
          WpGroup([
            WpGroupRow(
              'What the words mean',
              subtitle: 'Rested, Fresh, Steady, Building, Big jump, Light',
              trailing: Icon(WpIcons.chevronRight, color: c.inkMuted),
              onTap: () =>
                  showLoadWords(context, now: load.learning ? null : state),
            ),
          ]),
          const SizedBox(height: Sp.m),
          WpGroup([
            WpGroupRow(
              'Fitness and fatigue lines',
              subtitle: 'The two lines the word comes from, for the curious',
              trailing: AnimatedRotation(
                turns: _lines ? 0.25 : 0,
                duration: WpMotion.of(
                  context,
                  const Duration(milliseconds: 200),
                ),
                child: Icon(WpIcons.chevronRight, color: c.inkMuted),
              ),
              onTap: () => setState(() => _lines = !_lines),
            ),
          ]),
          if (_lines) ...[
            const SizedBox(height: Sp.m),
            LoadChart(days: _shown(load, 84), readable: true),
            const SizedBox(height: Sp.s),
            Text(
              'Fitness is your six-week average, fatigue your last week, in points a day (an easy minute is 1). Drag across the chart to read any day.',
              style: TextStyle(fontSize: 13, color: c.inkMuted),
            ),
          ],
          const SizedBox(height: Sp.m),
          WpGroup([
            WpGroupRow(
              'How it is worked out',
              subtitle: 'Heart rate, your zones, maximum heart rate',
              trailing: Icon(WpIcons.chevronRight, color: c.inkMuted),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => LoadMethodPage(
                    deps: widget.deps,
                    items: widget.items,
                    now: now,
                  ),
                ),
              ),
            ),
          ]),
          const SizedBox(height: Sp.l),
          Text(
            'A guide to help you train steadily, worked out on this phone, not medical advice.',
            style: TextStyle(fontSize: 13, color: c.inkMuted),
          ),
        ],
      );
    },
  );
}

/// "9% more than usual", "4% less than usual", "about the same as usual".
String _hereWords(TrainingLoad load) {
  final p = load.changeShown!;
  final r = p.round();
  if (r.abs() <= 2) return 'about the same as usual';
  if (r > 200) return 'over 3 times your usual';
  return '${r.abs()}% ${r > 0 ? 'more' : 'less'} than usual';
}

/// What each word means, for the list on the page.
String _meaning(LoadState s) => switch (s) {
  LoadState.rested => 'Much less than usual. Fine for a rest or holiday week.',
  LoadState.fresh => 'A little less than usual. Good before a race.',
  LoadState.steady => 'About your usual. Easy to keep up.',
  LoadState.building => 'Up to 30% more than usual. This is how fitness grows.',
  LoadState.bigJump => 'Much more than usual at once. Fine now and then; take an easy day if you feel worn.',
  LoadState.light =>
    'Under 2 h 20 of easy effort a week. More active time helps.',
};

/// What each word means, in a sheet: the six words in order, with the one that fits you now
/// marked. Opened from the Training load page.
Future<void> showLoadWords(BuildContext context, {LoadState? now}) =>
    showWpSheet<void>(
      context,
      tall: true,
      builder: (context) {
        final c = context.wp;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  'What the words mean',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: c.ink,
                  ),
                ),
              ),
              const SizedBox(height: Sp.xs),
              Text(
                'Each word compares your last 7 days with your usual week.',
                style: TextStyle(fontSize: 15, height: 1.4, color: c.inkMuted),
              ),
              const SizedBox(height: Sp.m),
              for (final s in [...LoadState.scale, LoadState.light])
                Semantics(
                  container: true,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: Sp.s,
                          runSpacing: Sp.xs,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              s.word,
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                color: c.ink,
                              ),
                            ),
                            if (s == now) const Pill('You now'),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _meaning(s),
                          style: TextStyle(
                            fontSize: 15,
                            height: 1.4,
                            color: c.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );

/// The week picked on the chart: its title and word, a sentence, and its workouts with their
/// effort in easy time.
class _WeekCard extends StatelessWidget {
  const _WeekCard({
    required this.deps,
    required this.week,
    required this.now,
    required this.items,
    required this.load,
  });
  final AppDeps deps;
  final LoadWeek week;
  final DateTime now;
  final List<LogItem> items;
  final TrainingLoad load;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final word = week.state;
    return Semantics(
      liveRegion: true,
      container: true,
      child: WpCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    loadWeekTitle(week, now),
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: c.ink,
                    ),
                  ),
                ),
                if (word != null) Pill(word.word),
              ],
            ),
            const SizedBox(height: Sp.xs),
            Text(
              loadWeekLine(week),
              style: TextStyle(fontSize: 15, height: 1.4, color: c.inkMuted),
            ),
            if (items.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: Sp.s),
                child: Text(
                  'No activities this week.',
                  style: TextStyle(fontSize: 14, color: c.inkMuted),
                ),
              )
            else
              for (final i in items) _workout(context, i),
          ],
        ),
      ),
    );
  }

  Widget _workout(BuildContext context, LogItem i) {
    final c = context.wp;
    final s = i.summary;
    final l = load.loads[i.id]!;
    final at = DateTime.fromMillisecondsSinceEpoch(s.startMs);
    final time = s.manual || s.movingS <= 0 ? s.elapsedS : s.movingS;
    return InkWell(
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DetailPage(deps: deps, id: i.id),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Icon(sportIcon(s.sport), color: c.inkMuted),
            const SizedBox(width: Sp.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.name,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: c.ink,
                    ),
                  ),
                  Text(
                    '${Weeks.nameOf(at.weekday)}, ${easyTime(time / 60)} · ${basisWords(l, s.effort)}',
                    style: TextStyle(fontSize: 13, color: c.inkMuted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: Sp.s),
            Text(
              easyTime(l.value),
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: c.ink,
                fontFeatures: wpTabular,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// How training load is worked out: the points, the heart rate used, your zones, and what to aim
/// for. Opened from the foot of [TrainingLoadPage].
class LoadMethodPage extends StatelessWidget {
  const LoadMethodPage({
    super.key,
    required this.deps,
    required this.items,
    required this.now,
  });
  final AppDeps deps;
  final List<LogItem> items;
  final DateTime now;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: deps.settings,
    builder: (context, _) {
      final c = context.wp;
      final load = TrainingLoad.of(items, now, deps.settings.body);
      return WpPage(
        title: 'How it is worked out',
        children: [
          Text(
            'Every workout gets points: an easy minute is 1, a moderate one 2, a hard one 3. They come from heart rate when the workout has it, else from how hard you said it was, else from its time, sport and pace. Your usual week is the average of the last six weeks; the last 7 days are compared with it.',
            style: TextStyle(fontSize: 15, color: c.inkMuted),
          ),
          const SizedBox(height: Sp.l),
          const WpGroupLabel('Heart rate'),
          WpGroup([
            WpGroupRow(
              load.recentWorkouts == 0
                  ? 'No workouts in six weeks'
                  : '${load.recentWithHr} of ${load.recentWorkouts} workouts had heart rate',
              subtitle: load.mostlyEstimated
                  ? 'Mostly estimated, so a rough guide. A heart-rate sensor makes it closer.'
                  : 'In the last six weeks',
            ),
            WpGroupRow(
              'Maximum ${load.maxHr.bpm} bpm',
              subtitle: TrainingLoadPage.sourceWords(load.maxHr),
              trailing: WpButton.tonal(
                onPressed: () => showBodySheet(context, deps.settings),
                child: Text(
                  load.maxHr.source == MaxHrSource.yours ? 'Change' : 'Set it',
                ),
              ),
            ),
            WpGroupRow(
              load.zones.usesReserve
                  ? 'Resting ${load.zones.restingHr} bpm'
                  : 'Resting heart rate not set',
              subtitle: load.zones.usesReserve
                  ? 'Your zones use your heart-rate reserve'
                  : 'Setting it makes your zones fit you better',
              trailing: load.zones.usesReserve
                  ? null
                  : WpButton.tonal(
                      onPressed: () => showBodySheet(context, deps.settings),
                      child: const Text('Set it'),
                    ),
            ),
          ]),
          const SizedBox(height: Sp.l),
          const WpGroupLabel('Your zones'),
          WpGroup([
            WpGroupRow(
              'Easy',
              subtitle: 'Counts 1 a minute. Most training belongs here.',
              leading: _ZoneDot(color: zoneColor(context, 1)),
              trailing: _Bpm(
                '${load.zones.easyFrom}–${load.zones.moderateFrom - 1}',
              ),
            ),
            WpGroupRow(
              'Moderate',
              subtitle: 'Counts 2 a minute.',
              leading: _ZoneDot(color: zoneColor(context, 2)),
              trailing: _Bpm(
                '${load.zones.moderateFrom}–${load.zones.hardFrom - 1}',
              ),
            ),
            WpGroupRow(
              'Hard',
              subtitle: 'Counts 3 a minute.',
              leading: _ZoneDot(color: zoneColor(context, 3)),
              trailing: _Bpm('${load.zones.hardFrom}+'),
            ),
          ]),
          Padding(
            padding: const EdgeInsets.only(top: Sp.s, left: Sp.xs),
            child: Text(
              'Below ${load.zones.easyFrom} bpm is light activity and is not counted.',
              style: TextStyle(fontSize: 13, color: c.inkMuted),
            ),
          ),
          const SizedBox(height: Sp.l),
          const WpGroupLabel('What to aim for'),
          WpGroup(const [
            WpGroupRow(
              'A usual week of 2 h 30 or more',
              subtitle: 'About 150 easy minutes a week, close to what health guidelines advise. Raise it a little at a time.',
            ),
            WpGroupRow(
              'Steady or Building most weeks',
              subtitle: 'Up to 30% more than usual. Fresh before a race. A few Big jump days in a hard week are fine; weeks of them are not.',
            ),
          ]),
          const SizedBox(height: Sp.l),
          Text(
            'An estimate worked out on this phone, as a guide and not medical advice.',
            style: TextStyle(fontSize: 13, color: c.inkMuted),
          ),
        ],
      );
    },
  );
}

/// Where your recent days sit, from less than usual to a big jump: the five words in order, the
/// current one marked. Shown only when there is a change to show (not settling, not light).
class LoadScale extends StatelessWidget {
  const LoadScale({super.key, required this.state});
  final LoadState state;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    Widget each(Widget Function(LoadState s, bool on) part) => Row(
      children: [
        for (final s in LoadState.scale) ...[
          if (s != LoadState.scale.first) const SizedBox(width: 4),
          Expanded(child: part(s, s == state)),
        ],
      ],
    );
    return ExcludeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          each(
            (s, on) => Container(
              height: 8,
              decoration: BoxDecoration(
                color: on ? c.secondary : c.contour,
                borderRadius: BorderRadius.circular(4),
              ),
            ),
          ),
          const SizedBox(height: 6),
          each(
            (s, on) => FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                s.word,
                maxLines: 1,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                  color: on ? c.ink : c.inkMuted,
                ),
              ),
            ),
          ),
          const SizedBox(height: 2),
          // Half the width each, so at large text sizes they wrap instead of spilling over.
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  'Less than usual',
                  style: TextStyle(fontSize: 11, color: c.inkMuted),
                ),
              ),
              const SizedBox(width: Sp.m),
              Expanded(
                child: Text(
                  'More than usual',
                  textAlign: TextAlign.end,
                  style: TextStyle(fontSize: 11, color: c.inkMuted),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The colour of a heart-rate zone (0 light, 1 easy, 2 moderate, 3 hard), cool to hot, readable
/// on both themes: the same on charts and on this page.
Color zoneColor(BuildContext context, int zone) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  const light = [
    Color(0xFF7B8794),
    Color(0xFF2F8A5B),
    Color(0xFFB98900),
    Color(0xFFC92F33),
  ];
  const night = [
    Color(0xFF9AA6B2),
    Color(0xFF6CC59A),
    Color(0xFFF2C14E),
    Color(0xFFFF6B6B),
  ];
  return (dark ? night : light)[zone.clamp(0, 3)];
}

class _ZoneDot extends StatelessWidget {
  const _ZoneDot({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 14,
    height: 14,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

class _Bpm extends StatelessWidget {
  const _Bpm(this.range);
  final String range;

  @override
  Widget build(BuildContext context) => Text(
    '$range bpm',
    style: TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w600,
      color: context.wp.ink,
      fontFeatures: wpTabular,
    ),
  );
}

/// An activity's own training load on its page: "Load 64, about 1 easy hour", where it came
/// from, and a way into Training load. Worked out from the whole log (pace is measured against
/// your usual), so it matches the number on the Training load page.
class ActivityLoadRow extends StatefulWidget {
  const ActivityLoadRow({super.key, required this.deps, required this.id});
  final AppDeps deps;
  final String id;

  @override
  State<ActivityLoadRow> createState() => _ActivityLoadRowState();
}

class _ActivityLoadRowState extends State<ActivityLoadRow> {
  late final Future<(List<LogItem>, DateTime)> _items = widget.deps
      .logItems()
      .then((v) => (v, DateTime.now()));

  @override
  Widget build(
    BuildContext context,
  ) => FutureBuilder<(List<LogItem>, DateTime)>(
    future: _items,
    builder: (context, snap) {
      final data = snap.data;
      if (data == null) return const SizedBox.shrink();
      final (items, now) = data;
      final load = TrainingLoad.of(items, now, widget.deps.settings.body);
      final l = load.loads[widget.id];
      final item = items.where((i) => i.id == widget.id).firstOrNull;
      if (l == null || item == null) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: Sp.m),
        child: WpGroup([
          WpGroupRow(
            activityLoadWords(l),
            subtitle:
                '${basisWords(l, item.summary.effort)[0].toUpperCase()}${basisWords(l, item.summary.effort).substring(1)}. One point is one easy minute.',
            icon: WpIcons.chart,
            trailing: Icon(WpIcons.chevronRight, color: context.wp.inkMuted),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) =>
                    TrainingLoadPage(deps: widget.deps, items: items, now: now),
              ),
            ),
          ),
        ]),
      );
    },
  );
}

/// Your usual week as a dashed line across the weeks, over the bars, joined smoothly from week
/// to week. Where it crosses the full-colour bar it turns to the background colour, so it reads
/// there too, with no outline around it.
class _UsualLinePainter extends CustomPainter {
  _UsualLinePainter(
    this.values, {
    required this.scale,
    required this.color,
    required this.onBar,
    this.loads = const [],
    this.strong,
  });
  final List<double> values;
  final double scale;
  final Color color;

  /// The line's colour over the full-colour bar.
  final Color onBar;

  /// Each week's bar, to find where the full-colour one is.
  final List<double> loads;
  final int? strong;

  @override
  void paint(Canvas canvas, Size size) {
    final n = values.length;
    if (n == 0 || scale <= 0) return;
    double x(int i) => size.width * (i + 0.5) / n;
    double y(double v) =>
        size.height - (v / scale).clamp(0.0, 1.0) * size.height;
    final pts = [
      Offset(0, y(values.first)),
      for (var i = 0; i < n; i++) Offset(x(i), y(values[i])),
      Offset(size.width, y(values.last)),
    ];
    final line = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (var i = 1; i < pts.length; i++) {
      final a = pts[i - 1], b = pts[i];
      final mx = (a.dx + b.dx) / 2;
      line.cubicTo(mx, a.dy, mx, b.dy, b.dx, b.dy);
    }
    final dashes = dashed(line);
    Paint pen(Color c) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..color = c;
    final k = strong;
    if (k == null || k < 0 || k >= loads.length || k >= n) {
      canvas.drawPath(dashes, pen(color));
      return;
    }
    // The full-colour bar, laid out as the bars are: 3 px each side, at most 44 wide.
    final slot = size.width / n;
    final w = math.min(math.max(0.0, slot - 6), 44.0);
    final h = math.max(
      loads[k] > 0 ? 3.0 : 0.0,
      (loads[k] / scale).clamp(0.0, 1.0) * size.height,
    );
    final bar = Rect.fromLTWH(x(k) - w / 2, size.height - h, w, h);
    canvas.save();
    canvas.clipPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addRect(bar),
    );
    canvas.drawPath(dashes, pen(color));
    canvas.restore();
    canvas.save();
    canvas.clipRect(bar);
    canvas.drawPath(dashes, pen(onBar));
    canvas.restore();
  }

  /// [path] cut into 6 px dashes with 5 px gaps.
  static Path dashed(Path path) {
    final out = Path();
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 11) {
        out.addPath(m.extractPath(d, math.min(d + 6, m.length)), Offset.zero);
      }
    }
    return out;
  }

  @override
  bool shouldRepaint(_UsualLinePainter old) =>
      old.scale != scale ||
      old.color != color ||
      old.onBar != onBar ||
      old.strong != strong ||
      !listEquals(old.values, values) ||
      !listEquals(old.loads, loads);
}
