import 'package:material_ui/material_ui.dart';

import 'adaptive.dart';
import 'backend.dart';
import 'deps.dart';
import 'design/components.dart';
import 'design/motion.dart';
import 'design/wp_controls.dart';
import 'design/wp_haptics.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_tab_frame.dart';
import 'design/wp_overlays.dart';
import 'design/wp_press.dart';
import 'detail.dart';
import 'format.dart' show calendarDays, clock;
import 'log_calendar.dart';
import 'log_rows.dart';
import 'log_summary.dart';
import 'log_weeks.dart' show byWeek;
import 'manual_entry_page.dart';
import 'models.dart';
import 'progress_view.dart';
import 'theme.dart';
import 'weeks.dart';
import 'health_connect_page.dart';
import 'strava_import_page.dart';

/// History (ADR 0007, the approved prototype): a big title with Search and Add, the tabs
/// Activities, Progress and Records, and Activities as a month calendar or a list grouped by
/// week. On tablets and wide windows Activities is two panes: the calendar or list on the left,
/// the chosen activity on the right (ADR 0004).
class LogScreen extends StatefulWidget {
  const LogScreen({super.key, required this.deps, this.clock});
  final AppDeps deps;

  /// "Now", for tests.
  final DateTime Function()? clock;

  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  List<LogItem>? _items;
  String? _error;
  String? _selected;

  @override
  void initState() {
    super.initState();
    widget.deps.logRevision.addListener(_load);
    widget.deps.logOpened.addListener(_load);
    widget.deps.logView.addListener(_showView);
    _load();
    _showView();
  }

  /// A widget asked for a view (Progress, or the list).
  void _showView() {
    final v = widget.deps.logView.value;
    if (v == null) return;
    widget.deps.logView.value = null;
    setState(() {
      _view = v.clamp(0, 2);
      if (_view == 0) _calendar = false;
    });
  }

