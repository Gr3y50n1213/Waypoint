import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'deps.dart';
import 'design/components.dart';
import 'design/motion.dart';
import 'design/wp_connected.dart';
import 'design/wp_controls.dart';
import 'design/wp_health.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_stats.dart';
import 'detail.dart' show DetailPage;
import 'format.dart';
import 'models.dart';
import 'streak.dart';
import 'theme.dart';
import 'weeks.dart';

/// The Hero tag the This week ring flies under, from the Feed card into [YourWeekPage].
const weekRingHero = 'your-week-ring';

/// What flies between the two rings. The flight lives in the Overlay, outside any Material, so
/// it brings its own text style (else the words show in the red debug style). Both rings are
/// drawn already full, scaled to the flight's size at that moment, and the one being left fades
/// into the one being reached, so the text and the stroke change smoothly both ways.
Widget weekRingShuttle(
  BuildContext flightContext,
  Animation<double> animation,
  HeroFlightDirection direction,
  BuildContext fromHeroContext,
  BuildContext toHeroContext,
) {
  final from = (fromHeroContext.widget as Hero).child;
  final to = (toHeroContext.widget as Hero).child;
  final style = DefaultTextStyle.of(toHeroContext).style
      .merge(Theme.of(toHeroContext).textTheme.bodyMedium);
  Widget fit(Widget w) =>
      FittedBox(fit: BoxFit.contain, child: w is WpRing ? w.still() : w);
  return Material(
    type: MaterialType.transparency,
    child: DefaultTextStyle(
      style: style,
      child: AnimatedBuilder(
        animation: animation,
        builder: (context, _) {
          // How far toward the ring being reached (the animation runs backwards on a pop).
          final t = direction == HeroFlightDirection.push
              ? animation.value
              : 1 - animation.value;
          return Stack(
            fit: StackFit.expand,
            children: [
              Opacity(opacity: (1 - t).clamp(0.0, 1.0), child: fit(from)),
              Opacity(opacity: t.clamp(0.0, 1.0), child: fit(to)),
            ],
          );
        },
      ),
    ),
  );
}

/// One week of your own log, for [YourWeekPage]: totals, a bar per day, by sport, against last
/// week and your usual week, and the streak at its end. Worked out on the phone.
class WeekStats {
  const WeekStats({
    required this.start,
    required this.distanceM,
    required this.movingS,
    required this.ascentM,
    required this.items,
    required this.days,
    required this.usualM,
    required this.lastM,
    required this.bySport,
    required this.streak,
    required this.target,
    required this.today,
  });

  /// The week's first day (by the app's week rule).
  final DateTime start;
  final double distanceM;
  final double movingS;
  final double ascentM;

  /// The week's activities, newest first.
  final List<LogItem> items;

  /// Distance per day, in the week's own order (first day first).
  final List<double> days;

  /// The average distance of the four weeks before this one (empty weeks count as zero); null
  /// when they were all empty.
  final double? usualM;

  /// The week before's distance.
  final double lastM;

  /// Distance and moving time per sport key, most distance first.
  final List<(String, double, double)> bySport;

  /// Weeks in a row at the week's end (or now, for this week).
  final int streak;

  /// Activities a week the streak asks for.
  final int target;

  /// Today's index in [days], or -1 for a past week.
  final int today;

  int get count => items.length;
  bool get current => today >= 0;
  DateTime get last => DateTime(start.year, start.month, start.day + 6);

  /// How far toward [usualM], 0 when there is nothing to compare with.
  double get progress {
    final u = usualM;
    return u == null || u <= 0 ? 0 : distanceM / u;
  }

  /// The activities on day [i] of the week.
  List<LogItem> on(int i) => [
    for (final it in items)
      if (Weeks.indexOf(
            DateTime.fromMillisecondsSinceEpoch(it.summary.startMs),
          ) ==
          i)
        it,
  ];

