import 'package:material_ui/material_ui.dart';

import 'backend.dart';
import 'deps.dart';
import 'design/wp_tab_frame.dart';
import 'design/components.dart';
import 'design/wp_connected.dart';
import 'design/wp_controls.dart';
import 'design/wp_haptics.dart';
import 'design/wp_icons.dart';
import 'design/wp_shapes.dart';
import 'design/wp_stats.dart';
import 'format.dart';
import 'log_weeks.dart' show weekStart;
import 'models.dart';
import 'progress.dart';
import 'progress_screen.dart';
import 'streak.dart';
import 'streak_sheet.dart';
import 'design/wp_streak_flame.dart';
import 'theme.dart';
import 'training_load.dart';
import 'training_load_view.dart';
import 'weeks.dart';
import 'your_week.dart';

enum ProgressPeriod { week, month, year }

/// Progress (ADR 0007, the approved prototype): your streak first, then a week, month or year
/// as one big number with a plain sentence about the change, bars you can tap, the totals, the
/// split by sport, and your goals. Everything is worked out on the phone from your own log.
class ProgressView extends StatefulWidget {
  const ProgressView({
    super.key,
    required this.deps,
    this.now,
    this.onThisWeek,
  });
  final AppDeps deps;
  final DateTime Function()? now;

  /// Kept for the Log's wiring; the week is shown here in full now.
  final VoidCallback? onThisWeek;

  @override
  State<ProgressView> createState() => _ProgressViewState();
}

class _ProgressViewState extends State<ProgressView> {
  List<LogItem>? _items;
  String? _error;
  ProgressPeriod _period = ProgressPeriod.week;
  int? _bar;

