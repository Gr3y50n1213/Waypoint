import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerDeviceKind, VelocityTracker;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'motion.dart';
import 'wp_haptics.dart';

/// The rules that pick a snap. Pure, so they are unit tested. Velocity is in logical pixels
/// per second, positive = moving down.
abstract final class WpSnapMath {
  /// Below this the release is a slow drag: go to the nearest snap.
  static const double flingSpeed = 600;

  /// At or above this a throw skips one snap, when there is one to skip.
  static const double hardFlingSpeed = 3500;

  /// A snap closer than this to the current position counts as "the one we are at".
  static const double slop = 1;

  /// The snap whose top is nearest to [position]; a tie goes to the higher snap.
  static int nearest(List<double> snaps, double position) {
    var best = 0;
    var dist = double.infinity;
    for (var i = 0; i < snaps.length; i++) {
      final d = (snaps[i] - position).abs();
      if (d < dist - 1e-9) {
        best = i;
        dist = d;
      }
    }
    return best;
  }

  /// Where a sheet released at [position] with [velocity] should settle.
  static int target(List<double> snaps, double position, double velocity) {
    if (snaps.length <= 1) return 0;
    if (velocity.abs() < flingSpeed) return nearest(snaps, position);
    // The snaps ahead of the sheet in the direction of the throw, nearest first.
    final ahead = <int>[];
    if (velocity > 0) {
      for (var i = 0; i < snaps.length; i++) {
        if (snaps[i] > position + slop) ahead.add(i);
      }
    } else {
      for (var i = snaps.length - 1; i >= 0; i--) {
        if (snaps[i] < position - slop) ahead.add(i);
      }
    }
    if (ahead.isEmpty) return nearest(snaps, position);
    if (velocity.abs() >= hardFlingSpeed && ahead.length >= 2) return ahead[1];
    return ahead.first;
  }

  /// The snap a tap on the grab bar goes to from [index], moving in [direction] (-1 up, +1
  /// down) and turning round at the ends. Returns the new index and the direction.
  static (int, int) step(int index, int direction, int count) {
    if (count <= 1) return (0, direction);
    var d = direction == 0 ? -1 : direction.sign;
    var next = index + d;
    if (next < 0 || next >= count) {
      d = -d;
      next = index + d;
    }
    return (next.clamp(0, count - 1), d);
  }
}

/// Owns the position of a [WpSnapSheet] so the screen can lay other layers (a map, chips) out
/// against it. Create it in a State that has a [TickerProvider]; dispose it there.
class WpSnapSheetController extends ChangeNotifier {
  WpSnapSheetController({required TickerProvider vsync, int initialIndex = 0})
    : _target = initialIndex,
      _settled = initialIndex,
      _anim = AnimationController.unbounded(vsync: vsync) {
    _anim.addStatusListener((s) {
      if (s == AnimationStatus.completed && !_dragging) _arrive();
    });
  }

  final AnimationController _anim;
  List<double> _snaps = const [];
  bool _reduceMotion = false;
  bool _dragging = false;
  bool _disposed = false;
  bool _resnapQueued = false;
  VelocityTracker? _tracker;
  int _target;
  int _settled;
  int _dir = -1;

  /// The sheet's top edge as an animation, for [AnimatedBuilder] and friends.
  Animation<double> get position => _anim;

  /// The sheet's top edge now. A spring may overshoot a snap a little; this keeps it near.
  double get top => _snaps.isEmpty
      ? _anim.value
      : _anim.value.clamp(_snaps.first - 16, _snaps.last + 16);

  /// The snap the sheet is at or heading for.
  int get index => _target;

  /// The snap the sheet last came to rest on.
  int get settledIndex => _settled;

  List<double> get snaps => List.unmodifiable(_snaps);
  int get count => _snaps.length;
  bool get isDragging => _dragging;

  /// How much of the panel is below the container at the resting snap.
  double get hiddenBottom =>
      _snaps.isEmpty ? 0 : _snaps[_settled] - _snaps.first;

