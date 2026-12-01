import 'package:flutter/widgets.dart';

import '../theme.dart';
import 'motion.dart';
import 'wp_haptics.dart';
import 'wp_press.dart';

/// One choice in a [WpConnectedChoice].
class WpChoice<T> {
  const WpChoice(this.value, this.label, {this.icon});
  final T value;
  final String label;
  final IconData? icon;
}

/// A Material 3 Expressive connected button group (Calendar or List; Week, Month or Year; Plain,
/// Photo or Clear): the buttons touch, the outer ends are round, and the chosen one rounds all
/// its corners and takes the selected colour (ADR 0014, rule 8). Every choice row in the app is
/// this, through [WpSegmented] or directly. With large text the buttons keep their words whole:
/// they share the width by their words, and only when even that does not fit does the row
/// scroll sideways.
class WpConnectedChoice<T> extends StatelessWidget {
  const WpConnectedChoice({
    super.key,
    required this.choices,
    required this.selected,
    required this.onChanged,
    this.disabled = const {},
    this.height = 55,
    this.fontSize = 17,
  });
  final List<WpChoice<T>> choices;
  final T selected;
  final ValueChanged<T> onChanged;

  /// Choices shown but not available (dimmed, not tappable).
  final Set<T> disabled;

  /// 55 for a main choice (a page's view), 48 for one among options.
  final double height;
  final double fontSize;

  static const _round = Radius.circular(29), _tight = Radius.circular(10);

  /// How wide a button must be to show its words whole, with the side padding it will have
  /// ([pad]: wide for large text, narrow otherwise) and never under a 48 touch target. Sharing
  /// the row, a button is never narrower than that: the 64 minimum gives way to the row.
  double _need(BuildContext context, WpChoice<T> ch, double pad) {
    final painter = TextPainter(
      text: TextSpan(
        text: ch.label,
        style: DefaultTextStyle.of(context).style
            .merge(TextStyle(fontSize: fontSize, fontWeight: FontWeight.w600)),
      ),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
      textDirection: Directionality.of(context),
    )..layout();
    final w = painter.width;
    painter.dispose();
    final need = w + (ch.icon == null ? 0 : 29) + 2 * pad + 2;
    return need < 48 ? 48 : need;
  }

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, box) => _build(context, box.maxWidth));

  Widget _build(BuildContext context, double room) {
    final c = context.wp;
    final (curve, duration) = WpMotion.curve(context, WpMotion.effectsDefault);
    // The words always stay whole. Equal buttons when they fit; when the text is large, each
    // button as wide as its words; only when even that does not fit does the row scroll.
    final scaled =
        MediaQuery.textScalerOf(context).scale(fontSize) > fontSize * 1.3;
    // Measured with the padding the buttons will really have: at normal text size five short
    // choices (voice cues: ½ km … 10 min) fit a 360-wide phone and must not scroll.
    final need = [for (final ch in choices) _need(context, ch, scaled ? 18 : 6)];
    final gaps = 4.0 * (choices.length - 1);
    final widest = need.reduce((a, b) => a > b ? a : b);
    final equal = !room.isFinite || widest * choices.length + gaps <= room;
    final fits = equal || need.reduce((a, b) => a + b) + gaps <= room;
    final big = !fits;
    Widget button(int i) {
      final ch = choices[i];
      final on = ch.value == selected;
      final off = disabled.contains(ch.value);
      final first = i == 0, last = i == choices.length - 1;
      final face = Semantics(
        button: true,
        selected: on,
        enabled: !off,
        label: ch.label,
        excludeSemantics: true,
        onTap: on || off ? null : () => onChanged(ch.value),
        child: WpPress(
          // Choosing what is already chosen does nothing, and says nothing.
          haptic: on ? null : WpHaptic.select,
          scale: 0.97,
          enabled: !off,
          onTap: on || off ? null : () => onChanged(ch.value),
          child: AnimatedOpacity(
            opacity: off ? 0.4 : 1,
            duration: duration,
            curve: curve,
            child: AnimatedContainer(
              duration: duration,
              curve: curve,
              constraints: BoxConstraints(minHeight: height, minWidth: 64),
              padding: EdgeInsets.symmetric(
                horizontal: big || scaled ? 18 : 6,
                vertical: 6,
              ),
              decoration: BoxDecoration(
                color: on ? c.selected : null,
                borderRadius: on
                    ? const BorderRadius.all(_round)
                    : BorderRadius.horizontal(
                        left: first ? _round : _tight,
                        right: last ? _round : _tight,
                      ),
                border: Border.all(
                  color: on ? const Color(0x00000000) : c.outline,
                ),
              ),
              child: Row(
                // Scrolling (large text): each button as wide as its words.
                mainAxisSize: big ? MainAxisSize.min : MainAxisSize.max,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (ch.icon != null) ...[
                    Icon(ch.icon, size: 21, color: on ? c.onSelected : c.ink),
                    const SizedBox(width: 8),
                  ],
                  Flexible(
                    flex: big ? 0 : 1,
                    child: Text(
                      ch.label,
                      maxLines: 1,
                      overflow: big
                          ? TextOverflow.visible
                          : TextOverflow.ellipsis,
                      softWrap: false,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: fontSize,
                        fontWeight: FontWeight.w600,
                        color: on ? c.onSelected : c.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      if (big) return face;
      // Large text that fits only unevenly: each button gets room in step with its words.
      return Expanded(flex: equal ? 1 : need[i].round(), child: face);
    }

    final row = Row(
      mainAxisSize: big ? MainAxisSize.min : MainAxisSize.max,
      children: [
        for (var i = 0; i < choices.length; i++) ...[
          if (i > 0) const SizedBox(width: 4),
          button(i),
        ],
      ],
    );
    return big
        ? SingleChildScrollView(scrollDirection: Axis.horizontal, child: row)
        : row;
  }
}

/// A flat progress bar: a filled part on a quiet track. Waves are kept for the weekly goal and
/// real work in progress (ADR 0007); everything else is this.
class WpFlatBar extends StatelessWidget {
  const WpFlatBar({
    super.key,
    required this.fraction,
    this.color,
    this.track,
    this.height = 10,
  });
  final double fraction;
  final Color? color, track;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final f = fraction.clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(height / 2),
      child: SizedBox(
        height: height,
        child: Stack(
          children: [
            Positioned.fill(child: ColoredBox(color: track ?? c.surfaceHigh)),
            FractionallySizedBox(
              widthFactor: f,
              heightFactor: 1,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: color ?? c.primary,
                  borderRadius: BorderRadius.circular(height / 2),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
