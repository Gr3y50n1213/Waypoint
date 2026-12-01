import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'design/components.dart';
import 'design/motion.dart';
import 'design/wp_icons.dart';
import 'design/wp_press.dart';
import 'format.dart';
import 'models.dart';
import 'theme.dart';
import 'weeks.dart';

/// Monday at midnight of the week holding [d].
/// The start of the week holding [d], by the app's one week rule (weeks.dart).
DateTime weekStart(DateTime d) => Weeks.start(d);

/// Activities grouped by week (starting on Weeks.firstDay), newest week first.
List<(DateTime, List<LogItem>)> byWeek(List<LogItem> items) {
  final map = <DateTime, List<LogItem>>{};
  for (final it in items) {
    final w = weekStart(
      DateTime.fromMillisecondsSinceEpoch(it.summary.startMs),
    );
    (map[w] ??= []).add(it);
  }
  final weeks = map.keys.toList()..sort((a, b) => b.compareTo(a));
  return [
    for (final w in weeks)
      (
        w,
        map[w]!..sort((a, b) => b.summary.startMs.compareTo(a.summary.startMs)),
      ),
  ];
}

/// "This week", "Last week" or "27 Oct – 2 Nov".
String weekLabel(DateTime start, DateTime now) {
  final thisWeek = weekStart(now);
  if (start == thisWeek) return 'This week';
  if (start == DateTime(thisWeek.year, thisWeek.month, thisWeek.day - 7)) {
    return 'Last week';
  }
  final end = DateTime(start.year, start.month, start.day + 6);
  String d(DateTime x) => '${x.day} ${monthName(x.month).substring(0, 3)}';
  return '${d(start)} – ${d(end)}';
}

/// "2:04" hours and minutes.
String hoursMinutes(double seconds) {
  final m = (seconds / 60).round();
  return '${m ~/ 60}:${two(m % 60)}';
}

/// One week as a card: its totals, a bar for each day, then each activity on one line.
class WeekCard extends StatelessWidget {
  const WeekCard({
    super.key,
    required this.start,
    required this.items,
    required this.imperial,
    required this.now,
    required this.onOpen,
    this.selected,
  });
  final DateTime start;
  final List<LogItem> items;
  final bool imperial;
  final DateTime now;
  final void Function(LogItem item) onOpen;

