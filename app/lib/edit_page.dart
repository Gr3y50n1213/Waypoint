import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'adaptive.dart';
import 'backend.dart';
import 'deps.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_loading.dart';
import 'design/wp_overlays.dart';
import 'edit_tools.dart';
import 'effort_sheet.dart';
import 'format.dart';
import 'models.dart';
import 'theme.dart';
import 'training_load.dart' show effortWords;
import 'sport_kind.dart';
import 'sport_picker.dart';
import 'sports_data.dart';

/// Edit an activity. The page holds only the everyday details: name, notes, sport and how hard
/// it was. Fixing the recording itself (cut, split, join, the distance indoors) is a list of
/// plain choices below, each on its own screen (edit_tools.dart). Returns true when the activity
/// was replaced (split or joined), so the page showing it closes.
class EditActivityPage extends StatefulWidget {
  const EditActivityPage({super.key, required this.deps, required this.id});
  final AppDeps deps;
  final String id;

  @override
  State<EditActivityPage> createState() => _EditActivityPageState();
}

class _EditActivityPageState extends State<EditActivityPage> {
  ActivitySummary? _s;
  String? _loadError;
  final _name = TextEditingController();
  final _notes = TextEditingController();
  int _sport = 0;

  /// The kind that sets the calories (VR workout: the kind of game); '' for the default.
  String _variant = '';

  /// How hard it felt, 1 to 10, or null; and what it was when the page opened.
  int? _effort;
  int? _effortWas;
  bool _busy = false;

  AppDeps get _d => widget.deps;
  bool get _imp => _d.settings.imperial;

  /// The sport's number; a sport this version does not know shows as Other (never Run).
  static int _codeOf(String key) {
    final i = sportKeys.indexOf(key);
    return i >= 0 ? i : sportKeys.indexOf('other');
  }

  /// Changes typed or picked here but not saved yet.
  bool get _dirty {
    final s = _s;
    if (s == null) return false;
    return _name.text.trim() != s.name ||
        _notes.text != s.notes ||
        sportKeys[_sport] != s.sport ||
        _variant != s.variant ||
        _effort != _effortWas ||
        (s.manual &&
            (_start?.millisecondsSinceEpoch != s.startMs ||
                _durationTyped != s.elapsedS.round() ||
                _distance.text.trim() != _distanceText(s.distanceM)));
  }