  static WeekStats of(
    List<LogItem> items,
    DateTime now, {
    int weeksAgo = 0,
    int target = 3,
  }) {
    final today = DateTime(now.year, now.month, now.day);
    final thisStart = Weeks.start(today);
    DateTime back(int n) =>
        DateTime(thisStart.year, thisStart.month, thisStart.day - 7 * n);
    final start = back(weeksAgo);
    final next = back(weeksAgo - 1);
    final before = List<double>.filled(4, 0);
    final days = List<double>.filled(7, 0);
    final inWeek = <LogItem>[];
    final sports = <String, (double, double)>{};
    var dist = 0.0, moving = 0.0, ascent = 0.0, last = 0.0;
    for (final it in items) {
      final s = it.summary;
      final t = DateTime.fromMillisecondsSinceEpoch(s.startMs);
      if (!t.isBefore(start) && t.isBefore(next)) {
        inWeek.add(it);
        dist += s.distanceM;
        moving += s.manual || s.movingS <= 0 ? s.elapsedS : s.movingS;
        ascent += s.elevationGainM;
        days[Weeks.indexOf(t)] += s.distanceM;
        final p = sports[s.sport] ?? (0.0, 0.0);
        sports[s.sport] = (
          p.$1 + s.distanceM,
          p.$2 + (s.manual || s.movingS <= 0 ? s.elapsedS : s.movingS),
        );
        continue;
      }
      for (var n = 1; n <= 4; n++) {
        final from = back(weeksAgo + n);
        final to = back(weeksAgo + n - 1);
        if (!t.isBefore(from) && t.isBefore(to)) {
          before[n - 1] += s.distanceM;
          break;
        }
      }
    }
    last = before[0];
    inWeek.sort((a, b) => b.summary.startMs.compareTo(a.summary.startMs));
    final sum = before.fold(0.0, (a, b) => a + b);
    final bySport =
        [for (final e in sports.entries) (e.key, e.value.$1, e.value.$2)]..sort(
          (a, b) => b.$2 != a.$2 ? b.$2.compareTo(a.$2) : b.$3.compareTo(a.$3),
        );
    // The streak as it stood at the week's end; this week's as of now.
    final end = weeksAgo == 0
        ? now
        : DateTime(start.year, start.month, start.day + 6, 23, 59);
    return WeekStats(
      start: start,
      distanceM: dist,
      movingS: moving,
      ascentM: ascent,
      items: inWeek,
      days: days,
      usualM: sum > 0 ? sum / 4 : null,
      lastM: last,
      bySport: bySport,
      streak: StreakInfo.of(items, end, target).length,
      target: target,
      today: weeksAgo == 0 ? Weeks.indexOf(today) : -1,
    );
  }
}

const _short = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', //
  'Nov', 'Dec',
];

/// "This week", "Last week", "Two weeks ago", "5 weeks ago" (the dates go under it).
String weekLabel(int weeksAgo, DateTime start) => switch (weeksAgo) {
  0 => 'This week',
  1 => 'Last week',
  2 => 'Two weeks ago',
  _ => '$weeksAgo weeks ago',
};

/// "Nov 8 to 14", "Oct 27 to Nov 2".
String weekRange(DateTime start) {
  final last = DateTime(start.year, start.month, start.day + 6);
  final from = '${_short[start.month - 1]} ${start.day}';
  return last.month == start.month
      ? '$from to ${last.day}'
      : '$from to ${_short[last.month - 1]} ${last.day}';
}

/// One decimal of km or miles: "9.8".
String _one(double m, bool imperial) =>
    (imperial ? m / 1609.344 : m / 1000).toStringAsFixed(1);

/// A day's distance above its bar: "5.0", or "<0.1" for a short walk round the block.
String _short1(double m, bool imperial) {
  final t = _one(m, imperial);
  return t == '0.0' ? '<0.1' : t;
}

/// "1 h 36 m" or "48 m".
String _time(double seconds) {
  final m = (seconds / 60).round();
  return m >= 60 ? '${m ~/ 60} h ${m % 60} m' : '$m m';
}

String _count(int n) => switch (n) {
  0 => 'no activities',
  1 => 'one activity',
  2 => 'two activities',
  3 => 'three activities',
  4 => 'four activities',
  5 => 'five activities',
  _ => '$n activities',
};