  AppDeps get _d => widget.deps;
  DateTime get _now => widget.now?.call() ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    _d.logRevision.addListener(_load);
    _load();
    if (!_d.goals.loaded) _d.goals.load();
  }

  @override
  void dispose() {
    _d.logRevision.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final items = await _d.logItems();
      if (mounted) setState(() => _items = items);
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _goalActions(Goal g) => showGoalActions(context, _d, g, _now);

  Future<void> _chooseTarget() async {
    await chooseWeeklyTarget(context, _d.settings);
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(Sp.l),
        child: NoticeBanner(
          'Could not load your progress: $_error',
          tone: PillTone.danger,
          icon: WpIcons.error,
        ),
      );
    }
    final items = _items;
    if (items == null) return const SizedBox.shrink();
    if (items.isEmpty) {
      return ListView(
        padding: wpListPadding(context, const EdgeInsets.all(Sp.l)),
        children: const [
          EmptyState(
            'Your progress builds up as you record. Record an activity and it appears here.',
            icon: WpIcons.chart,
          ),
        ],
      );
    }
    return ListenableBuilder(
      listenable: Listenable.merge([_d.settings, _d.goals]),
      builder: (context, _) {
        final c = context.wp;
        final now = _now;
        final imp = _d.settings.imperial;
        final p = PeriodSummary.of(items, now, _period);
        final unit = distanceUnit(imp);
        double conv(double m) => imp ? m / 1609.344 : m / 1000;
        // Strength, yoga and other time-only weeks are shown in time, never as "0.0 km".
        final byTime = p.byTime;
        final barValues = byTime
            ? [for (final v in p.timeBars) v / 3600]
            : [for (final v in p.bars) conv(v)];
        final sports = p.sportsByTime ? p.sportTime : p.bySport;
        // The bar shown first: the latest one with something in it, up to today.
        var latest = p.current;
        while (latest > 0 && barValues[latest] <= 0) {
          latest--;
        }
        final bar = (_bar ?? latest).clamp(0, barValues.length - 1);
        final most = sports.values.fold(0.0, (a, b) => a > b ? a : b);
        return ListView(
          padding: wpListPadding(
            context,
            const EdgeInsets.fromLTRB(20, 13, 20, 24),
          ),
          children: [
            if (items.isNotEmpty) ...[
              StreakFullCard(
                info: StreakInfo.of(
                  items,
                  now,
                  _d.settings.streakTarget,
                  recentWeeks: 10,
                ),
                onChange: _chooseTarget,
                seen: _d.settings.streakSeen,
                onShown: (n) => _d.settings.streakSeen = n,
              ),
              const SizedBox(height: 26),
            ],
            _Heading(
              'Goals',
              action: _d.goals.full
                  ? null
                  : WpButton.tonal(
                      onPressed: () => showGoalSheet(context, _d, now: now),
                      child: const Text('Add a goal'),
                    ),
            ),
            if (_d.goals.goals.isEmpty)
              Text(
                'A goal gives the week or month a number to aim for.',
                style: TextStyle(fontSize: 16, color: c.inkMuted),
              ),
            for (final g in _d.goals.goals)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: GoalCard(
                  goal: g,
                  status: goalStatus(g, items, now),
                  imperial: imp,
                  now: now,
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          GoalPage(deps: _d, goalId: g.id, now: widget.now),
                    ),
                  ),
                  onLongPress: () => _goalActions(g),
                ),
              ),
            const SizedBox(height: 16),
            WpConnectedChoice<ProgressPeriod>(
              choices: const [
                WpChoice(ProgressPeriod.week, 'Week'),
                WpChoice(ProgressPeriod.month, 'Month'),
                WpChoice(ProgressPeriod.year, 'Year'),
              ],
              selected: _period,
              onChanged: (v) => setState(() {
                _period = v;
                _bar = null;
              }),
            ),
            const SizedBox(height: 18),
            Text(
              p.title.toUpperCase(),
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.8,
                color: c.inkMuted,
              ),
            ),
            Text.rich(
              TextSpan(
                text: byTime
                    ? timeWords(p.seconds)
                    : conv(p.metres).toStringAsFixed(1),
                children: [
                  if (!byTime)
                    TextSpan(
                      text: ' $unit',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                        color: c.inkMuted,
                      ),
                    ),
                ],
              ),
              style: TextStyle(
                fontSize: 44,
                fontWeight: FontWeight.w700,
                height: 1.15,
                color: c.ink,
                fontFeatures: wpTabular,
              ),
            ),
            Row(
              children: [
                if ((byTime ? p.trendS : p.trend) != 0) ...[
                  Icon(
                    (byTime ? p.trendS : p.trend) > 0
                        ? WpIcons.trendUp
                        : WpIcons.trendDown,
                    size: 18,
                    color: c.inkMuted,
                  ),
                  const SizedBox(width: 6),
                ],
                Expanded(
                  child: Text(
                    byTime ? p.trendTimeWords() : p.trendWords(conv, unit),
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: c.inkMuted,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: c.card(),
              child: Column(
                children: [
                  PeriodBars(
                    values: barValues,
                    unit: byTime ? 'h' : unit,
                    labels: p.labels,
                    selected: bar,
                    upTo: p.current,
                    onSelect: (i) {
                      WpHaptics.play(WpHaptic.select);
                      setState(() => _bar = i);
                    },
                  ),
                  WpStatRow(rule: true, [
                    WpStat.duration('Time', p.seconds),
                    WpStat('Activities', '${p.count}'),
                    WpStat(
                      'Climbed',
                      elevation(p.climb, imp).split(' ').first,
                      unit: imp ? 'ft' : 'm',
                    ),
                  ]),
                  // Its own row at the foot of the card, as wide as the card, with room above it.
                  if (_period == ProgressPeriod.week) ...[
                    const SizedBox(height: Sp.m),
                    SizedBox(
                      width: double.infinity,
                      child: WpButton.tonal(
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                YourWeekPage(deps: _d, now: widget.now),
                          ),
                        ),
                        child: const Text('See your week'),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (sports.isNotEmpty) ...[
              _Heading(p.sportsByTime ? 'By sport, in time' : 'By sport'),
              for (final e in sports.entries)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      WpIconTile(
                        icon: sportIcon(e.key),
                        size: 39,
                        radius: 21,
                        iconSize: 23,
                      ),
                      const SizedBox(width: 13),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    sportLabelForKey(e.key),
                                    style: TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.w600,
                                      color: c.ink,
                                    ),
                                  ),
                                ),
                                Text(
                                  p.sportsByTime
                                      ? timeWords(e.value)
                                      : '${conv(e.value).toStringAsFixed(1)} $unit',
                                  style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                    color: c.ink,
                                    fontFeatures: wpTabular,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            WpFlatBar(fraction: most <= 0 ? 0 : e.value / most),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            const _Heading('Training load'),
            TrainingLoadCard(
              load: TrainingLoad.of(items, now, _d.settings.body),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) =>
                      TrainingLoadPage(deps: _d, items: items, now: now),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 21),
              child: Text(
                'Everything here is worked out on this phone from your own activities.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: c.inkMuted),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text, {this.action});
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 31, bottom: 10),
    child: Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      runSpacing: 8,
      children: [
        Semantics(
          header: true,
          child: Text(
            text.toUpperCase(),
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.84,
              color: context.wp.inkMuted,
            ),
          ),
        ),
        ?action,
      ],
    ),
  );
}

/// A week, month or year from the log: totals, one bar per day (or month), and the change from
/// the same point of the period before.
class PeriodSummary {
  PeriodSummary._({
    required this.title,
    required this.metres,
    required this.seconds,
    required this.climb,
    required this.count,
    required this.bars,
    required this.labels,
    required this.current,
    required this.trend,
    required this.bySport,
    required this.period,
    this.timeBars = const [],
    this.sportTime = const {},
    this.trendS = 0,
  });
  final String title;

  /// The same in time, for periods (or sports) with no distance: strength, yoga, a workout
  /// without GPS. Seconds.
  final List<double> timeBars;
  final Map<String, double> sportTime;
  final double trendS;

  /// Nothing with a distance, but time spent: the period is shown in time, not "0.0 km".
  bool get byTime => metres <= 0 && seconds > 0;

  /// A sport without distance in the list: the sports are compared by time.
  bool get sportsByTime => bySport.values.any((v) => v <= 0);

  String trendTimeWords() {
    final m = (trendS.abs() / 60).round();
    if (m < 1) return 'The same as $_before so far';
    return '${timeWords(trendS.abs())} ${trendS > 0 ? 'more' : 'less'} than $_before so far';
  }

  final double metres, seconds, climb;
  final int count;
  final List<double> bars;
  final List<String> labels;

  /// The bar for today (or this month).
  final int current;

  /// Metres more (positive) or less than the period before, up to the same point.
  final double trend;
  final Map<String, double> bySport;
  final ProgressPeriod period;

  static const _months = [
    'January', 'February', 'March', 'April', 'May', 'June', 'July', //
    'August', 'September', 'October', 'November', 'December',
  ];
  static const _short = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', //
    'Nov', 'Dec',
  ];

  String get _before => switch (period) {
    ProgressPeriod.week => 'last week',
    ProgressPeriod.month => 'last month',
    ProgressPeriod.year => 'last year',
  };

  String trendWords(double Function(double) conv, String unit) {
    final v = conv(trend.abs());
    if (v < 0.05) return 'The same as $_before so far';
    return '${v.toStringAsFixed(1)} $unit ${trend > 0 ? 'more' : 'less'} than $_before so far';
  }

  static PeriodSummary of(
    List<LogItem> items,
    DateTime now,
    ProgressPeriod period,
  ) {
    final today = DateTime(now.year, now.month, now.day);
    late DateTime start, end, prevStart, prevSoFar;
    late List<String> labels;
    late int current;
    late String title;
    switch (period) {
      case ProgressPeriod.week:
        start = weekStart(now);
        end = DateTime(start.year, start.month, start.day + 7);
        prevStart = DateTime(start.year, start.month, start.day - 7);
        prevSoFar = DateTime(today.year, today.month, today.day - 6);
        labels = Weeks.letters;
        current = Weeks.indexOf(now);
        final last = DateTime(start.year, start.month, start.day + 6);
        title =
            'This week · ${_short[start.month - 1]} ${start.day} to ${_short[last.month - 1]} ${last.day}';
      case ProgressPeriod.month:
        start = DateTime(now.year, now.month);
        end = DateTime(now.year, now.month + 1);
        prevStart = DateTime(now.year, now.month - 1);
        prevSoFar = DateTime(now.year, now.month - 1, now.day + 1);
        final n = calendarDays(start, end);
        labels = [
          for (var d = 1; d <= n; d++) d == 1 || d % 7 == 1 ? '$d' : '',
        ];
        current = now.day - 1;
        title = '${_months[now.month - 1]} ${now.year}';
      case ProgressPeriod.year:
        start = DateTime(now.year);
        end = DateTime(now.year + 1);
        prevStart = DateTime(now.year - 1);
        prevSoFar = DateTime(now.year - 1, now.month, now.day + 1);
        labels = [for (final m in _short) m.substring(0, 1)];
        current = now.month - 1;
        title = '${now.year}';
    }
    final bars = List<double>.filled(labels.length, 0);
    final timeBars = List<double>.filled(labels.length, 0);
    var metres = 0.0, seconds = 0.0, climb = 0.0, prev = 0.0, prevS = 0.0;
    var count = 0;
    final bySport = <String, double>{};
    final sportTime = <String, double>{};
    for (final i in items) {
      final s = i.summary;
      final at = DateTime.fromMillisecondsSinceEpoch(s.startMs);
      if (!at.isBefore(prevStart) &&
          at.isBefore(prevSoFar) &&
          at.isBefore(start)) {
        prev += s.distanceM;
        prevS += activeSeconds(s);
      }
      if (at.isBefore(start) || !at.isBefore(end)) continue;
      metres += s.distanceM;
      seconds += activeSeconds(s);
      climb += s.elevationGainM;
      count++;
      bySport[s.sport] = (bySport[s.sport] ?? 0) + s.distanceM;
      sportTime[s.sport] = (sportTime[s.sport] ?? 0) + activeSeconds(s);
      final idx = switch (period) {
        ProgressPeriod.week => Weeks.indexOf(at),
        ProgressPeriod.month => at.day - 1,
        ProgressPeriod.year => at.month - 1,
      };
      bars[idx] += s.distanceM;
      timeBars[idx] += activeSeconds(s);
    }
    final sorted = bySport.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final sortedTime = sportTime.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return PeriodSummary._(
      title: title,
      metres: metres,
      seconds: seconds,
      climb: climb,
      count: count,
      bars: bars,
      labels: labels,
      current: current,
      trend: metres - prev,
      bySport: {for (final e in sorted) e.key: e.value},
      period: period,
      timeBars: timeBars,
      sportTime: {for (final e in sortedTime) e.key: e.value},
      trendS: seconds - prevS,
    );
  }
}

