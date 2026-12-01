import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'adaptive.dart';
import 'backend.dart';
import 'deps.dart';
import 'design/components.dart';
import 'design/motion.dart';
import 'design/wp_connected.dart';
import 'design/wp_controls.dart';
import 'design/wp_haptics.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'design/wp_press.dart';
import 'diagnostics.dart';
import 'format.dart';
import 'log_weeks.dart';
import 'models.dart';
import 'progress.dart';
import 'theme.dart';

// ---------------------------------------------------------------------------------------------
// Words for amounts
// ---------------------------------------------------------------------------------------------

String _num(double v) {
  if (v >= 1000) {
    final s = v.round().toString();
    return s.replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]},');
  }
  return v < 100 ? v.toStringAsFixed(1) : v.round().toString();
}

/// An amount added by one activity: two decimals under 1, so a short walk is not "+0.0".
String _small(GoalKind k, double v, bool imp) {
  final shown = switch (k) {
    GoalKind.distance => imp ? v / 1609.344 : v / 1000,
    GoalKind.time => v / 3600,
    GoalKind.climb => imp ? v * 3.28084 : v,
    GoalKind.days => v,
  };
  if (k == GoalKind.days || k == GoalKind.climb) {
    return shown.round().toString();
  }
  return shown < 1 ? shown.toStringAsFixed(2) : _num(shown);
}

/// A distance in km or miles, without the unit.
String kmValue(double metres, bool imp) =>
    _num(imp ? metres / 1609.344 : metres / 1000);

/// "2:04" hours and minutes.
String _hm(double seconds) => hoursMinutes(seconds);

String metricValue(ProgressMetric m, double v, bool imp) => switch (m) {
  ProgressMetric.distance => kmValue(v, imp),
  ProgressMetric.time => _hm(v),
  ProgressMetric.climb => _num(imp ? v * 3.28084 : v),
};

String metricUnit(ProgressMetric m, bool imp) => switch (m) {
  ProgressMetric.distance => distanceUnit(imp),
  ProgressMetric.time => 'h',
  ProgressMetric.climb => imp ? 'ft' : 'm',
};

String goalValue(GoalKind k, double v, bool imp) => switch (k) {
  GoalKind.distance => kmValue(v, imp),
  GoalKind.time => _num(v / 3600),
  GoalKind.climb => _num(imp ? v * 3.28084 : v),
  GoalKind.days => v.round().toString(),
};

String goalUnit(GoalKind k, bool imp, {double? value}) => switch (k) {
  GoalKind.distance => distanceUnit(imp),
  GoalKind.time => 'h',
  GoalKind.climb => imp ? 'ft' : 'm',
  GoalKind.days => (value ?? 2).round() == 1 ? 'day' : 'days',
};

String goalTitle(Goal g, DateTime now) => switch (g.period) {
  GoalPeriod.year => '${now.year} goal',
  GoalPeriod.month => '${monthName(now.month)} goal',
  GoalPeriod.week => 'Weekly goal',
};

String _sportsWords(List<String> sports) {
  final names = [for (final s in sports) sportLabelForKey(s).toLowerCase()];
  final words = names.length <= 1
      ? names.join()
      : '${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';
  return words.isEmpty ? '' : '${words[0].toUpperCase()}${words.substring(1)}';
}

// ---------------------------------------------------------------------------------------------
// Small pieces shared by every card
// ---------------------------------------------------------------------------------------------

class _Card extends StatelessWidget {
  const _Card({
    required this.child,
    this.onTap,
    this.onLongPress,
    this.semantics,
    this.padding = const EdgeInsets.fromLTRB(Sp.l, Sp.m, Sp.l, Sp.m),
  });
  final EdgeInsetsGeometry padding;
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final String? semantics;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final box = Container(
      width: double.infinity,
      padding: padding,
      decoration: c.card(radius: Rad.tile),
      child: child,
    );
    if (onTap == null && onLongPress == null) return box;
    return Semantics(
      button: true,
      label: semantics,
      child: WpPress(
        onTap: onTap,
        onLongPress: onLongPress,
        scale: 0.98,
        child: box,
      ),
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text.toUpperCase(),
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w800,
      letterSpacing: 0.8,
      color: context.wp.inkMuted,
    ),
  );
}

class _Head extends StatelessWidget {
  const _Head(this.label, this.trailing);
  final String label;
  final Widget trailing;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: Sp.s,
      runSpacing: Sp.xs,
      children: [_Label(label), trailing],
    ),
  );
}

class _Meta extends StatelessWidget {
  const _Meta(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    maxLines: 1,
    style: TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w700,
      color: context.wp.inkMuted,
      fontFeatures: wpTabular,
    ),
  );
}

enum _Tone { up, down, flat }

class _Delta extends StatelessWidget {
  const _Delta(this.text, this.tone);
  final String text;
  final _Tone tone;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final color = switch (tone) {
      _Tone.up => c.positive,
      _Tone.down => c.danger,
      _Tone.flat => c.inkMuted,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: Sp.s, vertical: 3),
      decoration: BoxDecoration(
        color: Color.alphaBlend(color.withValues(alpha: 0.13), c.surface),
        borderRadius: BorderRadius.circular(Rad.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (tone != _Tone.flat) ...[
            Icon(
              tone == _Tone.up ? WpIcons.trendUp : WpIcons.trendDown,
              size: 13,
              color: color,
            ),
            const SizedBox(width: 3),
          ],
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: color,
                fontFeatures: wpTabular,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class DayDot extends StatelessWidget {
  const DayDot(
    this.state, {
    super.key,
    this.size = 22,
    this.label,
    this.animate = true,
  });
  final DayState state;
  final double size;
  final String? label;
  final bool animate;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final done = state == DayState.done || state == DayState.todayDone;
    final today = state == DayState.today || state == DayState.todayDone;
    Widget dot = CustomPaint(
      size: Size.square(size),
      painter: _DayPainter(
        state: state,
        accent: c.primary,
        ring: c.contour,
        faint: c.surfaceAlt,
      ),
    );
    final d = WpMotion.of(context, const Duration(milliseconds: 380));
    if (done && animate && d > Duration.zero) {
      dot = TweenAnimationBuilder<double>(
        tween: Tween(begin: 0.4, end: 1),
        duration: d,
        curve: Curves.easeOutBack,
        builder: (_, v, child) => Transform.scale(scale: v, child: child),
        child: dot,
      );
    }
    if (label == null) return dot;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        dot,
        const SizedBox(height: 3),
        Text(
          label!,
          style: TextStyle(
            fontSize: 10,
            fontWeight: today ? FontWeight.w900 : FontWeight.w700,
            color: today ? c.primary : c.inkMuted,
          ),
        ),
      ],
    );
  }
}

