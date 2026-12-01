import 'package:material_ui/material_ui.dart';

import 'dart:ui' show DisplayFeatureState, DisplayFeatureType;

import 'package:flutter/services.dart';

/// Phones stay in portrait; tablets (and iPads) may rotate to landscape.
/// The decision uses the shortest side in logical pixels, the standard Material
/// breakpoint, so split-screen windows and foldables are classified correctly.
enum DeviceClass { phone, tablet }

const double tabletShortestSideDp = 600;

/// At or above this width the bottom bar is replaced by a navigation rail (UI-SPEC: medium
/// windows and up).
const double railMinWidthDp = 600;

/// Layout size classes by window width (UI-SPEC, large screens). The window decides, not the
/// device, so split screen, floating windows and a foldable's two screens all work.
enum WindowClass { compact, medium, expanded }

WindowClass windowClassOf(double width) => width < 600
    ? WindowClass.compact
    : width < 840
    ? WindowClass.medium
    : WindowClass.expanded;

/// A fold or hinge in the screen, from the platform. Buttons must never sit on it.
class FoldInfo {
  const FoldInfo(this.bounds, {required this.vertical, required this.halfOpen});
  final Rect bounds;

  /// True when the fold line runs top to bottom (the screen splits into left and right).
  final bool vertical;

  /// True when the device is part-way open (book or tabletop position).
  final bool halfOpen;
}

FoldInfo? foldOf(BuildContext context) {
  for (final f in MediaQuery.displayFeaturesOf(context)) {
    if (f.type == DisplayFeatureType.fold ||
        f.type == DisplayFeatureType.hinge) {
      return FoldInfo(
        f.bounds,
        vertical: f.bounds.height > f.bounds.width,
        halfOpen: f.state == DisplayFeatureState.postureHalfOpened,
      );
    }
  }
  return null;
}

DeviceClass classify(Size size) => size.shortestSide >= tabletShortestSideDp
    ? DeviceClass.tablet
    : DeviceClass.phone;

bool useRail(Size size) => size.width >= railMinWidthDp;

List<DeviceOrientation> allowedOrientations(DeviceClass c) =>
    c == DeviceClass.tablet
    ? DeviceOrientation.values
    : const [DeviceOrientation.portraitUp];

/// Applies the orientation policy for the current window size.
/// Wrap the app's home with this widget.
class OrientationPolicy extends StatefulWidget {
  const OrientationPolicy({super.key, required this.child, this.apply});

  final Widget child;

  /// Overridable for tests; defaults to [SystemChrome.setPreferredOrientations].
  final Future<void> Function(List<DeviceOrientation>)? apply;

  @override
  State<OrientationPolicy> createState() => _OrientationPolicyState();
}

class _OrientationPolicyState extends State<OrientationPolicy> {
  DeviceClass? _last;

  @override
  Widget build(BuildContext context) {
    final cls = classify(MediaQuery.sizeOf(context));
    if (cls != _last) {
      _last = cls;
      (widget.apply ?? SystemChrome.setPreferredOrientations)(
        allowedOrientations(cls),
      );
    }
    return widget.child;
  }
}

/// Keeps single-column content at a comfortable width on tablets and wide windows
/// (ADR 0004): content is centred and never wider than [maxWidth].
class ContentColumn extends StatelessWidget {
  const ContentColumn({super.key, required this.child, this.maxWidth = 720});

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: child,
    ),
  );
}

/// Width at which the Log shows list and detail side by side.
const double twoPaneMinWidthDp = 840;

/// A list beside its detail (Log, Maps on wide windows). On a foldable held open like a book
/// the split sits exactly on the fold, so nothing is drawn across the crease; otherwise the
/// list gets [listWidth] and the detail the rest.
class TwoPane extends StatefulWidget {
  const TwoPane({
    super.key,
    required this.list,
    required this.detail,
    this.listWidth = 380,
    this.divider = true,
  });
  final Widget list;
  final Widget detail;
  final double listWidth;

  /// A hairline between the two (none while recording, where the map has its own edge).
  final bool divider;

  @override
  State<TwoPane> createState() => _TwoPaneState();
}

class _TwoPaneState extends State<TwoPane> {
  // Where this widget starts on the screen; the fold is given in screen coordinates.
  double _left = 0;

  void _measure() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final left = box.localToGlobal(Offset.zero).dx;
    if ((left - _left).abs() > 0.5 && mounted) setState(() => _left = left);
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    final fold = foldOf(context);
    final divider = widget.divider
        ? VerticalDivider(width: 1, color: Theme.of(context).dividerColor)
        : const SizedBox(width: 1);
    return LayoutBuilder(
      builder: (context, box) {
        final double start = fold != null && fold.vertical
            ? fold.bounds.left - _left
            : -1;
        if (fold != null &&
            fold.vertical &&
            start > 200 &&
            start < box.maxWidth - 200) {
          return Row(
            children: [
              SizedBox(width: start, child: widget.list),
              SizedBox(width: fold.bounds.width, child: divider),
              Expanded(child: widget.detail),
            ],
          );
        }
        return Row(
          children: [
            SizedBox(width: widget.listWidth, child: widget.list),
            divider,
            Expanded(child: widget.detail),
          ],
        );
      },
    );
  }
}