  /// Where the sheet is relative to snap [ref], as a fraction of the way to its neighbour:
  /// 0 at [ref], +1 at the next snap down, -1 at the next snap up.
  double progressFrom(int ref) {
    if (_snaps.isEmpty) return 0;
    final p = top, r = _snaps[ref];
    if (p > r && ref < _snaps.length - 1) {
      return ((p - r) / (_snaps[ref + 1] - r)).clamp(0.0, 1.0);
    }
    if (p < r && ref > 0) {
      return ((p - r) / (r - _snaps[ref - 1])).clamp(-1.0, 0.0);
    }
    return 0;
  }

  /// Whether the next tap on the grab bar moves the sheet up.
  bool get tapRises => _snaps.isNotEmpty && _next().$1 < _target;

  (int, int) _next() => WpSnapMath.step(_target, _dir, _snaps.length);

  /// Called by [WpSnapSheet] (and by a screen with several layers) on every build with the
  /// snap tops. The first call places the sheet at [initialIndex]. When the number of snaps
  /// changes (a snap is added or dropped at the top), the sheet keeps its place.
  void attach(
    List<double> snaps, {
    required bool reduceMotion,
    int? initialIndex,
  }) {
    assert(snaps.isNotEmpty);
    _reduceMotion = reduceMotion;
    if (_snaps.isEmpty) {
      _snaps = List.of(snaps);
      _target = _settled = (initialIndex ?? _target).clamp(0, snaps.length - 1);
      _anim.value = _snaps[_target];
      return;
    }
    var same = snaps.length == _snaps.length;
    for (var i = 0; same && i < snaps.length; i++) {
      if ((snaps[i] - _snaps[i]).abs() > 0.01) same = false;
    }
    if (same) return;
    final delta = snaps.length - _snaps.length;
    _snaps = List.of(snaps);
    if (delta != 0) {
      _target = (_target + delta).clamp(0, snaps.length - 1);
      _settled = (_settled + delta).clamp(0, snaps.length - 1);
    }
    if (_dragging || _resnapQueued) return;
    // The layout changed (rotation, a taller window): put the sheet on its snap again once
    // this build is over.
    _resnapQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _resnapQueued = false;
      if (_disposed || _dragging || _snaps.isEmpty) return;
      _anim.stop();
      _anim.value = _snaps[_target];
      _arrive();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _arrive() {
    if (_disposed) return;
    if (_settled != _target) {
      _settled = _target;
      notifyListeners();
    }
  }

  /// Moves to snap [i] with a spring (or at once with reduce motion). [velocity] is the
  /// speed the sheet already has, in pixels per second, positive = down.
  void animateTo(int i, {double velocity = 0}) {
    if (_snaps.isEmpty || _disposed) return;
    i = i.clamp(0, _snaps.length - 1);
    if (i != _target) {
      _dir = i < _target ? -1 : 1;
      _target = i;
      WpHaptics.play(WpHaptic.select);
      notifyListeners();
    }
    final to = _snaps[i];
    if (_reduceMotion || (_anim.value - to).abs() < 0.5) {
      _anim.stop();
      _anim.value = to;
      _arrive();
      return;
    }
    _anim.animateWith(
      WpMotion.spatialDefault.simulation(_anim.value, to, velocity),
    );
  }

  /// A tap on the grab bar.
  void stepNext() => animateTo(_next().$1);

  /// One snap up ("Show more details").
  void moveUp() => animateTo(_target - 1);

  /// One snap down ("Show more of the map").
  void moveDown() => animateTo(_target + 1);

  /// Goes to the snap a throw of [velocity] from the current place would reach.
  void fling(double velocity) =>
      animateTo(WpSnapMath.target(_snaps, top, velocity), velocity: velocity);

  /// A finger went down on the sheet. [time] and [globalY] start the speed reading; the
  /// speed is read from the finger's place on the screen, not from its place on the sheet
  /// (which moves along with it).
  void dragStart({Duration? time, double? globalY}) {
    if (_snaps.isEmpty) return;
    _anim.stop();
    _dragging = true;
    _tracker = VelocityTracker.withKind(PointerDeviceKind.touch);
    if (time != null && globalY != null) {
      _tracker!.addPosition(time, Offset(0, globalY));
    }
  }

  void dragBy(double dy, {Duration? time, double? globalY}) {
    if (_snaps.isEmpty) return;
    _dragging = true;
    if (time != null && globalY != null) {
      _tracker?.addPosition(time, Offset(0, globalY));
    }
    _anim.value = (_anim.value + dy).clamp(_snaps.first, _snaps.last);
  }

  /// The finger lifted. [velocity] (pixels per second, positive = down) is read from the
  /// samples given to [dragStart] and [dragBy] when left out.
  void dragEnd([double? velocity]) {
    if (!_dragging) return;
    _dragging = false;
    final v = velocity ?? _tracker?.getVelocity().pixelsPerSecond.dy ?? 0;
    _tracker = null;
    fling(v);
  }

  @override
  void dispose() {
    _disposed = true;
    _anim.dispose();
    super.dispose();
  }
}

/// Tells what is inside a [WpSnapSheet] whether its drags currently move the sheet instead of
/// scrolling ([WpSnapSheet.contentDrags] until the highest snap). Lists inside the sheet pass
/// [WpSnapSheet.physicsOf] as their `physics`.
class WpSnapSheetScope extends InheritedWidget {
  const WpSnapSheetScope({
    super.key,
    required this.scrollLocked,
    required super.child,
  });
  final bool scrollLocked;

