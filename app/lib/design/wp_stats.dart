import 'package:flutter/widgets.dart';

import '../theme.dart';

/// Sizes of a stat's number. The unit and label follow from it, so every number in the app is
/// presented the same way (ADR 0007, "one stat pattern"): label on top, the value big, the unit
/// small beside it.
enum WpStatSize {
  /// 24: a row of totals inside a card (This week, a month, an activity's summary).
  large(24, 16, 14),

  /// 21: a compact row (Last activity).
  medium(21, 14, 14),

  /// 25: a tile on the recording page.
  tile(25, 14, 14);

  const WpStatSize(this.value, this.unit, this.label);
  final double value, unit, label;
}

/// One measured number. [value] may be a plain string ("5.10") or built from [unitSpans] for a
/// duration ("2 h 12 m"), where the h and m are small like any unit.
class WpStat extends StatelessWidget {
  const WpStat(
    this.label,
    this.value, {
    super.key,
    this.unit,
    this.size = WpStatSize.large,
    this.color,
    this.mutedColor,
    this.align = CrossAxisAlignment.start,
  }) : parts = null;

  /// A length of time: "47:38" under an hour, "2 h 12 m" over it, "120 h" past a hundred.
  WpStat.duration(
    this.label,
    num seconds, {
    super.key,
    this.size = WpStatSize.large,
    this.color,
    this.mutedColor,
    this.align = CrossAxisAlignment.start,
  }) : value = '',
       unit = null,
       parts = durationParts(seconds);

  final String label;
  final String value;
  final String? unit;
  final WpStatSize size;
  final Color? color;
  final Color? mutedColor;
  final CrossAxisAlignment align;

  /// Alternating number and unit pieces when the value has several (see [durationParts]).
  final List<(String, bool)>? parts;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final ink = color ?? c.ink;
    final muted = mutedColor ?? c.inkMuted;
    TextStyle num0() => TextStyle(
      fontSize: size.value,
      fontWeight: FontWeight.w700,
      color: ink,
      height: 1.15,
      fontFeatures: wpTabular,
    );
    TextStyle unit0() => TextStyle(
      fontSize: size.unit,
      fontWeight: FontWeight.w600,
      color: muted,
      height: 1.15,
    );
    // A unit sits a hair away from its number; the number after a unit gets a real space.
    final spans = parts != null
        ? [
            for (var i = 0; i < parts!.length; i++)
              TextSpan(
                text: parts![i].$2
                    ? '\u2009${parts![i].$1}'
                    : (i > 0 ? ' ${parts![i].$1}' : parts![i].$1),
                style: parts![i].$2 ? unit0() : null,
              ),
          ]
        : [
            TextSpan(text: value),
            if (unit != null) TextSpan(text: '\u2009$unit', style: unit0()),
          ];
    final spoken = parts != null
        ? parts!.map((p) => p.$1).join(' ')
        : (unit == null ? value : '$value $unit');
    return Semantics(
      label: '$label $spoken',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: align,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: size.label,
              fontWeight: FontWeight.w600,
              color: muted,
              height: 1.2,
            ),
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text.rich(
              TextSpan(style: num0(), children: spans),
              maxLines: 1,
            ),
          ),
        ],
      ),
    );
  }
}

/// A length of time as pieces for [WpStat]: (text, isUnit). Under an hour it is one piece
/// ("47:38"); an hour or more is "2 h 12 m"; a hundred hours or more is just whole hours.
List<(String, bool)> durationParts(num seconds) {
  final s = seconds.isFinite ? seconds.round() : 0;
  if (s >= 360000) return [('${(s / 3600).round()}', false), ('h', true)];
  if (s >= 3600) {
    final h = s ~/ 3600, m = (s % 3600) ~/ 60;
    return [
      ('$h', false),
      ('h', true),
      (m.toString().padLeft(2, '0'), false),
      ('m', true),
    ];
  }
  final m = s ~/ 60, sec = s % 60;
  return [
    (
      '${m.toString().padLeft(2, '0')}:${sec.toString().padLeft(2, '0')}',
      false,
    ),
  ];
}

/// Stats in a row sized to their content and spread across the width, so a long value never
/// squeezes its neighbours. With [rule] a hairline above separates it from what is over it,
/// inside a card.
class WpStatRow extends StatelessWidget {
  const WpStatRow(
    this.stats, {
    super.key,
    this.rule = false,
    this.ruleColor,
    this.equal = false,
  });
  final List<Widget> stats;
  final bool rule;

  /// Equal columns with no dividers between them, so the stats of two rows line up (the save
  /// screen). Otherwise each stat is as wide as it needs to be, with a hairline between.
  final bool equal;

  /// The hairline above and between the stats; the soft outline colour when null.
  final Color? ruleColor;

  /// Below this width per stat, each stat keeps its own width so a long value has room; above
  /// it (tablets, landscape) the stats share the width evenly, so the last one is not pushed
  /// against the far edge.
  static const evenFrom = 140.0;

  @override
  Widget build(BuildContext context) {
    final line = ruleColor ?? context.wp.contour;
    final row = LayoutBuilder(
      builder: (context, box) {
        final even =
            !equal &&
            box.maxWidth.isFinite &&
            box.maxWidth / stats.length >= evenFrom;
        return _row(line, even);
      },
    );
    if (!rule) return row;
    return Container(
      margin: const EdgeInsets.only(top: 16),
      padding: const EdgeInsets.only(top: 16),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: line)),
      ),
      child: row,
    );
  }

  Widget _row(Color line, bool even) {
    Widget divided(int i) => i == 0
        ? stats[i]
        : DecoratedBox(
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: line)),
            ),
            child: Padding(
              padding: const EdgeInsets.only(left: 13),
              child: stats[i],
            ),
          );
    if (even) {
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < stats.length; i++) Expanded(child: divided(i)),
          ],
        ),
      );
    }
    return equal
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [for (final s in stats) Expanded(child: s)],
          )
        : IntrinsicHeight(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < stats.length; i++)
                  Flexible(child: divided(i)),
              ],
            ),
          );
  }
}