class _DayPainter extends CustomPainter {
  _DayPainter({
    required this.state,
    required this.accent,
    required this.ring,
    required this.faint,
  });
  final DayState state;
  final Color accent, ring, faint;

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.width / 2;
    final centre = Offset(r, r);
    switch (state) {
      case DayState.done:
      case DayState.todayDone:
        if (state == DayState.todayDone) {
          canvas.drawCircle(
            centre,
            r + 2.6,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.4
              ..color = accent.withValues(alpha: 0.45),
          );
        }
        // The check is cut out of the circle, so it shows whatever is behind.
        canvas.saveLayer(Offset.zero & size, Paint());
        canvas.drawCircle(centre, r, Paint()..color = accent);
        final check = Path()
          ..moveTo(size.width * 0.27, size.height * 0.53)
          ..lineTo(size.width * 0.43, size.height * 0.68)
          ..lineTo(size.width * 0.74, size.height * 0.36);
        canvas.drawPath(
          check,
          Paint()
            ..blendMode = BlendMode.clear
            ..style = PaintingStyle.stroke
            ..strokeWidth = size.width * 0.12
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round,
        );
        canvas.restore();
      case DayState.today:
        canvas.drawCircle(
          centre,
          r - 1.25,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5
            ..color = accent,
        );
      case DayState.missed:
        canvas.drawCircle(
          centre,
          r - 0.75,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = ring,
        );
      case DayState.future:
        canvas.drawCircle(centre, r - 1, Paint()..color = faint);
    }
  }

  @override
  bool shouldRepaint(_DayPainter old) =>
      old.state != state || old.accent != accent;
}