/// Bars you can tap: the chosen one is in the accent colour with its value above it, the rest
/// in a quiet outline colour; days still to come are an empty stub.
class PeriodBars extends StatelessWidget {
  const PeriodBars({
    super.key,
    required this.values,
    required this.labels,
    required this.selected,
    required this.upTo,
    required this.onSelect,
    this.unit = '',
  });
  final List<double> values;
  final List<String> labels;

  /// "km", "mi" or "h", said after each value.
  final String unit;
  final int selected;

  /// Bars after this one are still to come.
  final int upTo;
  final ValueChanged<int> onSelect;

  static const _h = 105.0;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final most = values.fold(0.0, (a, b) => a > b ? a : b);
    final many = values.length > 12;
    return SizedBox(
      height: _h + 46,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < values.length; i++)
            Expanded(
              child: Semantics(
                button: true,
                selected: i == selected,
                label: '${labels[i]} ${values[i].toStringAsFixed(1)} $unit',
                excludeSemantics: true,
                onTap: () => onSelect(i),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onSelect(i),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      SizedBox(
                        height: 18,
                        child: i == selected && values[i] > 0
                            ? FittedBox(
                                child: Text(
                                  values[i].toStringAsFixed(1),
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: c.ink,
                                    fontFeatures: wpTabular,
                                  ),
                                ),
                              )
                            : null,
                      ),
                      const SizedBox(height: 4),
                      Container(
                        height: most <= 0 || values[i] <= 0
                            ? 4
                            : (values[i] / most * _h).clamp(4.0, _h),
                        margin: EdgeInsets.symmetric(horizontal: many ? 1 : 7),
                        decoration: BoxDecoration(
                          color: values[i] <= 0
                              ? c.surfaceHigh
                              : (i == selected ? c.primary : c.outline),
                          borderRadius: BorderRadius.circular(many ? 3 : 8),
                        ),
                      ),
                      Container(height: 1, color: c.contour),
                      SizedBox(
                        height: 22,
                        child: Center(
                          child: Text(
                            labels[i],
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.visible,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: i == selected
                                  ? FontWeight.w700
                                  : FontWeight.w600,
                              color: i == selected ? c.ink : c.inkMuted,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Your streak in full (Log, Progress): the flame, how long it is and your best, one sentence,
/// the last ten weeks as dots, this week against the target, and the target with Change.
class StreakFullCard extends StatelessWidget {
  const StreakFullCard({
    super.key,
    required this.info,
    required this.onChange,
    this.seen,
    this.onShown,
  });
  final StreakInfo info;
  final VoidCallback onChange;

  /// The streak length celebrated last time; a longer one plays the growing-flame moment once.
  final int? seen;
  final ValueChanged<int>? onShown;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final on = c.onFlameContainer;
    final best = info.best;
    return StreakMoment(
      weeks: info.length,
      seen: seen,
      onShown: onShown,
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: c.flameContainer,
          borderRadius: BorderRadius.circular(31),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                WpStreakFlame(weeks: info.length, size: 60),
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
                      Text(
                        info.length > 0
                            ? 'Best: $best ${best == 1 ? 'week' : 'weeks'}'
                            : 'Best so far: $best ${best == 1 ? 'week' : 'weeks'}. A new one can start any week.',
                        style: TextStyle(fontSize: 16, color: on),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(
              info.message,
              style: TextStyle(fontSize: 17, height: 1.3, color: on),
            ),
            const SizedBox(height: 16),
            WpStreakWeeks(info, color: on, size: 23, spread: true),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Flexible(
                  child: Text(
                    '${info.recent.length} weeks ago',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: on,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  'This week',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: on,
                  ),
                ),
              ],
            ),
            Container(
              margin: const EdgeInsets.only(top: 16),
              padding: const EdgeInsets.only(top: 16),
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: on.withValues(alpha: 0.18)),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'This week',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: on,
                      ),
                    ),
                  ),
                  Text(
                    '${info.thisWeek.clamp(0, info.target)} of ${info.target}',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                      color: on,
                      fontFeatures: wpTabular,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            WpFlatBar(
              fraction: info.thisWeek / info.target,
              color: on,
              track: on.withValues(alpha: 0.2),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Target: ${info.target} a week',
                    style: TextStyle(fontSize: 16, color: on),
                  ),
                ),
                WpButton.tonal(
                  onPressed: onChange,
                  surface: true,
                  child: const Text('Change'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Seconds as "45 min" or "3 h 20".
String timeWords(double seconds) {
  final m = (seconds / 60).round();
  if (m < 60) return '$m min';
  final h = m ~/ 60, r = m % 60;
  return r == 0 ? '$h h' : '$h h ${r.toString().padLeft(2, '0')}';
}
