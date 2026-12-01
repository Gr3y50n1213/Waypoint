import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'deps.dart';
import 'design/wp_controls.dart';
import 'design/wp_haptics.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'design/wp_press.dart';
import 'exercise_page.dart';
import 'exercise_picker.dart';
import 'format.dart';
import 'models.dart';
import 'record_dock.dart' show recordDockOverlap;
import 'theme.dart';
import 'workout.dart';
import 'workout_controller.dart';

/// The strength workout while it records (Stage 5, mock-up stage5-screens 2): one card per
/// exercise with its sets, last time's numbers faint beside them, a tick per set that starts the
/// rest, and the rest bar at the bottom. Finish is the dock's, as for every recording.
class WorkoutLogger extends StatefulWidget {
  const WorkoutLogger({super.key, required this.deps, required this.status});
  final AppDeps deps;
  final LiveStatus status;

  @override
  State<WorkoutLogger> createState() => _WorkoutLoggerState();
}

class _WorkoutLoggerState extends State<WorkoutLogger> {
  Map<String, Exercise> _library = const {};

  WorkoutController get _w => widget.deps.workout;

  @override
  void initState() {
    super.initState();
    _loadLibrary();
  }

  Future<void> _loadLibrary() async {
    try {
      final all = [
        ...await widget.deps.backend.exerciseLibrary(),
        ...widget.deps.strength.ownExercises,
      ];
      if (mounted) setState(() => _library = {for (final e in all) e.id: e});
    } catch (_) {
      // Without the library every exercise shows weight and reps: still usable.
    }
  }

  /// What a set of this exercise holds; an unknown one is read from its sets.
  String _kindOf(ExerciseEntry e) {
    final known = _library[e.exercise]?.kind;
    if (known != null) return known;
    final timed = e.sets.any((s) => s.durationS != null && s.reps == null);
    return timed ? 'time' : 'weight_reps';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        _w,
        widget.deps.settings,
        widget.deps.strength,
      ]),
      builder: (context, _) {
        final log = _w.log;
        final imperial = widget.deps.settings.imperial;
        // On a phone nothing above keeps it clear of the status bar (found on the A13).
        return SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Header(
                title: _routineName(log.routine),
                movingMs: widget.status.movingMs,
                done: log.setsDone,
                planned: log.setsPlanned,
                hr: widget.status.lastHr,
              ),
              Expanded(
                child: log.isEmpty
                    ? _Empty(onAdd: _add)
                    : ReorderableListView.builder(
                        buildDefaultDragHandles: false,
                        padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
                        itemCount: log.exercises.length + 1,
                        onReorderItem: (from, to) {
                          if (from >= log.exercises.length) return;
                          // onReorderItem already allows for the item taken out.
                          _w.moveExercise(from, to);
                        },
                        itemBuilder: (context, i) {
                          if (i == log.exercises.length) {
                            return Padding(
                              key: const ValueKey('add'),
                              padding: const EdgeInsets.only(top: Sp.s),
                              child: WpButton.secondaryIcon(
                                onPressed: _add,
                                icon: Icon(WpIcons.add),
                                label: const Text('Add exercise'),
                              ),
                            );
                          }
                          final e = log.exercises[i];
                          return _ExerciseCard(
                            key: ObjectKey(e.exercise + i.toString()),
                            index: i,
                            entry: e,
                            kind: _kindOf(e),
                            info: _library[e.exercise],
                            last: _w.last[e.exercise],
                            imperial: imperial,
                            controller: _w,
                            deps: widget.deps,
                          );
                        },
                      ),
              ),
              _RestBar(controller: _w),
              const SizedBox(height: recordDockOverlap),
            ],
          ),
        );
      },
    );
  }

  String _routineName(String id) {
    if (id.isEmpty) return 'Strength';
    for (final r in widget.deps.strength.routines) {
      if (r.id == id) return r.name;
    }
    return 'Strength';
  }

  Future<void> _add() async {
    final picked = await pickExercises(context, widget.deps);
    if (picked.isEmpty) return;
    // Your own new exercise joins the library this screen knows.
    setState(() => _library = {..._library, for (final e in picked) e.id: e});
    await _w.addExercises(picked);
  }
}

