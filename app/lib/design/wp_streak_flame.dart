import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../streak.dart';
import '../theme.dart';
import 'motion.dart';
import 'wp_haptics.dart';
import 'wp_icons.dart';
import 'wp_shapes.dart';

/// The streak, drawn one way everywhere it appears (Record, You, Progress, the streak sheet and
/// its share picture): the flame on a scalloped "cookie" in the flame colour that gains a point
/// and a little size at every badge (3, 5, 8, 10, 15, 20, 26 and 52 weeks), the title, and the
/// recent weeks as dots.
///
/// When a new week has counted since the streak was last shown, the first of these on screen
/// marks it once, calmly (ADR 0014, decision 10; guardrails: motion only for a change, no
/// confetti): the cookie gathers into a circle and blooms out with its points, the flame lifts
/// back in, one soft ring fades outward, the title rolls to the new count and this week's dot
/// fills. A badge week springs a little further and gives a success buzz instead of a light
/// one. With reduce motion it simply shows the new state.

/// Plays the moment for its streak widgets below it ([WpStreakFlame], [WpStreakTitle],
/// [WpStreakWeeks]). [seen] is the length shown last time (Settings.streakSeen); [onShown] is
/// told the length it marked, so it plays once.
class StreakMoment extends StatefulWidget {
  const StreakMoment({
    super.key,
    required this.weeks,
    required this.child,
    this.seen,
    this.onShown,
  });
  final int weeks;
  final int? seen;
  final ValueChanged<int>? onShown;
  final Widget child;

  /// How long the moment takes; a badge week a little longer.
  static const length = Duration(milliseconds: 1250);
  static const badgeLength = Duration(milliseconds: 1600);

  /// A short pause first, so a screen that has just opened has settled.
  static const delay = Duration(milliseconds: 350);

  static StreakMomentState? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_MomentScope>()?.state;

  @override
  State<StreakMoment> createState() => StreakMomentState();
}

class StreakMomentState extends State<StreakMoment>
    with SingleTickerProviderStateMixin {
  late final AnimationController _t = AnimationController(vsync: this, value: 1)
    ..addListener(_tick);
  Timer? _wait;
  int _from = 0;
  bool _badge = false;
  bool _buzzed = true;

  /// 0 to 1 through the moment; 1 at rest.
  double get t => _t.value;
  int get from => _from;
  int get to => widget.weeks;
  bool get badge => _badge;
  bool get playing => _t.value < 1;

  @override
  void initState() {
    super.initState();
    _consider();
  }

  @override
  void didUpdateWidget(StreakMoment oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.weeks != widget.weeks && !playing) _consider();
  }

  /// Plays when the streak is longer than the one shown last time; remembers a shorter one,
  /// so the next week that counts is marked again.
  void _consider() {
    final seen = widget.seen;
    _from = widget.weeks;
    if (seen == null || widget.weeks == seen) return;
    if (widget.weeks < seen) {
      final now = widget.weeks;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => widget.onShown?.call(now),
      );
      return;
    }
    _from = seen;
    _t.value = 0;
    _wait?.cancel();
    _wait = Timer(StreakMoment.delay, _play);
  }

  void _play() {
    if (!mounted) return;
    widget.onShown?.call(to);
    _badge = StreakInfo.milestones.contains(to);
    if (MediaQuery.disableAnimationsOf(context)) {
      setState(() {
        _from = to;
        _t.value = 1;
      });
      return;
    }
    _buzzed = false;
    _t.duration = _badge ? StreakMoment.badgeLength : StreakMoment.length;
    _t.forward(from: 0).whenComplete(() {
      if (mounted) setState(() => _from = to);
    });
  }

  void _tick() {
    // The buzz lands as the shape blooms, not before.
    if (!_buzzed && _t.value >= _bloomAt) {
      _buzzed = true;
      WpHaptics.play(_badge ? WpHaptic.success : WpHaptic.confirm);
    }
  }

  @override
  void dispose() {
    _wait?.cancel();
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _MomentScope(state: this, notifier: _t, child: widget.child);
}

class _MomentScope extends InheritedNotifier<AnimationController> {
  const _MomentScope({
    required this.state,
    required super.notifier,
    required super.child,
  });
  final StreakMomentState state;
}

