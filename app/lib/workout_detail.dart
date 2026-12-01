import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'deps.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_press.dart';
import 'exercise_page.dart';
import 'theme.dart';
import 'workout.dart';
import 'workout_controller.dart';

/// A saved strength workout on its activity page (plan section 5, "Where it shows"): each
/// exercise with its ticked sets, its best estimated 1RM, and Save as routine.
class WorkoutSection extends StatelessWidget {
  const WorkoutSection({
    super.key,
    required this.deps,
    required this.workout,
    required this.name,
  });
  final AppDeps deps;
  final WorkoutLog workout;

  /// The activity's name, offered as the routine's name.
  final String name;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final imp = deps.settings.imperial;
    final done = [
      for (final e in workout.exercises)
        if (e.sets.any((s) => s.done)) e,
    ];
    if (done.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionHeader('Exercises'),
        for (final e in done)
          Padding(
            padding: const EdgeInsets.only(bottom: Sp.s),
            child: Semantics(
              button: true,
              hint: 'Opens its history and records',
              child: WpPress(
                scale: 0.98,
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => ExercisePage(
                      deps: deps,
                      exercise: e.exercise,
                      name: e.name,
                    ),
                  ),
                ),
                child: Container(
                  padding: const EdgeInsets.all(Sp.m),
                  decoration: BoxDecoration(
                    color: c.surface,
                    borderRadius: BorderRadius.circular(Rad.card),
                    border: Border.all(color: c.contour),
                  ),
                  child: _Exercise(entry: e, imperial: imp),
                ),
              ),
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: WpButton.text(
            onPressed: () => _saveRoutine(context),
            child: const Text('Save as routine'),
          ),
        ),
      ],
    );
  }

  void _saveRoutine(BuildContext context) {
    unawaited(
      deps.strength.saveRoutine(
        Routine.fromWorkout(
          'r${DateTime.now().microsecondsSinceEpoch}',
          name,
          workout,
          DateTime.now().millisecondsSinceEpoch,
        ),
      ),
    );
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            'Saved as the routine $name. Start it from Record, Strength.',
          ),
        ),
      );
  }
}

class _Exercise extends StatelessWidget {
  const _Exercise({required this.entry, required this.imperial});
  final ExerciseEntry entry;
  final bool imperial;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final sets = entry.sets.where((s) => s.done).toList();
    double? best;
    for (final s in sets) {
      final e = s.e1rmKg;
      if (e != null && (best == null || e > best)) best = e;
    }
    var n = 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          entry.name,
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: c.ink,
          ),
        ),
        const SizedBox(height: 4),
        for (final s in sets)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: [
                SizedBox(
                  width: 28,
                  child: Text(
                    switch (s.kind) {
                      SetKind.warmup => 'W',
                      SetKind.drop => 'D',
                      SetKind.failure => 'F',
                      SetKind.normal => '${++n}',
                    },
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: s.kind == SetKind.normal ? c.inkMuted : c.warning,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    setText(s, imperial).isEmpty
                        ? 'Done'
                        : setText(s, imperial),
                    style: TextStyle(color: c.ink, fontFeatures: wpTabular),
                  ),
                ),
              ],
            ),
          ),
        if (best != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              'Best estimated 1RM ${weightText(best, imperial)}',
              style: TextStyle(color: c.inkMuted, fontSize: 13),
            ),
          ),
      ],
    );
  }
}