  @override
  void dispose() {
    _query.dispose();
    widget.deps.logRevision.removeListener(_load);
    widget.deps.logOpened.removeListener(_load);
    widget.deps.logView.removeListener(_showView);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final items = await widget.deps.logItems();
      if (!mounted) return;
      setState(() {
        _items = items;
        _error = null;
        if (_selected != null && !items.any((i) => i.id == _selected)) {
          _selected = null;
        }
      });
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _import() async {
    try {
      final r = await widget.deps.backend.importFile();
      if (r == null) return;
      widget.deps.logRevision.value++;
      if (!mounted) return;
      setState(() => _selected = r.id);
      if (r.already) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'That workout was already in your Log. Anything it had that the entry lacked was added.',
            ),
          ),
        );
      }
    } on BackendError catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Import failed: ${e.message}')));
    }
  }

  /// The Add menu says what each choice does.
  Future<void> _add() async {
    final v = await showWpActions<int>(
      context,
      title: 'Add an activity',
      actions: const [
        WpAction(0, 'Add manually: sport, distance and time', WpIcons.edit),
        WpAction(1, 'Import a GPX, TCX or FIT file', WpIcons.upload),
        WpAction(2, 'Bring in your Strava archive', WpIcons.upload),
        WpAction(
          3,
          'From Health Connect: Samsung Health, Fitbit',
          WpIcons.heart,
        ),
      ],
    );
    if (!mounted || v == null) return;
    if (v == 1) {
      await _import();
    } else if (v == 2 || v == 3) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => v == 2
              ? StravaImportPage(deps: widget.deps)
              : HealthConnectPage(deps: widget.deps),
        ),
      );
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => ManualEntryPage(deps: widget.deps),
        ),
      );
    }
  }

  int _view = 0; // 0 activities, 1 progress, 2 records
  bool _calendar = true;

  // Filters for the list: a sport (null for all) and words in the name or the sport.
  String? _sport;
  bool _searching = false;
  final _query = TextEditingController();

  List<LogItem> _filtered(List<LogItem> items) {
    final q = _query.text.trim().toLowerCase();
    return [
      for (final i in items)
        if ((_sport == null || i.summary.sport == _sport) &&
            (q.isEmpty ||
                i.summary.name.toLowerCase().contains(q) ||
                sportLabelForKey(i.summary.sport).toLowerCase().contains(q)))
          i,
    ];
  }

  /// The sports you have, most used first: the filter chips.
  List<String> _sports(List<LogItem> items) {
    final n = <String, int>{};
    for (final i in items) {
      n[i.summary.sport] = (n[i.summary.sport] ?? 0) + 1;
    }
    return n.keys.toList()..sort((a, b) => n[b]!.compareTo(n[a]!));
  }

  @override
  Widget build(BuildContext context) {
    // The title and the tabs share the width of the view under them, so on a tablet their
    // left edges line up with it (Progress is wider; Activities side by side is full width).
    final wide = MediaQuery.sizeOf(context).width >= twoPaneMinWidthDp;
    final double width = switch (_view) {
      1 => 1040,
      0 when wide => double.infinity,
      _ => 720,
    };
    // The title and the switcher slide away as you scroll down and come back as you scroll up.
    return WpTabFrame(
      header: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ContentColumn(
            maxWidth: width,
            child: WpLargeTitle(
              'Log',
              actions: [
                WpIconButton(
                  tooltip: _searching ? 'Close search' : 'Search',
                  icon: Icon(_searching ? WpIcons.close : WpIcons.search),
                  onPressed: () => setState(() {
                    _searching = !_searching;
                    if (_searching) {
                      _view = 0;
                      _calendar = false;
                    } else {
                      _query.clear();
                    }
                  }),
                ),
                WpIconButton(
                  tooltip: 'Add an activity',
                  icon: const Icon(WpIcons.add),
                  onPressed: _add,
                ),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(
              _view == 1 ? 20 : 16,
              8,
              _view == 1 ? 20 : 16,
              5,
            ),
            child: ContentColumn(
              maxWidth: _view == 1 ? 1000 : 720,
              child: WpSegmented<int>(
                pill: true,
                segments: const [
                  WpSegment(0, 'Activities'),
                  WpSegment(1, 'Progress'),
                  WpSegment(2, 'Records'),
                ],
                selected: _view,
                onChanged: (v) => setState(() => _view = v),
              ),
            ),
          ),
        ],
      ),
      body: switch (_view) {
        1 => ContentColumn(
          maxWidth: 1040,
          child: ProgressView(
            deps: widget.deps,
            onThisWeek: () => setState(() => _view = 0),
          ),
        ),
        2 => ContentColumn(child: RecordsView(deps: widget.deps)),
        _ => _activities(context),
      },
    );
  }

  Widget _activities(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= twoPaneMinWidthDp;
    final list = _list(context, wide);
    if (!wide) return ContentColumn(child: list);
    final shown = _shownId;
    return TwoPane(
      list: list,
      detail: shown == null
          ? Center(
              child: Text(
                _items == null ? '' : 'No activity to show.',
                style: Theme.of(context).textTheme.bodyLarge,
              ),
            )
          // The pane starts under the Log header (which floats over the body), so the
          // activity's own Share and More are not hidden behind Search and Add; its scrolling
          // does not slide the Log header away either.
          : Builder(
              builder: (context) => NotificationListener<ScrollNotification>(
                onNotification: (_) => true,
                child: Padding(
                  padding: EdgeInsets.only(top: wpListTop(context)),
                  child: MediaQuery.removePadding(
                    context: context,
                    removeTop: true,
                    child: ActivityDetail(
                      key: ValueKey(shown),
                      deps: widget.deps,
                      id: shown,
                      onDeleted: () => setState(() => _selected = null),
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  /// On a wide window the detail pane is never empty: it shows the chosen activity, or the
  /// newest one that matches the filters.
  String? get _shownId {
    final items = _items;
    if (items == null) return null;
    final visible = _filtered(items);
    if (_selected != null && visible.any((i) => i.id == _selected)) {
      return _selected;
    }
    return visible.isEmpty ? null : visible.first.id;
  }

  void _open(LogItem it, bool wide) {
    if (wide) {
      setState(() => _selected = it.id);
    } else {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DetailPage(deps: widget.deps, id: it.id),
        ),
      );
    }
  }

  static const _short = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', //
    'Nov', 'Dec',
  ];

  String _weekTitle(DateTime start, DateTime now) {
    final thisWeek = Weeks.start(now);
    final days = calendarDays(start, thisWeek);
    if (days == 0) return 'This week';
    if (days == 7) return 'Last week';
    final end = DateTime(start.year, start.month, start.day + 6);
    // Weeks from another year say which (years of imports otherwise all look alike).
    final year = end.year == now.year ? '' : ', ${end.year}';
    return start.month == end.month
        ? '${_short[start.month - 1]} ${start.day} to ${end.day}$year'
        : '${_short[start.month - 1]} ${start.day} to ${_short[end.month - 1]} ${end.day}$year';
  }

  Widget _list(BuildContext context, bool wide) {
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(Sp.l),
        child: NoticeBanner(
          'Could not load your log: $_error',
          tone: PillTone.danger,
          icon: WpIcons.error,
        ),
      );
    }
    if (_items == null) return const _ListSkeleton();
    final all = _items!;
    final items = _filtered(all);
    final sports = _sports(all);
    final now = (widget.clock ?? DateTime.now)();
    return ListenableBuilder(
      listenable: widget.deps.settings,
      builder: (context, _) {
        final imp = widget.deps.settings.imperial;
        final shown = wide ? _shownId : null;
        // Rows are made only as they scroll into view, so years of imports do not stutter.
        final children = <Widget Function()>[];
        if (!_calendar) {
          for (final (start, list) in byWeek(items)) {
            final metres = list.fold(0.0, (a, i) => a + i.summary.distanceM);
            children.add(
              () => LogGroupHeader(
                _weekTitle(start, now),
                total:
                    '${metres > 0 ? '${totalDistance(metres, imp)} · ' : ''}${list.length} ${list.length == 1 ? 'activity' : 'activities'}',
              ),
            );
            for (var i = 0; i < list.length; i++) {
              final s = list[i].summary;
              final d = DateTime.fromMillisecondsSinceEpoch(s.startMs);
              children.add(
                () => LogRow(
                  item: list[i],
                  imperial: imp,
                  subtitle:
                      '${_short[d.month - 1]} ${d.day} · ${clock(s.elapsedS)}',
                  first: i == 0,
                  last: i == list.length - 1,
                  selected: list[i].id == shown,
                  onTap: () => _open(list[i], wide),
                ),
              );
            }
          }
        }
        final head = <Widget>[
          if (_searching) ...[
            WpTextField(
              controller: _query,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'Search by name or sport',
                prefixIcon: Icon(WpIcons.search),
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: Sp.m),
          ],
          _ViewSwitch(
            calendar: _calendar,
            onChanged: (v) => setState(() => _calendar = v),
          ),
          if (!_calendar && sports.length > 1) ...[
            const SizedBox(height: 13),
            _SportFilter(
              sports: sports,
              selected: _sport,
              onChanged: (s) => setState(() => _sport = s),
            ),
          ],
          if (all.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: Sp.l),
              child: EmptyState(
                'Nothing here yet. Record an activity from the Record tab, or add one with the plus button.',
                icon: WpIcons.log,
              ),
            )
          else if (_calendar)
            LogCalendar(
              items: all,
              imperial: imp,
              now: now,
              selectedId: shown,
              onOpen: (it) => _open(it, wide),
            )
          else if (items.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: Sp.l),
              child: EmptyState(
                'No activities match.',
                actionLabel: 'Show everything',
                onAction: () => setState(() {
                  _sport = null;
                  _query.clear();
                }),
              ),
            ),
        ];
        return ListView.builder(
          padding: wpListPadding(
            context,
            const EdgeInsets.fromLTRB(20, 13, 20, Sp.l),
          ),
          itemCount: head.length + children.length,
          itemBuilder: (context, i) =>
              i < head.length ? head[i] : children[i - head.length](),
        );
      },
    );
  }
}