/// Where the gather ends and the bloom begins, as a share of the moment.
const _bloomAt = 0.2;

double _span(double t, double a, double b) => ((t - a) / (b - a)).clamp(0, 1);

/// Calm springs: the expressive default for a week, a little livelier for a badge.
WpSpring _spring(bool badge) =>
    badge ? const WpSpring(0.6, 300) : WpMotion.spatialDefault;

/// The streak flame: the flame on a cookie in the flame colour. Inside a [StreakMoment] that is
/// playing, it gathers and blooms; otherwise it is still.
class WpStreakFlame extends StatelessWidget {
  const WpStreakFlame({super.key, required this.weeks, this.size = 56});
  final int weeks;

  /// The size at no streak; it grows by up to a sixth with the badges.
  final double size;

  /// Points and depth of the cookie for a streak of [weeks]: a point more at each badge.
  static (int lobes, double amp) shapeOf(int weeks) {
    final badges = StreakInfo.milestones.where((m) => weeks >= m).length;
    return (5 + badges, weeks <= 0 ? 0.0 : 0.035 + 0.006 * badges);
  }

  /// How much bigger than its base size the flame is for a streak of [weeks].
  static double growthOf(int weeks) =>
      1 + 0.02 * StreakInfo.milestones.where((m) => weeks >= m).length;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final m = StreakMoment.of(context);
    final playing = m != null && m.playing;
    final t = playing ? m.t : 1.0;
    final from = playing ? m.from : weeks;
    final badge = playing && m.badge;

    final (oldLobes, oldAmp) = shapeOf(from);
    final (newLobes, newAmp) = shapeOf(weeks);
    final full = size * growthOf(weeks);
    final oldScale = growthOf(from) / growthOf(weeks);

    int lobes = newLobes;
    double amp = newAmp, scale = 1, turn = 0, lift = 0, ring = -1;
    if (playing) {
      if (t < _bloomAt) {
        // Gather: the points relax into a circle, it dips and starts to turn.
        final g = Curves.easeInOut.transform(_span(t, 0, _bloomAt));
        lobes = oldLobes;
        amp = oldAmp * (1 - g);
        scale = oldScale * (1 - 0.08 * g);
        turn = -0.22 * g;
        lift = g;
      } else {
        // Bloom: the new points spring out, the turn unwinds, the flame follows a beat later.
        final spring = _spring(badge);
        final b = spring.curve.transform(_span(t, _bloomAt, 1));
        final f = spring.curve.transform(_span(t, _bloomAt + 0.08, 1));
        amp = math.max(0, newAmp * b);
        scale = oldScale * 0.92 + (1 - oldScale * 0.92) * b;
        turn = -0.22 * (1 - b);
        lift = 1 - f;
        ring = _span(t, _bloomAt + 0.04, 0.8);
      }
    }