  /// Back with changes not saved: ask first.
  Future<void> _leave() async {
    final drop = await showWpConfirm(
      context,
      title: 'Discard your changes?',
      message: 'The name, notes, sport and how hard it was go back to how they were.',
      confirm: 'Discard',
      cancel: 'Keep editing',
      destructive: true,
    );
    if (drop && mounted) {
      final s = _s!;
      setState(() {
        _name.text = s.name;
        _notes.text = s.notes;
        _sport = _codeOf(s.sport);
        _variant = s.variant;
        _effort = _effortWas;
      });
      Navigator.of(context).pop();
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  // Typed in by hand: when it started, how long it was and how far, as they can change.
  DateTime? _start;
  final _hours = TextEditingController();
  final _minutes = TextEditingController();
  final _seconds = TextEditingController();
  final _distance = TextEditingController();

  int get _durationTyped =>
      ((int.tryParse(_hours.text.trim()) ?? 0) * 60 +
              (int.tryParse(_minutes.text.trim()) ?? 0)) *
          60 +
      (int.tryParse(_seconds.text.trim()) ?? 0);

  @override
  void dispose() {
    _name.dispose();
    _notes.dispose();
    _hours.dispose();
    _minutes.dispose();
    _seconds.dispose();
    _distance.dispose();
    super.dispose();
  }

  /// "5", "3.2" or "10.25": the distance as typed, without trailing zeros.
  String _distanceText(double m) {
    if (m <= 0) return '';
    final t = (_imp ? m / 1609.344 : m / 1000).toStringAsFixed(2);
    return t.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }

  Future<void> _load() async {
    try {
      final s = await _d.backend.get(widget.id);
      if (!mounted) return;
      setState(() {
        _s = s;
        _name.text = s.name;
        _notes.text = s.notes;
        _sport = _codeOf(s.sport);
        _variant = s.variant;
        _effort = s.effort;
        _effortWas = s.effort;
        if (s.manual) {
          _start = DateTime.fromMillisecondsSinceEpoch(s.startMs);
          final d = s.elapsedS.round();
          _hours.text = '${d ~/ 3600}';
          _minutes.text = '${(d % 3600) ~/ 60}';
          _seconds.text = '${d % 60}';
          _distance.text = _distanceText(s.distanceM);
        }
      });
    } on BackendError catch (e) {
      if (mounted) setState(() => _loadError = e.message);
    }
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      _snack('An activity needs a name.');
      return;
    }
    final s = _s!;
    int? startMs, durationS;
    double? distanceM;
    if (s.manual) {
      final now = DateTime.now();
      if (_start != null && _start!.isAfter(now)) {
        _snack('The start time is still to come. Pick a time that has passed.');
        return;
      }
      final m = int.tryParse(_minutes.text.trim()) ?? 0;
      final sec = int.tryParse(_seconds.text.trim()) ?? 0;
      if (m > 59 || sec > 59) {
        _snack('Minutes and seconds go up to 59.');
        return;
      }
      final d = _durationTyped;
      if (d < 60 || d > 48 * 3600) {
        _snack('The duration must be between 1 minute and 48 hours.');
        return;
      }
      final typed = _distance.text.trim().replaceAll(',', '.');
      final km = typed.isEmpty ? -1.0 : double.tryParse(typed);
      if (km == null || (typed.isNotEmpty && km < 0)) {
        _snack('Enter the distance as a number, for example 5 or 3.2.');
        return;
      }
      if (_start?.millisecondsSinceEpoch != s.startMs) {
        startMs = _start?.millisecondsSinceEpoch;
      }
      if (d != s.elapsedS.round()) durationS = d;
      if (typed != _distanceText(s.distanceM)) {
        distanceM = km < 0 ? -1 : (_imp ? km * 1609.344 : km * 1000);
      }
    }
    setState(() => _busy = true);
    try {
      await _d.backend.editActivity(
        widget.id,
        name: name,
        notes: _notes.text,
        // Only when the person changed it: saving notes must never change the sport.
        sport: sportKeys[_sport] == _s?.sport ? null : _sport,
        // Only when changed; 0 clears it.
        effort: _effort == _effortWas ? null : (_effort ?? 0),
        // Only a kind that sets calories, and only when changed (a new sport starts on its
        // default kind).
        variant: _variant == _s?.variant ||
                calorieKinds(sportDefs[_sport]).isEmpty
            ? null
            : _variant,
        startMs: startMs,
        durationS: durationS,
        distanceM: distanceM,
      );
      _d.logRevision.value++;
      // When it is shared, its post shows the change (the same post, updated).
      await _d.postQueue.update(widget.id);
      _snack('Saved.');
      await _load();
    } on BackendError catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _start ?? now,
      firstDate: DateTime(2000),
      lastDate: now,
    );
    if (d == null || !mounted) return;
    final s = _start ?? now;
    setState(() => _start = DateTime(d.year, d.month, d.day, s.hour, s.minute));
  }