/// The week in a sentence against your usual week: "2.7 mi to go to reach your usual week.
/// Three activities so far."
String weekSentence(WeekStats w, bool imperial) {
  final unit = distanceUnit(imperial);
  final u = w.usualM;
  final n = _count(w.count);
  final cap = n[0].toUpperCase() + n.substring(1);
  if (u == null) {
    return w.current ? '$cap so far.' : '$cap this week.';
  }
  final gap = u - w.distanceM;
  final close = gap.abs() < (imperial ? 160.9 : 100);
  if (w.current) {
    if (close) return 'Your usual week reached. $cap so far.';
    if (gap > 0) {
      return '${_one(gap, imperial)} $unit to go to reach your usual week. $cap so far.';
    }
    return '${_one(-gap, imperial)} $unit more than your usual week. $cap so far.';
  }
  if (close) return 'About your usual week, with $n.';
  return '${_one(gap.abs(), imperial)} $unit ${gap > 0 ? 'less' : 'more'} than your usual week, with $n.';
}

/// Your week in full: the ring against your usual week, the totals, a bar per day (tap one for
/// its activities), by sport, against last week, the streak and goal, and the week's
/// activities, with arrows to step back through weeks. Opened from the Feed's This week card,
/// Progress, and the This week widget.
class YourWeekPage extends StatefulWidget {
  const YourWeekPage({super.key, required this.deps, this.now});
  final AppDeps deps;
  final DateTime Function()? now;

  @override
  State<YourWeekPage> createState() => _YourWeekPageState();
}

class _YourWeekPageState extends State<YourWeekPage> {
  List<LogItem>? _items;
  Object? _error;
  int _ago = 0;
  int? _day;

  /// How far back the arrows go: the week of the first activity.
  int _oldest = 0;

