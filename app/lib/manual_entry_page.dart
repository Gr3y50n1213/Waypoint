import 'package:material_ui/material_ui.dart';

import 'effort_sheet.dart';
import 'training_load.dart' show effortWords;
import 'design/wp_layout.dart';
import 'theme.dart';

import 'design/wp_controls.dart';

import 'package:flutter/services.dart';

import 'adaptive.dart';
import 'backend.dart';
import 'deps.dart';
import 'format.dart';
import 'models.dart';
import 'design/wp_icons.dart';
import 'sport_def.dart';
import 'sport_picker.dart';

/// Add an activity by typing it in: strength, yoga, a swim, a treadmill run, anything without GPS.
/// What is typed counts toward totals, but never toward records, splits or data-quality checks.
class ManualEntryPage extends StatefulWidget {
  const ManualEntryPage({
    super.key,
    required this.deps,
    this.initialSport = 5,
    this.now,
    this.pool = false,
  });
  final AppDeps deps;
  final int initialSport;

  /// Opened from Record for a pool swim. A typed-in swim starts as a pool swim either way.
  final bool pool;

  /// For tests: the clock used for the default start time.
  final DateTime? now;

  @override
  State<ManualEntryPage> createState() => _ManualEntryPageState();
}

class _ManualEntryPageState extends State<ManualEntryPage> {
  late int _sport = widget.initialSport;
  late DateTime _start = _roundedNow();
  final _name = TextEditingController();
  final _hours = TextEditingController(text: '0');
  final _minutes = TextEditingController(text: '30');
  final _seconds = TextEditingController(text: '0');
  int? _effort;
  final _distance = TextEditingController();
  final _notes = TextEditingController();
  bool _nameEdited = false;
  bool _saving = false;
  String? _error;

  // A pool swim (plan section 7): the pool, laps or distance (each fills the other), stroke.
  // A swim typed in is almost always in a pool (open water records live), so Pool is first.
  bool _pool = true;
  double _poolLen = 25;
  bool _otherLen = false;
  String _stroke = 'freestyle';
  final _laps = TextEditingController();
  final _poolDistance = TextEditingController();
  final _poolOther = TextEditingController();

  static const _yard = 0.9144;
  bool get _isSwim => sportByCode(_sport).key == 'swim';
  bool get _poolMode => _isSwim && _pool;

  /// The pool's unit: yards for a pool measured in yards (25 yd), else metres.
  bool get _yards => !_otherLen && (_poolLen - 25 * _yard).abs() < 0.001;
  double get _unitM => _yards ? _yard : 1;

  void _lapsChanged() {
    final n = int.tryParse(_laps.text.trim());
    if (n == null) return;
    final d = n * _poolLen / _unitM;
    _poolDistance.text = d == d.roundToDouble()
        ? '${d.round()}'
        : d.toStringAsFixed(1);
    setState(() {});
  }

  void _distanceChanged() {
    final d = double.tryParse(_poolDistance.text.trim().replaceAll(',', '.'));
    if (d == null) return;
    final laps = d * _unitM / _poolLen;
    if ((laps - laps.round()).abs() < 0.01) _laps.text = '${laps.round()}';
    setState(() {});
  }

  void _setLength(double metres, {bool other = false}) {
    setState(() {
      _poolLen = metres;
      _otherLen = other;
    });
    _lapsChanged();
  }

  DateTime _roundedNow() {
    final n = widget.now ?? DateTime.now();
    return DateTime(n.year, n.month, n.day, n.hour, (n.minute ~/ 5) * 5);
  }

  @override
  void initState() {
    super.initState();
    _name.text = _defaultName();
  }

