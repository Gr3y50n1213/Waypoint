import 'package:material_ui/material_ui.dart';

import 'design/components.dart';
import 'design/wp_controls.dart';

import 'backend.dart';
import 'charts.dart' show tabularFigures;
import 'deps.dart';
import 'design/wp_tab_frame.dart';
import 'detail.dart';
import 'format.dart';
import 'models.dart';
import 'theme.dart';
import 'design/wp_loading.dart';
import 'exercise_page.dart';
import 'workout.dart';

/// Personal records across all activities. Only GPS activities with no data warnings count.
class RecordsView extends StatefulWidget {
  const RecordsView({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<RecordsView> createState() => _RecordsViewState();
}

class _RecordsViewState extends State<RecordsView> {
  int _sport = 0;
  List<PersonalRecord> _records = const [];

  /// Strength (Stage 5): every exercise done, with its bests. Shown instead of the GPS records.
  static const _strength = -1;
  List<ExerciseSummary> _exercises = const [];

  /// Activity names by id, so each record says which activity it came from.
  Map<String, String> _names = const {};
  bool _loaded = false;
  String? _error;

  AppDeps get _d => widget.deps;

  @override
  void initState() {
    super.initState();
    _d.logRevision.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    _d.logRevision.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      if (_sport == _strength) {
        final x = await _d.backend.exerciseSummary();
        if (!mounted) return;
        setState(() {
          _exercises = x;
          _loaded = true;
          _error = null;
        });
        return;
      }
      final r = await _d.backend.logRecords(_sport);
      final items = await _d.logItems();
      if (!mounted) return;
      setState(() {
        _records = r;
        _names = {for (final i in items) i.id: i.summary.name};
        _loaded = true;
        _error = null;
      });
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  String _value(PersonalRecord r, bool imp) => switch (r.kind) {
    'time' => clock(r.value),
    'distance' => distance(r.value, imp),
    _ => elevation(r.value, imp),
  };

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text('Could not load your records: $_error'),
      );
    }
    return ListenableBuilder(
      listenable: _d.settings,
      builder: (context, _) {
        final imp = _d.settings.imperial;
        final c = context.wp;
        return ListView(
          padding: wpListPadding(
            context,
            const EdgeInsets.fromLTRB(20, 16, 20, 24),
          ),
          children: [
            Text(
              'Your fastest times and longest efforts, worked out on this phone.',
              style: TextStyle(fontSize: 17, color: c.inkMuted),
            ),
            const SizedBox(height: 16),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Wrap(
                spacing: 8,
                children: [
                  for (var i = 0; i < 4; i++)
                    WpChip(
                      avatar: Icon(sportIcon(sportKeys[i]), size: 21),
                      label: Text(sportLabels[i]),
                      selected: _sport == i,
                      onSelected: (_) {
                        setState(() => _sport = i);
                        _load();
                      },
                    ),
                  WpChip(
                    avatar: Icon(sportIcon('strength'), size: 21),
                    label: const Text('Strength'),
                    selected: _sport == _strength,
                    onSelected: (_) {
                      setState(() {
                        _sport = _strength;
                        _loaded = false;
                      });
                      _load();
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            if (!_loaded)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: WpLoading()),
              )
            else if (_sport == _strength)
              ..._strengthList(context, imp)
            else if (_records.isEmpty)
              Container(
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.all(18),
                decoration: c.card(radius: Rad.tile),
                child: Text(
                  'No records yet. They appear once you have a clean GPS activity that is long enough, for runs from 1 km.',
                  style: TextStyle(fontSize: 16, color: c.ink),
                ),
              ),
            if (_sport != _strength)
              for (final r in _records)
                Semantics(
                  button: true,
                  child: InkWell(
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => DetailPage(deps: _d, id: r.activityId),
                      ),
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 16),
                      decoration: BoxDecoration(
                        border: Border(bottom: BorderSide(color: c.contour)),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  r.label,
                                  style: TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w700,
                                    color: c.ink,
                                  ),
                                ),
                                if (_names[r.activityId] != null)
                                  Text(
                                    _names[r.activityId]!,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 16,
                                      color: c.inkMuted,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                _value(r, imp),
                                style: TextStyle(
                                  fontSize: 25,
                                  fontWeight: FontWeight.w700,
                                  color: c.ink,
                                  fontFeatures: tabularFigures,
                                ),
                              ),
                              Text(
                                dateOnly(r.startMs),
                                style: TextStyle(
                                  fontSize: 16,
                                  color: c.inkMuted,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            const SizedBox(height: 16),
            Text(
              _sport == _strength
                  ? 'Strength records count ticked sets only, never warm-ups. The 1RM is an estimate (Epley formula, sets of 1 to 12 reps).'
                  : 'Records use only GPS activities with no data warnings. Anything typed in by hand never counts, because nothing was measured.',
              style: TextStyle(fontSize: 14, color: c.inkMuted),
            ),
          ],
        );
      },
    );
  }

  List<Widget> _strengthList(BuildContext context, bool imp) {
    final c = context.wp;
    if (_exercises.isEmpty) {
      return [
        Container(
          margin: const EdgeInsets.only(top: 8),
          padding: const EdgeInsets.all(18),
          decoration: c.card(radius: Rad.tile),
          child: Text(
            'No strength records yet. Record a Strength workout and tick your sets: each exercise shows here with its bests.',
            style: TextStyle(fontSize: 16, color: c.ink),
          ),
        ),
      ];
    }
    return [
      for (final x in _exercises)
        Semantics(
          button: true,
          child: InkWell(
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) =>
                    ExercisePage(deps: _d, exercise: x.exercise, name: x.name),
              ),
            ),
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 14),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.contour)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          x.name,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            color: c.ink,
                          ),
                        ),
                        Text(
                          [
                            if (x.bests.heaviestKg != null)
                              'heaviest ${weightText(x.bests.heaviestKg!, imp)}',
                            if (x.bests.longestS != null)
                              'longest ${shortClock(x.bests.longestS!)}',
                            '${x.bests.sessions} ${x.bests.sessions == 1 ? 'session' : 'sessions'}',
                            'last ${workoutDate(x.lastMs)}',
                          ].join(' · '),
                          style: TextStyle(fontSize: 15, color: c.inkMuted),
                        ),
                      ],
                    ),
                  ),
                  if (x.bests.bestE1rmKg != null)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          weightNumber(x.bests.bestE1rmKg!, imp),
                          style: TextStyle(
                            fontSize: 25,
                            fontWeight: FontWeight.w700,
                            color: c.ink,
                            fontFeatures: tabularFigures,
                          ),
                        ),
                        Text(
                          'est. 1RM, ${weightUnit(imp)}',
                          style: TextStyle(fontSize: 14, color: c.inkMuted),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
    ];
  }
}