  @override
  bool updateShouldNotify(WpSnapSheetScope old) =>
      old.scrollLocked != scrollLocked;
}

/// A pull-up sheet that rests at a few fixed heights (snaps), for "map on top, details below"
/// screens: Activity Detail (Expanded, Default, Collapsed) and the Maps route list (big,
/// medium, small). Screens use this, never their own pull panel (ADR 0005, ADR 0025).
///
/// How it behaves:
/// - It settles on a snap with a spring ([WpMotion.spatialDefault]); with reduce motion it
///   jumps instead.
/// - A fling goes to the NEXT snap in the direction of the throw; a very hard throw may skip
///   one. A slow release goes to the nearest snap ([WpSnapMath]).
/// - A tap on the grab bar area steps to the next snap in the direction it last moved and
///   turns round at the ends, so from the middle snap of three it goes: up to the top, back
///   to the middle, down to the bottom, back to the middle, and so on. It starts upward.
/// - Each change of snap plays a "select" haptic.
/// - TalkBack gets a button (tap = the next step) and two custom actions, "Show more
///   details" (up one snap) and "Show more of the map" (down one snap).
/// - The panel keeps one steady height while it moves, so dragging only moves it and never
///   lays its content out again (60 fps on a weak phone). The part of the panel that is below
///   the screen at the current resting snap is cut off from the content's area, so the last
///   item of a list can always scroll into view; that area changes only when the sheet has
///   settled, not on every frame.
///
/// Positions are the sheet's TOP edge in pixels from the top of the [Stack] it sits in,
/// smaller = higher. Snap 0 is the highest.
///
/// The sheet. Place it in a [Stack] (it positions itself). [height] is the steady height of
/// the panel, from the highest snap to the bottom of the stack: `stackHeight - snaps.first`.
class WpSnapSheet extends StatefulWidget {
  const WpSnapSheet({
    super.key,
    required this.controller,
    required this.height,
    required this.child,
    this.header,
    this.color,
    this.scrollHandOff = true,
    this.contentDrags = false,
    this.upLabel = 'Show more details',
    this.downLabel = 'Show more of the map',
    this.stateLabels,
  });

  final WpSnapSheetController controller;

  /// The panel's steady height.
  final double height;

  /// The content under the grab bar. Its scrollables are cut off at the screen's edge at every
  /// snap (see the class note).
  final Widget child;

  /// What sits under the grab bar and is dragged with it (a title row). Rebuilt while the
  /// sheet moves, so keep it light. The whole grab bar area (bar and header) drags and taps.
  final Widget Function(BuildContext context, WpSnapSheetController controller)?
  header;

