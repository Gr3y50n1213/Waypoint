import 'package:material_ui/material_ui.dart';

import 'design/motion.dart';
import 'design/wp_haptics.dart';
import 'design/wp_icons.dart';
import 'design/wp_controls.dart';
import 'design/wp_overlays.dart';
import 'design/wp_stats.dart';
import 'format.dart';
import 'log_rows.dart';
import 'log_weeks.dart' show weekStart;
import 'models.dart';
import 'theme.dart';
import 'weeks.dart';

/// The mark a sport leaves on a calendar day: a shape, so sports can be told apart without
/// colour (run a dot, walk a ring, ride a square, hike a diamond, swim a triangle, strength a
/// bar, yoga a cross).
class SportMark extends StatelessWidget {
  const SportMark(this.sport, {super.key, required this.color, this.size = 8});
  final String sport;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: CustomPaint(painter: _MarkPainter(sport, color)),
  );
}

class _MarkPainter extends CustomPainter {
  _MarkPainter(this.sport, this.color);
  final String sport;
  final Color color;

  @override
  void paint(Canvas canvas, Size s) {
    final fill = Paint()..color = color;
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = s.width * 0.22;
    final c = s.center(Offset.zero);
    final r = s.width / 2;
    switch (sport) {
      case 'walk':
        canvas.drawCircle(c, r - line.strokeWidth / 2, line);
      case 'ride':
        canvas.drawRRect(
          RRect.fromRectAndRadius(Offset.zero & s, Radius.circular(r * 0.3)),
          fill,
        );
      case 'hike':
        canvas.drawPath(
          Path()
            ..moveTo(c.dx, 0)
            ..lineTo(s.width, c.dy)
            ..lineTo(c.dx, s.height)
            ..lineTo(0, c.dy)
            ..close(),
          fill,
        );
      case 'swim':
        canvas.drawPath(
          Path()
            ..moveTo(c.dx, 0)
            ..lineTo(s.width, s.height)
            ..lineTo(0, s.height)
            ..close(),
          fill,
        );
      case 'strength':
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(0, s.height * 0.3, s.width, s.height * 0.4),
            Radius.circular(r * 0.2),
          ),
          fill,
        );
      case 'yoga':
        final w = s.width * 0.32;
        canvas.drawRect(Rect.fromLTWH(c.dx - w / 2, 0, w, s.height), fill);
        canvas.drawRect(Rect.fromLTWH(0, c.dy - w / 2, s.width, w), fill);
      default:
        canvas.drawCircle(c, r, fill);
    }
  }

  @override
  bool shouldRepaint(_MarkPainter old) =>
      old.sport != sport || old.color != color;
}

/// The Log as a month: a real month grid (starting on your week's first day) with a mark for each sport you did that
/// day, the month's totals and a legend in the same card, and the chosen day's activities
/// underneath. Arrows step between months; there is nothing to step to past this month or
/// before your first activity.
class LogCalendar extends StatefulWidget {
  const LogCalendar({
    super.key,
    required this.items,
    required this.imperial,
    required this.now,
    required this.onOpen,
    this.selectedId,
  });
  final List<LogItem> items;
  final bool imperial;
  final DateTime now;
  final ValueChanged<LogItem> onOpen;
  final String? selectedId;

  @override
  State<LogCalendar> createState() => _LogCalendarState();
}

class _LogCalendarState extends State<LogCalendar> {
  late DateTime _month = DateTime(widget.now.year, widget.now.month);
  DateTime? _day;

  static DateTime _date(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return DateTime(d.year, d.month, d.day);
  }

  Map<DateTime, List<LogItem>> get _byDay {
    final m = <DateTime, List<LogItem>>{};
    for (final i in widget.items) {
      (m[_date(i.summary.startMs)] ??= []).add(i);
    }
    for (final l in m.values) {
      l.sort((a, b) => b.summary.startMs.compareTo(a.summary.startMs));
    }
    return m;
  }

  DateTime? get _first {
    DateTime? f;
    for (final i in widget.items) {
      final d = _date(i.summary.startMs);
      if (f == null || d.isBefore(f)) f = d;
    }
    return f;
  }