  Future<void> _pickTime() async {
    final s = _start ?? DateTime.now();
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: s.hour, minute: s.minute),
    );
    if (t == null || !mounted) return;
    setState(() => _start = DateTime(s.year, s.month, s.day, t.hour, t.minute));
  }

  Widget _numberField(TextEditingController c, String label) => WpTextField(
    controller: c,
    keyboardType: TextInputType.number,
    inputFormatters: [
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(3),
    ],
    onChanged: (_) => setState(() {}),
    decoration: InputDecoration(labelText: label),
  );

  /// Opens a tool; when it replaced the activity, this page closes too.
  Future<void> _open(Widget page) async {
    final r = await Navigator.of(context)
        .push<EditOutcome>(MaterialPageRoute(builder: (_) => page));
    if (!mounted) return;
    if (r == EditOutcome.replaced) {
      Navigator.of(context).pop(true);
    } else if (r == EditOutcome.changed) {
      await _d.postQueue.update(widget.id);
      await _load();
    }
  }

  // ---- join with another ----

  Future<void> _join() async {
    List<LogItem> all;
    try {
      all = await _d.backend.list();
    } on BackendError catch (e) {
      _snack(e.message);
      return;
    }
    final s = _s!;
    final others = [
      for (final it in all)
        if (it.id != widget.id &&
            it.summary.sport == s.sport &&
            !it.summary.manual)
          it,
    ];
    if (!mounted) return;
    if (others.isEmpty) {
      _snack(
        'There is no other ${sportLabelForKey(s.sport).toLowerCase()} to join with.',
      );
      return;
    }
    final pick = await showWpSheet<LogItem>(
      context,
      tall: true,
      builder: (c) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.all(Sp.l),
              child: Text(
                'Join with which activity?',
                style: Theme.of(c).textTheme.titleMedium,
              ),
            ),
            for (final it in others)
              WpRow(
                title: Text(it.summary.name),
                subtitle: Text(
                  '${dateTime(it.summary.startMs)}   ${distance(it.summary.distanceM, _imp)}',
                ),
                onTap: () => Navigator.pop(c, it),
              ),
          ],
        ),
      ),
    );
    if (pick == null || !mounted) return;
    final ok = await showWpConfirm(
      context,
      title: 'Join these two activities?',
      message:
          '"${s.name}" and "${pick.summary.name}" become one activity. Both originals are replaced. Distance is not counted across the gap between them.',
      confirm: 'Join',
    );
    if (!ok) return;
    setState(() => _busy = true);
    try {
      final joined = await _d.backend.merge(widget.id, pick.id);
      _d.logRevision.value++;
      // One post for the joined activity, never one per original.
      await _d.postQueue.replaced([widget.id, pick.id], joined);
      if (mounted) {
        Navigator.of(context).pop(true);
        _snack('Joined. Find it in the Log.');
      }
    } on BackendError catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Recorded indoors: no route, distance from a treadmill, footpod, trainer or steps.
  static bool _indoor(ActivitySummary s) =>
      !s.manual &&
      s.source.isEmpty &&
      s.track.isEmpty &&
      s.distanceSource == 'device' &&
      s.distanceM > 0;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _leave();
      },
      child: WpPage(
        title: 'Edit activity',
        maxWidth: double.infinity,
        body: ContentColumn(
          maxWidth: 720,
          child: _loadError != null
              ? Padding(
                  padding: const EdgeInsets.all(Sp.l),
                  child: Text('Could not open this activity: $_loadError'),
                )
              : _s == null
              ? const Center(child: WpLoading())
              : ListView(
                  padding: const EdgeInsets.all(Sp.l),
                  children: _sections(t, _s!),
                ),
        ),
      ),
    );
  }

  List<Widget> _sections(ThemeData t, ActivitySummary s) {
    final canCut = !s.manual && s.elapsedS >= 20;
    WpGroupRow tool(
      String title,
      String subtitle,
      IconData icon,
      VoidCallback onTap,
    ) => WpGroupRow(
      title,
      subtitle: subtitle,
      leading: Icon(icon),
      trailing: const Icon(WpIcons.chevronRight),
      onTap: _busy ? null : onTap,
    );
    return [
      WpTextField(
        controller: _name,
        // Rebuilds, so Back knows there are changes to keep.
        onChanged: (_) => setState(() {}),
        decoration: const InputDecoration(labelText: 'Name'),
      ),
      const SizedBox(height: Sp.m),
      WpTextField(
        controller: _notes,
        // Rebuilds, so Back knows there are changes to keep.
        onChanged: (_) => setState(() {}),
        maxLines: 3,
        decoration: const InputDecoration(labelText: 'Notes'),
      ),
      const SizedBox(height: Sp.m),
      WpFieldBox(
        label: 'Sport',
        value: sportLabels[_sport],
        onTap: _busy
            ? null
            : () async {
                final v = await pickSport(
                  context,
                  _d.settings,
                  title: 'Sport',
                  selected: _sport,
                );
                if (v != null && v != _sport && mounted) {
                  setState(() {
                    _sport = v;
                    _variant = '';
                  });
                }
              },
      ),
      if (calorieKinds(sportDefs[_sport]).isNotEmpty) ...[
        const SizedBox(height: Sp.s),
        SportKindChoice(
          sport: sportDefs[_sport],
          selected: _variant,
          onChanged: _busy ? null : (v) => setState(() => _variant = v),
        ),
      ],
      if (s.manual) ...[
        const SizedBox(height: Sp.m),
        // Typed in by hand, so its time, length and distance can be put right here.
        Wrap(
          spacing: Sp.s,
          runSpacing: Sp.s,
          children: [
            WpButton.secondaryIcon(
              onPressed: _busy ? null : _pickDate,
              icon: const Icon(WpIcons.calendar),
              label: Text(
                _start == null
                    ? 'Date'
                    : dateOnly(_start!.millisecondsSinceEpoch),
              ),
            ),
            WpButton.secondaryIcon(
              onPressed: _busy ? null : _pickTime,
              icon: const Icon(WpIcons.time),
              label: Text(
                _start == null
                    ? 'Time'
                    : '${two(_start!.hour)}:${two(_start!.minute)}',
              ),
            ),
          ],
        ),
        const SizedBox(height: Sp.m),
        Row(
          children: [
            Expanded(child: _numberField(_hours, 'Hours')),
            const SizedBox(width: Sp.s),
            Expanded(child: _numberField(_minutes, 'Minutes')),
            const SizedBox(width: Sp.s),
            Expanded(child: _numberField(_seconds, 'Seconds')),
          ],
        ),
        const SizedBox(height: Sp.m),
        WpTextField(
          controller: _distance,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            labelText: 'Distance in ${distanceUnit(_imp)} (optional)',
          ),
        ),
      ],
      const SizedBox(height: Sp.m),
      WpFieldBox(
        label: 'How hard was it? (optional)',
        value: _effort == null
            ? 'Not set'
            : '${_effort!} of 10 · ${effortWords(_effort!)}',
        onTap: _busy
            ? null
            : () async {
                final v = await pickEffort(context, _effort);
                if (v != null && mounted) {
                  setState(() => _effort = v == 0 ? null : v);
                }
              },
      ),
      const SizedBox(height: Sp.l),
      WpButton.primary(
        onPressed: _busy ? null : _save,
        child: const Text('Save'),
      ),
      const SizedBox(height: Sp.xl),
      if (s.manual)
        Text(
          'Typed in by hand, so there is no recording to cut, split or join.',
          style: t.textTheme.bodySmall,
        )
      else ...[
        const WpGroupLabel('Fix the recording'),
        WpGroup([
          if (_indoor(s))
            tool(
              'Correct the distance',
              'Use what the treadmill or trainer showed',
              WpIcons.measure,
              () => _open(
                IndoorDistancePage(deps: _d, id: widget.id, summary: s),
              ),
            ),
          if (canCut)
            tool(
              'Cut the start or end',
              'Forgot to stop, or started too early',
              WpIcons.cut,
              () => _open(TrimPage(deps: _d, id: widget.id, summary: s)),
            ),
          if (canCut)
            tool(
              'Split into two',
              'Say, a run and the walk after it',
              WpIcons.split,
              () => _open(SplitPage(deps: _d, id: widget.id, summary: s)),
            ),
          tool(
            'Join with another',
            'When a recording was stopped and restarted',
            WpIcons.join,
            _join,
          ),
        ]),
        if (!canCut)
          Padding(
            padding: const EdgeInsets.only(top: Sp.s, left: Sp.xs),
            child: Text(
              'Too short to cut or split.',
              style: t.textTheme.bodySmall,
            ),
          ),
      ],
      const SizedBox(height: Sp.l),
    ];
  }
}
