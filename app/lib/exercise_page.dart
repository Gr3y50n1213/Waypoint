import 'package:material_ui/material_ui.dart';

import 'backend.dart';
import 'charts.dart';
import 'deps.dart';
import 'design/components.dart';
import 'design/wp_layout.dart';
import 'design/wp_loading.dart';
import 'muscle_map.dart';
import 'theme.dart';
import 'workout.dart';

/// One exercise across all your workouts (plan section 5, mock-up stage5-screens 3): the best
/// estimated 1RM and how it was worked out, its course over time, the records, every session,
/// and how to do it with the muscles it works.
class ExercisePage extends StatefulWidget {
  const ExercisePage({
    super.key,
    required this.deps,
    required this.exercise,
    required this.name,
  });
  final AppDeps deps;
  final String exercise;
  final String name;

  @override
  State<ExercisePage> createState() => _ExercisePageState();
}

class _ExercisePageState extends State<ExercisePage> {
  ExerciseHistory? _history;
  Exercise? _info;
  String? _error;
  final _cursor = ChartCursor();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _cursor.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final h = await widget.deps.backend.exerciseHistory(widget.exercise);
      Exercise? info;
      for (final e in [
        ...widget.deps.strength.ownExercises,
        ...await widget.deps.backend.exerciseLibrary(),
      ]) {
        if (e.id == widget.exercise) info = e;
      }
      if (mounted) {
        setState(() {
          _history = h;
          _info = info;
        });
      }
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final h = _history;
    return WpPage(
      title: widget.name,
      children: [
        if (_error != null)
          Text('Could not load this exercise: $_error')
        else if (h == null)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: WpLoading()),
          )
        else
          ..._content(context, h),
      ],
    );
  }

  List<Widget> _content(BuildContext context, ExerciseHistory h) {
    final c = context.wp;
    final imp = widget.deps.settings.imperial;
    final b = h.bests;
    // Oldest first, for the chart.
    final sessions = [...h.sessions]
      ..sort((x, y) => x.startMs.compareTo(y.startMs));
    final best = b.bestE1rmKg;
    // Which set gave the best estimate, and when.
    WorkoutSet? bestSet;
    int? bestWhen;
    if (best != null) {
      for (final s in sessions) {
        for (final set in s.sets) {
          final e = set.e1rmKg;
          if (e != null && (e - best).abs() < 1e-6) {
            bestSet = set;
            bestWhen = s.startMs;
          }
        }
      }
    }
    final info = _info;
    return [
      if (best != null) ...[
        // Wraps at large text sizes rather than running off the screen.
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              'Best estimated 1RM',
              style: TextStyle(fontSize: 15, color: c.inkMuted),
            ),
            const Pill('Estimate'),
          ],
        ),
        Text(
          weightText(best, imp),
          style: TextStyle(
            fontSize: 44,
            fontWeight: FontWeight.w800,
            color: c.ink,
            fontFeatures: wpTabular,
          ),
        ),
        if (bestSet != null && bestWhen != null)
          Text(
            'From ${setText(bestSet, imp)} on ${workoutDate(bestWhen)} (Epley formula: '
            'weight × (1 + reps ÷ 30), for 1 to 12 reps).',
            style: TextStyle(color: c.inkMuted),
          ),
        LineChart(
          title: 'Best estimated 1RM',
          values: [for (final s in sessions) s.bestE1rmKg],
          format: (v) => weightText(v, imp),
          color: c.primary,
          cursor: _cursor,
        ),
      ] else if (sessions.isEmpty)
        const EmptyState(
          'Not done yet. Your sets and records show here once you have ticked some.',
        )
      else
        Text(
          'No estimated 1RM: it needs a set with weight and 1 to 12 reps.',
          style: TextStyle(color: c.inkMuted),
        ),
      const WpGroupLabel('Records'),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (b.heaviestKg != null)
            _tile(context, weightText(b.heaviestKg!, imp), 'heaviest'),
          if (b.mostReps != null)
            _tile(
              context,
              '${b.mostReps}',
              b.mostRepsAtKg == null || b.mostRepsAtKg == 0
                  ? 'most reps'
                  : 'most reps at ${weightText(b.mostRepsAtKg!, imp)}',
            ),
          if (b.bestSessionVolumeKg != null)
            _tile(
              context,
              weightNumber(b.bestSessionVolumeKg!, imp),
              'best volume, ${weightUnit(imp)}',
            ),
          if (b.longestS != null)
            _tile(context, shortClock(b.longestS!), 'longest'),
          _tile(
            context,
            '${b.sessions}',
            b.sessions == 1 ? 'session' : 'sessions',
          ),
        ],
      ),
      if (sessions.isNotEmpty) ...[
        const WpGroupLabel('History'),
        WpGroup([
          for (final s in sessions.reversed.take(30))
            WpGroupRow(
              workoutDate(s.startMs),
              subtitle: [
                for (final set in s.sets.where((x) => x.counts))
                  setText(set, imp),
              ].join(', '),
            ),
        ]),
      ],
      if (info != null) ...[
        const WpGroupLabel('How to'),
        MuscleMap(primary: info.primary, secondary: info.secondary),
        const SizedBox(height: Sp.s),
        Text(
          [
            info.primary.map(muscleName).join(', '),
            if (info.secondary.isNotEmpty)
              'helped by ${info.secondary.map(muscleName).join(', ').toLowerCase()}',
            equipmentName(info.equipment),
          ].join(' · '),
          style: TextStyle(color: c.inkMuted),
        ),
        const SizedBox(height: Sp.s),
        for (var i = 0; i < info.how.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text('${i + 1}. ${info.how[i]}'),
          ),
      ],
      const SizedBox(height: Sp.l),
    ];
  }

  Widget _tile(BuildContext context, String value, String label) {
    final c = context.wp;
    return Container(
      constraints: const BoxConstraints(minWidth: 104),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(Rad.tile),
        border: Border.all(color: c.contour),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: c.ink,
              fontFeatures: wpTabular,
            ),
          ),
          Text(label, style: TextStyle(fontSize: 13, color: c.inkMuted)),
        ],
      ),
    );
  }
}