  /// The day shown under the grid: the one you tapped, or else the latest day with an activity
  /// in this month, or else today when it is this month.
  DateTime? _shownDay(Map<DateTime, List<LogItem>> byDay) {
    if (_day != null &&
        _day!.month == _month.month &&
        _day!.year == _month.year) {
      return _day;
    }
    final inMonth =
        byDay.keys
            .where((d) => d.year == _month.year && d.month == _month.month)
            .toList()
          ..sort();
    if (inMonth.isNotEmpty) return inMonth.last;
    final t = widget.now;
    return t.year == _month.year && t.month == _month.month
        ? DateTime(t.year, t.month, t.day)
        : null;
  }

  void _step(int by) {
    WpHaptics.play(WpHaptic.select);
    setState(() {
      _month = DateTime(_month.year, _month.month + by);
      _day = null;
    });
  }

  /// Tap the month's name: pick a year, then a month, instead of stepping back one at a time
  /// through years of imports.
  Future<void> _jump() async {
    final first = _first;
    if (first == null) return;
    final now = widget.now;
    var year = _month.year;
    if (first.year < now.year) {
      final y = await showWpChoiceSheet<int>(
        context,
        title: 'Go to a year',
        options: [for (var y = now.year; y >= first.year; y--) (y, '$y')],
        selected: _month.year,
      );
      if (y == null || !mounted) return;
      year = y;
    }
    final from = year == first.year ? first.month : 1;
    final to = year == now.year ? now.month : 12;
    final m = await showWpChoiceSheet<int>(
      context,
      title: 'Go to a month in $year',
      options: [for (var m = to; m >= from; m--) (m, _months[m - 1])],
      selected: year == _month.year ? _month.month : to,
    );
    if (m == null || !mounted) return;
    WpHaptics.play(WpHaptic.select);
    setState(() {
      _month = DateTime(year, m);
      _day = null;
    });
  }

