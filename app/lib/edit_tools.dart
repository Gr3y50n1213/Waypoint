import 'package:material_ui/material_ui.dart';

import 'adaptive.dart';
import 'backend.dart';
import 'charts.dart' show tabularFigures;
import 'deps.dart';
import 'design/wp_controls.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'format.dart';
import 'models.dart';
import 'theme.dart';

/// The Edit page's tools for fixing a recording, each on its own screen with one explanation, one
/// control, what will happen, and one action. Anything that cannot be undone asks first.

/// What a tool did: changed the activity (look again), or replaced it (a split: the old one is
/// gone, so the pages showing it close).
enum EditOutcome { changed, replaced }

/// The frame every tool shares, sized like the Edit page.
class _ToolFrame extends StatelessWidget {
  const _ToolFrame({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => WpPage(
    title: title,
    maxWidth: double.infinity,
    body: ContentColumn(
      maxWidth: 720,
      child: ListView(padding: const EdgeInsets.all(Sp.l), children: children),
    ),
  );
}

void _snack(BuildContext context, String m) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(m)));

// ---- cut the start or end ----

class TrimPage extends StatefulWidget {
  const TrimPage({
    super.key,
    required this.deps,
    required this.id,
    required this.summary,
  });
  final AppDeps deps;
  final String id;
  final ActivitySummary summary;

  @override
  State<TrimPage> createState() => _TrimPageState();
}

class _TrimPageState extends State<TrimPage> {
  late RangeValues _range = RangeValues(0, widget.summary.elapsedS);
  ActivitySummary? _after;
  bool _busy = false;
  int _asked = 0;

  ActivitySummary get _s => widget.summary;
  bool get _imp => widget.deps.settings.imperial;
  int _ms(double seconds) => _s.startMs + (seconds * 1000).round();

  /// At least ten seconds kept, and something actually cut.
  bool get _ready =>
      _range.end - _range.start >= 10 &&
      (_range.start > 0 || _range.end < _s.elapsedS);

  /// What it will be, worked out once the person lets go of the slider.
  Future<void> _lookAhead() async {
    final ask = ++_asked;
    if (!_ready) {
      setState(() => _after = null);
      return;
    }
    try {
      final p = await widget.deps.backend.trimPreview(
        widget.id,
        _ms(_range.start),
        _ms(_range.end),
      );
      if (mounted && ask == _asked) setState(() => _after = p);
    } on BackendError {
      // No preview: the numbers above still say what is kept.
    }
  }