/// "Push day", then "24:18 · 7 of 15 sets" (and heart rate when a strap is paired).
class _Header extends StatelessWidget {
  const _Header({
    required this.title,
    required this.movingMs,
    required this.done,
    required this.planned,
    this.hr,
  });
  final String title;
  final int movingMs;
  final int done;
  final int planned;
  final int? hr;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final line = [
      clock(movingMs / 1000),
      '$done of $planned ${planned == 1 ? 'set' : 'sets'}',
      if (hr != null) '$hr bpm',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(Sp.l, Sp.m, Sp.l, Sp.s),
      child: Semantics(
        header: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 26,
                fontWeight: FontWeight.w800,
                color: c.ink,
              ),
            ),
            Text(
              line,
              style: TextStyle(
                fontSize: 15,
                color: c.inkMuted,
                fontFeatures: wpTabular,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.onAdd});
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(Sp.l),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(WpIcons.workout, size: 48, color: context.wp.inkMuted),
          const SizedBox(height: Sp.m),
          Text(
            'Add your first exercise. Each set you tick starts the rest timer.',
            textAlign: TextAlign.center,
            style: TextStyle(color: context.wp.inkMuted),
          ),
          const SizedBox(height: Sp.l),
          WpButton.primaryIcon(
            onPressed: onAdd,
            icon: Icon(WpIcons.add),
            label: const Text('Add exercise'),
          ),
        ],
      ),
    ),
  );
}

class _ExerciseCard extends StatelessWidget {
  const _ExerciseCard({
    super.key,
    required this.index,
    required this.entry,
    required this.kind,
    required this.info,
    required this.last,
    required this.imperial,
    required this.controller,
    required this.deps,
  });
  final AppDeps deps;
  final int index;
  final ExerciseEntry entry;
  final String kind;
  final Exercise? info;
  final List<WorkoutSet>? last;
  final bool imperial;
  final WorkoutController controller;