/// Calendar or List: one connected, labelled switch.
class _ViewSwitch extends StatelessWidget {
  const _ViewSwitch({required this.calendar, required this.onChanged});
  final bool calendar;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final (curve, duration) = WpMotion.curve(context, WpMotion.effectsDefault);
    Widget half(bool isCal) {
      final on = isCal == calendar;
      const round = Radius.circular(29), tight = Radius.circular(10);
      return Expanded(
        child: Semantics(
          button: true,
          selected: on,
          label: isCal ? 'Calendar' : 'List',
          excludeSemantics: true,
          onTap: () => onChanged(isCal),
          child: WpPress(
            haptic: WpHaptic.select,
            scale: 0.97,
            onTap: () => onChanged(isCal),
            child: AnimatedContainer(
              duration: duration,
              curve: curve,
              height: 55,
              decoration: BoxDecoration(
                color: on ? c.selected : null,
                borderRadius: on
                    ? const BorderRadius.all(round)
                    : BorderRadius.horizontal(
                        left: isCal ? round : tight,
                        right: isCal ? tight : round,
                      ),
                border: Border.all(
                  color: on ? const Color(0x00000000) : c.outline,
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    isCal ? WpIcons.log : WpIcons.list,
                    size: 21,
                    color: on ? c.onSelected : c.ink,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      isCal ? 'Calendar' : 'List',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        color: on ? c.onSelected : c.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Row(children: [half(true), const SizedBox(width: 4), half(false)]);
  }
}

/// All sports and each sport you have, as round chips in a row that scrolls sideways.
class _SportFilter extends StatelessWidget {
  const _SportFilter({
    required this.sports,
    required this.selected,
    required this.onChanged,
  });
  final List<String> sports;
  final String? selected;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final (curve, duration) = WpMotion.curve(context, WpMotion.effectsDefault);
    Widget chip(String? key, String label) {
      final on = key == selected;
      return Semantics(
        button: true,
        selected: on,
        label: label,
        excludeSemantics: true,
        onTap: () => onChanged(key),
        child: WpPress(
          haptic: WpHaptic.select,
          onTap: () => onChanged(key),
          child: AnimatedContainer(
            duration: duration,
            curve: curve,
            height: 47,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            decoration: BoxDecoration(
              color: on ? c.selected : null,
              borderRadius: BorderRadius.circular(Rad.pill),
              border: Border.all(
                color: on ? const Color(0x00000000) : c.outline,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (on) ...[
                  Icon(WpIcons.check, size: 17, color: c.onSelected),
                  const SizedBox(width: 6),
                ],
                Text(
                  label,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: on ? c.onSelected : c.ink,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final all = [
      chip(null, 'All sports'),
      for (final s in sports) chip(s, sportLabelForKey(s)),
    ];
    return SizedBox(
      height: 47,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: all.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (_, i) => all[i],
      ),
    );
  }
}

class _ListSkeleton extends StatelessWidget {
  const _ListSkeleton();

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return ListView(
      padding: wpListPadding(context, const EdgeInsets.all(Sp.l)),
      children: [
        for (var i = 0; i < 3; i++)
          Container(
            height: 150,
            margin: const EdgeInsets.only(bottom: Sp.m),
            decoration: BoxDecoration(
              color: c.surfaceAlt,
              borderRadius: BorderRadius.circular(Rad.card),
            ),
          ),
      ],
    );
  }
}