  static const _months = [
    'January', 'February', 'March', 'April', 'May', 'June', 'July', //
    'August', 'September', 'October', 'November', 'December',
  ];
  static const _days = [
    'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', //
    'Sunday',
  ];
  static const _short = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', //
    'Nov', 'Dec',
  ];

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final byDay = _byDay;
    final today = DateTime(widget.now.year, widget.now.month, widget.now.day);
    final thisMonth = DateTime(today.year, today.month);
    final first = _first;
    final canBack =
        first != null && _month.isAfter(DateTime(first.year, first.month));
    final canNext = _month.isBefore(thisMonth);
    final gridStart = weekStart(_month);
    final monthEnd = DateTime(_month.year, _month.month + 1);
    final weeks = (calendarDays(gridStart, monthEnd) / 7).ceil();
    final shown = _shownDay(byDay);
    final inMonth = [
      for (final e in byDay.entries)
        if (e.key.year == _month.year && e.key.month == _month.month)
          ...e.value,
    ];
    final metres = inMonth.fold(0.0, (a, i) => a + i.summary.distanceM);
    final seconds = inMonth.fold(0.0, (a, i) => a + i.summary.movingS);
    final sports = <String>{for (final i in inMonth) i.summary.sport}.toList()
      ..sort();
    final (curve, duration) = WpMotion.curve(context, WpMotion.effectsDefault);

    Widget cell(DateTime d) {
      final own = d.month == _month.month;
      final future = d.isAfter(today);
      final acts = byDay[d] ?? const <LogItem>[];
      final on = shown != null && d == shown && own;
      final isToday = d == today;
      final ink = on ? c.onPrimary : (own && !future ? c.ink : c.inkMuted);
      final marks = own
          ? <String>{for (final a in acts) a.summary.sport}.take(3)
          : const <String>[];
      return Expanded(
        child: Semantics(
          button: own,
          // A day still to come cannot be opened yet.
          enabled: own ? !future : null,
          selected: on,
          label:
              '${_days[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}, ${acts.isEmpty ? 'nothing logged' : '${acts.length} ${acts.length == 1 ? 'activity' : 'activities'}'}',
          excludeSemantics: true,
          onTap: own && !future ? () => setState(() => _day = d) : null,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: own && !future
                ? () {
                    WpHaptics.play(WpHaptic.select);
                    setState(() => _day = d);
                  }
                : null,
            child: SizedBox(
              height: 55,
              child: Center(
                child: AnimatedContainer(
                  duration: duration,
                  curve: curve,
                  width: 38,
                  height: 51,
                  decoration: BoxDecoration(
                    color: on ? c.primary : null,
                    borderRadius: BorderRadius.circular(19),
                    border: isToday && !on
                        ? Border.all(color: c.outline, width: 2)
                        : null,
                  ),
                  child: MediaQuery.withClampedTextScaling(
                    maxScaleFactor: 1.25,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            '${d.day}',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                              color: ink,
                              fontFeatures: wpTabular,
                            ),
                          ),
                          const SizedBox(height: 4),
                          SizedBox(
                            height: 8,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (final m in marks) ...[
                                  if (m != marks.first)
                                    const SizedBox(width: 3),
                                  SportMark(m, color: on ? c.onPrimary : c.ink),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget dow(String s) => Expanded(
      child: Padding(
        padding: const EdgeInsets.only(top: 5, bottom: 8),
        child: Text(
          s,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: c.inkMuted,
          ),
        ),
      ),
    );

    final dayItems = shown == null
        ? const <LogItem>[]
        : (byDay[shown] ?? const []);
    final dayMetres = dayItems.fold(0.0, (a, i) => a + i.summary.distanceM);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 21, bottom: 13),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  liveRegion: true,
                  button: canBack || canNext,
                  hint: canBack || canNext ? 'Choose a month' : null,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(Rad.field),
                      onTap: canBack || canNext ? _jump : null,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          // 48 high to touch (the Android minimum); the row is 48 already, so the
                          // title stays where it was.
                          vertical: 8.5,
                          horizontal: 4,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                '${_months[_month.month - 1]} ${_month.year}',
                                style: TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w700,
                                  color: c.ink,
                                ),
                              ),
                            ),
                            if (canBack || canNext) ...[
                              const SizedBox(width: 4),
                              Icon(WpIcons.expand, color: c.inkMuted),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              WpIconButton(
                tooltip: 'Previous month',
                icon: const Icon(WpIcons.backChevron),
                onPressed: canBack ? () => _step(-1) : null,
              ),
              WpIconButton(
                tooltip: 'Next month',
                icon: const Icon(WpIcons.chevronRight),
                onPressed: canNext ? () => _step(1) : null,
              ),
            ],
          ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(13, 13, 13, 18),
          decoration: c.card(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // The letters follow the week rule, as the grid does (Sunday first in the US).
              Row(children: [for (final s in Weeks.letters) dow(s)]),
              for (var w = 0; w < weeks; w++)
                Row(
                  children: [
                    for (var k = 0; k < 7; k++)
                      cell(
                        DateTime(
                          gridStart.year,
                          gridStart.month,
                          gridStart.day + w * 7 + k,
                        ),
                      ),
                  ],
                ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: WpStatRow(rule: true, [
                  WpStat(
                    'Distance',
                    (widget.imperial ? metres / 1609.344 : metres / 1000)
                        .toStringAsFixed(1),
                    unit: distanceUnit(widget.imperial),
                  ),
                  WpStat('Activities', '${inMonth.length}'),
                  WpStat.duration('Time', seconds),
                ]),
              ),
              if (sports.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 18,
                    runSpacing: 6,
                    children: [
                      for (final s in sports)
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SportMark(s, color: c.ink),
                            const SizedBox(width: 6),
                            Text(
                              sportLabelForKey(s),
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: c.inkMuted,
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        if (shown != null) ...[
          const SizedBox(height: 8),
          LogGroupHeader(
            '${_days[shown.weekday - 1]}, ${_short[shown.month - 1]} ${shown.day}',
            total: dayMetres > 0
                ? totalDistance(dayMetres, widget.imperial)
                : null,
            ink: true,
          ),
          if (dayItems.isEmpty)
            Text(
              shown == today
                  ? 'Nothing logged yet today.'
                  : 'Nothing logged this day.',
              style: TextStyle(fontSize: 16, color: c.inkMuted),
            ),
          for (var i = 0; i < dayItems.length; i++)
            LogRow(
              item: dayItems[i],
              imperial: widget.imperial,
              subtitle: _sub(context, dayItems[i]),
              first: i == 0,
              last: i == dayItems.length - 1,
              selected: dayItems[i].id == widget.selectedId,
              onTap: () => widget.onOpen(dayItems[i]),
            ),
        ],
        const SizedBox(height: 16),
      ],
    );
  }

  /// "4:12 PM · 47:38".
  String _sub(BuildContext context, LogItem i) {
    final d = DateTime.fromMillisecondsSinceEpoch(i.summary.startMs);
    final time = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(d),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    return '$time · ${clock(i.summary.elapsedS)}';
  }
}
