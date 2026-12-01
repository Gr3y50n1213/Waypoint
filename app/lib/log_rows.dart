import 'package:material_ui/material_ui.dart';

import 'design/components.dart';
import 'design/wp_icons.dart';
import 'design/wp_press.dart';
import 'design/wp_shapes.dart';
import 'format.dart';
import 'models.dart';
import 'personal_bests.dart';
import 'theme.dart';

/// One activity in the Log (ADR 0007): sport tile, name, a short line under it, and the
/// distance with its pace on the right (time when there is no distance). Rows in a group join
/// up: the first is round on top, the last round at the bottom.
class LogRow extends StatelessWidget {
  const LogRow({
    super.key,
    required this.item,
    required this.imperial,
    required this.subtitle,
    required this.onTap,
    this.first = true,
    this.last = true,
    this.selected = false,
  });
  final LogItem item;
  final bool imperial;
  final String subtitle;
  final VoidCallback onTap;
  final bool first, last;

  /// Shown in the detail pane beside the list (tablets).
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final s = item.summary;
    const big = Radius.circular(29), small = Radius.circular(8);
    final hasDistance = s.distanceM > 0;
    // Moving time, the same time the pace beside it is worked out from.
    final time = s.movingS > 0 ? s.movingS : s.elapsedS;
    final (value, unit) = hasDistance
        ? _split(distance(s.distanceM, imperial))
        : (clock(time), null);
    final under = hasDistance && s.movingS > 0
        ? (s.usesPace
              ? shortPace(pace(s.distanceM, s.movingS, imperial))
              : speed(s.distanceM, s.movingS, imperial))
        : null;
    final flagged = s.quality.isNotEmpty;
    // A trophy only where this activity holds a personal best.
    final best = PersonalBests.of(item.id).length;
    final spoken =
        '${s.name}, ${sportLabelForKey(s.sport)}, ${hasDistance ? '${distance(s.distanceM, imperial)}, ' : ''}${clock(time)}${best > 0 ? ', ${best == 1 ? 'a personal best' : '$best personal bests'}' : ''}${flagged ? '. Data warning' : ''}';
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 0 : 3),
      child: Semantics(
        button: true,
        selected: selected,
        label: spoken,
        excludeSemantics: true,
        onTap: onTap,
        child: WpPress(
          scale: 0.985,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
            decoration: BoxDecoration(
              color: selected ? c.selected : c.surface,
              borderRadius: BorderRadius.vertical(
                top: first ? big : small,
                bottom: last ? big : small,
              ),
            ),
            child: Row(
              children: [
                WpIconTile(
                  icon: sportIcon(s.sport),
                  size: 50,
                  radius: 21,
                  iconSize: 29,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              s.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                color: c.ink,
                              ),
                            ),
                          ),
                          if (best > 0) ...[
                            const SizedBox(width: 6),
                            Icon(WpIcons.trophy, size: 17, color: c.primary),
                          ],
                          if (flagged) ...[
                            const SizedBox(width: 6),
                            Icon(WpIcons.warning, size: 17, color: c.warning),
                          ],
                        ],
                      ),
                      Text(
                        s.manual ? '$subtitle · Entered by hand' : subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          color: c.inkMuted,
                          fontFeatures: wpTabular,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text.rich(
                      TextSpan(
                        text: value,
                        children: [
                          if (unit != null)
                            TextSpan(
                              text: ' $unit',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: c.inkMuted,
                              ),
                            ),
                        ],
                      ),
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: c.ink,
                        fontFeatures: wpTabular,
                      ),
                    ),
                    if (under != null)
                      Text(
                        under,
                        style: TextStyle(
                          fontSize: 14,
                          color: c.inkMuted,
                          fontFeatures: wpTabular,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static (String, String?) _split(String s) {
    final i = s.indexOf(' ');
    return i < 0 ? (s, null) : (s.substring(0, i), s.substring(i + 1));
  }
}

/// A small heading above a group of rows, with an optional total on the right.
class LogGroupHeader extends StatelessWidget {
  const LogGroupHeader(this.title, {super.key, this.total, this.ink = false});
  final String title;
  final String? total;

  /// The total in ink rather than muted (a chosen day in the calendar).
  final bool ink;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 16, 0, 10),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                ink ? title : title.toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  letterSpacing: ink ? 0 : 0.84,
                  color: c.inkMuted,
                ),
              ),
            ),
          ),
          if (total != null)
            Text(
              total!,
              style: TextStyle(
                fontSize: ink ? 16 : 14,
                fontWeight: FontWeight.w600,
                color: ink ? c.ink : c.inkMuted,
                fontFeatures: wpTabular,
              ),
            ),
        ],
      ),
    );
  }
}

/// "11.8 mi" with one decimal, for totals.
String totalDistance(double metres, bool imperial) =>
    '${(imperial ? metres / 1609.344 : metres / 1000).toStringAsFixed(1)} ${distanceUnit(imperial)}';
