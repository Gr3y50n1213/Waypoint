import 'dart:ui' show Brightness;

import 'design/components.dart' show sportIcon;
import 'design/wp_palette.dart';
import 'format.dart';
import 'log_weeks.dart';
import 'models.dart';
import 'progress.dart';
import 'streak.dart';
import 'week_summary.dart';
import 'calories.dart' show BodyInfo;
import 'training_load.dart';
import 'weeks.dart';
import 'progress_screen.dart'
    show goalPaceText, goalTitle, goalUnit, goalValue, kmValue;

/// Sports short enough for a widget button.
const _shortSports = [
  'Run',
  'Ride',
  'Walk',
  'Hike',
  'Swim',
  'Strength',
  'Yoga',
];

/// What the home-screen widgets show, worked out with the same code as the Log and Progress
/// so the numbers always agree. Only totals and names: never a place or a route.
Map<String, Object?> widgetSnapshot({
  required List<LogItem> items,
  required List<Goal> goals,
  required bool imperial,
  required List<int> recentSports,
  WpAccent accent = WpAccent.moss,
  int streakTarget = 3,
  BodyInfo body = const BodyInfo(),
  required DateTime now,
}) {
  final data = ProgressData.compute(items, now);
  final load = TrainingLoad.of(items, now, body, keep: 42);
  final ws = WeekSummary.of(items, now, goals);
  final streak = StreakInfo.of(items, now, streakTarget);
  final week = data.weeks.isEmpty ? null : data.weeks.last;
  final byTime = data.metric == ProgressMetric.time;
  final metres = week?.metres ?? 0;
  final secs = week?.seconds ?? 0;
  final count = week?.count ?? 0;

  Map<String, Object?>? goal;
  final g = goals.where((g) => !g.paused).firstOrNull;
  if (g != null) {
    final s = goalStatus(g, items, now);
    goal = {
      'title': goalTitle(g, now),
      'done': goalValue(g.kind, s.done, imperial),
      'target': goalValue(g.kind, g.target, imperial),
      'unit': goalUnit(g.kind, imperial, value: g.target),
      'fraction': (s.done / g.target).clamp(0.0, 1.0),
      'status': goalPaceText(g, s, imperial),
    };
  }

  final newest = [...items]
    ..sort((a, b) => b.summary.startMs.compareTo(a.summary.startMs));
  Map<String, Object?>? last;
  if (newest.isNotEmpty) {
    final a = newest.first.summary;
    final t = activeSeconds(a);
    final hasDistance = a.distanceM > 0;
    last = {
      'sport': sportLabelForKey(a.sport),
      'icon': sportIcon(a.sport).codePoint,
      'when': _when(a.startMs, now),
      // So the widget can say "Yesterday" tomorrow without the app (HomeWidgets.kt).
      'start_ms': a.startMs,
      'name': a.name.isEmpty
          ? defaultActivityName(a.startMs, sportLabelForKey(a.sport))
          : a.name,
      'distance': hasDistance ? distance(a.distanceM, imperial) : clock(t),
      'detail': !hasDistance
          ? ''
          : a.sport == 'ride'
          ? '${clock(t)} · ${speed(a.distanceM, t, imperial)}'
          : '${clock(t)} · ${pace(a.distanceM, t, imperial)}',
    };
  }

  return {
    'unit': distanceUnit(imperial),
    'palette': {
      'light': _palette(WpPalette.of(accent, Brightness.light)),
      'dark': _palette(WpPalette.of(accent, Brightness.dark)),
    },
    'imperial': imperial,
    'week': {
      'start_ms': weekStart(now).millisecondsSinceEpoch,
      // The next week's start on the calendar: a week with a clock change is not 7 x 24 hours.
      'end_ms': _nextWeek(weekStart(now)).millisecondsSinceEpoch,
      'big': byTime ? hoursMinutes(secs) : kmValue(metres, imperial),
      'unit': byTime ? 'h' : distanceUnit(imperial),
      'line': count == 0
          ? 'Nothing yet this week.'
          : '${byTime ? '' : '${hoursMinutes(secs)} · '}$count ${count == 1 ? 'activity' : 'activities'}',
      'count': count,
      'metres': metres,
      'seconds': secs,
      'per_day': ws.perDayMetres,
      'goal_fraction': ws.goalFraction,
      'goal_text': ws.goalMetres == null
          ? null
          : '${kmValue(metres, imperial)} of ${kmValue(ws.goalMetres!, imperial)} ${distanceUnit(imperial)}',
      'days': [
        for (final d in data.days)
          d == DayState.done || d == DayState.todayDone,
      ],
      'today': data.today,
      // Day letters in this person's week order (weeks.dart), for the day bars.
      'letters': Weeks.letters,
    },
    'goal': goal,
    'last': last,
    // Training load (training_load.dart): the word, the three numbers, the last six weeks.
    'load': {
      'word': load.learning
          ? 'Still settling'
          : LoadState.forDay(load.today).word,
      'learning': load.learning,
      'fitness': load.today.fitness.round(),
      'recent': load.today.fatigue.round(),
      // Recent against your usual, in percent (plus is more); null while settling or light.
      'change': load.changeShown?.round(),
      'fit': [for (final d in load.days) (d.fitness * 10).round() / 10],
      'tired': [for (final d in load.days) (d.fatigue * 10).round() / 10],
    },
    'streak': {
      'weeks': streak.length,
      'best': streak.best,
      'target': streak.target,
      'this_week': streak.thisWeek,
      'message': streak.message,
      'recent': streak.recent,
    },
    'sports': [
      // Your three most used sports, in a steady order so the buttons never swap places.
      for (final code in [...recentSports.take(3)]..sort())
        {
          'code': code,
          'label': code >= 0 && code < _shortSports.length
              ? _shortSports[code]
              : sportLabels[code.clamp(0, sportLabels.length - 1)],
          'icon': sportIcon(sportKeys[code.clamp(0, sportKeys.length - 1)])
              .codePoint,
        },
    ],
  };
}

/// The colours the widgets and the recording notification draw with: the person's accent, light
/// and dark, as ARGB numbers.
Map<String, int> _palette(WpPalette p) => {
  'p': p.primary.toARGB32(),
  'onp': p.onPrimary.toARGB32(),
  'pc': p.primaryContainer.toARGB32(),
  'onpc': p.onPrimaryContainer.toARGB32(),
  'bg': p.background.toARGB32(),
  's1': p.surface1.toARGB32(),
  's2': p.surface2.toARGB32(),
  's3': p.surface3.toARGB32(),
  'ink': p.ink.toARGB32(),
  'mut': p.muted.toARGB32(),
  'outs': p.outline.toARGB32(),
  'outv': p.outlineSoft.toARGB32(),
  'sc': p.selected.toARGB32(),
  'onsc': p.onSelected.toARGB32(),
  'fl': p.flame.toARGB32(),
  'onfl': p.onFlame.toARGB32(),
  'flc': p.flameContainer.toARGB32(),
  'onflc': p.onFlameContainer.toARGB32(),
  'dng': p.danger.toARGB32(),
  // The support green data lines use (fitness on the Training load widget).
  'pos': p.positive.toARGB32(),
};

String _when(int ms, DateTime now) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final days = calendarDays(d, now);
  if (days <= 0) return 'Today';
  if (days == 1) return 'Yesterday';
  if (days < 7) return '$days days ago';
  return dateOnly(ms);
}

/// The start of the week after the one starting [start], by the calendar (so a week with a
/// daylight-saving change still ends at midnight).
DateTime _nextWeek(DateTime start) =>
    DateTime(start.year, start.month, start.day + 7);
