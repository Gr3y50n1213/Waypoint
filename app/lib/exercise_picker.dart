import 'package:material_ui/material_ui.dart';

import 'deps.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'theme.dart';
import 'workout.dart';

/// Opens the add-exercise sheet (mock-up stage5-screens 3): search, filter by muscle group and
/// equipment, pick several. Returns the exercises picked (none when closed).
Future<List<Exercise>> pickExercises(BuildContext context, AppDeps deps) async {
  List<Exercise> library;
  try {
    library = await deps.backend.exerciseLibrary();
  } catch (_) {
    library = const [];
  }
  // When each exercise was last done, so the ones you use come first.
  final recent = <String, int>{};
  try {
    for (final x in await deps.backend.exerciseSummary()) {
      recent[x.exercise] = x.lastMs;
    }
  } catch (_) {}
  if (!context.mounted) return const [];
  final picked = await showWpSheet<List<Exercise>>(
    context,
    tall: true,
    builder: (c) => ExercisePickerSheet(
      deps: deps,
      library: library,
      recent: recent,
      onDone: (x) => Navigator.of(c).pop(x),
    ),
  );
  return picked ?? const [];
}

class ExercisePickerSheet extends StatefulWidget {
  const ExercisePickerSheet({
    super.key,
    required this.deps,
    required this.library,
    required this.onDone,
    this.recent = const {},
  });
  final AppDeps deps;
  final List<Exercise> library;

  /// Exercise id to when it was last done (ms since 1970); done ones are listed first.
  final Map<String, int> recent;
  final ValueChanged<List<Exercise>> onDone;

  @override
  State<ExercisePickerSheet> createState() => _ExercisePickerSheetState();
}

class _ExercisePickerSheetState extends State<ExercisePickerSheet> {
  final _search = TextEditingController();
  String? _group;
  String? _equipment;
  final List<Exercise> _picked = [];

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<Exercise> get _all => [
    ...widget.deps.strength.ownExercises,
    ...widget.library,
  ];

  bool _keep(Exercise e) {
    if (!e.matches(_search.text)) return false;
    final g = _group;
    if (g != null) {
      final muscles = muscleGroups.firstWhere((x) => x.$1 == g).$2;
      if (!e.primary.any(muscles.contains)) return false;
    }
    if (_equipment != null && e.equipment != _equipment) return false;
    return true;
  }

  static const _equipmentChoices = [
    'barbell',
    'dumbbell',
    'kettlebell',
    'machine',
    'cable',
    'bodyweight',
    'band',
  ];

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final recent = widget.recent;
    int byName(Exercise a, Exercise b) =>
        a.name.toLowerCase().compareTo(b.name.toLowerCase());
    final shown = [
      for (final e in _all)
        if (_keep(e)) e,
    ]..sort(byName);
    // Nothing typed or chosen: the eight done most recently get their own group on top. While
    // searching or filtering, the ones done before come first, most recent first.
    final browsing =
        _search.text.trim().isEmpty && _group == null && _equipment == null;
    final done = [
      for (final e in shown)
        if (recent.containsKey(e.id)) e,
    ]..sort((a, b) => recent[b.id]!.compareTo(recent[a.id]!));
    final top = browsing ? done.take(8).toList() : done;
    final rest = browsing
        ? shown
        : [
            for (final e in shown)
              if (!recent.containsKey(e.id)) e,
          ];
    // While typing, the keyboard takes most of a landscape screen: the title and chips step
    // aside so the results keep their room.
    final typing = MediaQuery.viewInsetsOf(context).bottom > 0;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!typing)
            Padding(
              padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.s),
              child: Text(
                'Add exercise',
                style: TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w800,
                  color: c.ink,
                ),
              ),
            ),
          // Keyed: the title and chips come and go with the keyboard, and the field must stay
          // the same field, or it loses focus and the keyboard closes again at once.
          Padding(
            key: const ValueKey('search'),
            padding: const EdgeInsets.symmetric(horizontal: Sp.l),
            child: WpTextField(
              controller: _search,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: 'Search ${_all.length} exercises',
                prefixIcon: Icon(WpIcons.search),
              ),
            ),
          ),
          const SizedBox(height: Sp.s),
          if (!typing) ...[
            _chips([
              for (final (g, _) in muscleGroups)
                (
                  g,
                  _group == g,
                  () => setState(() => _group = _group == g ? null : g),
                ),
            ]),
            const SizedBox(height: 6),
            _chips([
              for (final e in _equipmentChoices)
                (
                  equipmentName(e),
                  _equipment == e,
                  () => setState(() => _equipment = _equipment == e ? null : e),
                ),
            ]),
            const SizedBox(height: Sp.s),
          ],
          Flexible(
            key: const ValueKey('results'),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(horizontal: Sp.l),
              children: [
                if (shown.isEmpty)
                  const EmptyState('No exercise matches. Make your own below.')
                else ...[
                  if (top.isNotEmpty) ...[
                    WpGroupLabel(browsing ? 'Recent' : 'Done before'),
                    WpGroup([for (final e in top) _row(e)]),
                    if (rest.isNotEmpty)
                      WpGroupLabel(browsing ? 'All exercises' : 'Others'),
                  ],
                  if (rest.isNotEmpty) WpGroup([for (final e in rest) _row(e)]),
                ],
                const SizedBox(height: Sp.m),
                WpGroup([
                  WpGroupRow(
                    'Make your own exercise',
                    icon: WpIcons.add,
                    onTap: _makeOwn,
                  ),
                ]),
                const SizedBox(height: Sp.l),
              ],
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, Sp.m),
              child: WpButton.primary(
                onPressed: _picked.isEmpty
                    ? null
                    : () => widget.onDone(List.of(_picked)),
                child: Text(
                  _picked.isEmpty
                      ? 'Pick exercises'
                      : _picked.length == 1
                      ? 'Add 1 exercise'
                      : 'Add ${_picked.length} exercises',
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _chips(List<(String, bool, VoidCallback)> chips) => SizedBox(
    height: 40,
    child: ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: Sp.l),
      children: [
        for (final (label, on, tap) in chips) ...[
          WpChip(label: Text(label), selected: on, onSelected: (_) => tap()),
          const SizedBox(width: 6),
        ],
      ],
    ),
  );

  Widget _row(Exercise e) {
    final on = _picked.any((x) => x.id == e.id);
    // "Upper back, lats · biceps, rear shoulders · dumbbell": main muscles, helpers, equipment.
    final main = e.primary.map(muscleName).join(', ');
    final line = [
      if (main.isNotEmpty) main[0] + main.substring(1).toLowerCase(),
      if (e.secondary.isNotEmpty)
        e.secondary.map(muscleName).join(', ').toLowerCase(),
      equipmentName(e.equipment).toLowerCase(),
    ].join(' · ');
    return WpGroupRow(
      e.name,
      subtitle: line,
      trailing: Icon(
        on ? WpIcons.filled(WpIcons.done) : WpIcons.add,
        color: on ? context.wp.primary : context.wp.inkMuted,
      ),
      onTap: () => setState(() {
        if (on) {
          _picked.removeWhere((x) => x.id == e.id);
        } else {
          _picked.add(e);
        }
      }),
    );
  }

  Future<void> _makeOwn() async {
    final made = await showWpSheet<Exercise>(
      context,
      tall: true,
      builder: (c) => _OwnExerciseSheet(
        initialName: _search.text.trim(),
        onDone: (e) => Navigator.of(c).pop(e),
      ),
    );
    if (made == null || !mounted) return;
    final saved = await widget.deps.strength.saveOwnExercise(made);
    if (!mounted) return;
    setState(() => _picked.add(saved));
  }
}