  bool get _weight => kind == 'weight_reps' || kind == 'weight_time';
  bool get _reps => kind == 'weight_reps' || kind == 'reps';
  bool get _time =>
      kind == 'time' || kind == 'weight_time' || kind == 'distance_time';

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final label = TextStyle(fontSize: 12, color: c.inkMuted, letterSpacing: .4);
    return Padding(
      padding: const EdgeInsets.only(bottom: Sp.m),
      child: Container(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: c.contour),
        ),
        padding: const EdgeInsets.fromLTRB(Sp.m, Sp.s, Sp.s, Sp.s),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: ReorderableDragStartListener(
                    index: index,
                    child: Semantics(
                      header: true,
                      hint: 'Drag to move',
                      child: Text(
                        entry.name,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: c.ink,
                        ),
                      ),
                    ),
                  ),
                ),
                WpPress(
                  onTap: () => _pickRest(context),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: Sp.s,
                      vertical: 12,
                    ),
                    child: Text(
                      entry.restS == 0
                          ? 'no rest'
                          : 'rest ${shortClock(entry.restS)}',
                      style: TextStyle(
                        color: c.primary,
                        fontWeight: FontWeight.w600,
                        fontFeatures: wpTabular,
                      ),
                    ),
                  ),
                ),
                WpIconButton(
                  icon: Icon(WpIcons.more),
                  tooltip: 'More for ${entry.name}',
                  onPressed: () => _more(context),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 4),
              child: Row(
                children: [
                  SizedBox(width: 40, child: Text('SET', style: label)),
                  Expanded(flex: 3, child: Text('LAST TIME', style: label)),
                  if (_weight)
                    Expanded(
                      flex: 2,
                      child: Text(
                        weightUnit(imperial).toUpperCase(),
                        style: label,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  if (_reps)
                    Expanded(
                      flex: 2,
                      child: Text(
                        'REPS',
                        style: label,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  if (_time)
                    Expanded(
                      flex: 2,
                      child: Text(
                        'TIME',
                        style: label,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  const SizedBox(width: 56),
                ],
              ),
            ),
            for (var j = 0; j < entry.sets.length; j++) _setRow(context, j),
            Align(
              alignment: Alignment.centerLeft,
              child: WpButton.text(
                onPressed: () => controller.addSet(index),
                child: const Text('Add set'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _setRow(BuildContext context, int j) {
    final c = context.wp;
    final s = entry.sets[j];
    final hint = controller.suggested(index, j);
    final lastSet = (last != null && j < last!.length) ? last![j] : null;
    final tag = switch (s.kind) {
      SetKind.warmup => 'W',
      SetKind.drop => 'D',
      SetKind.failure => 'F',
      SetKind.normal => '${j + 1 - _warmupsBefore(j)}',
    };
    Widget value(
      String? shown,
      String? faint,
      VoidCallback onTap,
      String what,
    ) {
      final text = shown ?? faint ?? '–';
      return Expanded(
        flex: 2,
        child: Semantics(
          button: true,
          label: '$what ${shown ?? faint ?? 'not set'}',
          child: WpPress(
            onTap: onTap,
            child: Container(
              height: 44,
              margin: const EdgeInsets.symmetric(horizontal: 3),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: s.done ? Colors.transparent : c.surfaceAlt,
                borderRadius: BorderRadius.circular(10),
              ),
              child: ExcludeSemantics(
                child: Text(
                  text,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: shown != null
                        ? FontWeight.w700
                        : FontWeight.w400,
                    color: shown != null ? c.ink : c.inkMuted,
                    fontFeatures: wpTabular,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    String? w(double? kg) =>
        kg == null ? null : (kg <= 0 ? 'BW' : weightNumber(kg, imperial));
    String? t(int? sec) => sec == null ? null : shortClock(sec);
    final row = Container(
      constraints: const BoxConstraints(minHeight: 52),
      decoration: BoxDecoration(
        color: s.done ? c.primaryContainer.withValues(alpha: .45) : null,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 40,
            child: WpPress(
              onTap: () => _setMenu(context, j),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  tag,
                  textAlign: TextAlign.center,
                  semanticsLabel: 'Set ${j + 1}, ${_kindWord(s.kind)}. Options',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: s.kind == SetKind.normal ? c.ink : c.warning,
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              lastSet == null ? '–' : setText(lastSet, imperial),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: c.inkMuted, fontFeatures: wpTabular),
            ),
          ),
          if (_weight)
            value(
              w(s.weightKg),
              w(hint.weightKg),
              () => _editWeight(context, j, hint),
              'Weight',
            ),
          if (_reps)
            value(
              s.reps?.toString(),
              hint.reps?.toString(),
              () => _editReps(context, j, hint),
              'Reps',
            ),
          if (_time)
            value(
              t(s.durationS),
              t(hint.durationS),
              () => _editTime(context, j, hint),
              'Time',
            ),
          _Tick(
            done: s.done,
            label: 'Set ${j + 1} done',
            onTap: () {
              WpHaptics.play(s.done ? WpHaptic.toggleOff : WpHaptic.confirm);
              controller.toggleDone(index, j);
            },
          ),
        ],
      ),
    );
    return Dismissible(
      key: ObjectKey(s),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: Sp.l),
        decoration: BoxDecoration(
          color: c.danger,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Icon(WpIcons.delete, color: c.paper),
      ),
      onDismissed: (_) => _deleteSet(context, j),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: row,
      ),
    );
  }

  int _warmupsBefore(int j) =>
      entry.sets.take(j).where((s) => s.kind == SetKind.warmup).length;

  static String _kindWord(SetKind k) => switch (k) {
    SetKind.warmup => 'warm-up',
    SetKind.drop => 'drop set',
    SetKind.failure => 'to failure',
    SetKind.normal => 'normal',
  };

  void _deleteSet(BuildContext context, int j) {
    final removed = entry.sets[j];
    final at = index;
    controller.removeSet(at, j);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('Set deleted'),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () {
              final e = controller.log.exercises[at];
              final sets = [...e.sets]
                ..insert(j.clamp(0, e.sets.length), removed);
              controller.updateExercise(at, e.copyWith(sets: sets));
            },
          ),
        ),
      );
  }

  Future<void> _setMenu(BuildContext context, int j) async {
    final s = entry.sets[j];
    final pick = await showWpSheet<String>(
      context,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
          child: WpGroup([
            for (final k in SetKind.values)
              WpGroupRow(
                switch (k) {
                  SetKind.normal => 'Normal set',
                  SetKind.warmup => 'Warm-up (not counted)',
                  SetKind.drop => 'Drop set',
                  SetKind.failure => 'To failure',
                },
                trailing: s.kind == k ? Icon(WpIcons.check) : null,
                onTap: () => Navigator.of(c).pop(k.name),
              ),
            WpGroupRow(
              'Delete set',
              danger: true,
              icon: WpIcons.delete,
              onTap: () => Navigator.of(c).pop('delete'),
            ),
          ]),
        ),
      ),
    );
    if (pick == null || !context.mounted) return;
    if (pick == 'delete') {
      _deleteSet(context, j);
      return;
    }
    controller.updateSet(
      index,
      j,
      s.copyWith(kind: SetKind.values.byName(pick)),
    );
  }

  Future<void> _editWeight(BuildContext context, int j, WorkoutSet hint) async {
    final step = imperial ? 5.0 : 2.5;
    final start = hint.weightKg == null
        ? 0.0
        : double.parse(weightNumber(hint.weightKg!, imperial));
    final v = await showNumberPad(
      context,
      title: 'Weight, ${weightUnit(imperial)}',
      value: start,
      step: step,
      decimals: true,
      note: 'For body weight only, leave it at 0.',
    );
    if (v == null) return;
    final s = entry.sets[j];
    controller.updateSet(
      index,
      j,
      s.copyWith(weightKg: weightKgFrom(v, imperial)),
    );
  }

  Future<void> _editReps(BuildContext context, int j, WorkoutSet hint) async {
    final v = await showNumberPad(
      context,
      title: 'Reps',
      value: (hint.reps ?? 8).toDouble(),
      step: 1,
    );
    if (v == null) return;
    final s = entry.sets[j];
    controller.updateSet(index, j, s.copyWith(reps: v.round().clamp(0, 999)));
  }

  Future<void> _editTime(BuildContext context, int j, WorkoutSet hint) async {
    final v = await showNumberPad(
      context,
      title: 'Time, seconds',
      value: (hint.durationS ?? 60).toDouble(),
      step: 15,
    );
    if (v == null) return;
    final s = entry.sets[j];
    controller.updateSet(
      index,
      j,
      s.copyWith(durationS: v.round().clamp(0, 36000)),
    );
  }

  Future<void> _pickRest(BuildContext context) async {
    const choices = [0, 30, 45, 60, 90, 120, 150, 180, 240, 300];
    final pick = await showWpSheet<int>(
      context,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              WpGroupLabel('Rest after each set of ${entry.name}'),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final s in choices)
                    WpChip(
                      label: Text(s == 0 ? 'None' : shortClock(s)),
                      selected: entry.restS == s,
                      onSelected: (_) => Navigator.of(c).pop(s),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (pick != null) controller.setRest(index, pick);
  }

  Future<void> _more(BuildContext context) async {
    final how = info?.how ?? const [];
    final pick = await showWpSheet<String>(
      context,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(entry.name, style: Theme.of(c).textTheme.titleLarge),
              if (info != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    [
                      ...info!.primary.map(muscleName),
                      equipmentName(info!.equipment),
                    ].join(' · '),
                    style: TextStyle(color: c.wp.inkMuted),
                  ),
                ),
              if (how.isNotEmpty) ...[
                const WpGroupLabel('How to'),
                for (var k = 0; k < how.length; k++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text('${k + 1}. ${how[k]}'),
                  ),
              ],
              const SizedBox(height: Sp.m),
              WpGroup([
                WpGroupRow(
                  'History and records',
                  icon: WpIcons.chart,
                  onTap: () => Navigator.of(c).pop('page'),
                ),
                WpGroupRow(
                  'Remove from this workout',
                  danger: true,
                  icon: WpIcons.delete,
                  onTap: () => Navigator.of(c).pop('remove'),
                ),
              ]),
            ],
          ),
        ),
      ),
    );
    if (pick == 'page' && context.mounted) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ExercisePage(
            deps: deps,
            exercise: entry.exercise,
            name: entry.name,
          ),
        ),
      );
      return;
    }
    if (pick != 'remove' || !context.mounted) return;
    final hasDone = entry.sets.any((s) => s.done);
    if (hasDone &&
        !await showWpConfirm(
          context,
          title: 'Remove ${entry.name}?',
          message: 'Its ticked sets are left out of this workout.',
          confirm: 'Remove',
          destructive: true,
        )) {
      return;
    }
    controller.removeExercise(index);
  }
}

