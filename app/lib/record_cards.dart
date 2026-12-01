import 'package:material_ui/material_ui.dart';

import 'streak.dart';

import 'design/components.dart';
import 'design/wp_icons.dart';
import 'design/wp_press.dart';
import 'design/wp_shapes.dart';
import 'design/wp_stats.dart';
import 'design/wp_wave.dart';
import 'format.dart';
import 'models.dart';
import 'theme.dart';
import 'week_summary.dart';
import 'weeks.dart';
import 'design/wp_streak_flame.dart';

/// "5.10 mi" as ("5.10", "mi"): the value and its unit, so a number is always shown the same
/// way (WpStat).
(String, String?) splitUnit(String s) {
  final i = s.indexOf(' ');
  return i < 0 ? (s, null) : (s.substring(0, i), s.substring(i + 1));
}

/// One tile of the ready check: an icon, a small label and a value.
class ReadyTile extends StatelessWidget {
  const ReadyTile({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    this.warn = false,
    this.onTap,
  });
  final IconData icon;
  final String label;
  final String value;

  /// The value needs attention (location off): warning colour, and the words say why.
  final bool warn;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final tile = Container(
      padding: const EdgeInsets.all(13),
      decoration: c.card(radius: Rad.tile),
      // Fills the height its row gives it; the words stay centred.
      alignment: Alignment.centerLeft,
      child: Row(
        children: [
          Icon(icon, size: 24, color: warn ? c.warning : c.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.6,
                    height: 1.35,
                    color: c.inkMuted,
                  ),
                ),
                Text(
                  value,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    height: 1.32,
                    color: warn ? c.warning : c.ink,
                    fontFeatures: wpTabular,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return Semantics(
      button: onTap != null,
      label: '$label, $value',
      excludeSemantics: true,
      onTap: onTap,
      child: onTap == null
          ? tile
          : WpPress(scale: 0.97, onTap: onTap, child: tile),
    );
  }
}

/// Seven bars for this week, Monday first: a bar for each day's distance, today's in the accent
/// colour. Days with nothing show a short stub, so the row never looks broken.
class WeekBars extends StatelessWidget {
  const WeekBars({
    super.key,
    required this.perDay,
    required this.today,
    required this.barColor,
    required this.todayColor,
    required this.labelColor,
  });
  final List<double> perDay;
  final int today;
  final Color barColor, todayColor, labelColor;

  static const _area = 49.0;

  @override
  Widget build(BuildContext context) {
    final most = perDay.fold(0.0, (a, b) => a > b ? a : b);
    // Single letters: they may grow with the text setting, but not without end, and the row
    // grows with them so the bars keep their room.
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.6);
    final labelH = scaler.scale(13) * 1.4;
    return ExcludeSemantics(
      child: SizedBox(
        height: _area + 6 + labelH + 1,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (var i = 0; i < 7; i++) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Container(
                      height: most <= 0
                          ? 4
                          : (perDay[i] / most * _area).clamp(4.0, _area),
                      decoration: BoxDecoration(
                        color: i == today ? todayColor : barColor,
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      Weeks.letters[i],
                      textScaler: scaler,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        fontWeight: FontWeight.w600,
                        color: labelColor,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// This week, from your own log: the distance (against your weekly goal when you have one),
/// a bar for each day, and the totals.
class WeekCard extends StatelessWidget {
  const WeekCard({super.key, required this.week, required this.imperial});
  final WeekSummary week;
  final bool imperial;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final on = c.onPrimaryContainer;
    final soft = on.withValues(alpha: 0.78);
    final unit = distanceUnit(imperial);
    final dist = (imperial ? week.metres / 1609.344 : week.metres / 1000)
        .toStringAsFixed(1);
    final goal = week.goalMetres;
    final headline = goal == null
        ? '$dist $unit'
        : '$dist of ${_one(goal, imperial)} $unit';
    TextStyle small(FontWeight w) => TextStyle(
      fontSize: 16,
      fontWeight: w,
      color: w == FontWeight.w700 ? on : soft,
      fontFeatures: wpTabular,
    );
    return Container(
      padding: const EdgeInsets.all(21),
      decoration: BoxDecoration(
        color: c.primaryContainer,
        borderRadius: BorderRadius.circular(36),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('This week', style: small(FontWeight.w700)),
              Flexible(
                child: Text(
                  headline,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: small(FontWeight.w600),
                ),
              ),
            ],
          ),
          if (week.goalFraction != null) ...[
            const SizedBox(height: 13),
            WpWaveBar(
              fraction: week.goalFraction!,
              color: c.primary,
              trackColor: on.withValues(alpha: 0.18),
              semanticsLabel: 'Weekly distance goal',
            ),
          ],
          const SizedBox(height: 13),
          WeekBars(
            perDay: week.perDayMetres,
            today: week.today,
            barColor: on.withValues(alpha: 0.3),
            todayColor: c.primary,
            labelColor: soft,
          ),
          WpStatRow(rule: true, ruleColor: on.withValues(alpha: 0.18), [
            WpStat('Distance', dist, unit: unit, color: on, mutedColor: soft),
            WpStat.duration('Time', week.seconds, color: on, mutedColor: soft),
            WpStat('Activities', '${week.count}', color: on, mutedColor: soft),
          ]),
        ],
      ),
    );
  }

  /// A whole number when it is one (20), otherwise one decimal (11.8).
  static String _one(double metres, bool imperial) {
    final v = imperial ? metres / 1609.344 : metres / 1000;
    return v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1);
  }
}

/// The most recent activity: its route, name, when, and three numbers. Tapping opens it.
class LastActivityCard extends StatelessWidget {
  const LastActivityCard({
    super.key,
    required this.item,
    required this.imperial,
    required this.now,
    required this.onTap,
  });
  final LogItem item;
  final bool imperial;
  final DateTime now;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final s = item.summary;
    final stats = <Widget>[
      if (s.distanceM > 0)
        ...() {
          final (d, u) = splitUnit(distance(s.distanceM, imperial));
          return [WpStat('Distance', d, unit: u, size: WpStatSize.medium)];
        }(),
      WpStat.duration('Time', s.elapsedS, size: WpStatSize.medium),
      if (s.distanceM > 0 && s.movingS > 0)
        ...() {
          final label = s.usesPace ? 'Pace' : 'Speed';
          final raw = s.usesPace
              ? pace(s.distanceM, s.movingS, imperial)
              : speed(s.distanceM, s.movingS, imperial);
          final (v, u) = splitUnit(raw);
          return [
            WpStat(label, shortPace(v), unit: u, size: WpStatSize.medium),
          ];
        }(),
    ];
    // A button to a screen reader, read as one item.
    return Semantics(
      button: true,
      child: WpPress(
        scale: 0.985,
        onTap: onTap,
        child: Container(
          clipBehavior: Clip.antiAlias,
          decoration: c.card(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (s.track.length > 1)
                TrackThumb(s.track, height: 110, framed: false),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 13, 16, 0),
                child: Row(
                  children: [
                    WpIconTile(
                      icon: sportIcon(s.sport),
                      size: 44,
                      radius: 21,
                      iconSize: 26,
                    ),
                    const SizedBox(width: 13),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              color: c.ink,
                            ),
                          ),
                          Text(
                            _when(context),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 14, color: c.inkMuted),
                          ),
                        ],
                      ),
                    ),
                    Icon(WpIcons.chevronRight, size: 21, color: c.inkMuted),
                  ],
                ),
              ),
              Container(
                margin: const EdgeInsets.fromLTRB(16, 13, 16, 16),
                padding: const EdgeInsets.symmetric(
                  horizontal: 13,
                  vertical: 14,
                ),
                decoration: BoxDecoration(
                  color: c.surfaceAlt,
                  borderRadius: BorderRadius.circular(26),
                ),
                child: WpStatRow(stats),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// "Yesterday at 4:12 PM", "Tuesday at 7:05 AM", or the date for older ones.
  String _when(BuildContext context) {
    final d = DateTime.fromMillisecondsSinceEpoch(item.summary.startMs);
    final today = DateTime(now.year, now.month, now.day);
    final days = calendarDays(d, today);
    final time = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(d),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    const names = [
      'Monday',
      'Tuesday',
      'Wednesday',
      'Thursday',
      'Friday',
      'Saturday',
      'Sunday',
    ];
    final day = switch (days) {
      0 => 'Today',
      1 => 'Yesterday',
      < 7 => names[d.weekday - 1],
      _ => dateOnly(item.summary.startMs),
    };
    return '$day at $time';
  }
}