class GoalRing extends StatelessWidget {
  const GoalRing({
    super.key,
    required this.fraction,
    required this.size,
    required this.center,
  });
  final double fraction;
  final double size;
  final Widget center;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final d = WpMotion.of(context, const Duration(milliseconds: 900));
    return SizedBox.square(
      dimension: size,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: d == Duration.zero ? fraction : 0, end: fraction),
        duration: d,
        curve: Curves.easeOutCubic,
        builder: (_, v, child) => CustomPaint(
          painter: _RingPainter(v, c.primary, c.surfaceAlt, size < 70 ? 6 : 9),
          child: child,
        ),
        // The numbers shrink to stay inside the ring at any text size.
        child: Padding(
          padding: EdgeInsets.all(size * 0.17),
          child: Center(
            child: FittedBox(fit: BoxFit.scaleDown, child: center),
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.f, this.fg, this.bg, this.width);
  final double f;
  final Color fg, bg;
  final double width;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(width / 2);
    canvas.drawArc(
      rect,
      0,
      math.pi * 2,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..color = bg,
    );
    if (f > 0) {
      canvas.drawArc(
        rect,
        -math.pi / 2,
        math.pi * 2 * f.clamp(0.0, 1.0),
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..strokeCap = StrokeCap.round
          ..color = fg,
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.f != f || old.fg != fg;
}

// ---------------------------------------------------------------------------------------------
// This week so far against your usual week
// ---------------------------------------------------------------------------------------------

class _Key extends StatelessWidget {
  const _Key(this.first, this.second);
  final String first;
  final String second;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    Widget item(bool dashed, String t) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 14,
          height: 2,
          child: dashed
              ? Row(
                  children: [
                    Expanded(child: Container(color: c.inkMuted)),
                    const SizedBox(width: 3),
                    Expanded(child: Container(color: c.inkMuted)),
                  ],
                )
              : ColoredBox(color: c.primary),
        ),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            t,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: c.inkMuted,
            ),
          ),
        ),
      ],
    );
    return Wrap(
      spacing: Sp.l,
      runSpacing: 4,
      children: [item(false, first), item(true, second)],
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Twelve weeks as bars
// ---------------------------------------------------------------------------------------------

class _Bars extends StatefulWidget {
  const _Bars({
    required this.values,
    required this.usual,
    required this.labels,
    required this.selected,
    required this.onSelect,
  });
  final List<double> values;
  final double usual;
  final List<String> labels;
  final int? selected;
  final ValueChanged<int?> onSelect;

  @override
  State<_Bars> createState() => _BarsState();
}

class _BarsState extends State<_Bars> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this);
  List<double> _from = const [];
  late List<double> _to = widget.values;
  int? _dragging;

  @override
  void initState() {
    super.initState();
    _from = List.filled(widget.values.length, 0);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _run(const Duration(milliseconds: 600)),
    );
  }

  void _run(Duration d) {
    if (!mounted) return;
    final dd = WpMotion.of(context, d);
    if (dd == Duration.zero) {
      _c.value = 1;
      return;
    }
    _c
      ..duration = dd
      ..forward(from: 0);
  }

  @override
  void didUpdateWidget(_Bars old) {
    super.didUpdateWidget(old);
    if (old.values != widget.values) {
      // From where the bars are now to the new heights (a calm change, never a jump).
      final t = Curves.easeOutCubic.transform(_c.value);
      _from = [
        for (var i = 0; i < _to.length; i++) _from[i] + (_to[i] - _from[i]) * t,
      ];
      _to = widget.values;
      _run(const Duration(milliseconds: 420));
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  int _index(double dx, double w) => (dx / w * widget.values.length)
      .floor()
      .clamp(0, widget.values.length - 1);

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) {
            final i = _index(d.localPosition.dx, w);
            WpHaptics.play(WpHaptic.select);
            widget.onSelect(widget.selected == i ? null : i);
          },
          onHorizontalDragStart: (d) {
            _dragging = _index(d.localPosition.dx, w);
            WpHaptics.play(WpHaptic.select);
            widget.onSelect(_dragging);
          },
          onHorizontalDragUpdate: (d) {
            final i = _index(d.localPosition.dx, w);
            if (i != _dragging) {
              _dragging = i;
              WpHaptics.play(WpHaptic.threshold);
              widget.onSelect(i);
            }
          },
          onHorizontalDragEnd: (_) => _dragging = null,
          child: AnimatedBuilder(
            animation: _c,
            builder: (context, _) {
              final t = Curves.easeOutCubic.transform(_c.value);
              final shown = [
                for (var i = 0; i < _to.length; i++)
                  _from[i] + (_to[i] - _from[i]) * t,
              ];
              return CustomPaint(
                size: Size(w, 74),
                painter: _BarsPainter(
                  values: shown,
                  top: math.max(
                    1,
                    [..._to, widget.usual].reduce(math.max) * 1.12,
                  ),
                  usual: widget.usual,
                  labels: widget.labels,
                  selected: widget.selected,
                  accent: c.primary,
                  ink: c.ink,
                  muted: c.inkMuted,
                  surface: c.surface,
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter({
    required this.values,
    required this.top,
    required this.usual,
    required this.labels,
    required this.selected,
    required this.accent,
    required this.ink,
    required this.muted,
    required this.surface,
  });
  final List<double> values;
  final double top;
  final double usual;
  final List<String> labels;
  final int? selected;
  final Color accent, ink, muted, surface;

  @override
  void paint(Canvas canvas, Size size) {
    final n = values.length;
    final h = size.height - 16;
    final bw = size.width / n;
    final cur = n - 1;
    for (var i = 0; i < n; i++) {
      final v = values[i];
      final bh = math.max(v > 0 ? 3.0 : 2.0, (h - 4) * v / top);
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(i * bw + bw * 0.17, h - bh, bw * 0.66, bh),
        const Radius.circular(4),
      );
      final sel = selected;
      Color color = i == cur
          ? accent
          : Color.alphaBlend(accent.withValues(alpha: 0.35), surface);
      if (sel != null) {
        color = i == sel ? ink : color.withValues(alpha: 0.4);
      }
      canvas.drawRRect(
        rect,
        Paint()..color = v > 0 ? color : muted.withValues(alpha: 0.25),
      );
    }
    final y = h - (h - 4) * usual / top;
    final dash = Paint()
      ..color = ink.withValues(alpha: 0.5)
      ..strokeWidth = 1;
    for (var x = 0.0; x < size.width; x += 6) {
      canvas.drawLine(
        Offset(x, y),
        Offset(math.min(x + 3, size.width), y),
        dash,
      );
    }
    for (var i = 0; i < n; i++) {
      final l = labels[i];
      if (l.isEmpty) continue;
      final tp = TextPainter(
        text: TextSpan(
          text: l,
          style: TextStyle(
            fontFamily: wpFontFamily,
            fontFeatures: wpTabular,
            fontSize: 10,
            fontWeight: i == selected || (selected == null && i == cur)
                ? FontWeight.w900
                : FontWeight.w700,
            color: i == selected ? ink : muted,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final cx = (i * bw + bw / 2 - tp.width / 2).clamp(
        0.0,
        size.width - tp.width,
      );
      tp.paint(canvas, Offset(cx, h + 4));
    }
  }

  @override
  bool shouldRepaint(_BarsPainter old) => true;
}

// ---------------------------------------------------------------------------------------------
// Active days
// ---------------------------------------------------------------------------------------------

/// The Log's middle tab: this week against your usual week, your goals, twelve weeks, active
/// days, streak and best week. Sections appear as there is data for them.
/// "On track", "3.2 km ahead of schedule" and so on, as the goal card says it (also on the widget).
String goalPaceText(Goal g, GoalStatus s, bool imp) => _paceWords(g, s, imp).$1;

(String, _Tone) _paceWords(Goal g, GoalStatus s, bool imp) {
  if (g.paused) return ('Paused', _Tone.flat);
  if (s.complete) return ('Done', _Tone.up);
  final a = s.ahead;
  final unit = goalUnit(g.kind, imp, value: a.abs());
  final v = goalValue(g.kind, a.abs(), imp);
  if (g.kind == GoalKind.days ? a.abs() < 0.5 : a.abs() < g.target * 0.01) {
    return ('On track', _Tone.flat);
  }
  return a > 0
      ? ('$v $unit ahead of schedule', _Tone.up)
      : ('$v $unit behind schedule', _Tone.down);
}

class GoalCard extends StatelessWidget {
  const GoalCard({
    super.key,
    required this.goal,
    required this.status,
    required this.imperial,
    required this.now,
    required this.onTap,
    required this.onLongPress,
  });
  final Goal goal;
  final GoalStatus status;
  final bool imperial;
  final DateTime now;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final g = goal, s = status;
    final f = (s.done / g.target).clamp(0.0, 1.0);
    final (words, tone) = _paceWords(g, s, imperial);
    return Opacity(
      opacity: g.paused ? 0.6 : 1,
      child: _Card(
        padding: const EdgeInsets.all(18),
        onTap: onTap,
        onLongPress: onLongPress,
        semantics:
            '${goalTitle(g, now)}: ${goalValue(g.kind, s.done, imperial)} of ${goalValue(g.kind, g.target, imperial)} ${goalUnit(g.kind, imperial)}, $words. Hold for Edit, Pause or Delete.',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        goalTitle(g, now),
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: c.ink,
                        ),
                      ),
                      Text(
                        g.paused ? 'Paused' : _sportsWords(g.sports),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14, color: c.inkMuted),
                      ),
                    ],
                  ),
                ),
                Text(
                  '${(f * 100).floor()}%',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: c.ink,
                    fontFeatures: wpTabular,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 13),
            WpFlatBar(fraction: f),
            const SizedBox(height: 8),
            Text(
              '${goalValue(g.kind, s.done, imperial)} of ${goalValue(g.kind, g.target, imperial)} ${goalUnit(g.kind, imperial, value: g.target)} · $words',
              style: TextStyle(
                fontSize: 14,
                color: c.inkMuted,
                fontFeatures: wpTabular,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> deleteGoal(BuildContext context, AppDeps deps, Goal g) async {
  final ok = await showWpConfirm(
    context,
    title: 'Delete this goal?',
    message: 'Your activities stay; only the goal goes.',
    cancel: 'Keep',
    confirm: 'Delete',
    destructive: true,
  );
  if (ok) {
    WpHaptics.play(WpHaptic.confirm);
    await deps.goals.remove(g.id);
  }
}

class GoalPage extends StatefulWidget {
  const GoalPage({
    super.key,
    required this.deps,
    required this.goalId,
    this.now,
  });
  final AppDeps deps;
  final String goalId;
  final DateTime Function()? now;

  @override
  State<GoalPage> createState() => _GoalPageState();
}

class _GoalPageState extends State<GoalPage> {
  List<LogItem>? _items;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final items = await widget.deps.backend.list();
      if (mounted) setState(() => _items = items);
    } on BackendError catch (e) {
      AppLog.add('goal page', e);
      if (mounted) setState(() => _items = const []);
    }
  }

  Future<void> _menu(Goal g, DateTime now) async {
    final a = await showWpActions<int>(
      context,
      title: goalTitle(g, now),
      actions: [
        const WpAction(0, 'Edit', WpIcons.edit),
        WpAction(
          1,
          g.paused ? 'Resume' : 'Pause',
          g.paused ? WpIcons.play : WpIcons.pause,
        ),
        const WpAction(2, 'Delete', WpIcons.delete),
      ],
    );
    if (!mounted || a == null) return;
    switch (a) {
      case 0:
        await showGoalSheet(context, widget.deps, existing: g, now: now);
      case 1:
        await widget.deps.goals.put(g.copyWith(paused: !g.paused));
      case 2:
        await deleteGoal(context, widget.deps, g);
        if (mounted && !widget.deps.goals.goals.any((x) => x.id == g.id)) {
          Navigator.of(context).pop();
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final deps = widget.deps;
    return Scaffold(
      body: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge([deps.goals, deps.settings]),
          builder: (context, _) {
            final g = deps.goals.goals
                .where((x) => x.id == widget.goalId)
                .firstOrNull;
            final items = _items;
            final now = widget.now?.call() ?? DateTime.now();
            if (g == null) return const SizedBox();
            final imp = deps.settings.imperial;
            return Column(
              children: [
                WpTopBar(
                  title: goalTitle(g, now),
                  trailing: WpIconButton(
                    tooltip: 'More',
                    circled: true,
                    icon: const Icon(WpIcons.moreHorizontal),
                    onPressed: () => _menu(g, now),
                  ),
                ),
                Expanded(
                  child: items == null
                      ? const Center(child: WpSpinner(size: 22))
                      : ContentColumn(
                          child: _body(
                            context,
                            g,
                            goalStatus(g, items, now),
                            imp,
                            now,
                          ),
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _body(
    BuildContext context,
    Goal g,
    GoalStatus s,
    bool imp,
    DateTime now,
  ) {
    final c = context.wp;
    final t = Theme.of(context);
    final f = (s.done / g.target).clamp(0.0, 1.0);
    final (words, tone) = _paceWords(g, s, imp);
    final unit = goalUnit(g.kind, imp, value: g.target);
    final status = g.paused
        ? 'Paused'
        : s.complete
        ? 'Done'
        : s.ahead >= -g.target * 0.01
        ? 'On track'
        : 'Behind';
    final range = switch (g.period) {
      GoalPeriod.year => '1 Jan – 31 Dec',
      GoalPeriod.month =>
        '1 – ${DateTime(now.year, now.month + 1, 0).day} ${monthName(now.month).substring(0, 3)}',
      GoalPeriod.week => weekLabel(s.start, now),
    };
    final perWeek = g.period == GoalPeriod.week;
    return ListView(
      padding: const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, Sp.xl),
      children: [
        Center(
          child: GoalRing(
            fraction: f,
            size: 128,
            center: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  goalValue(g.kind, s.done, imp),
                  style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w900,
                    fontFeatures: wpTabular,
                    color: c.ink,
                  ),
                ),
                Text(
                  'of ${goalValue(g.kind, g.target, imp)} $unit',
                  style: t.textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: Sp.m),
        Center(
          child: Text(
            status,
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
          ),
        ),
        const SizedBox(height: Sp.xs),
        if (!g.paused && !s.complete) Center(child: _Delta(words, tone)),
        const SizedBox(height: Sp.xs),
        Center(
          child: Text(
            '${_sportsWords(g.sports)} · $range',
            style: t.textTheme.bodySmall,
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: Sp.l),
        _Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Head(
                switch (g.period) {
                  GoalPeriod.year => 'This year',
                  GoalPeriod.month => 'This month',
                  GoalPeriod.week => 'This week',
                },
                g.paused
                    ? const SizedBox()
                    : _Meta(
                        'Where to be today: ${goalValue(g.kind, s.pace, imp)} ${goalUnit(g.kind, imp, value: s.pace)}',
                      ),
              ),
              const SizedBox(height: Sp.s),
              _GoalChart(goal: g, status: s, imperial: imp),
              const SizedBox(height: Sp.s),
              _Key(
                'You',
                'An even schedule to ${goalValue(g.kind, g.target, imp)}',
              ),
            ],
          ),
        ),
        const SizedBox(height: Sp.m),
        _Card(
          child: Row(
            children: [
              Expanded(
                child: StatTile(
                  'Left',
                  goalValue(g.kind, s.left, imp),
                  unit: goalUnit(g.kind, imp, value: s.left),
                ),
              ),
              Expanded(
                child: StatTile(
                  perWeek ? 'Days left' : 'Weeks left',
                  '${perWeek ? s.daysLeft : s.weeksLeft}',
                ),
              ),
              Expanded(
                child: StatTile(
                  perWeek ? 'A day' : 'A week',
                  goalValue(g.kind, perWeek ? s.perDay : s.perWeek, imp),
                  unit: goalUnit(
                    g.kind,
                    imp,
                    value: perWeek ? s.perDay : s.perWeek,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: Sp.m),
        _Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Label(
                s.counted.isEmpty
                    ? 'Nothing counted yet'
                    : 'Counted ${switch (g.period) {
                        GoalPeriod.year => 'this year',
                        GoalPeriod.month => 'this month',
                        GoalPeriod.week => 'this week',
                      }}',
              ),
              if (s.counted.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: Sp.s),
                  child: Text(
                    'Activities of ${_sportsWords(g.sports).toLowerCase()} count as you record them.',
                    style: t.textTheme.bodySmall,
                  ),
                ),
              for (final it in s.counted.take(5))
                Padding(
                  padding: const EdgeInsets.only(top: Sp.s),
                  child: Row(
                    children: [
                      const DayDot(DayState.done, size: 18, animate: false),
                      const SizedBox(width: Sp.m),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              it.summary.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              dateTime(it.summary.startMs),
                              style: t.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      Text(
                        '+${_small(g.kind, goalAmount(g.kind, [it.summary]), imp)} ${goalUnit(g.kind, imp, value: 1)}',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w900,
                          color: c.positive,
                          fontFeatures: wpTabular,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Your line through the period against a steady pace, today marked.
class _GoalChart extends StatelessWidget {
  const _GoalChart({
    required this.goal,
    required this.status,
    required this.imperial,
  });
  final Goal goal;
  final GoalStatus status;
  final bool imperial;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final s = status;
    // Your running total at each counted activity, oldest first.
    final points = <(double, double)>[(0, 0)];
    var run = 0.0;
    final total = s.end.difference(s.start).inSeconds;
    for (final it in s.counted.reversed) {
      run += goalAmount(goal.kind, [it.summary]);
      final at =
          DateTime.fromMillisecondsSinceEpoch(it.summary.startMs)
              .difference(s.start)
              .inSeconds /
          total;
      points.add((at, run));
    }
    points.add((s.fraction, run));
    final d = WpMotion.of(context, const Duration(milliseconds: 800));
    String amount(double v) =>
        '${goalValue(goal.kind, v, imperial)} ${goalUnit(goal.kind, imperial, value: v)}';
    // What the picture shows, for a screen reader.
    return Semantics(
      label:
          'Chart of your total so far, ${amount(s.done)} of ${amount(goal.target)}, '
          'against an even schedule, which is at ${amount(s.pace)} today',
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: d == Duration.zero ? 1 : 0, end: 1),
        duration: d,
        curve: Curves.easeOutCubic,
        builder: (_, t, _) => CustomPaint(
          size: const Size(double.infinity, 110),
          painter: _GoalPainter(
            points,
            goal.target,
            s.fraction,
            s.pace,
            t,
            c.primary,
            c.inkMuted,
            c.contour,
            c.surface,
          ),
        ),
      ),
    );
  }
}

class _GoalPainter extends CustomPainter {
  _GoalPainter(
    this.points,
    this.target,
    this.today,
    this.pace,
    this.t,
    this.accent,
    this.muted,
    this.base,
    this.surface,
  );
  final List<(double, double)> points;
  final double target, today, pace, t;
  final Color accent, muted, base, surface;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height - 4;
    final top = math.max(target, points.last.$2) * 1.05;
    double x(double f) => 4 + (w - 8) * f;
    double y(double v) => h - (h - 8) * v / top;
    canvas.drawLine(Offset(0, h), Offset(w, h), Paint()..color = base);
    final dash = Paint()
      ..color = muted
      ..strokeWidth = 1.5;
    final from = Offset(x(0), y(0)), to = Offset(x(1), y(target));
    final len = (to - from).distance;
    for (var d = 0.0; d < len; d += 7) {
      canvas.drawLine(
        Offset.lerp(from, to, d / len)!,
        Offset.lerp(from, to, math.min(d + 4, len) / len)!,
        dash,
      );
    }
    // Today.
    final tx = x(today);
    for (var yy = 4.0; yy < h; yy += 5) {
      canvas.drawLine(
        Offset(tx, yy),
        Offset(tx, math.min(yy + 2.5, h)),
        Paint()
          ..color = accent.withValues(alpha: 0.6)
          ..strokeWidth = 1,
      );
    }
    final line = Path()..moveTo(x(points.first.$1), y(points.first.$2));
    final area = Path()..moveTo(x(0), h);
    var prev = points.first.$2;
    for (final (f, v) in points) {
      // A step: the total rises when an activity is done.
      line.lineTo(x(f), y(prev));
      line.lineTo(x(f), y(v));
      area.lineTo(x(f), y(prev));
      area.lineTo(x(f), y(v));
      prev = v;
    }
    area
      ..lineTo(x(points.last.$1), h)
      ..close();
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, 0, x(today) * t + 6, h + 4));
    canvas.drawPath(area, Paint()..color = accent.withValues(alpha: 0.15));
    canvas.drawPath(
      line,
      Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.restore();
    if (t > 0.98) {
      canvas.drawCircle(Offset(tx, y(pace)), 3.5, Paint()..color = surface);
      canvas.drawCircle(
        Offset(tx, y(pace)),
        3.5,
        Paint()
          ..color = muted
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
      canvas.drawCircle(
        Offset(tx, y(points.last.$2)),
        5.5,
        Paint()..color = surface,
      );
      canvas.drawCircle(
        Offset(tx, y(points.last.$2)),
        4,
        Paint()..color = accent,
      );
    }
  }

  @override
  bool shouldRepaint(_GoalPainter old) => old.t != t || old.points != points;
}

// ---------------------------------------------------------------------------------------------
// New goal (and Edit)
// ---------------------------------------------------------------------------------------------

/// Sensible starting amounts, and the steps of - and +, in the shown unit (km or miles, hours,
/// metres or feet, days).
double _start(GoalKind k, GoalPeriod p) => switch ((k, p)) {
  (GoalKind.distance, GoalPeriod.year) => 1000,
  (GoalKind.distance, GoalPeriod.month) => 100,
  (GoalKind.distance, GoalPeriod.week) => 25,
  (GoalKind.time, GoalPeriod.year) => 200,
  (GoalKind.time, GoalPeriod.month) => 16,
  (GoalKind.time, GoalPeriod.week) => 4,
  (GoalKind.climb, GoalPeriod.year) => 20000,
  (GoalKind.climb, GoalPeriod.month) => 2000,
  (GoalKind.climb, GoalPeriod.week) => 500,
  (GoalKind.days, GoalPeriod.year) => 150,
  (GoalKind.days, GoalPeriod.month) => 15,
  (GoalKind.days, GoalPeriod.week) => 4,
};

double _step(GoalKind k, GoalPeriod p) => switch ((k, p)) {
  (GoalKind.distance, GoalPeriod.year) => 50,
  (GoalKind.distance, GoalPeriod.month) => 10,
  (GoalKind.distance, GoalPeriod.week) => 5,
  (GoalKind.time, GoalPeriod.year) => 10,
  (GoalKind.time, GoalPeriod.month) => 1,
  (GoalKind.time, GoalPeriod.week) => 0.5,
  (GoalKind.climb, GoalPeriod.year) => 1000,
  (GoalKind.climb, GoalPeriod.month) => 100,
  (GoalKind.climb, GoalPeriod.week) => 50,
  (GoalKind.days, _) => 1,
};

/// From the shown unit to what is stored (metres, seconds, days).
double _toStored(GoalKind k, double v, bool imp) => switch (k) {
  GoalKind.distance => v * (imp ? 1609.344 : 1000),
  GoalKind.time => v * 3600,
  GoalKind.climb => imp ? v / 3.28084 : v,
  GoalKind.days => v,
};

double _toShown(GoalKind k, double v, bool imp) => switch (k) {
  GoalKind.distance => v / (imp ? 1609.344 : 1000),
  GoalKind.time => v / 3600,
  GoalKind.climb => imp ? v * 3.28084 : v,
  GoalKind.days => v,
};

/// Edit, Pause or Resume, and Delete for a goal: what holding its card offers, wherever it is.
Future<void> showGoalActions(
  BuildContext context,
  AppDeps deps,
  Goal g,
  DateTime now,
) async {
  final a = await showWpActions<int>(
    context,
    title: goalTitle(g, now),
    actions: [
      const WpAction(0, 'Edit', WpIcons.edit),
      WpAction(
        1,
        g.paused ? 'Resume' : 'Pause',
        g.paused ? WpIcons.play : WpIcons.pause,
      ),
      const WpAction(2, 'Delete', WpIcons.delete),
    ],
  );
  if (!context.mounted || a == null) return;
  switch (a) {
    case 0:
      await showGoalSheet(context, deps, existing: g, now: now);
    case 1:
      await deps.goals.put(g.copyWith(paused: !g.paused));
    case 2:
      await deleteGoal(context, deps, g);
  }
}

/// Adds a goal, or edits [existing]. [period] is where a new one starts (a year unless given).
Future<void> showGoalSheet(
  BuildContext context,
  AppDeps deps, {
  Goal? existing,
  DateTime? now,
  String? sport,
  GoalPeriod? period,
}) async {
  List<LogItem> items = const [];
  try {
    items = await deps.backend.list();
  } on BackendError catch (e) {
    AppLog.add('goal sheet', e);
  }
  if (!context.mounted) return;
  await showWpSheet<void>(
    context,
    tall: true,
    builder: (c) => _GoalSheet(
      deps: deps,
      existing: existing,
      items: items,
      period: period,
      now: now ?? DateTime.now(),
      sport: sport,
    ),
  );
}

class _GoalSheet extends StatefulWidget {
  const _GoalSheet({
    required this.deps,
    required this.items,
    required this.now,
    this.existing,
    this.sport,
    this.period,
  });

  /// Where a new goal starts.
  final GoalPeriod? period;
  final AppDeps deps;
  final Goal? existing;
  final List<LogItem> items;
  final DateTime now;
  final String? sport;

  @override
  State<_GoalSheet> createState() => _GoalSheetState();
}

class _GoalSheetState extends State<_GoalSheet> {
  late GoalKind _kind = widget.existing?.kind ?? GoalKind.distance;
  late GoalPeriod _period =
      widget.existing?.period ?? widget.period ?? GoalPeriod.year;
  late final bool _imp = widget.deps.settings.imperial;
  late double _amount = widget.existing == null
      ? _startFor(_kind, _period)
      : _toShown(widget.existing!.kind, widget.existing!.target, _imp);
  late final Set<String> _sports = {
    ...?widget.existing?.sports,
    if (widget.existing == null)
      ...(widget.sport != null ? [widget.sport!] : _usedSports.take(2)),
  };
  Timer? _repeat;
  bool _saving = false;

  List<String> get _usedSports {
    final n = <String, int>{};
    for (final i in widget.items) {
      n[i.summary.sport] = (n[i.summary.sport] ?? 0) + 1;
    }
    final used = n.keys.toList()..sort((a, b) => n[b]!.compareTo(n[a]!));
    return used.isEmpty ? const ['run'] : used;
  }

  List<String> get _choices {
    final out = [..._usedSports];
    for (final s in const ['run', 'walk', 'ride', 'hike']) {
      if (!out.contains(s)) out.add(s);
    }
    for (final s in _sports) {
      if (!out.contains(s)) out.add(s);
    }
    return out.take(math.max(4, _sports.length)).toList();
  }

  @override
  void dispose() {
    _repeat?.cancel();
    super.dispose();
  }

  /// In miles, a round number near the same distance (1,000 km a year is about 600 miles).
  double _startFor(GoalKind k, GoalPeriod p) {
    final v = _start(k, p);
    if (!_imp || k != GoalKind.distance) return v;
    final step = _step(k, p);
    return ((v / 1.609344) / step).round() * step;
  }

  void _setKind(GoalKind k) {
    if (k == _kind) return;
    WpHaptics.play(WpHaptic.select);
    setState(() {
      _kind = k;
      _amount = _startFor(k, _period);
    });
  }

  void _setPeriod(GoalPeriod p) {
    setState(() {
      _period = p;
      _amount = _startFor(_kind, p);
    });
  }

  void _bump(int dir) {
    final step = _step(_kind, _period);
    final next = (_amount + dir * step).clamp(step, step * 2000).toDouble();
    if (next == _amount) {
      WpHaptics.play(WpHaptic.reject);
      return;
    }
    WpHaptics.play(WpHaptic.threshold);
    setState(() => _amount = next);
  }

  /// Held: repeats, faster the longer you hold.
  void _hold(int dir) {
    var n = 0;
    _repeat?.cancel();
    void tick() {
      _bump(dir);
      n++;
      _repeat = Timer(
        Duration(milliseconds: n < 4 ? 260 : (n < 12 ? 120 : 60)),
        tick,
      );
    }

    tick();
  }

  void _release() {
    _repeat?.cancel();
    _repeat = null;
  }

  Future<void> _save() async {
    if (_sports.isEmpty || _saving) return;
    setState(() => _saving = true);
    final g = Goal(
      id: widget.existing?.id ?? 'g${DateTime.now().microsecondsSinceEpoch}',
      kind: _kind,
      period: _period,
      target: _toStored(_kind, _amount, _imp),
      sports: _sports.toList(),
      paused: widget.existing?.paused ?? false,
    );
    await widget.deps.goals.put(g);
    WpHaptics.play(WpHaptic.success);
    if (mounted) Navigator.of(context).pop();
  }

  String get _amountText {
    if (_kind == GoalKind.time) {
      return _amount == _amount.roundToDouble()
          ? _amount.round().toString()
          : _amount.toStringAsFixed(1);
    }
    return _num(_amount).replaceAll('.0', '');
  }

  String get _unitText {
    final when = switch (_period) {
      GoalPeriod.year => 'in ${widget.now.year}',
      GoalPeriod.month => 'in ${monthName(widget.now.month)}',
      GoalPeriod.week => 'a week',
    };
    final u = switch (_kind) {
      GoalKind.distance => distanceUnit(_imp),
      GoalKind.time => _amount == 1 ? 'hour' : 'hours',
      GoalKind.climb => _imp ? 'ft' : 'm',
      GoalKind.days => _amount == 1 ? 'active day' : 'active days',
    };
    return '$u $when';
  }

  /// What the goal means each week, and what you did in the same period last year.
  String get _helper {
    final stored = _toStored(_kind, _amount, _imp);
    final (start, end) = goalRange(_period, widget.now);
    final draft = Goal(
      id: '',
      kind: _kind,
      period: _period,
      target: stored,
      sports: _sports.isEmpty ? const ['-'] : _sports.toList(),
    );
    final status = goalStatus(draft, widget.items, widget.now);
    final per = status.perWeek;
    String fmt(double v) =>
        '${goalValue(_kind, v, _imp)} ${goalUnit(_kind, _imp, value: v)}';
    final lastStart = switch (_period) {
      GoalPeriod.year => DateTime(start.year - 1),
      GoalPeriod.month => DateTime(start.year, start.month - 1),
      // By the calendar: a week with a clock change is not 7 x 24 hours.
      GoalPeriod.week => DateTime(start.year, start.month, start.day - 7),
    };
    final last = goalAmount(_kind, [
      for (final i in widget.items)
        if (_sports.contains(i.summary.sport) &&
            !DateTime.fromMillisecondsSinceEpoch(i.summary.startMs)
                .isBefore(lastStart) &&
            DateTime.fromMillisecondsSinceEpoch(i.summary.startMs)
                .isBefore(start))
          i.summary,
    ]);
    final lastWord = switch (_period) {
      GoalPeriod.year => 'Last year',
      GoalPeriod.month => 'Last month',
      GoalPeriod.week => 'Last week',
    };
    final soFar = status.done;
    final first = _period == GoalPeriod.week
        ? (soFar > 0 ? 'So far this week: ${fmt(soFar)}. ' : '')
        : soFar > 0
        ? 'You have ${fmt(soFar)} so far, so about ${fmt(per)} a week finishes it. '
        : 'About ${fmt(per)} a week. ';
    final lastWords = last > 0
        ? '$lastWord you did ${fmt(last)}.'
        : 'Nothing to compare with from ${lastWord.toLowerCase()}.';
    return '$first$lastWords';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final (curve, duration) = WpMotion.curve(context, WpMotion.effectsDefault);
    Widget kind(GoalKind k, IconData icon, String label) {
      final on = k == _kind;
      return Semantics(
        button: true,
        selected: on,
        label: label,
        excludeSemantics: true,
        onTap: () => _setKind(k),
        child: WpPress(
          haptic: null,
          onTap: () => _setKind(k),
          scale: 0.96,
          child: AnimatedContainer(
            duration: duration,
            curve: curve,
            // 48: Android's touch target (accessibility proposal 1).
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(
              horizontal: Sp.m,
              vertical: Sp.m,
            ),
            decoration: BoxDecoration(
              color: on
                  ? Color.alphaBlend(
                      c.primary.withValues(alpha: 0.08),
                      c.surface,
                    )
                  : c.surface,
              borderRadius: BorderRadius.circular(Rad.inner + 2),
              border: Border.all(
                color: on ? c.primary : c.contour,
                width: on ? 2 : 1,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  on ? WpIcons.filled(icon) : icon,
                  size: 20,
                  color: on ? c.primary : c.inkMuted,
                ),
                const SizedBox(width: Sp.s),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: c.ink,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    Widget stepBtn(IconData icon, int dir, String label) => Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: () => _bump(dir),
      child: GestureDetector(
        onLongPressStart: (_) => _hold(dir),
        onLongPressEnd: (_) => _release(),
        onLongPressCancel: _release,
        child: WpPress(
          haptic: null,
          onTap: () => _bump(dir),
          scale: 0.9,
          child: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: c.surface,
              shape: BoxShape.circle,
              border: Border.all(color: c.contour),
            ),
            child: Icon(icon, size: 20, color: c.ink),
          ),
        ),
      ),
    );

    Widget sportChip(String s) {
      final on = _sports.contains(s);
      return Semantics(
        button: true,
        selected: on,
        label: sportLabelForKey(s),
        excludeSemantics: true,
        onTap: () => setState(() => on ? _sports.remove(s) : _sports.add(s)),
        child: WpPress(
          haptic: null,
          onTap: () {
            WpHaptics.play(on ? WpHaptic.toggleOff : WpHaptic.toggleOn);
            setState(() => on ? _sports.remove(s) : _sports.add(s));
          },
          scale: 0.94,
          child: AnimatedContainer(
            duration: duration,
            curve: curve,
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: Sp.s),
            decoration: BoxDecoration(
              color: on
                  ? Color.alphaBlend(
                      c.primary.withValues(alpha: 0.1),
                      c.surface,
                    )
                  : c.surface,
              borderRadius: BorderRadius.circular(Rad.pill),
              border: Border.all(color: on ? c.primary : c.contour),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (on) ...[
                  const DayDot(DayState.done, size: 15, animate: false),
                  const SizedBox(width: 5),
                ],
                Flexible(
                  child: Text(
                    sportLabelForKey(s),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: on ? c.primary : c.inkMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final choices = _choices;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          Sp.l,
          0,
          Sp.l,
          Sp.l + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    widget.existing == null ? 'New goal' : 'Edit goal',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                WpIconButton(
                  tooltip: 'Close',
                  circled: true,
                  icon: const Icon(WpIcons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
            const SizedBox(height: Sp.m),
            Row(
              children: [
                Expanded(
                  child: kind(GoalKind.distance, WpIcons.distance, 'Distance'),
                ),
                const SizedBox(width: Sp.s),
                Expanded(child: kind(GoalKind.time, WpIcons.time, 'Time')),
              ],
            ),
            const SizedBox(height: Sp.s),
            Row(
              children: [
                Expanded(child: kind(GoalKind.climb, WpIcons.climb, 'Climb')),
                const SizedBox(width: Sp.s),
                Expanded(
                  child: kind(GoalKind.days, WpIcons.calendar, 'Active days'),
                ),
              ],
            ),
            const SizedBox(height: Sp.m),
            WpSegmented<GoalPeriod>(
              pill: true,
              segments: const [
                WpSegment(GoalPeriod.week, 'A week'),
                WpSegment(GoalPeriod.month, 'A month'),
                WpSegment(GoalPeriod.year, 'A year'),
              ],
              selected: _period,
              onChanged: _setPeriod,
            ),
            const SizedBox(height: Sp.l),
            Row(
              children: [
                stepBtn(WpIcons.remove, -1, 'Less'),
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    label: '$_amountText $_unitText',
                    excludeSemantics: true,
                    child: Column(
                      children: [
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            _amountText,
                            style: TextStyle(
                              fontSize: 34,
                              fontWeight: FontWeight.w900,
                              fontFeatures: wpTabular,
                              color: c.ink,
                            ),
                          ),
                        ),
                        Text(
                          _unitText,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: c.inkMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                stepBtn(WpIcons.add, 1, 'More'),
              ],
            ),
            const SizedBox(height: Sp.s),
            Text(
              _helper,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: Sp.l),
            Text(
              'Sports that count',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: c.inkMuted,
              ),
            ),
            const SizedBox(height: Sp.s),
            Row(
              children: [
                for (var i = 0; i < choices.length; i++) ...[
                  if (i > 0) const SizedBox(width: Sp.s),
                  Expanded(child: sportChip(choices[i])),
                ],
              ],
            ),
            const SizedBox(height: Sp.l),
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52),
              child: WpButton.primary(
                onPressed: _sports.isEmpty || _saving ? null : _save,
                child: Text(
                  widget.existing == null ? 'Save goal' : 'Save changes',
                ),
              ),
            ),
            if (_sports.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: Sp.s),
                child: Text(
                  'Tick at least one sport.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