  /// The activity shown beside the list on a tablet.
  final String? selected;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final t = Theme.of(context);
    final metres = items.fold(0.0, (a, i) => a + i.summary.distanceM);
    final secs = items.fold(
      0.0,
      (a, i) => a + (i.summary.manual ? i.summary.elapsedS : i.summary.movingS),
    );
    final unit = distanceUnit(imperial);
    final km = imperial ? metres / 1609.344 : metres / 1000;
    // Each day's bar: distance, or time where a day has none (strength, yoga).
    final perDay = List<double>.filled(7, 0);
    final useTime = metres <= 0;
    for (final it in items) {
      final d = DateTime.fromMillisecondsSinceEpoch(it.summary.startMs);
      perDay[Weeks.indexOf(d)] += useTime
          ? (it.summary.manual ? it.summary.elapsedS : it.summary.movingS)
          : it.summary.distanceM;
    }
    final top = perDay.reduce(math.max);
    final current = weekStart(now) == start;
    Widget total(String v, String u) => Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: v,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w900,
              color: c.ink,
              fontFeatures: wpTabular,
            ),
          ),
          TextSpan(
            text: ' $u',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: c.inkMuted,
            ),
          ),
        ],
      ),
    );
    final days = Weeks.letters;
    return Container(
      decoration: c.card(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Sp.l, Sp.m, Sp.l, Sp.s),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    weekLabel(start, now),
                    style: t.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Wrap(
                  spacing: Sp.m,
                  children: [
                    if (metres > 0)
                      total(km.toStringAsFixed(km < 100 ? 1 : 0), unit),
                    total(hoursMinutes(secs), 'h'),
                    total(
                      '${items.length}',
                      items.length == 1 ? 'activity' : 'activities',
                    ),
                  ],
                ),
                const SizedBox(height: Sp.m),
                ExcludeSemantics(
                  child: SizedBox(
                    height: 40 + MediaQuery.textScalerOf(context).scale(12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        for (var i = 0; i < 7; i++)
                          Expanded(
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                Container(
                                  width: 16,
                                  height: top <= 0
                                      ? 3
                                      : math.max(3, 26 * perDay[i] / top),
                                  decoration: BoxDecoration(
                                    color: perDay[i] > 0
                                        ? c.primary
                                        : c.contour,
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  days[i],
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight:
                                        current && Weeks.indexOf(now) == i
                                        ? FontWeight.w900
                                        : FontWeight.w700,
                                    color: current && Weeks.indexOf(now) == i
                                        ? c.primary
                                        : c.inkMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          for (final it in items) ...[
            Divider(height: 1, color: c.contour, indent: Sp.l, endIndent: Sp.l),
            LogRow(
              item: it,
              imperial: imperial,
              selected: it.id == selected,
              onTap: () => onOpen(it),
            ),
          ],
          const SizedBox(height: Sp.xs),
        ],
      ),
    );
  }
}

/// One activity on one line: sport, name, day and time with its pace underneath; distance and
/// time on the right, in aligned columns.
class LogRow extends StatelessWidget {
  const LogRow({
    super.key,
    required this.item,
    required this.imperial,
    required this.onTap,
    this.selected = false,
  });
  final LogItem item;
  final bool imperial;
  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final s = item.summary;
    final d = DateTime.fromMillisecondsSinceEpoch(s.startMs);
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final when = '${days[d.weekday - 1]} ${d.hour}:${two(d.minute)}';
    final hasDistance = s.distanceM > 0;
    final rate = !hasDistance || s.manual
        ? null
        : s.usesPace
        ? pace(s.distanceM, s.movingS, imperial)
        : speed(s.distanceM, s.movingS, imperial);
    final time = clock(s.manual ? s.elapsedS : s.movingS);
    final dist = hasDistance
        ? '${distance(s.distanceM, imperial).split(' ').first} ${distanceUnit(imperial)}'
        : null;
    final (curve, duration) = WpMotion.curve(context, WpMotion.effectsDefault);
    return Semantics(
      button: true,
      selected: selected,
      label: [
        s.name,
        sportLabelForKey(s.sport),
        dateTime(s.startMs),
        ?dist,
        time,
        if (s.manual) 'Entered by hand',
        if (s.records.isNotEmpty)
          s.records.length == 1
              ? '1 best effort'
              : '${s.records.length} best efforts',
        if (s.quality.isNotEmpty) 'Data warning',
      ].join(', '),
      excludeSemantics: true,
      onTap: onTap,
      child: WpPress(
        onTap: onTap,
        scale: 0.98,
        child: AnimatedContainer(
          duration: duration,
          curve: curve,
          margin: const EdgeInsets.symmetric(horizontal: Sp.s, vertical: 2),
          padding: const EdgeInsets.symmetric(
            horizontal: Sp.s,
            vertical: Sp.s + 2,
          ),
          decoration: BoxDecoration(
            color: selected
                ? Color.alphaBlend(c.primary.withValues(alpha: 0.1), c.surface)
                : c.surface,
            borderRadius: BorderRadius.circular(Rad.inner),
          ),
          child: Row(
            children: [
              SportBadge(s.sport, size: 34),
              const SizedBox(width: Sp.m),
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
                              fontSize: 14,
                              fontWeight: FontWeight.w800,
                              color: c.ink,
                            ),
                          ),
                        ),
                        if (s.records.isNotEmpty) ...[
                          const SizedBox(width: 4),
                          Icon(
                            WpIcons.filled(WpIcons.trophy),
                            size: 14,
                            color: c.primary,
                          ),
                        ],
                        if (s.quality.isNotEmpty) ...[
                          const SizedBox(width: 4),
                          Icon(WpIcons.warning, size: 14, color: c.warning),
                        ],
                        if (s.manual) ...[
                          const SizedBox(width: 4),
                          Icon(WpIcons.edit, size: 14, color: c.inkMuted),
                        ],
                      ],
                    ),
                    Text(
                      [when, ?rate].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: c.inkMuted,
                        fontFeatures: wpTabular,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: Sp.s),
              // At very large text the numbers shrink to fit rather than squeeze the name.
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 96),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerEnd,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        dist ?? time,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w900,
                          color: c.ink,
                          fontFeatures: wpTabular,
                        ),
                      ),
                      if (dist != null)
                        Text(
                          time,
                          style: TextStyle(
                            fontSize: 12,
                            color: c.inkMuted,
                            fontFeatures: wpTabular,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The month, between weeks, when it changes.
class MonthDivider extends StatelessWidget {
  const MonthDivider(this.month, {super.key});
  final DateTime month;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final label = month.year == now.year
        ? monthName(month.month)
        : '${monthName(month.month)} ${month.year}';
    return Semantics(
      header: true,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Sp.xs, Sp.s, Sp.xs, Sp.xs),
        child: Text(
          label.toUpperCase(),
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w800,
            letterSpacing: 1,
            color: context.wp.inkMuted,
          ),
        ),
      ),
    );
  }
}