/// Your streak, compact: the flame, how long it is, one encouraging sentence, and your last
/// eight weeks as dots (a filled dot is a week that reached the target; the ringed one is this
/// week). Tapping it opens the weekly target.
class StreakCard extends StatelessWidget {
  const StreakCard({
    super.key,
    required this.info,
    required this.onTap,
    this.seen,
    this.onShown,
  });
  final StreakInfo info;
  final VoidCallback onTap;

  /// The streak length marked last time (Settings.streakSeen): a longer one plays the moment.
  final int? seen;
  final ValueChanged<int>? onShown;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final on = c.onFlameContainer;
    return Semantics(
      button: true,
      label: '${info.title}. ${info.message} Opens the weekly target.',
      excludeSemantics: true,
      onTap: onTap,
      child: StreakMoment(
        weeks: info.length,
        seen: seen,
        onShown: onShown,
        child: WpPress(
          scale: 0.985,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: c.flameContainer,
              borderRadius: BorderRadius.circular(31),
            ),
            child: Row(
              children: [
                WpStreakFlame(weeks: info.length, size: 54),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      WpStreakTitle(
                        info.length,
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: on,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        info.message,
                        style: TextStyle(fontSize: 16, height: 1.25, color: on),
                      ),
                      const SizedBox(height: 10),
                      WpStreakWeeks(info, color: on),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(WpIcons.chevronRight, size: 18, color: on),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