    return Semantics(
      label: weeks > 0 ? '$weeks-week streak' : 'No streak yet',
      image: true,
      excludeSemantics: true,
      child: SizedBox.square(
        dimension: full,
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            if (ring > 0 && ring < 1)
              Positioned.fill(
                child: CustomPaint(
                  painter: _RingPainter(
                    color: c.flame,
                    grow:
                        Curves.easeOutCubic.transform(ring) *
                        (badge ? 0.45 : 0.32),
                    opacity: (badge ? 0.5 : 0.35) * (1 - ring),
                  ),
                ),
              ),
            Transform.rotate(
              angle: turn,
              child: Transform.scale(
                scale: scale,
                child: WpCookie(
                  size: full,
                  color: c.flame,
                  amp: amp,
                  lobes: lobes,
                  child: Transform.rotate(
                    angle: -turn,
                    child: Transform.translate(
                      offset: Offset(0, full * 0.07 * lift),
                      child: Transform.scale(
                        scale: 1 - 0.22 * lift,
                        child: Icon(
                          WpIcons.filled(WpIcons.streak),
                          size: full * 0.5,
                          color: c.onFlame,
                        ),
                      ),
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

class _RingPainter extends CustomPainter {
  _RingPainter({
    required this.color,
    required this.grow,
    required this.opacity,
  });
  final Color color;
  final double grow;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    final r = size.shortestSide / 2 * (1 + grow);
    canvas.drawCircle(
      size.center(Offset.zero),
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(2, size.shortestSide * 0.035)
        ..color = color.withValues(alpha: opacity),
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.grow != grow || old.opacity != opacity || old.color != color;
}

/// The streak's title ("5-week streak"). In a playing [StreakMoment] the old title rolls up and
/// out as the new one rolls in, without overshoot (it is text to read).
class WpStreakTitle extends StatelessWidget {
  const WpStreakTitle(this.weeks, {super.key, required this.style});
  final int weeks;
  final TextStyle style;

  static String of(int weeks) =>
      weeks > 0 ? '$weeks-week streak' : 'No streak yet';

  @override
  Widget build(BuildContext context) {
    final m = StreakMoment.of(context);
    final now = Text(of(weeks), style: style);
    if (m == null || !m.playing || m.from == weeks) return now;
    final p = Curves.easeOutCubic.transform(_span(m.t, 0.22, 0.52));
    final h = (style.fontSize ?? 20) * 0.8;
    // Old up and out, new up and in.
    Widget roll(Widget old, Widget next) => ClipRect(
      child: Stack(
        alignment: AlignmentDirectional.centerStart,
        children: [
          Opacity(
            opacity: 1 - p,
            child: Transform.translate(offset: Offset(0, -h * p), child: old),
          ),
          Opacity(
            opacity: p,
            child: Transform.translate(
              offset: Offset(0, h * (1 - p)),
              child: next,
            ),
          ),
        ],
      ),
    );
    // Only the number moves when there was a streak before; the words stay put.
    if (m.from <= 0 || weeks <= 0) {
      return roll(Text(of(m.from), style: style), now);
    }
    return Semantics(
      label: of(weeks),
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          roll(Text('${m.from}', style: style), Text('$weeks', style: style)),
          Text('-week streak', style: style),
        ],
      ),
    );
  }
}

/// The recent weeks as dots, oldest first: filled for a week that counted, a ring with a short
/// bar for a rest week, a faint ring for one that fell short, and an outer ring around this
/// week. In a playing [StreakMoment] this week's fill grows in, if this week counted.
class WpStreakWeeks extends StatelessWidget {
  const WpStreakWeeks(
    this.info, {
    super.key,
    required this.color,
    this.size = 16,
    this.spread = false,
  });
  final StreakInfo info;
  final Color color;
  final double size;

  /// Across the whole width (Progress), rather than side by side and wrapping (the cards).
  final bool spread;

  @override
  Widget build(BuildContext context) {
    final m = StreakMoment.of(context);
    final weeks = info.recent;
    double fillOf(int i) {
      if (!weeks[i]) return 0;
      final last = i == weeks.length - 1;
      if (!last || m == null || !m.playing) return 1;
      return _spring(m.badge).curve.transform(_span(m.t, 0.38, 0.95));
    }

    final dots = [
      for (var i = 0; i < weeks.length; i++)
        _Dot(
          size: size,
          color: color,
          fill: fillOf(i),
          rest: info.restAt(i),
          current: i == weeks.length - 1,
        ),
    ];
    if (spread) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: dots,
      );
    }
    // A Wrap, so a narrow phone puts the last weeks on a second line instead of cutting them off.
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: dots,
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({
    required this.size,
    required this.color,
    required this.fill,
    required this.rest,
    required this.current,
  });
  final double size;
  final Color color;

  /// 0 empty to 1 filled (more than 1 while springing).
  final double fill;
  final bool rest;
  final bool current;

  @override
  Widget build(BuildContext context) {
    final line = size * 0.16;
    final dot = SizedBox.square(
      dimension: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: fill > 0 || rest ? color : color.withValues(alpha: 0.4),
                width: line,
              ),
            ),
          ),
          if (fill > 0)
            Transform.scale(
              scale: fill,
              child: Container(
                decoration: BoxDecoration(shape: BoxShape.circle, color: color),
              ),
            ),
          if (rest && fill <= 0)
            Container(
              width: size * 0.42,
              height: line,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(line),
              ),
            ),
        ],
      ),
    );
    if (!current) return dot;
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: color.withValues(alpha: 0.5), width: 2),
      ),
      child: dot,
    );
  }
}
