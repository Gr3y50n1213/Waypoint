import 'package:flutter/widgets.dart';

import 'motion.dart';
import 'wp_haptics.dart';

/// Makes anything tappable answer the finger: it presses in while held and springs back when
/// let go (style guide "Motion, button states and haptics"), and plays [haptic] on tap. With
/// Reduce Motion on, it does not move.
///
/// With [onLongPress], holding it presses in further and, once the hold registers, plays the
/// long-press haptic and springs back before [onLongPress] runs (usually a sheet of quick
/// actions).
///
/// Without [onTap] or [onLongPress] it only adds the movement: a wrapped button keeps its own
/// tap, focus and semantics and plays its haptic itself (see [withHaptic]).
class WpPress extends StatefulWidget {
  const WpPress({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.haptic = WpHaptic.tap,
    this.scale = 0.95,
    this.enabled = true,
    this.minPress = Duration.zero,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// Played when the tap lands. Null for none.
  final WpHaptic? haptic;

  /// How far it presses in: 0.95 for buttons, about 0.88 for small icons, 0.985 for cards.
  final double scale;
  final bool enabled;

  /// Shortest time it stays pressed, so a quick tap still shows the whole press before it
  /// springs back. A tap lasts a frame or two, so without this the press barely starts (owner,
  /// 2026-11-28, on the Record button). Zero for ordinary buttons.
  final Duration minPress;

  @override
  State<WpPress> createState() => _WpPressState();
}

class _WpPressState extends State<WpPress> with SingleTickerProviderStateMixin {
  // 1 is at rest, [widget.scale] is fully pressed. Unbounded so the spring may overshoot.
  late final AnimationController _c = AnimationController.unbounded(
    vsync: this,
    value: 1,
  );

  bool get _still => MediaQuery.disableAnimationsOf(context);

  /// When the finger went down, and which press a pending spring-back belongs to.
  DateTime? _downAt;
  int _press = 0;

  void _to(double target, WpSpring spring) {
    // A long press can close the screen it was on (Finish); the finger lifts after that.
    if (!mounted) return;
    if (_still) {
      _c.value = 1;
      return;
    }
    _c.animateWith(spring.simulation(_c.value, target, _c.velocity));
  }

  void _down(PointerDownEvent _) {
    if (!widget.enabled) return;
    _downAt = DateTime.now();
    _press++;
    if (widget.onLongPress != null) {
      // A long press is coming if they keep holding: sink slowly and a little further, so the
      // hold is felt before it fires.
      _to(1 - (1 - widget.scale) * 2, WpMotion.spatialSlow);
    } else {
      _to(widget.scale, WpMotion.effectsFast);
    }
  }

  void _up([Object? _]) {
    final held = _downAt == null
        ? widget.minPress
        : DateTime.now().difference(_downAt!);
    final wait = widget.minPress - held;
    if (wait <= Duration.zero || _still) {
      _to(1, WpMotion.spatialFast);
      return;
    }
    // Let go too soon to be seen: finish pressing in, then spring back (unless a new press
    // has begun meanwhile).
    final press = _press;
    Future<void>.delayed(wait, () {
      if (mounted && press == _press) _to(1, WpMotion.spatialFast);
    });
  }

  void _tap() {
    final h = widget.haptic;
    if (h != null) WpHaptics.play(h);
    widget.onTap?.call();
  }

  void _long() {
    WpHaptics.play(WpHaptic.longPress);
    _to(1, WpMotion.spatialDefault);
    widget.onLongPress?.call();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget child = AnimatedBuilder(
      animation: _c,
      builder: (_, child) => Transform.scale(scale: _c.value, child: child),
      child: widget.child,
    );
    if (widget.onTap != null || widget.onLongPress != null) {
      child = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.enabled && widget.onTap != null ? _tap : null,
        onLongPress: widget.enabled && widget.onLongPress != null
            ? _long
            : null,
        child: child,
      );
    }
    return Listener(
      onPointerDown: _down,
      onPointerUp: _up,
      onPointerCancel: _up,
      child: child,
    );
  }
}

/// [action] with [haptic] played first; null stays null, so a disabled button stays disabled.
VoidCallback? withHaptic(VoidCallback? action, WpHaptic? haptic) {
  if (action == null || haptic == null) return action;
  return () {
    WpHaptics.play(haptic);
    action();
  };
}