  DateTime get _now => widget.now?.call() ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final items = await widget.deps.logItems();
      if (!mounted) return;
      var first = _now;
      for (final i in items) {
        final t = DateTime.fromMillisecondsSinceEpoch(i.summary.startMs);
        if (t.isBefore(first)) first = t;
      }
      final weeks = calendarDays(Weeks.start(first), Weeks.start(_now)) ~/ 7;
      setState(() {
        _items = items;
        _oldest = math.max(0, weeks);
      });
    } on Exception catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void _step(int by) => setState(() {
    _ago = (_ago + by).clamp(0, _oldest);
    _day = null;
  });

  @override
  Widget build(BuildContext context) {
    final items = _items;
    if (_error != null) {
      return WpPage(
        title: 'Your week',
        children: [
          NoticeBanner(
            'Could not load your week: $_error',
            tone: PillTone.danger,
            icon: WpIcons.error,
          ),
        ],
      );
    }
    return ListenableBuilder(
      listenable: widget.deps.settings,
      builder: (context, _) {
        final imp = widget.deps.settings.imperial;
        final w = items == null
            ? null
            : WeekStats.of(
                items,
                _now,
                weeksAgo: _ago,
                target: widget.deps.settings.streakTarget,
              );
        return WpPage(
          title: 'Your week',
          children: [
            _header(context, w),
            const SizedBox(height: Sp.m),
            _ring(context, w, imp),
            if (w != null) ..._body(context, w, imp),
          ],
        );
      },
    );
  }

  Widget _header(BuildContext context, WeekStats? w) {
    final c = context.wp;
    final start =
        w?.start ?? Weeks.start(DateTime(_now.year, _now.month, _now.day));
    return Row(
      children: [
        WpIconButton(
          icon: const Icon(WpIcons.backChevron),
          tooltip: 'Week before',
          onPressed: w == null || _ago >= _oldest ? null : () => _step(1),
        ),
        Expanded(
          child: Semantics(
            liveRegion: true,
            child: Column(
              children: [
                Text(
                  weekLabel(_ago, start),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: c.ink,
                  ),
                ),
                Text(
                  weekRange(start),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: c.inkMuted),
                ),
              ],
            ),
          ),
        ),
        WpIconButton(
          icon: const Icon(WpIcons.chevronRight),
          tooltip: 'Week after',
          onPressed: _ago == 0 ? null : () => _step(-1),
        ),
      ],
    );
  }

  Widget _ring(BuildContext context, WeekStats? w, bool imp) {
    final c = context.wp;
    final unit = imp ? 'miles' : 'km';
    final usual = w?.usualM;
    final value = w == null ? '' : _one(w.distanceM, imp);
    final ring = WpRing(
      progress: w?.progress ?? 0,
      hue: WpMetric.distance.hue,
      size: 176,
      stroke: 14,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 40,
              fontWeight: FontWeight.w800,
              height: 1.05,
              color: c.ink,
              fontFeatures: wpTabular,
            ),
          ),
          Text(unit, style: TextStyle(fontSize: 14, color: c.inkMuted)),
          if (usual != null)
            Text(
              'usual week ${_one(usual, imp)} ${distanceUnit(imp)}',
              style: TextStyle(fontSize: 12, color: c.inkMuted),
            ),
        ],
      ),
    );
    return Center(
      child: Semantics(
        label: w == null
            ? 'Loading your week'
            : usual == null
            ? '$value $unit'
            : '$value $unit of your usual ${_one(usual, imp)}',
        excludeSemantics: true,
        // The Feed's ring grows into this one; other weeks have no ring to come from.
        child: _ago == 0
            ? Hero(
                tag: weekRingHero,
                flightShuttleBuilder: weekRingShuttle,
                child: ring,
              )
            : ring,
      ),
    );
  }

  List<Widget> _body(BuildContext context, WeekStats w, bool imp) {
    final c = context.wp;
    final unit = distanceUnit(imp);
    final names = [
      for (var i = 0; i < 7; i++) Weeks.nameOf(Weeks.weekdayAt(i)),
    ];
    final top = w.days.fold<double>(0, math.max);
    var day =
        _day ?? (w.current ? w.today : w.days.lastIndexWhere((d) => d > 0));
    if (day < 0) day = 0;
    final dayItems = w.on(day);
    final sportTotal = w.bySport.fold<double>(0, (a, s) => a + s.$3);
    final (curve, duration) = WpMotion.curve(context, WpMotion.spatialDefault);
    return [
      const SizedBox(height: Sp.m),
      Text(
        weekSentence(w, imp),
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 15, color: c.inkMuted),
      ),
      const SizedBox(height: Sp.m),
      WpCard(
        child: WpStatRow([
          WpStat('Time', _time(w.movingS)),
          WpStat('Climb', elevation(w.ascentM, imp)),
          WpStat('Activities', '${w.count}'),
        ]),
      ),
      const SizedBox(height: Sp.l),
      // The hint on the label's own line, at its baseline (the label is padded below).
      Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          const Expanded(child: WpGroupLabel('Day by day')),
          Padding(
            padding: const EdgeInsets.only(bottom: Sp.s, right: Sp.s),
            child: Text(
              'Tap a day',
              style: TextStyle(fontSize: 13, color: c.inkMuted),
            ),
          ),
        ],
      ),
      WpCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 150 + MediaQuery.textScalerOf(context).scale(36),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (var i = 0; i < 7; i++)
                    Expanded(
                      child: Semantics(
                        button: true,
                        selected: i == day,
                        enabled: !(w.current && i > w.today),
                        label: w.days[i] > 0
                            ? '${names[i]}, ${_one(w.days[i], imp)} $unit'
                            : '${names[i]}, ${w.on(i).isEmpty ? 'rest day' : '${w.on(i).length} activities'}',
                        excludeSemantics: true,
                        onTap: w.current && i > w.today
                            ? null
                            : () => setState(() => _day = i),
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: w.current && i > w.today
                              ? null
                              : () => setState(() => _day = i),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              if (w.days[i] > 0)
                                FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    _short1(w.days[i], imp),
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: c.inkMuted,
                                      fontFeatures: wpTabular,
                                    ),
                                  ),
                                ),
                              const SizedBox(height: 4),
                              AnimatedContainer(
                                duration: duration,
                                curve: curve,
                                margin: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                ),
                                height: w.days[i] > 0 && top > 0
                                    ? 10 + w.days[i] / top * 100
                                    : (w.on(i).isNotEmpty ? 10 : 4),
                                decoration: BoxDecoration(
                                  color: w.days[i] > 0 || w.on(i).isNotEmpty
                                      ? metricInk(
                                          context,
                                          WpMetric.distance.hue,
                                        )
                                      : c.contour,
                                  borderRadius: BorderRadius.circular(5),
                                  border: i == day
                                      ? Border.all(color: c.ink, width: 2)
                                      : null,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                Weeks.letters[i],
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: i == day
                                      ? FontWeight.w800
                                      : FontWeight.w600,
                                  color: w.current && i > w.today
                                      ? c.inkMuted.withValues(alpha: 0.5)
                                      : (i == day ? c.ink : c.inkMuted),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: Sp.m),
            Semantics(
              liveRegion: true,
              child: Text(
                names[day] + (w.today == day ? ', today' : ''),
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: c.ink,
                ),
              ),
            ),
            if (dayItems.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: Sp.xs),
                child: Text(
                  w.today == day
                      ? 'Nothing recorded yet today.'
                      : 'Rest day. Nothing recorded.',
                  style: TextStyle(fontSize: 14, color: c.inkMuted),
                ),
              )
            else
              for (final it in dayItems)
                _activity(context, it, imp, withDay: false),
          ],
        ),
      ),
      if (w.bySport.isNotEmpty) ...[
        const SizedBox(height: Sp.l),
        const WpGroupLabel('By sport'),
        WpCard(
          child: Column(
            children: [
              for (final s in w.bySport)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(sportIcon(s.$1), size: 20, color: c.inkMuted),
                          const SizedBox(width: Sp.s),
                          Expanded(
                            child: Text(
                              sportLabelForKey(s.$1),
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: c.ink,
                              ),
                            ),
                          ),
                          const SizedBox(width: Sp.s),
                          Flexible(
                            child: Text(
                              [
                                if (s.$2 > 0) '${_one(s.$2, imp)} $unit',
                                _time(s.$3),
                              ].join(' · '),
                              textAlign: TextAlign.end,
                              style: TextStyle(
                                fontSize: 14,
                                color: c.inkMuted,
                                fontFeatures: wpTabular,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      WpFlatBar(
                        fraction: sportTotal <= 0 ? 0 : s.$3 / sportTotal,
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
      const SizedBox(height: Sp.l),
      WpGroup([
        WpGroupRow('Last week', value: '${_one(w.lastM, imp)} $unit'),
        WpGroupRow(
          'Your usual week',
          subtitle: 'The average of the four weeks before',
          value: w.usualM == null ? 'Not yet' : '${_one(w.usualM!, imp)} $unit',
        ),
        WpGroupRow(
          'Streak',
          value: w.streak == 1 ? '1 week' : '${w.streak} weeks',
        ),
        WpGroupRow(
          'Weekly goal',
          value:
              '${w.count} of ${w.target} ${w.target == 1 ? 'activity' : 'activities'}${w.count >= w.target ? ', done' : ''}',
        ),
      ]),
      const SizedBox(height: Sp.l),
      const WpGroupLabel('Activities'),
      if (w.items.isEmpty)
        Text(
          w.current
              ? 'Nothing recorded this week yet.'
              : 'Nothing recorded that week.',
          style: TextStyle(fontSize: 15, color: c.inkMuted),
        )
      else
        WpCard(
          padding: const EdgeInsets.symmetric(
            horizontal: Sp.l,
            vertical: Sp.xs,
          ),
          child: Column(
            children: [for (final it in w.items) _activity(context, it, imp)],
          ),
        ),
    ];
  }

  Widget _activity(
    BuildContext context,
    LogItem it,
    bool imp, {
    bool withDay = true,
  }) {
    final c = context.wp;
    final s = it.summary;
    final at = DateTime.fromMillisecondsSinceEpoch(s.startMs);
    final time = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(at),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    final meta = withDay ? '${Weeks.nameOf(at.weekday)}, $time' : time;
    final right = s.distanceM > 0
        ? distance(s.distanceM, imp)
        : _time(s.manual || s.movingS <= 0 ? s.elapsedS : s.movingS);
    void open() => Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DetailPage(deps: widget.deps, id: it.id),
      ),
    );
    return Semantics(
      button: true,
      label: '${s.name}, $meta, $right',
      excludeSemantics: true,
      onTap: open,
      child: InkWell(
        onTap: open,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              Icon(sportIcon(s.sport), color: c.inkMuted),
              const SizedBox(width: Sp.m),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.name,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                    Text(
                      meta,
                      style: TextStyle(fontSize: 13, color: c.inkMuted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: Sp.s),
              Text(
                right,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: c.ink,
                  fontFeatures: wpTabular,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
