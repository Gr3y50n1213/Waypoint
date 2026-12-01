import 'package:flutter/widgets.dart';

import 'motion.dart';

/// A list item arriving: it fades in and rises a little, each item a beat after the one above
/// ([index]), so a list unfolds instead of popping in. Plays once, when first built; with
/// Reduce Motion on it is simply there.
class WpAppear extends StatelessWidget {
  const WpAppear({super.key, required this.index, required this.child});
  final int index;
  final Widget child;

  /// The delay between one item and the next, and the most items that wait (later ones arrive
  /// with the last of these, so a long list never feels slow).
  static const step = Duration(milliseconds: 45);
  static const maxStagger = 8;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    final spring = WpMotion.spatialDefault;
    final wait = step * index.clamp(0, maxStagger);
    final total = wait + spring.duration;
    final start = wait.inMicroseconds / total.inMicroseconds;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: total,
      curve: Interval(start, 1, curve: spring.curve),
      builder: (_, v, child) => Opacity(
        opacity: v.clamp(0, 1).toDouble(),
        child: Transform.translate(
          offset: Offset(0, 18 * (1 - v)),
          child: child,
        ),
      ),
      child: child,
    );
  }
}