  /// The panel's fill: the page colour by default.
  final Color? color;

  /// At the highest snap, pulling down on content that is scrolled to its top drags the sheet
  /// down. Turn off when the highest snap is not a "full" state.
  final bool scrollHandOff;

  /// Until the sheet is at its highest snap, a drag anywhere on the content moves the sheet
  /// and the content itself does not scroll (a list sheet; its lists pass [physicsOf]). From the highest snap the content
  /// scrolls, and hands off as above.
  final bool contentDrags;

  /// The words for the step up and the step down (TalkBack custom actions and the button).
  final String upLabel;
  final String downLabel;

  /// One short name per snap ("Expanded", "Default", "Collapsed"), read out as the state.
  final List<String>? stateLabels;

  /// The physics for a list inside the sheet: it does not scroll while the sheet takes the
  /// drag (see [contentDrags]), and behaves as usual otherwise (also outside any sheet). A
  /// list sets this itself because its own default (a primary list is always scrollable)
  /// would otherwise win over the setting of the sheet.
  static ScrollPhysics? physicsOf(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<WpSnapSheetScope>();
    return scope != null && scope.scrollLocked
        ? const NeverScrollableScrollPhysics()
        : null;
  }

  @override
  State<WpSnapSheet> createState() => _WpSnapSheetState();
}

class _WpSnapSheetState extends State<WpSnapSheet> {
  /// Content is laid out at least this tall (dp), whatever is hidden below the screen.
  static const double _minContentHeight = 360;

  bool _handOff = false;

  bool _onScroll(ScrollNotification n) {
    if (!widget.scrollHandOff || n.metrics.axis != Axis.vertical) return false;
    final ctl = widget.controller;
    if (n is OverscrollNotification && n.overscroll < 0 && ctl.index == 0) {
      if (n.dragDetails != null) {
        // The finger keeps pulling down on content that is already at its top.
        if (!_handOff) {
          _handOff = true;
          ctl.dragStart();
        }
        ctl.dragBy(-n.overscroll);
      } else if (!_handOff && n.velocity < -WpSnapMath.flingSpeed) {
        // A fling ran into the top of the content: carry it on into the sheet.
        ctl.fling(-n.velocity);
      }
    } else if (n is ScrollEndNotification && _handOff) {
      _handOff = false;
      ctl.dragEnd(n.dragDetails?.velocity.pixelsPerSecond.dy ?? 0);
    }
    return false;
  }

  Widget _draggable(Widget child, {required HitTestBehavior behavior}) {
    final ctl = widget.controller;
    return GestureDetector(
      behavior: behavior,
      onVerticalDragStart: (d) =>
          ctl.dragStart(time: d.sourceTimeStamp, globalY: d.globalPosition.dy),
      onVerticalDragUpdate: (d) => ctl.dragBy(
        d.delta.dy,
        time: d.sourceTimeStamp,
        globalY: d.globalPosition.dy,
      ),
      onVerticalDragEnd: (_) => ctl.dragEnd(),
      onVerticalDragCancel: () => ctl.dragEnd(0),
      child: child,
    );
  }

