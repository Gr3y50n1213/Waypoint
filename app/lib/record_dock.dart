import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

import 'design/motion.dart';
import 'design/wp_controls.dart';
import 'design/wp_haptics.dart';
import 'design/wp_icons.dart';
import 'design/wp_press.dart';
import 'design/wp_shapes.dart';
import 'models.dart';
import 'theme.dart';

/// How far the dock rises over the bottom of the content above it, so the content runs on under
/// its rounded top instead of stopping at a hard edge.
const double recordDockOverlap = 29;

/// What the dock does before a recording: Options, the scalloped Start (Add for sports without
/// GPS) and Sensor, with Add manually underneath.
class DockIdle {
  const DockIdle({
    required this.sport,
    required this.gps,
    required this.needsLocation,
    required this.busy,
    required this.strap,
    required this.onStart,
    required this.onManual,
    required this.onOptions,
    required this.onSensor,
  });
  final int sport;
  final bool gps;

  /// Location is off and the sport needs it: Start asks for it first.
  final bool needsLocation;
  final bool busy;
  final HrStatus strap;
  final VoidCallback onStart;
  final VoidCallback onManual;
  final VoidCallback onOptions;
  final VoidCallback onSensor;
}

/// The button beside Pause on a phone: Map, Laps or Data, whichever page comes next.
class DockSide {
  const DockSide({
    required this.icon,
    required this.label,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
}

/// What the dock does while recording: Lap, Pause and the side button (Finish when there is no
/// side button, as on wide windows). Paused: Finish (held), Resume and Lap.
class DockLive {
  const DockLive({
    required this.status,
    required this.busy,
    required this.onPause,
    this.onLap,
    required this.onFinish,
    this.side,
    this.top,
  });
  final LiveStatus status;
  final bool busy;
  final VoidCallback onPause;

  /// Null for a sport that measures no distance: laps mark distance, so there is no Lap.
  final VoidCallback? onLap;

  /// Finish was held: already deliberate.
  final VoidCallback onFinish;
  final DockSide? side;

  /// Shown above the buttons (on a phone: the page dots, the live share line, the interval
  /// step or "Hold Finish to end the recording.").
  final Widget? top;

  bool get paused => status.state == RunState.paused;
}

/// The one bar of controls on Record, before and during a recording (ADR 0024). It is never
/// rebuilt from scratch when a recording starts: the scalloped Start morphs into the rounded
/// square Pause, Options and Sensor give way to Lap and Map, Add manually folds away, and the
/// tray glides from floating above the tab bar down onto the screen's bottom edge. Finishing
/// runs it backwards. Calm (no overshoot) and instant with reduce motion.
class RecordDock extends StatefulWidget {
  const RecordDock({
    super.key,
    required this.idle,
    this.live,
    required this.glove,
    this.wasLive = false,
    this.jump = false,
  });
  final DockIdle idle;

  /// Set while recording; null before (and after) one.
  final DockLive? live;
  final bool glove;

  /// Where a newly built dock starts: true when the last dock shown was recording, so coming
  /// back from the Save screen runs the morph backwards rather than appearing as Start.
  final bool wasLive;

  /// Change without animating (the screen's first look at the phone's state).
  final bool jump;

  @override
  State<RecordDock> createState() => _RecordDockState();
}

class _RecordDockState extends State<RecordDock>
    with SingleTickerProviderStateMixin {
  /// 0 is ready to start, 1 recording.
  late final AnimationController _t = AnimationController(
    vsync: this,
    value: widget.wasLive ? 1 : 0,
  );
  double? _target;

  /// The live set-up last shown, so the way back can still draw it while it folds away.
  DockLive? _lastLive;

  /// The bottom inset while ready to start (it includes the floating tab bar). Held while
  /// recording, so the tray glides down smoothly when the tab bar goes, instead of jumping.
  double? _idleBottom;

  @override
  void initState() {
    super.initState();
    // A spring settles within a hair of its end; land exactly on it, so the settled dock is
    // the plain Start or Pause, not a sliver of the morph.
    _t.addStatusListener((_) {
      final target = _target;
      if (!_t.isAnimating && target != null && _t.value != target) {
        _t.value = target;
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _drive();
  }

  @override
  void didUpdateWidget(RecordDock old) {
    super.didUpdateWidget(old);
    _drive();
  }

  void _drive() {
    final target = widget.live != null ? 1.0 : 0.0;
    if (widget.jump || MediaQuery.disableAnimationsOf(context)) {
      _target = target;
      if (_t.value != target || _t.isAnimating) {
        _t.stop();
        _t.value = target;
      }
      return;
    }
    if (_target == target) return;
    _target = target;
    // Back from the Save screen the whole view fades in first; the Pause-to-Start morph waits
    // for that, so it is seen rather than hidden under the fade.
    if (_target == 0 && _t.value == 1 && !_t.isAnimating && _first) {
      _first = false;
      _t.animateWith(_Wait(0.32, WpMotion.morph.simulation(_t.value, 0, 0)));
      return;
    }
    _first = false;
    _t.animateWith(WpMotion.morph.simulation(_t.value, target, _t.velocity));
  }

  /// True until the dock first moves: only a dock that opens as Pause waits for the fade.
  bool _first = true;

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final idle = widget.idle;
    final live = widget.live;
    if (live != null) _lastLive = live;
    final shown = live ?? _lastLive;
    final pad = MediaQuery.paddingOf(context);
    if (live == null || _idleBottom == null) _idleBottom = pad.bottom;
    final idleBottom = _idleBottom!;
    final narrow = MediaQuery.sizeOf(context).width < 360;
    final glove = widget.glove;
    final k = glove ? 1.25 : 1.0;
    final startSize = glove
        ? (narrow ? 136.0 : 160.0)
        : (narrow ? 120.0 : 136.0);
    final pauseSize = 115 * k;
    final paused = shown?.paused ?? false;

    // The buttons either side change over with a fade and a slight grow (effects spring).
    final (fxCurve, fxDuration) = WpMotion.curve(context, WpMotion.effectsSlow);
    Widget slot(Widget child) => Flexible(
      child: AnimatedSwitcher(
        duration: fxDuration,
        switchInCurve: fxCurve,
        switchOutCurve: fxCurve,
        transitionBuilder: (child, a) => FadeTransition(
          opacity: a,
          child: ScaleTransition(
            scale: Tween(begin: 0.88, end: 1.0).animate(a),
            child: child,
          ),
        ),
        child: child,
      ),
    );
    final Widget left, right;
    if (live == null) {
      left = _TrayAction(
        key: const ValueKey('options'),
        icon: WpIcons.filters,
        label: 'Options',
        semantics: '${sportLabels[idle.sport]} options',
        glove: glove,
        onTap: idle.onOptions,
      );
      right = _TrayAction(
        key: const ValueKey('sensor'),
        icon: idle.strap.connected
            ? WpIcons.filled(WpIcons.heartRate)
            : WpIcons.heartRate,
        label: 'Sensor',
        semantics: idle.strap.connected
            ? 'Sensor: ${idle.strap.name ?? 'connected'}'
            : 'Sensor: pair a strap, footpod, treadmill or bike',
        tint: idle.strap.connected ? c.danger : null,
        glove: glove,
        onTap: idle.onSensor,
      );
    } else {
      final onLap = live.onLap;
      // Without Lap its place stays, empty, so Pause keeps the middle.
      final Widget lap = onLap == null
          ? Visibility(
              key: const ValueKey('nolap'),
              visible: false,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              child: _SquareAction(
                icon: WpIcons.flag,
                label: 'Lap',
                scale: k,
                onTap: null,
              ),
            )
          : _SquareAction(
              key: const ValueKey('lap'),
              icon: WpIcons.flag,
              label: 'Lap',
              scale: k,
              onTap: live.busy ? null : onLap,
            );
      final finish = _FinishButton(
        key: const ValueKey('finish'),
        scale: k,
        enabled: !live.busy,
        onFinish: live.onFinish,
        onTapAlone: () => WpHaptics.play(WpHaptic.reject),
      );
      final side = live.side;
      left = live.paused ? finish : lap;
      right = live.paused
          ? lap
          : side != null
          ? _SquareAction(
              key: const ValueKey('side'),
              icon: side.icon,
              label: side.label,
              scale: k,
              onTap: side.onTap,
            )
          : finish;
    }
    final leftSlot = slot(left);
    final rightSlot = slot(right);
    final top = shown?.top;
    final manual = WpButton.text(
      onPressed: idle.onManual,
      child: const Text('Add manually'),
    );
    final spoken = live != null
        ? (live.paused ? 'Resume' : 'Pause')
        : idle.gps
        ? '${idle.needsLocation ? 'Allow location and start' : 'Start'} ${sportLabels[idle.sport].toLowerCase()}'
        : 'Add ${sportLabels[idle.sport].toLowerCase()}';

    return LayoutBuilder(
      builder: (context, box) => AnimatedBuilder(
        animation: _t,
        builder: (context, _) {
          final t = _t.value;
          final w = box.maxWidth;
          // Floating: as wide as the content column (at most 520) less the tab bar's side gap,
          // with its own gap above the tab bar. Docked: edge to edge, top corners only.
          final width = lerpDouble(math.min(520.0, w), w, t)!;
          final margin = lerpDouble(10, 0, t)!;
          final inner = lerpDouble(narrow ? 4 : 16, 10, t)!;
          return Align(
            alignment: Alignment.bottomCenter,
            heightFactor: 1,
            child: SizedBox(
              width: width,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  margin,
                  0,
                  margin,
                  lerpDouble(10 + idleBottom, 0, t)!,
                ),
                child: WpTray(
                  bottomRadius: lerpDouble(36, 0, t),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      inner,
                      8,
                      inner,
                      lerpDouble(0, 18, t)!,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (top != null && t > 0)
                          _Fold(
                            amount: t,
                            from: Alignment.bottomCenter,
                            child: IgnorePointer(
                              ignoring: live == null,
                              child: top,
                            ),
                          ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceAround,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            leftSlot,
                            _MainButton(
                              t: t,
                              size: lerpDouble(startSize, pauseSize, t)!,
                              corner: 30 * k,
                              paused: paused,
                              spoken: spoken,
                              word: idle.gps ? 'Start' : 'Add',
                              enabled: live != null ? !live.busy : !idle.busy,
                              dim: live == null && idle.busy,
                              onTap: live != null ? live.onPause : idle.onStart,
                              iconSize: 50 * k,
                            ),
                            rightSlot,
                          ],
                        ),
                        if (t < 1)
                          _Fold(
                            amount: 1 - t,
                            from: Alignment.topCenter,
                            child: IgnorePointer(
                              ignoring: live != null,
                              child: manual,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Shows [amount] (0 to 1) of [child]'s height, fading with it: Add manually folding away, the
/// page dots unfolding.
class _Fold extends StatelessWidget {
  const _Fold({required this.amount, required this.from, required this.child});
  final double amount;
  final Alignment from;
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRect(
    child: Align(
      alignment: from,
      heightFactor: amount.clamp(0.0, 1.0),
      child: Opacity(opacity: amount.clamp(0.0, 1.0), child: child),
    ),
  );
}

/// Start and Pause are one button: the scalloped cookie at [t] 0, the rounded square at 1 (a
/// circle while paused), with "Start" fading out and the pause icon fading in. Pressing relaxes
/// the scallops to a circle, as Start always did; that and the morph fold into one outline.
class _MainButton extends StatefulWidget {
  const _MainButton({
    required this.t,
    required this.size,
    required this.corner,
    required this.paused,
    required this.spoken,
    required this.word,
    required this.enabled,
    required this.dim,
    required this.onTap,
    required this.iconSize,
  });
  final double t;
  final double size;
  final double corner;
  final bool paused;
  final String spoken;
  final String word;
  final bool enabled;
  final bool dim;
  final VoidCallback onTap;
  final double iconSize;

  @override
  State<_MainButton> createState() => _MainButtonState();
}

class _MainButtonState extends State<_MainButton> {
  bool _down = false;

  void _set(bool v) {
    if (mounted && _down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final w = widget;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final t = w.t;
    final word = (1 - t * 2).clamp(0.0, 1.0);
    final icon = (t * 2 - 1).clamp(0.0, 1.0);
    return Semantics(
      button: true,
      enabled: w.enabled,
      label: w.spoken,
      excludeSemantics: true,
      onTap: w.enabled ? w.onTap : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: w.enabled ? (_) => _set(true) : null,
        onTapUp: (_) => _set(false),
        onTapCancel: () => _set(false),
        onTap: w.enabled
            ? () {
                WpHaptics.play(WpHaptic.heavy);
                w.onTap();
              }
            : null,
        child: AnimatedScale(
          scale: _down ? 0.95 : 1,
          // Presses in at once, springs back (WpPress does the same for every button).
          duration: reduce
              ? Duration.zero
              : (_down ? WpMotion.effectsFast : WpMotion.spatialFast).duration,
          curve: (_down ? WpMotion.effectsFast : WpMotion.spatialFast).curve,
          child: TweenAnimationBuilder<double>(
            // Pressed, the points relax to a circle; let go, they spring back.
            tween: Tween(end: _down ? 0 : 0.065),
            duration: reduce ? Duration.zero : WpMotion.spatialDefault.duration,
            curve: WpMotion.spatialDefault.curve,
            builder: (_, amp, _) => TweenAnimationBuilder<double>(
              // Paused, the square rounds into a circle, like the Start it came from (ADR
              // 0014, rule 7); a shape change, so the expressive spring.
              tween: Tween(end: w.paused ? 1 : 0),
              duration: reduce
                  ? Duration.zero
                  : WpMotion.spatialDefault.duration,
              curve: WpMotion.spatialDefault.curve,
              builder: (_, round, _) => Opacity(
                opacity: w.dim ? lerpDouble(0.5, 1, t)! : 1,
                child: SizedBox(
                  width: w.size,
                  height: w.size,
                  child: CustomPaint(
                    painter: _MorphPainter(
                      t: t,
                      amp: amp * (1 - t),
                      corner: lerpDouble(
                        w.corner,
                        w.size / 2,
                        round.clamp(0.0, 1.0),
                      )!,
                      color: c.primary,
                    ),
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        if (word > 0)
                          Opacity(
                            opacity: word,
                            child: Text(
                              w.word,
                              style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w700,
                                color: c.onPrimary,
                              ),
                            ),
                          ),
                        if (icon > 0)
                          Opacity(
                            opacity: icon,
                            child: Icon(
                              WpIcons.filled(
                                w.paused ? WpIcons.play : WpIcons.pause,
                              ),
                              size: w.iconSize,
                              color: c.onPrimary,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MorphPainter extends CustomPainter {
  _MorphPainter({
    required this.t,
    required this.amp,
    required this.corner,
    required this.color,
  });
  final double t;
  final double amp;
  final double corner;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    if (t >= 1) {
      // Settled: a true rounded square (or circle), not a sampled outline.
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Offset.zero & size,
          Radius.circular(corner.clamp(0, size.shortestSide / 2)),
        ),
        paint,
      );
    } else if (t <= 0) {
      canvas.drawPath(cookiePath(size, amp, 9), paint);
    } else {
      canvas.drawPath(cookieToRoundedSquare(size, amp, 9, corner, t), paint);
    }
  }

  @override
  bool shouldRepaint(_MorphPainter old) =>
      old.t != t ||
      old.amp != amp ||
      old.corner != corner ||
      old.color != color;
}

/// A square-rounded outlined button with its label underneath, beside Start: Options and Sensor.
class _TrayAction extends StatelessWidget {
  const _TrayAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    required this.semantics,
    required this.glove,
    this.tint,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final String semantics;
  final bool glove;
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final size = glove ? 80.0 : 68.0;
    return Semantics(
      button: true,
      label: semantics,
      excludeSemantics: true,
      onTap: onTap,
      child: WpPress(
        onTap: onTap,
        scale: 0.95,
        child: SizedBox(
          width: 89,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(26),
                  border: Border.all(color: c.outline),
                ),
                child: Icon(icon, size: 29, color: tint ?? c.ink),
              ),
              const SizedBox(height: 7),
              // Large text shrinks the word to fit rather than cutting it short.
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                    color: c.inkMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A filled rounded-square button with its label underneath: Lap, Map, Laps, Data.
class _SquareAction extends StatelessWidget {
  const _SquareAction({
    super.key,
    required this.icon,
    required this.label,
    required this.scale,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final double scale;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: WpPress(
        onTap: onTap,
        enabled: enabled,
        scale: 0.95,
        child: SizedBox(
          width: 89 * scale,
          child: Opacity(
            opacity: enabled ? 1 : 0.4,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 68 * scale,
                  height: 68 * scale,
                  decoration: BoxDecoration(
                    color: c.surfaceHigh,
                    borderRadius: BorderRadius.circular(26 * scale),
                  ),
                  child: Icon(icon, size: 31 * scale, color: c.ink),
                ),
                const SizedBox(height: 7),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                    color: c.inkMuted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Finish: a dark circle you hold. A ring fills while you hold; letting go early starts over.
/// A plain tap only says to hold.
class _FinishButton extends StatefulWidget {
  const _FinishButton({
    super.key,
    required this.scale,
    required this.enabled,
    required this.onFinish,
    required this.onTapAlone,
  });
  final double scale;
  final bool enabled;
  final VoidCallback onFinish;
  final VoidCallback onTapAlone;

  @override
  State<_FinishButton> createState() => _FinishButtonState();
}

class _FinishButtonState extends State<_FinishButton>
    with SingleTickerProviderStateMixin {
  // The press has to be held about as long as a long press takes to register.
  late final _hold = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 500),
  );

  @override
  void dispose() {
    _hold.dispose();
    super.dispose();
  }

  void _down() {
    if (!widget.enabled) return;
    if (MediaQuery.disableAnimationsOf(context)) return;
    _hold.forward(from: 0);
  }

  void _release() {
    if (_hold.isAnimating || _hold.value > 0) _hold.reverse();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final k = widget.scale;
    // The ring is a true circle the width of the button's slot, with the dark button inside it.
    final box = 89 * k;
    final size = box - 16;
    return Semantics(
      button: true,
      enabled: widget.enabled,
      label: 'Finish, hold to finish',
      excludeSemantics: true,
      onTap: widget.enabled ? widget.onTapAlone : null,
      onLongPress: widget.enabled ? widget.onFinish : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => _down(),
        onTapUp: (_) => _release(),
        onTapCancel: _release,
        onTap: widget.enabled ? widget.onTapAlone : null,
        onLongPress: widget.enabled
            ? () {
                WpHaptics.play(WpHaptic.longPress);
                widget.onFinish();
              }
            : null,
        child: SizedBox(
          width: 89 * k,
          child: Opacity(
            opacity: widget.enabled ? 1 : 0.4,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: box,
                  height: box,
                  child: AnimatedBuilder(
                    animation: _hold,
                    builder: (_, _) => CustomPaint(
                      painter: _RingPainter(_hold.value, c.primary, c.contour),
                      child: Center(
                        child: Container(
                          width: size,
                          height: size,
                          decoration: BoxDecoration(
                            color: c.ink,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            WpIcons.filled(WpIcons.finishFlag),
                            size: 34 * k,
                            color: c.paper,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Text(
                  'Finish',
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                    color: c.inkMuted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.t, this.color, this.track);
  final double t;
  final Color color, track;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(3);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round;
    // Nothing is drawn until you press and hold: the ring is the hold's progress, not a fixture.
    if (t > 0) {
      canvas.drawArc(rect, 0, math.pi * 2, false, p..color = track);
      canvas.drawArc(
        rect,
        -math.pi / 2,
        math.pi * 2 * t,
        false,
        p..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.t != t || old.color != color;
}

/// Holds still for [seconds], then runs [then]: a pause that lives in the animation itself.
class _Wait extends Simulation {
  _Wait(this.seconds, this.then);
  final double seconds;
  final Simulation then;

  @override
  double x(double time) => then.x(math.max(0, time - seconds));

  @override
  double dx(double time) => time < seconds ? 0 : then.dx(time - seconds);

  @override
  bool isDone(double time) => time >= seconds && then.isDone(time - seconds);
}