/// The done tick: a 48 dp target; a rounded square that becomes round and filled when done
/// (the one expressive touch, instant with reduce motion).
class _Tick extends StatelessWidget {
  const _Tick({required this.done, required this.label, required this.onTap});
  final bool done;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final still = MediaQuery.disableAnimationsOf(context);
    return Semantics(
      button: true,
      checked: done,
      label: label,
      child: WpPress(
        onTap: onTap,
        haptic: null,
        child: SizedBox(
          width: 56,
          height: 52,
          child: Center(
            child: AnimatedContainer(
              duration: still
                  ? Duration.zero
                  : const Duration(milliseconds: 260),
              curve: Curves.easeOutBack,
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: done ? c.primary : c.surfaceAlt,
                borderRadius: BorderRadius.circular(done ? 20 : 10),
                border: done ? null : Border.all(color: c.outline),
              ),
              child: Icon(
                WpIcons.check,
                size: 22,
                color: done ? c.onPrimary : c.inkMuted,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The rest between sets: time left large, a thin bar, +15 s and Skip. The phone signals the end
/// itself (vibration, and the voice when cues are on), so it works with the screen off.
class _RestBar extends StatefulWidget {
  const _RestBar({required this.controller});
  final WorkoutController controller;

  @override
  State<_RestBar> createState() => _RestBarState();
}

class _RestBarState extends State<_RestBar> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
    _changed();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _tick?.cancel();
    super.dispose();
  }

  void _changed() {
    final resting = widget.controller.restEndsMs != null;
    if (resting && _tick == null) {
      _tick = Timer.periodic(const Duration(milliseconds: 250), (_) {
        final left = widget.controller.restLeftS();
        if (left == null || left <= 0) {
          widget.controller.restEnded();
        }
        if (mounted) setState(() {});
      });
    } else if (!resting) {
      _tick?.cancel();
      _tick = null;
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.controller;
    final left = w.restLeftS();
    if (left == null) return const SizedBox.shrink();
    final c = context.wp;
    final total = w.restTotalS <= 0 ? 1 : w.restTotalS;
    return Container(
      margin: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.s),
      padding: const EdgeInsets.fromLTRB(Sp.m, Sp.s, Sp.s, Sp.s),
      decoration: BoxDecoration(
        color: c.primaryContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Semantics(
                  liveRegion: left % 15 == 0,
                  label:
                      'Rest, ${left ~/ 60} minutes ${left % 60} seconds left',
                  child: ExcludeSemantics(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: 'REST  ',
                            style: TextStyle(
                              fontSize: 13,
                              letterSpacing: .6,
                              fontWeight: FontWeight.w700,
                              color: c.onPrimaryContainer,
                            ),
                          ),
                          TextSpan(
                            text: shortClock(left),
                            style: TextStyle(
                              fontSize: 28,
                              fontWeight: FontWeight.w800,
                              color: c.onPrimaryContainer,
                              fontFeatures: wpTabular,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              WpButton.text(
                onPressed: () => w.addRest(15),
                child: const Text('+15 s'),
              ),
              WpButton.text(onPressed: w.skipRest, child: const Text('Skip')),
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: (left / total).clamp(0.0, 1.0),
              minHeight: 5,
              backgroundColor: c.surface,
              color: c.primary,
            ),
          ),
        ],
      ),
    );
  }
}

/// A number with big steppers and a typed field: weight, reps or seconds. Returns null when
/// closed without Done.
Future<double?> showNumberPad(
  BuildContext context, {
  required String title,
  required double value,
  required double step,
  bool decimals = false,
  String? note,
}) => showWpSheet<double>(
  context,
  tall: true,
  builder: (c) => _NumberPad(
    title: title,
    value: value,
    step: step,
    decimals: decimals,
    note: note,
  ),
);

class _NumberPad extends StatefulWidget {
  const _NumberPad({
    required this.title,
    required this.value,
    required this.step,
    required this.decimals,
    this.note,
  });
  final String title;
  final double value;
  final double step;
  final bool decimals;
  final String? note;

  @override
  State<_NumberPad> createState() => _NumberPadState();
}

class _NumberPadState extends State<_NumberPad> {
  late final _field = TextEditingController(text: _text(widget.value));

  String _text(double v) {
    if (!widget.decimals) return v.round().toString();
    final r = (v * 100).round() / 100;
    return r == r.roundToDouble() ? r.toStringAsFixed(0) : '$r';
  }

  double get _value =>
      double.tryParse(_field.text.replaceAll(',', '.').trim()) ?? 0;

  void _bump(double by) {
    final v = (_value + by).clamp(0.0, 9999.0);
    // Snap to the step so 61 + 2.5 goes to 62.5, not 63.5.
    final snapped = by == 0 ? v : (v / widget.step).round() * widget.step;
    _field.text = _text(snapped.clamp(0.0, 9999.0));
    setState(() {});
  }

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final stepText = _text(widget.step);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        Sp.l,
        0,
        Sp.l,
        Sp.l + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: Sp.m),
          Row(
            children: [
              SizedBox(
                width: 96,
                height: 64,
                child: WpButton.secondary(
                  onPressed: () => _bump(-widget.step),
                  child: FittedBox(
                    child: Text(
                      '−$stepText',
                      maxLines: 1,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                      semanticsLabel: 'Minus $stepText',
                    ),
                  ),
                ),
              ),
              const SizedBox(width: Sp.s),
              Expanded(
                // The field shows only the number; a screen reader also hears what it is.
                child: Semantics(
                  label: widget.title,
                  child: WpTextField(
                    controller: _field,
                    autofocus: false,
                    keyboardType: TextInputType.numberWithOptions(
                      decimal: widget.decimals,
                    ),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(
                        RegExp(widget.decimals ? r'[0-9.,]' : r'[0-9]'),
                      ),
                      LengthLimitingTextInputFormatter(7),
                    ],
                    onChanged: (_) => setState(() {}),
                    style: const TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.w800,
                      fontFeatures: wpTabular,
                    ),
                    decoration: const InputDecoration(),
                  ),
                ),
              ),
              const SizedBox(width: Sp.s),
              SizedBox(
                width: 96,
                height: 64,
                child: WpButton.secondary(
                  onPressed: () => _bump(widget.step),
                  child: FittedBox(
                    child: Text(
                      '+$stepText',
                      maxLines: 1,
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                      ),
                      semanticsLabel: 'Plus $stepText',
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (widget.note != null)
            Padding(
              padding: const EdgeInsets.only(top: Sp.s),
              child: Text(
                widget.note!,
                style: TextStyle(color: context.wp.inkMuted),
              ),
            ),
          const SizedBox(height: Sp.l),
          WpButton.primary(
            onPressed: () => Navigator.of(context).pop(_value),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }
}