  Widget _grabArea(BuildContext context) {
    final c = context.wp;
    final ctl = widget.controller;
    final labels = widget.stateLabels;
    final index = ctl.index;
    final bar = Container(
      width: 36,
      height: 5,
      decoration: BoxDecoration(
        color: c.contour,
        borderRadius: BorderRadius.circular(3),
      ),
    );
    final header = widget.header;
    return Semantics(
      container: true,
      button: true,
      label: ctl.tapRises ? widget.upLabel : widget.downLabel,
      value: labels != null && index < labels.length ? labels[index] : null,
      onTap: ctl.stepNext,
      customSemanticsActions: {
        if (index > 0) CustomSemanticsAction(label: widget.upLabel): ctl.moveUp,
        if (index < ctl.count - 1)
          CustomSemanticsAction(label: widget.downLabel): ctl.moveDown,
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        // The tap is on the node above; a second one here split the header into its own
        // unnamed button for a screen reader.
        excludeFromSemantics: true,
        onTap: ctl.stepNext,
        onVerticalDragStart: (d) => ctl.dragStart(
          time: d.sourceTimeStamp,
          globalY: d.globalPosition.dy,
        ),
        onVerticalDragUpdate: (d) => ctl.dragBy(
          d.delta.dy,
          time: d.sourceTimeStamp,
          globalY: d.globalPosition.dy,
        ),
        onVerticalDragEnd: (_) => ctl.dragEnd(),
        onVerticalDragCancel: () => ctl.dragEnd(0),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, Sp.s),
          child: Column(
            children: [
              bar,
              if (header != null) ...[
                const SizedBox(height: Sp.s),
                header(context, ctl),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final ctl = widget.controller;
    const radius = BorderRadius.vertical(top: Radius.circular(Rad.sheet));
    final body = DecoratedBox(
      decoration: BoxDecoration(
        color: widget.color ?? c.paper,
        border: Border(top: BorderSide(color: c.contour)),
        borderRadius: radius,
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListenableBuilder(
              listenable: Listenable.merge([ctl, ctl.position]),
              builder: (context, _) => _grabArea(context),
            ),
            Expanded(
              child: ListenableBuilder(
                listenable: ctl,
                builder: (context, _) {
                  final locked = widget.contentDrags && ctl.index != 0;
                  final base = ScrollConfiguration.of(context);
                  // At the highest snap even short content takes the pull (so a tab with little
                  // in it still hands the drag to the sheet).
                  final ScrollPhysics? physics =
                      (widget.scrollHandOff && ctl.index == 0)
                      ? const AlwaysScrollableScrollPhysics().applyTo(
                          base.getScrollPhysics(context),
                        )
                      : null;
                  final inner = WpSnapSheetScope(
                    scrollLocked: locked,
                    child: ScrollConfiguration(
                      // No stretch or glow at the top: the sheet takes the pull instead.
                      behavior: base.copyWith(
                        overscroll: false,
                        physics: physics,
                      ),
                      child: NotificationListener<ScrollNotification>(
                        onNotification: _onScroll,
                        child: widget.child,
                      ),
                    ),
                  );
                  // The part of the panel below the screen is not given to the content, so a
                  // list can scroll its last item into view. The content is never laid out
                  // smaller than [_minContentHeight] (it is off screen then anyway), so a
                  // collapsed sheet does not squeeze it into an overflow.
                  Widget content = LayoutBuilder(
                    builder: (context, box) {
                      final h = box.maxHeight;
                      final room = math.max(
                        h - ctl.hiddenBottom,
                        math.min(h, _minContentHeight),
                      );
                      return Align(
                        alignment: Alignment.topCenter,
                        child: SizedBox(
                          width: box.maxWidth,
                          height: room,
                          child: inner,
                        ),
                      );
                    },
                  );
                  if (locked) {
                    content = _draggable(
                      content,
                      behavior: HitTestBehavior.translucent,
                    );
                  }
                  return content;
                },
              ),
            ),
          ],
        ),
      ),
    );
    // The shadow comes from a short strip with four equal corners behind the panel's top edge
    // (the opaque panel hides the rest), not from the whole panel: Impeller blurs a rounded
    // rectangle cheaply only when its corners match, and a screen-sized blur of the top-only
    // rounded panel cost the A13 a third of its frames while the sheet moved.
    final panel = Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: Rad.sheet * 2 + 48,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: const BorderRadius.all(Radius.circular(Rad.sheet)),
              boxShadow: c.floatShadow,
            ),
          ),
        ),
        Positioned.fill(child: body),
      ],
    );
    return AnimatedBuilder(
      animation: ctl.position,
      // Its own layer: moving the sheet then only shifts the layer, so its content is not
      // repainted on every frame of a drag or settle (the A13 dropped frames above Default).
      child: RepaintBoundary(child: panel),
      builder: (context, child) => Positioned(
        top: ctl.top,
        left: 0,
        right: 0,
        height: widget.height,
        child: child!,
      ),
    );
  }
}
