import 'package:material_ui/material_ui.dart';

import 'backend.dart';
import 'deps.dart';
import 'design/components.dart';
import 'design/wp_connected.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_loading.dart';
import 'theme.dart';

/// Bringing in everything recorded on Strava, from the archive Strava gives you (a ZIP): each
/// activity with its name, sport, description and route, marked "From Strava", none twice
/// (ffi/src/archive.rs). The archive is read where it was saved; nothing about it leaves the phone.
class StravaImportPage extends StatefulWidget {
  const StravaImportPage({super.key, required this.deps});
  final AppDeps deps;

  /// Activities brought in per step, so the bar moves and leaving stops soon.
  static const batch = 25;

  @override
  State<StravaImportPage> createState() => _StravaImportPageState();
}

class _StravaImportPageState extends State<StravaImportPage> {
  ({String path, String name})? _archive;
  ({int total, int withFiles})? _scan;
  bool _busy = false;
  bool _running = false;
  int _done = 0, _added = 0, _already = 0, _failed = 0;
  final List<String> _problems = [];
  bool _finished = false;
  String? _error;

  Backend get _b => widget.deps.backend;

  @override
  void dispose() {
    _running = false;
    if (_archive != null) _b.archiveClose();
    super.dispose();
  }

  Future<void> _choose() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final a = await _b.archivePick();
      if (a == null) return;
      final scan = await _b.archiveScan(a.path);
      if (!mounted) return;
      setState(() {
        _archive = a;
        _scan = scan;
        _finished = false;
        _done = _added = _already = _failed = 0;
        _problems.clear();
      });
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _bringIn() async {
    final a = _archive, scan = _scan;
    if (a == null || scan == null) return;
    setState(() => _running = true);
    var from = 0;
    try {
      while (_running && from < scan.total) {
        final step = await _b.archiveImport(
          a.path,
          from,
          count: StravaImportPage.batch,
        );
        if (!mounted) return;
        setState(() {
          _added += step.added;
          _already += step.already;
          _failed += step.failed;
          for (final p in step.problems) {
            if (_problems.length < 5) _problems.add(p);
          }
          _done = step.next;
        });
        if (step.next <= from) break;
        from = step.next;
      }
      if (mounted) setState(() => _finished = from >= scan.total);
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      widget.deps.logRevision.value++;
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final scan = _scan;
    final children = <Widget>[];
    if (scan == null) {
      children.addAll([
        Text(
          'Bring in everything you recorded on Strava.',
          style: t.textTheme.bodyLarge,
        ),
        const SizedBox(height: Sp.m),
        const WpGroup([
          _Step(
            1,
            'On strava.com, open Settings',
            'My Account, then Request your archive',
          ),
          _Step(2, 'Download the ZIP', 'From the email Strava sends you'),
          _Step(
            3,
            'Choose it here',
            'Workouts already in your Log are not added twice',
          ),
        ]),
        const SizedBox(height: Sp.l),
        WpButton.primary(
          onPressed: _busy ? null : _choose,
          child: _busy
              ? const WpLoading(size: 20)
              : const Text('Choose the archive'),
        ),
      ]);
    } else {
      final total = scan.total;
      final fraction = total == 0 ? 1.0 : _done / total;
      children.addAll([
        Text(_archive?.name ?? '', style: t.textTheme.titleMedium),
        const SizedBox(height: Sp.xs),
        Text(
          total == 0
              ? 'No activities in this archive.'
              : '$total ${total == 1 ? 'activity' : 'activities'} found',
          style: t.textTheme.bodyMedium,
        ),
        const SizedBox(height: Sp.l),
        if (_running || _done > 0) ...[
          WpFlatBar(fraction: fraction),
          const SizedBox(height: Sp.s),
          Text('$_done of $total', style: t.textTheme.bodySmall),
          const SizedBox(height: Sp.m),
        ],
        if (_finished || (!_running && _done > 0))
          NoticeBanner(
            [
              'Added $_added to your Log.',
              if (_already > 0)
                '$_already ${_already == 1 ? 'was' : 'were'} already there.',
              if (_failed > 0) '$_failed could not be read.',
              if (!_finished)
                'Stopped early. Choose the archive again to finish.',
            ].join(' '),
            icon: _finished ? WpIcons.check : WpIcons.info,
            tone: _finished ? PillTone.positive : PillTone.neutral,
          ),
        if (_problems.isNotEmpty) ...[
          const SizedBox(height: Sp.s),
          for (final p in _problems) Text(p, style: t.textTheme.bodySmall),
        ],
        const SizedBox(height: Sp.l),
        if (!_finished && total > 0)
          WpButton.primary(
            onPressed: _running ? null : _bringIn,
            child: Text(
              _running
                  ? 'Bringing them in'
                  : 'Bring in $total ${total == 1 ? 'activity' : 'activities'}',
            ),
          )
        else
          WpButton.secondary(
            onPressed: () => Navigator.of(context).maybePop(),
            child: const Text('Done'),
          ),
        if (_running) ...[
          const SizedBox(height: Sp.s),
          Text(
            'Leaving pauses it. Nothing is added twice.',
            style: t.textTheme.bodySmall,
          ),
        ],
      ]);
    }
    if (_error != null) {
      children.addAll([
        const SizedBox(height: Sp.m),
        NoticeBanner(_error!, icon: WpIcons.error, tone: PillTone.danger),
      ]);
    }
    return WpPage(title: 'Strava archive', children: children);
  }
}

/// One numbered step of getting the archive.
class _Step extends StatelessWidget {
  const _Step(this.n, this.title, this.subtitle);
  final int n;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return WpGroupRow(
      title,
      subtitle: subtitle,
      leading: Container(
        width: 32,
        height: 32,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: c.surfaceAlt, shape: BoxShape.circle),
        child: Text(
          '$n',
          style: TextStyle(fontWeight: FontWeight.w700, color: c.ink),
        ),
      ),
    );
  }
}
