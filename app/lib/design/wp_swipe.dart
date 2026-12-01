import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'motion.dart';
import 'wp_haptics.dart';
import 'wp_icons.dart';

/// A list row you swipe toward the start to remove, as in Google's own apps: the row slides over
/// a red band whose icon grows and ticks once the swipe has gone far enough to act (and shrinks
/// back, with no tick, if you pull back). Letting go past that point removes the row; [onSwiped]
/// then offers Undo. TalkBack and Switch Access users reach the same action through
/// [semanticLabel], since a swipe is not something every hand or reader can do.
class WpSwipeToDelete extends StatefulWidget {
  const WpSwipeToDelete({
    super.key,
    required this.id,
    required this.onSwiped,
    required this.child,
    this.label = 'Delete',
    required this.semanticLabel,
  });

  /// Stays the same for the same row, so the list knows which one went.
  final Object id;
  final VoidCallback onSwiped;
  final Widget child;

  /// Shown on the band behind the row.
  final String label;

  /// The action as a screen reader offers it, for example "Delete chat with jo".
  final String semanticLabel;

  /// How far (of the row's width) a swipe goes before letting go acts.
  static const threshold = 0.35;

  @override
  State<WpSwipeToDelete> createState() => _WpSwipeToDeleteState();
}

class _WpSwipeToDeleteState extends State<WpSwipeToDelete> {
  bool _armed = false;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final (curve, time) = WpMotion.curve(context, WpMotion.spatialFast);
    final band = Container(
      decoration: BoxDecoration(
        color: c.danger,
        borderRadius: BorderRadius.circular(Rad.card),
      ),
      alignment: AlignmentDirectional.centerEnd,
      padding: const EdgeInsetsDirectional.only(end: Sp.l),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            widget.label,
            style: TextStyle(
              color: c.paper,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(width: Sp.s),
          AnimatedScale(
            scale: _armed ? 1.25 : 1,
            duration: time,
            curve: curve,
            child: Icon(WpIcons.delete, color: c.paper, size: 26),
          ),
        ],
      ),
    );
    return Semantics(
      customSemanticsActions: {
        CustomSemanticsAction(label: widget.semanticLabel): widget.onSwiped,
      },
      child: Dismissible(
        key: ValueKey(widget.id),
        direction: DismissDirection.endToStart,
        dismissThresholds: const {
          DismissDirection.endToStart: WpSwipeToDelete.threshold,
        },
        background: band,
        onUpdate: (d) {
          if (d.reached != _armed) {
            if (d.reached) WpHaptics.play(WpHaptic.threshold);
            setState(() => _armed = d.reached);
          }
        },
        onDismissed: (_) => widget.onSwiped(),
        child: widget.child,
      ),
    );
  }
}