  @override
  void dispose() {
    for (final c in [
      _name,
      _hours,
      _minutes,
      _seconds,
      _distance,
      _notes,
      _laps,
      _poolDistance,
      _poolOther,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  String _defaultName() =>
      '${sportLabels[_sport]} ${monthName(_start.month).substring(0, 3)} ${_start.day}';

  /// Only sports that can measure distance take one (none for a court, a gym or yoga).
  bool get _showsDistance => sportByCode(_sport).showsDistance;

  Future<void> _pickDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: _start,
      firstDate: DateTime(2000),
      // Nothing from the future: today is the last day offered.
      lastDate: widget.now ?? DateTime.now(),
    );
    if (d == null) return;
    setState(() {
      _start = DateTime(d.year, d.month, d.day, _start.hour, _start.minute);
      if (!_nameEdited) _name.text = _defaultName();
    });
  }

  Future<void> _pickTime() async {
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: _start.hour, minute: _start.minute),
    );
    if (t == null) return;
    setState(
      () => _start = DateTime(
        _start.year,
        _start.month,
        _start.day,
        t.hour,
        t.minute,
      ),
    );
  }

  Future<void> _save() async {
    final h = int.tryParse(_hours.text.trim()) ?? 0;
    final m = int.tryParse(_minutes.text.trim()) ?? 0;
    final sec = int.tryParse(_seconds.text.trim()) ?? 0;
    if (m > 59 || sec > 59) {
      setState(() => _error = 'Minutes and seconds go up to 59.');
      return;
    }
    final seconds = (h * 60 + m) * 60 + sec;
    if (_start.isAfter(widget.now ?? DateTime.now())) {
      setState(
        () => _error =
            'The start time is still to come. Pick a time that has passed.',
      );
      return;
    }
    final imp = widget.deps.settings.imperial;
    double? meters;
    PoolSwim? pool;
    if (_poolMode) {
      final laps = int.tryParse(_laps.text.trim());
      if (laps == null || laps < 1 || laps > 2000) {
        setState(() => _error = 'Enter how many lengths of the pool you swam.');
        return;
      }
      if (_poolLen < 10 || _poolLen > 100) {
        setState(() => _error = 'A pool is 10 to 100 m long.');
        return;
      }
      pool = PoolSwim(lengthM: _poolLen, laps: laps, stroke: _stroke);
    } else if (_showsDistance && _distance.text.trim().isNotEmpty) {
      final v = double.tryParse(_distance.text.trim().replaceAll(',', '.'));
      if (v == null || v < 0) {
        setState(
          () =>
              _error = 'Enter the distance as a number, for example 5 or 3.2.',
        );
        return;
      }
      meters = imp ? v * 1609.344 : v * 1000;
    }
    if (seconds < 60) {
      setState(() => _error = 'The duration must be at least 1 minute.');
      return;
    }
    if (seconds > 48 * 3600) {
      setState(() => _error = 'An activity can be at most 48 hours long.');
      return;
    }
    if (_name.text.trim().isEmpty) {
      setState(() => _error = 'Give the activity a name.');
      return;
    }
    setState(() {
      _error = null;
      _saving = true;
    });
    try {
      final id = await widget.deps.backend.addManual(
        name: _name.text.trim(),
        sport: _sport,
        startMs: _start.millisecondsSinceEpoch,
        durationS: seconds,
        distanceM: meters,
        notes: _notes.text.trim(),
        pool: pool,
      );
      // How hard it was, for training load (as on the save screen after a recording).
      if (_effort != null) {
        await widget.deps.backend.editActivity(id, effort: _effort);
      }
      widget.deps.logRevision.value++;
      if (mounted) Navigator.of(context).pop(true);
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final imp = widget.deps.settings.imperial;
    return WpPage(
      title: 'Add manually',
      maxWidth: double.infinity,
      body: ContentColumn(
        maxWidth: 640,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'For workouts without GPS: strength, yoga, a pool swim, a treadmill run. '
              'This counts toward your weekly and monthly totals, but never toward records, because nothing was measured.',
            ),
            const SizedBox(height: 16),
            WpFieldBox(
              label: 'Sport',
              value: sportLabels[_sport],
              onTap: () async {
                final v = await pickSport(
                  context,
                  widget.deps.settings,
                  title: 'Sport',
                  selected: _sport,
                );
                if (v == null || !mounted) return;
                setState(() {
                  _sport = v;
                  if (!_nameEdited) _name.text = _defaultName();
                });
              },
            ),
            const SizedBox(height: 16),
            WpTextField(
              controller: _name,
              decoration: const InputDecoration(labelText: 'Name'),
              onChanged: (_) => _nameEdited = true,
            ),
            const SizedBox(height: 16),
            Text('When it started', style: t.textTheme.labelLarge),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                WpButton.secondaryIcon(
                  onPressed: _pickDate,
                  icon: const Icon(WpIcons.calendar),
                  label: Text(dateOnly(_start.millisecondsSinceEpoch)),
                ),
                WpButton.secondaryIcon(
                  onPressed: _pickTime,
                  icon: const Icon(WpIcons.time),
                  label: Text('${two(_start.hour)}:${two(_start.minute)}'),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text('How long', style: t.textTheme.labelLarge),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(child: _numberField(_hours, 'Hours')),
                const SizedBox(width: 12),
                Expanded(child: _numberField(_minutes, 'Minutes')),
                const SizedBox(width: 12),
                Expanded(child: _numberField(_seconds, 'Seconds')),
              ],
            ),
            if (_isSwim) ...[
              const SizedBox(height: 16),
              WpSegmented<bool>(
                segments: const [
                  WpSegment(true, 'Pool'),
                  WpSegment(false, 'Open water'),
                ],
                selected: _pool,
                onChanged: (v) => setState(() => _pool = v),
              ),
            ],
            if (_poolMode) ..._poolFields(context),
            if (_showsDistance && !_poolMode) ...[
              const SizedBox(height: 16),
              WpTextField(
                controller: _distance,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: 'Distance in ${distanceUnit(imp)} (optional)',
                ),
              ),
            ],
            const SizedBox(height: 16),
            WpFieldBox(
              label: 'How hard was it? (optional)',
              value: _effort == null
                  ? 'Not set'
                  : '${_effort!} of 10 · ${effortWords(_effort!)}',
              onTap: _saving
                  ? null
                  : () async {
                      final v = await pickEffort(context, _effort);
                      if (v != null && mounted) {
                        setState(() => _effort = v == 0 ? null : v);
                      }
                    },
            ),
            const SizedBox(height: 16),
            WpTextField(
              controller: _notes,
              maxLines: 3,
              decoration: const InputDecoration(labelText: 'Notes (optional)'),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  border: Border.all(color: t.colorScheme.error),
                  borderRadius: BorderRadius.circular(Rad.card),
                ),
                child: Text(_error!),
              ),
            ],
            const SizedBox(height: 24),
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: WpButton.primary(
                onPressed: _saving ? null : _save,
                child: const Text('Save activity'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _poolFields(BuildContext context) {
    final t = Theme.of(context);
    final h = int.tryParse(_hours.text.trim()) ?? 0;
    final m = int.tryParse(_minutes.text.trim()) ?? 0;
    final sec = int.tryParse(_seconds.text.trim()) ?? 0;
    final laps = int.tryParse(_laps.text.trim()) ?? 0;
    final unit = _yards ? 'yd' : 'm';
    return [
      const SizedBox(height: 16),
      Text('Pool length', style: t.textTheme.labelLarge),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (label, metres) in const [
            ('25 m', 25.0),
            ('50 m', 50.0),
            ('25 yd', 25 * _yard),
          ])
            WpChip(
              label: Text(label),
              selected: !_otherLen && (_poolLen - metres).abs() < 0.001,
              onSelected: (_) => _setLength(metres),
            ),
          WpChip(
            label: const Text('Other'),
            selected: _otherLen,
            onSelected: (_) => _setLength(
              double.tryParse(_poolOther.text.trim()) ?? 33.3,
              other: true,
            ),
          ),
        ],
      ),
      if (_otherLen) ...[
        const SizedBox(height: 8),
        WpTextField(
          controller: _poolOther,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Pool length in metres'),
          onChanged: (v) {
            final x = double.tryParse(v.trim().replaceAll(',', '.'));
            if (x != null) _setLength(x, other: true);
          },
        ),
      ],
      const SizedBox(height: 16),
      Row(
        children: [
          Expanded(
            child: WpTextField(
              controller: _laps,
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(4),
              ],
              decoration: const InputDecoration(labelText: 'Lengths'),
              onChanged: (_) => _lapsChanged(),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: WpTextField(
              controller: _poolDistance,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(labelText: 'Distance in $unit'),
              onChanged: (_) => _distanceChanged(),
            ),
          ),
        ],
      ),
      if (laps > 0)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            'Pace ${poolPace(laps * _poolLen, ((h * 60 + m) * 60 + sec).toDouble(), yards: _yards)}',
            style: t.textTheme.bodyMedium,
          ),
        ),
      const SizedBox(height: 16),
      Text('Main stroke', style: t.textTheme.labelLarge),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final k in const [
            'freestyle',
            'breaststroke',
            'backstroke',
            'butterfly',
            'mixed',
          ])
            WpChip(
              label: Text(strokeName(k)),
              selected: _stroke == k,
              onSelected: (_) => setState(() => _stroke = k),
            ),
        ],
      ),
    ];
  }

  Widget _numberField(TextEditingController c, String label) => WpTextField(
    controller: c,
    keyboardType: TextInputType.number,
    inputFormatters: [
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(3),
    ],
    decoration: InputDecoration(labelText: label),
  );
}
