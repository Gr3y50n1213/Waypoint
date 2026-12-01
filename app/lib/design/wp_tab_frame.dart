import 'package:flutter/rendering.dart' show RenderObject, RenderProxyBox;
import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'motion.dart';

/// The frame of a main tab with a title (Feed, Log, You): the [header] (title, actions, a
/// switcher) floats over the [body]. Scrolling down slides it away; any scroll up brings it
/// back, and it is always shown at the top of a list. It snaps fully open or closed, never half.
/// The status-bar strip above it stays solid. With reduce motion it appears without sliding.
///
/// The body's lists make room for the header and the floating bottom bar with
/// [wpListPadding]; that is the only thing a screen has to do (polish pass, 2026-11-09).
class WpTabFrame extends StatefulWidget {
  const WpTabFrame({super.key, required this.header, required this.body});
  final Widget header;
  final Widget body;

  @override
  State<WpTabFrame> createState() => _WpTabFrameState();
}

class _WpTabFrameState extends State<WpTabFrame> {
  double _height = 0;
  bool _hidden = false;

  /// Content is passing under the header: it gets a hairline edge.
  bool _under = false;

  bool _onScroll(ScrollNotification n) {
    final m = n.metrics;
    if (m.axis != Axis.vertical) return false;
    var hidden = _hidden;
    var under = _under;
    if (n is ScrollUpdateNotification) {
      final d = n.scrollDelta ?? 0;
      under = m.extentBefore > 0.5;
      // Near the top the header is always shown, so the first item is never hidden by it.
      if (m.extentBefore <= _height) {
        hidden = false;
      } else if (d > 2) {
        hidden = true;
      } else if (d < -2) {
        hidden = false;
      }
    } else if (n is OverscrollNotification && n.overscroll < 0) {
      hidden = false;
    }
    if (hidden != _hidden || under != _under) {
      setState(() {
        _hidden = hidden;
        _under = under;
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final pad = MediaQuery.paddingOf(context);
    final (curve, duration) = WpMotion.curve(context, WpMotion.spatialDefault);
    return Stack(
      children: [
        Positioned.fill(
          child: WpTabInsets(
            top: pad.top + _height,
            bottom: pad.bottom,
            child: NotificationListener<ScrollNotification>(
              onNotification: _onScroll,
              child: widget.body,
            ),
          ),
        ),
        Positioned(
          top: pad.top,
          left: 0,
          right: 0,
          child: AnimatedSlide(
            offset: _hidden ? const Offset(0, -1.05) : Offset.zero,
            duration: duration,
            curve: curve,
            child: _Measured(
              onHeight: (h) {
                if ((h - _height).abs() > 0.5) setState(() => _height = h);
              },
              child: AnimatedContainer(
                duration: duration,
                decoration: BoxDecoration(
                  color: c.paper,
                  border: Border(
                    bottom: BorderSide(
                      color: _under && !_hidden ? c.contour : c.paper,
                    ),
                  ),
                ),
                child: widget.header,
              ),
            ),
          ),
        ),
        // The status-bar strip: solid, so content never shows under the clock and icons.
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: pad.top,
          child: ColoredBox(color: c.paper),
        ),
      ],
    );
  }
}

/// Room a list inside a [WpTabFrame] leaves for the header above it and the bottom bar below.
class WpTabInsets extends InheritedWidget {
  const WpTabInsets({
    super.key,
    required this.top,
    required this.bottom,
    required super.child,
  });
  final double top;
  final double bottom;

  static WpTabInsets? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WpTabInsets>();

  @override
  bool updateShouldNotify(WpTabInsets old) =>
      old.top != top || old.bottom != bottom;
}

/// [base] plus the room a list needs: under a [WpTabFrame] header, and above the floating
/// bottom bar (or the system's gesture bar). Every scrolling list on a main tab uses this.
EdgeInsets wpListPadding(BuildContext context, EdgeInsets base) {
  final i = WpTabInsets.maybeOf(context);
  return base.copyWith(
    top: base.top + (i?.top ?? 0),
    bottom: base.bottom + (i?.bottom ?? MediaQuery.paddingOf(context).bottom),
  );
}

/// The top of the list area under a [WpTabFrame] header (for a pull-to-refresh spinner).
double wpListTop(BuildContext context) =>
    WpTabInsets.maybeOf(context)?.top ?? 0;

/// Reports its child's height after layout.
class _Measured extends SingleChildRenderObjectWidget {
  const _Measured({required this.onHeight, required super.child});
  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasured(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RenderMeasured r) =>
      r.onHeight = onHeight;
}

class _RenderMeasured extends RenderProxyBox {
  _RenderMeasured(this.onHeight);
  ValueChanged<double> onHeight;
  double? _last;

  @override
  void performLayout() {
    super.performLayout();
    final h = size.height;
    if (_last != h) {
      _last = h;
      WidgetsBinding.instance.addPostFrameCallback((_) => onHeight(h));
    }
  }
}
