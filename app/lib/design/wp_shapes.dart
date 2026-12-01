import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../theme.dart';

/// A scalloped "cookie" outline: a circle whose edge swells and dips [lobes] times by [amp] (a
/// fraction of the radius). The Start button uses 9 lobes at 0.065, avatars 12 at 0.05, and
/// pressing Start relaxes it to a plain circle (amp 0). Same recipe as the approved prototype.
Path cookiePath(Size size, double amp, int lobes, {int steps = 96}) {
  final path = Path();
  final cx = size.width / 2, cy = size.height / 2;
  final base = math.min(size.width, size.height) / 2 / (1 + amp);
  for (var i = 0; i < steps; i++) {
    final t = i / steps * math.pi * 2;
    final r = base * (1 + amp * math.cos(lobes * t));
    final p = Offset(cx + r * math.cos(t), cy + r * math.sin(t));
    if (i == 0) {
      path.moveTo(p.dx, p.dy);
    } else {
      path.lineTo(p.dx, p.dy);
    }
  }
  return path..close();
}

/// Unit directions for [steps] evenly spaced angles, worked out once per step count.
final _rays = <int, List<Offset>>{};
List<Offset> _raysFor(int steps) => _rays.putIfAbsent(
  steps,
  () => [
    for (var i = 0; i < steps; i++)
      Offset(
        math.cos(i / steps * math.pi * 2),
        math.sin(i / steps * math.pi * 2),
      ),
  ],
);

/// How far from the centre a square of half-side [half] with corners of radius [corner] reaches
/// along the unit direction [d].
double _roundedSquareReach(Offset d, double half, double corner) {
  final ax = d.dx.abs(), ay = d.dy.abs();
  final s = half / math.max(ax, ay);
  final inner = half - corner;
  if (ax * s <= inner || ay * s <= inner) return s;
  // In a corner: where the ray leaves the corner's circle (centre (inner, inner)).
  final dc = (ax + ay) * inner;
  final disc = dc * dc - 2 * inner * inner + corner * corner;
  return dc + math.sqrt(math.max(0, disc));
}

/// The Start cookie (amp, [lobes]) part way, [t] from 0 to 1, to a rounded square with corners
/// of [corner] (the recording Pause button, a circle when [corner] is half the side). Both
/// outlines are sampled at the same [steps] angles and each point moves straight along its ray,
/// so the shape never folds over itself (ADR 0024).
Path cookieToRoundedSquare(
  Size size,
  double amp,
  int lobes,
  double corner,
  double t, {
  int steps = 96,
}) {
  final path = Path();
  final cx = size.width / 2, cy = size.height / 2;
  final half = math.min(size.width, size.height) / 2;
  final base = half / (1 + amp);
  final rc = corner.clamp(0.0, half);
  final rays = _raysFor(steps);
  for (var i = 0; i < steps; i++) {
    final d = rays[i];
    final cookie =
        base * (1 + amp * math.cos(lobes * (i / steps * math.pi * 2)));
    final square = _roundedSquareReach(d, half, rc);
    final r = cookie + (square - cookie) * t;
    if (i == 0) {
      path.moveTo(cx + r * d.dx, cy + r * d.dy);
    } else {
      path.lineTo(cx + r * d.dx, cy + r * d.dy);
    }
  }
  return path..close();
}

class WpCookieClipper extends CustomClipper<Path> {
  const WpCookieClipper(this.amp, this.lobes);
  final double amp;
  final int lobes;

  @override
  Path getClip(Size size) => cookiePath(size, amp, lobes);

  @override
  bool shouldReclip(WpCookieClipper old) =>
      old.amp != amp || old.lobes != lobes;
}

/// A fill clipped to a cookie outline.
class WpCookie extends StatelessWidget {
  const WpCookie({
    super.key,
    required this.size,
    required this.color,
    this.amp = 0.065,
    this.lobes = 9,
    this.child,
  });
  final double size;
  final Color color;
  final double amp;
  final int lobes;
  final Widget? child;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: ClipPath(
      clipper: WpCookieClipper(amp, lobes),
      child: ColoredBox(
        color: color,
        child: Center(child: child),
      ),
    ),
  );
}

/// The raised panel the controls sit on: rounded on top, a soft shadow upward and a hairline
/// edge, so scrolling content passes under it without a hard cut (ADR 0007).
class WpTray extends StatelessWidget {
  const WpTray({
    super.key,
    required this.child,
    this.floating = false,
    this.bottomRadius,
  });
  final Widget child;

  /// Rounded on all four corners, as a card that floats above the floating tab bar (Record,
  /// before starting). Otherwise only the top is rounded and the tray sits on the screen's
  /// bottom edge (the recording screen, which has no tab bar).
  final bool floating;

  /// The bottom corners part way between the two, while the Record dock glides from floating
  /// to docked (ADR 0024). Overrides [floating] when given.
  final double? bottomRadius;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    const top = Radius.circular(36);
    final bottom = Radius.circular(bottomRadius ?? (floating ? 36 : 0));
    final soft = BoxShadow(
      color: c.ink.withValues(alpha: 0.18),
      blurRadius: 36,
      spreadRadius: -13,
      offset: const Offset(0, -13),
    );
    // Impeller blurs a rounded rectangle cheaply only when its four corners match. With square
    // or part-rounded bottom corners the soft shadow comes from a strip with four equal corners
    // behind the top edge instead (the tray hides the rest; it only shows above the tray).
    final even = bottom == top;
    final tray = DecoratedBox(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.vertical(top: top, bottom: bottom),
        boxShadow: [
          if (even) soft,
          BoxShadow(color: c.contour, offset: const Offset(0, -1)),
        ],
      ),
      child: child,
    );
    if (even) return tray;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: 36 * 2 + 48,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: const BorderRadius.all(top),
              boxShadow: [soft],
            ),
          ),
        ),
        tray,
      ],
    );
  }
}

/// A square-ish rounded tile holding an icon: the icon tile on a card, the hero, a route row.
class WpIconTile extends StatelessWidget {
  const WpIconTile({
    super.key,
    required this.icon,
    this.size = 44,
    this.radius,
    this.iconSize,
    this.fill,
    this.color,
  });
  final IconData icon;
  final double size;
  final double? radius;
  final double? iconSize;
  final Color? fill;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final fg = color ?? c.onSelected;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: fill ?? c.selected,
        borderRadius: BorderRadius.circular(radius ?? size * 0.36),
      ),
      alignment: Alignment.center,
      child: Icon(icon, size: iconSize ?? size * 0.5, color: fg),
    );
  }
}

/// Lays its child out in full but takes [overlap] less height, so the child reaches up over what
/// is above it (the controls tray rising over the scrolling content). Touches in the overlapped
/// part still reach the child.
class WpOverlapTop extends SingleChildRenderObjectWidget {
  const WpOverlapTop({super.key, required this.overlap, required super.child});
  final double overlap;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderOverlapTop(overlap);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderOverlapTop renderObject,
  ) => renderObject.overlap = overlap;
}

class RenderOverlapTop extends RenderShiftedBox {
  RenderOverlapTop(this._overlap) : super(null);
  double _overlap;
  set overlap(double v) {
    if (v == _overlap) return;
    _overlap = v;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints.loosen(), parentUsesSize: true);
    size = constraints.constrain(
      Size(child.size.width, math.max(0, child.size.height - _overlap)),
    );
    (child.parentData! as BoxParentData).offset = Offset(
      (size.width - child.size.width) / 2,
      -_overlap,
    );
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      hitTestChildren(result, position: position);
}
