import 'package:material_ui/material_ui.dart';

import 'interval_plan.dart';
import 'charts.dart';
import 'theme.dart';

/// The interval step during a recording: its name, what is left, a bar, and what comes next.
/// Calm, like the other live numbers: no animation, figures that do not jump about.
class IntervalLine extends StatelessWidget {
  const IntervalLine({super.key, required this.step});
  final LiveInterval step;

  static String leftText(LiveInterval s) {
    if (s.byDistance) {
      final m = s.left.ceil();
      return m >= 1000
          ? '${(m / 1000).toStringAsFixed(2)} km left'
          : '$m m left';
    }
    final secs = s.left.ceil();
    return '${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')} left';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    if (step.finished) {
      return Semantics(
        label: 'Plan done: every step finished',
        child: Text(
          'Workout done',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: c.ink,
          ),
        ),
      );
    }
    final accent = step.work ? c.primary : c.inkMuted;
    return Semantics(
      label:
          '${step.name}, ${leftText(step)}${step.next == null ? '' : '. Next, ${step.next}'}',
      excludeSemantics: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Flexible(
                child: Text(
                  step.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: c.ink,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                leftText(step),
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                  fontFeatures: tabularFigures,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: SizedBox(
              height: 6,
              child: Stack(
                children: [
                  Positioned.fill(child: ColoredBox(color: c.surfaceAlt)),
                  FractionallySizedBox(
                    widthFactor: step.fraction,
                    heightFactor: 1,
                    child: ColoredBox(color: accent),
                  ),
                ],
              ),
            ),
          ),
          // What comes next, on its own line so it is never cut short.
          if (step.next != null) ...[
            const SizedBox(height: 4),
            Text(
              'Next: ${step.next}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 15, color: c.inkMuted),
            ),
          ],
        ],
      ),
    );
  }
}
