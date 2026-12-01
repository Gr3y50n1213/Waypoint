import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'deps.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'sport_def.dart';
import 'theme.dart';
import 'workout.dart';
import 'workout_controller.dart';

/// Before a strength workout (mock-up stage5-screens 2): your routines, each with Start, and
/// "Start an empty workout". Returns the workout to begin, or null (Back: nothing starts).
class StrengthStartPage extends StatelessWidget {
  const StrengthStartPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: deps.strength,
    builder: (context, _) {
      final routines = deps.strength.routines;
      return WpPage(
        title: 'Strength',
        children: [
          WpButton.primaryIcon(
            onPressed: () => Navigator.of(context).pop(const WorkoutLog()),
            icon: Icon(WpIcons.play),
            label: const Text('Start an empty workout'),
          ),
          const WpGroupLabel('Your routines'),
          if (routines.isEmpty)
            const EmptyState(
              'No routines yet. After a workout, choose Save as routine to start it again with '
              'the same exercises.',
            )
          else
            WpGroup([
              for (final r in routines)
                WpGroupRow(
                  r.name,
                  subtitle: _summary(r),
                  onLongPress: () => _delete(context, r),
                  trailing: WpButton.tonal(
                    onPressed: () => Navigator.of(context).pop(r.start()),
                    child: const Text('Start'),
                  ),
                ),
            ]),
          if (routines.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: Sp.s),
              child: Text(
                'Hold a routine to delete it.',
                style: TextStyle(color: context.wp.inkMuted),
              ),
            ),
        ],
      );
    },
  );

  static String _summary(Routine r) {
    final n = r.exercises.length;
    final names = r.exercises.take(3).map((e) => e.name).join(', ');
    return '$n ${n == 1 ? 'exercise' : 'exercises'} · $names${n > 3 ? '…' : ''}';
  }

  Future<void> _delete(BuildContext context, Routine r) async {
    if (await showWpConfirm(
      context,
      title: 'Delete ${r.name}?',
      message: 'Workouts you did with it stay in your log.',
      confirm: 'Delete',
      destructive: true,
    )) {
      unawaited(deps.strength.deleteRoutine(r.id));
    }
  }
}

/// The sport that opens the workout logger.
bool loggedAsWorkout(int sport) => sportByCode(sport).key == 'strength';