  Future<void> _cut() async {
    final ok = await showWpConfirm(
      context,
      title: 'Cut this activity?',
      message:
          'Everything outside ${clock(_range.start)} to ${clock(_range.end)} is deleted from this activity. This cannot be undone. Export it first if you want to keep a copy.',
      confirm: 'Cut',
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.deps.backend.trim(
        widget.id,
        _ms(_range.start),
        _ms(_range.end),
      );
      widget.deps.logRevision.value++;
      if (!mounted) return;
      _snack(context, 'Cut.');
      Navigator.of(context).pop(EditOutcome.changed);
    } on BackendError catch (e) {
      if (mounted) _snack(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final kept = _range.end - _range.start;
    return _ToolFrame(
      title: 'Cut the start or end',
      children: [
        Text(
          'Drag the two ends in to keep only the part you want. Handy when you forgot to stop the recording.',
          style: t.textTheme.bodyLarge,
        ),
        const SizedBox(height: Sp.l),
        WpRangeSlider(
          values: _range,
          min: 0,
          max: _s.elapsedS,
          labels: RangeLabels(clock(_range.start), clock(_range.end)),
          onChanged: _busy
              ? null
              : (v) => setState(() {
                  _range = v;
                  _after = null;
                }),
          onChangeEnd: (_) => _lookAhead(),
        ),
        Text(
          'Keep ${clock(_range.start)} to ${clock(_range.end)}  (${clock(kept)} long)',
          style: t.textTheme.titleSmall?.copyWith(fontFeatures: tabularFigures),
        ),
        if (_after != null)
          Padding(
            padding: const EdgeInsets.only(top: Sp.xs),
            child: Text(
              'After cutting: ${distance(_after!.distanceM, _imp)} in ${clock(_after!.elapsedS)}',
              style: t.textTheme.bodyLarge?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        if (kept < 10)
          Padding(
            padding: const EdgeInsets.only(top: Sp.xs),
            child: Text(
              'Keep at least ten seconds.',
              style: t.textTheme.bodySmall,
            ),
          ),
        const SizedBox(height: Sp.l),
        WpButton.primary(
          onPressed: _busy || !_ready ? null : _cut,
          child: const Text('Cut'),
        ),
      ],
    );
  }
}

// ---- split into two ----

class SplitPage extends StatefulWidget {
  const SplitPage({
    super.key,
    required this.deps,
    required this.id,
    required this.summary,
  });
  final AppDeps deps;
  final String id;
  final ActivitySummary summary;

  @override
  State<SplitPage> createState() => _SplitPageState();
}

class _SplitPageState extends State<SplitPage> {
  late double _at = widget.summary.elapsedS / 2;
  bool _busy = false;

  ActivitySummary get _s => widget.summary;

  Future<void> _split() async {
    final ok = await showWpConfirm(
      context,
      title: 'Split into two activities?',
      message:
          'This activity becomes two: before and after ${clock(_at)}. The original is replaced.',
      confirm: 'Split',
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    try {
      final parts = await widget.deps.backend.split(
        widget.id,
        _s.startMs + (_at * 1000).round(),
      );
      widget.deps.logRevision.value++;
      // Its post, if shared, stays one post: it now shows the first part.
      if (parts.isNotEmpty) {
        await widget.deps.postQueue.replaced([widget.id], parts.first);
      }
      if (!mounted) return;
      _snack(context, 'Split into two activities. Find them in the Log.');
      Navigator.of(context).pop(EditOutcome.replaced);
    } on BackendError catch (e) {
      if (mounted) _snack(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final at = _at.clamp(5.0, _s.elapsedS - 5);
    return _ToolFrame(
      title: 'Split into two',
      children: [
        Text(
          'Choose where one activity ends and the next begins. Say, a run and the walk after it.',
          style: t.textTheme.bodyLarge,
        ),
        const SizedBox(height: Sp.l),
        WpSlider(
          value: at,
          min: 5,
          max: _s.elapsedS - 5,
          label: clock(at),
          onChanged: _busy ? null : (v) => setState(() => _at = v),
        ),
        Text(
          'Split at ${clock(at)}',
          style: t.textTheme.titleSmall?.copyWith(fontFeatures: tabularFigures),
        ),
        const SizedBox(height: Sp.xs),
        Text(
          'First ${clock(at)}, then ${clock(_s.elapsedS - at)}',
          style: t.textTheme.bodyMedium?.copyWith(fontFeatures: tabularFigures),
        ),
        const SizedBox(height: Sp.l),
        WpButton.primary(
          onPressed: _busy ? null : _split,
          child: const Text('Split'),
        ),
      ],
    );
  }
}

// ---- correct the distance (indoors) ----

class IndoorDistancePage extends StatefulWidget {
  const IndoorDistancePage({
    super.key,
    required this.deps,
    required this.id,
    required this.summary,
  });
  final AppDeps deps;
  final String id;
  final ActivitySummary summary;

  @override
  State<IndoorDistancePage> createState() => _IndoorDistancePageState();
}

class _IndoorDistancePageState extends State<IndoorDistancePage> {
  final _typed = TextEditingController();
  bool _busy = false;
  String? _problem;

  bool get _imp => widget.deps.settings.imperial;

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  Future<void> _set() async {
    final unitM = _imp ? 1609.344 : 1000.0;
    final v = double.tryParse(_typed.text.trim().replaceAll(',', '.'));
    if (v == null || v <= 0) {
      setState(
        () => _problem = 'Type the distance the treadmill or trainer showed.',
      );
      return;
    }
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      final f = await widget.deps.backend.setIndoorDistance(
        widget.id,
        v * unitM,
      );
      // Measured by steps: the next indoor run uses a step length closer to yours.
      final learned = await widget.deps.backend.learnStride(
        widget.summary.startMs,
        f,
      );
      widget.deps.logRevision.value++;
      if (!mounted) return;
      _snack(
        context,
        learned
            ? 'Distance set. Waypoint learned your step length from it, so the next one is closer.'
            : 'Distance set.',
      );
      Navigator.of(context).pop(EditOutcome.changed);
    } on BackendError catch (e) {
      if (mounted) _snack(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return _ToolFrame(
      title: 'Correct the distance',
      children: [
        Text(
          'Waypoint recorded ${distance(widget.summary.distanceM, _imp)}. If the treadmill or trainer showed something else, type it here: the whole recording is scaled to match, splits and pace included.',
          style: t.textTheme.bodyLarge,
        ),
        const SizedBox(height: Sp.l),
        WpTextField(
          controller: _typed,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: 'Distance it showed (${distanceUnit(_imp)})',
            errorText: _problem,
          ),
        ),
        const SizedBox(height: Sp.l),
        WpButton.primary(
          onPressed: _busy ? null : _set,
          child: const Text('Set distance'),
        ),
      ],
    );
  }
}
