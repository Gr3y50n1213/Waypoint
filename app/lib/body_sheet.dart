import 'package:material_ui/material_ui.dart';

import 'calories.dart';
import 'design/wp_controls.dart';
import 'design/wp_overlays.dart';
import 'format.dart';
import 'theme.dart';

const _lbPerKg = 2.2046226218;

/// Your weight, birth year and sex, for the calorie estimate. Only the weight is needed; age and
/// sex make the heart-rate formula closer. Kept with this phone's settings, never shared.
Future<void> showBodySheet(BuildContext context, Settings settings) =>
    showWpSheet<void>(
      context,
      tall: true,
      builder: (c) => _BodySheet(settings: settings),
    );

class _BodySheet extends StatefulWidget {
  const _BodySheet({required this.settings});
  final Settings settings;

  @override
  State<_BodySheet> createState() => _BodySheetState();
}

class _BodySheetState extends State<_BodySheet> {
  late final BodyInfo _start = widget.settings.body;
  late final bool _imp = widget.settings.imperial;
  late final _weight = TextEditingController(
    text: _start.weightKg == null
        ? ''
        : (_imp ? _start.weightKg! * _lbPerKg : _start.weightKg!)
              .toStringAsFixed(_imp ? 0 : 1),
  );
  late final _born = TextEditingController(
    text: _start.birthYear?.toString() ?? '',
  );
  late final _maxHr = TextEditingController(
    text: _start.maxHr?.toString() ?? '',
  );
  late final _restHr = TextEditingController(
    text: _start.restingHr?.toString() ?? '',
  );
  late BodySex? _sex = _start.sex;
  String? _problem;

  @override
  void dispose() {
    _weight.dispose();
    _born.dispose();
    _maxHr.dispose();
    _restHr.dispose();
    super.dispose();
  }

  void _save() {
    final w = double.tryParse(_weight.text.trim().replaceAll(',', '.'));
    final kg = w == null ? null : (_imp ? w / _lbPerKg : w);
    if (_weight.text.trim().isNotEmpty && (kg == null || kg < 20 || kg > 300)) {
      setState(
        () => _problem = _imp
            ? 'Enter a weight between 45 and 660 lb.'
            : 'Enter a weight between 20 and 300 kg.',
      );
      return;
    }
    final y = int.tryParse(_born.text.trim());
    final year = DateTime.now().year;
    if (_born.text.trim().isNotEmpty &&
        (y == null || y < 1900 || y > year - 10)) {
      setState(() => _problem = 'Enter a year of birth such as 1990.');
      return;
    }
    final hr = int.tryParse(_maxHr.text.trim());
    if (_maxHr.text.trim().isNotEmpty && (hr == null || hr < 120 || hr > 230)) {
      setState(
        () => _problem = 'Enter a maximum heart rate between 120 and 230 bpm.',
      );
      return;
    }
    final rest = int.tryParse(_restHr.text.trim());
    if (_restHr.text.trim().isNotEmpty &&
        (rest == null || rest < 30 || rest > 110)) {
      setState(
        () => _problem = 'Enter a resting heart rate between 30 and 110 bpm.',
      );
      return;
    }
    if (rest != null && hr != null && hr - rest < 40) {
      setState(
        () => _problem =
            'The resting heart rate must be at least 40 bpm under the maximum.',
      );
      return;
    }
    widget.settings.body = BodyInfo(
      weightKg: kg,
      birthYear: y,
      sex: _sex,
      maxHr: hr,
      restingHr: rest,
    );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final k = context.wp;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          Sp.l,
          0,
          Sp.l,
          Sp.l + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: Sp.xs),
              child: Semantics(
                header: true,
                child: Text(
                  'Your body',
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w800,
                    color: k.ink,
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(left: Sp.xs, top: 4, bottom: Sp.m),
              child: Text(
                'For calories and training load. Kept on this phone and in your locked backup, never shown to anyone.',
                style: TextStyle(fontSize: 16, color: k.inkMuted),
              ),
            ),
            WpTextField(
              controller: _weight,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: _imp ? 'Weight (lb)' : 'Weight (kg)',
              ),
            ),
            const SizedBox(height: Sp.m),
            WpTextField(
              controller: _born,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Year of birth (optional)',
              ),
            ),
            const SizedBox(height: Sp.m),
            WpTextField(
              controller: _maxHr,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Maximum heart rate, bpm (optional)',
                helperText: 'Leave empty and Waypoint estimates it.',
              ),
            ),
            const SizedBox(height: Sp.m),
            WpTextField(
              controller: _restHr,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Resting heart rate, bpm (optional)',
                helperText: 'Lying still, first thing in the morning.',
              ),
            ),
            const SizedBox(height: Sp.m),
            Padding(
              padding: const EdgeInsets.only(left: Sp.xs, bottom: Sp.xs),
              child: Text(
                'Sex, for the heart-rate formula (optional)',
                style: TextStyle(fontSize: 15, color: k.inkMuted),
              ),
            ),
            WpSegmented<int>(
              segments: const [
                WpSegment(0, 'Female'),
                WpSegment(1, 'Male'),
                WpSegment(2, 'Not given'),
              ],
              selected: switch (_sex) {
                BodySex.female => 0,
                BodySex.male => 1,
                null => 2,
              },
              onChanged: (v) => setState(
                () => _sex = switch (v) {
                  0 => BodySex.female,
                  1 => BodySex.male,
                  _ => null,
                },
              ),
            ),
            if (_problem != null) ...[
              const SizedBox(height: Sp.s),
              Text(_problem!, style: TextStyle(color: k.danger)),
            ],
            const SizedBox(height: Sp.l),
            SizedBox(
              width: double.infinity,
              child: WpButton.primary(
                onPressed: _save,
                child: const Text('Save'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "72.5 kg, born 1990, female" or "Not set", for a settings row.
String bodySummary(BodyInfo b, bool imperial) {
  final w = b.weightKg;
  if (w == null) return 'Not set';
  final parts = [
    imperial ? '${(w * _lbPerKg).round()} lb' : '${w.toStringAsFixed(1)} kg',
    if (b.birthYear != null) 'born ${b.birthYear}',
    if (b.sex != null) b.sex == BodySex.female ? 'female' : 'male',
  ];
  return parts.join(', ');
}