/// Makes your own exercise: its name, what a set holds, main muscle group and equipment.
class _OwnExerciseSheet extends StatefulWidget {
  const _OwnExerciseSheet({required this.initialName, required this.onDone});
  final String initialName;
  final ValueChanged<Exercise> onDone;

  @override
  State<_OwnExerciseSheet> createState() => _OwnExerciseSheetState();
}

class _OwnExerciseSheetState extends State<_OwnExerciseSheet> {
  late final _name = TextEditingController(text: widget.initialName);
  String _kind = 'weight_reps';
  String _group = 'Chest';
  String _equipment = 'other';

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final name = _name.text.trim();
    return Padding(
      padding: EdgeInsets.fromLTRB(
        Sp.l,
        0,
        Sp.l,
        Sp.l + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Your own exercise',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: Sp.m),
            WpTextField(
              controller: _name,
              maxLength: 40,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(labelText: 'Name'),
            ),
            const WpGroupLabel('A set is'),
            WpSegmented<String>(
              segments: const [
                WpSegment('weight_reps', 'Weight and reps'),
                WpSegment('reps', 'Reps'),
                WpSegment('time', 'Time'),
              ],
              selected: _kind,
              onChanged: (v) => setState(() => _kind = v),
            ),
            const WpGroupLabel('Works mostly'),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final (g, _) in muscleGroups)
                  WpChip(
                    label: Text(g),
                    selected: _group == g,
                    onSelected: (_) => setState(() => _group = g),
                  ),
              ],
            ),
            const WpGroupLabel('Equipment'),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final e in const [
                  'barbell',
                  'dumbbell',
                  'kettlebell',
                  'machine',
                  'cable',
                  'bodyweight',
                  'band',
                  'other',
                ])
                  WpChip(
                    label: Text(equipmentName(e)),
                    selected: _equipment == e,
                    onSelected: (_) => setState(() => _equipment = e),
                  ),
              ],
            ),
            const SizedBox(height: Sp.l),
            WpButton.primary(
              onPressed: name.isEmpty
                  ? null
                  : () => widget.onDone(
                      Exercise(
                        id: 'own:${DateTime.now().microsecondsSinceEpoch}',
                        name: name,
                        category: 'full_body',
                        kind: _kind,
                        primary: [
                          muscleGroups
                              .firstWhere((x) => x.$1 == _group)
                              .$2
                              .first,
                        ],
                        equipment: _equipment,
                        restS: _kind == 'weight_reps' ? 90 : 60,
                      ),
                    ),
              child: const Text('Make it'),
            ),
          ],
        ),
      ),
    );
  }
}
