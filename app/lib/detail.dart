import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'activity_charts.dart';
import 'design/wp_stats.dart';
import 'design/motion.dart';
import 'design/wp_haptics.dart';
import 'diagnostics.dart';

import 'design/wp_controls.dart';
import 'design/wp_navigation.dart';
import 'design/wp_overlays.dart';

import 'adaptive.dart';
import 'analysis.dart';
import 'progress.dart' show activeSeconds;
import 'backend.dart';
import 'calories.dart';
import 'charts.dart';
import 'deps.dart';
import 'segment_screens.dart';
import 'compose_page.dart';
import 'design/components.dart';
import 'route_show_page.dart';
import 'design/wp_press.dart';
import 'design/wp_snap_sheet.dart';
import 'edit_page.dart';
import 'format.dart';
import 'map_regions.dart';
import 'models.dart';
import 'sport_kind.dart';
import 'training_load.dart' show HeartZones, MaxHrSource;
import 'training_load_view.dart' show ActivityLoadRow, zoneColor;
import 'name_dialog.dart';
import 'share_actions.dart';
import 'share_card.dart';
import 'theme.dart';
import 'track_map.dart';
import 'design/wp_icons.dart';
import 'social_screens.dart';
import 'social_service.dart';
import 'design/wp_loading.dart';
import 'sport_def.dart';
import 'workout.dart';
import 'workout_detail.dart';

/// Full-screen wrapper used on phones.
class DetailPage extends StatelessWidget {
  const DetailPage({super.key, required this.deps, required this.id});
  final AppDeps deps;
  final String id;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: ContentColumn(
      maxWidth: 840,
      child: ActivityDetail(
        deps: deps,
        id: id,
        showBack: true,
        onDeleted: () => Navigator.of(context).pop(),
      ),
    ),
  );
}

class ActivityDetail extends StatefulWidget {
  const ActivityDetail({
    super.key,
    required this.deps,
    required this.id,
    required this.onDeleted,
    this.showBack = false,
  });
  final AppDeps deps;
  final String id;
  final VoidCallback onDeleted;

  /// Shows a Back button over the map (when this is a page of its own, not a pane).
  final bool showBack;

  @override
  State<ActivityDetail> createState() => _ActivityDetailState();
}

class _ActivityDetailState extends State<ActivityDetail>
    with SingleTickerProviderStateMixin {
  late Future<ActivitySummary> _future;
  Future<List<LogItem>>? _all;
  final _cursor = ChartCursor();

  /// The pull-up panel: Expanded, Default (index 1 of 3) and Collapsed. On a wide window there
  /// is no Expanded and Default is index 0.
  late final WpSnapSheetController _sheetCtl = WpSnapSheetController(
    vsync: this,
    initialIndex: 1,
  );

  @override
  void initState() {
    super.initState();
    _future = widget.deps.backend.get(widget.id);
    _loadWarnings();
    _loadPost();
  }

  /// The shared post for this activity, when you shared it: its cheers and comments show in the
  /// bar at the foot of the screen.
  FeedPost? _post;

  Future<void> _loadPost() async {
    final pid = widget.deps.social.postOf(widget.id);
    if (pid == null) {
      if (_post != null && mounted) setState(() => _post = null);
      return;
    }
    try {
      final list = (await widget.deps.social.feed()).posts;
      final found = list.where((p) => p.id == pid).firstOrNull;
      if (mounted) setState(() => _post = found);
    } on SocialException catch (e) {
      AppLog.add('detail post', e);
    }
  }

  /// Data warnings you dismissed stay dismissed for that activity.
  bool _warningsHidden = false;
  String get _warnKey => 'warn.hide.${widget.id}';

  Future<void> _loadWarnings() async {
    try {
      final p = await widget.deps.backend.prefsGet();
      if (mounted) setState(() => _warningsHidden = p[_warnKey] == '1');
    } on BackendError catch (e) {
      AppLog.add('warnings pref', e);
    }
  }

  Future<void> _hideWarnings() async {
    WpHaptics.play(WpHaptic.tap);
    setState(() => _warningsHidden = true);
    try {
      await widget.deps.backend.prefsSet(_warnKey, '1');
    } on BackendError catch (e) {
      AppLog.add('warnings pref', e);
    }
  }

  @override
  void didUpdateWidget(ActivityDetail old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id) {
      _cursor.value = null;
      _all = null;
      _warningsHidden = false;
      _future = widget.deps.backend.get(widget.id);
      _loadWarnings();
      _post = null;
      _loadPost();
    }
  }

  @override
  void dispose() {
    _sheetCtl.dispose();
    _cursor.dispose();
    super.dispose();
  }

  Future<void> _delete() async {
    final shared = widget.deps.social.postOf(widget.id) != null;
    final ok = await showWpConfirm(
      context,
      title: 'Delete this activity?',
      message: shared
          ? 'It is removed from this device, and your post of it is taken off your followers\' feeds. This cannot be undone.'
          : 'It is removed from this device. This cannot be undone.',
      cancel: 'Keep',
      confirm: 'Delete',
      destructive: true,
    );
    if (!ok) return;
    // The post goes first: an activity deleted while its post stayed would leave followers
    // seeing something you removed. If the post cannot be taken down, nothing is deleted.
    try {
      await widget.deps.social.withdraw(widget.id);
    } on SocialException catch (e) {
      _snack(
        'Your post could not be taken down, so nothing was deleted. ${e.message}',
      );
      return;
    }
    try {
      await widget.deps.backend.delete(widget.id);
      widget.deps.logRevision.value++;
      widget.onDeleted();
    } on BackendError catch (e) {
      _snack(e.message);
    }
  }

  Future<void> _saveAsRoute(String defaultName) async {
    final name = await askForName(
      context,
      title: 'Save as route',
      label: 'Route name',
      initial: defaultName,
      message: 'Makes a route from the GPS track of this activity, so you can follow or share it. The activity itself is not changed.',
      confirm: 'Save route',
    );
    if (name == null) return;
    try {
      await widget.deps.backend.routeFromActivity(widget.id, name);
      widget.deps.routesRevision.value++;
      _snack('Route saved. Find it in the Maps tab.');
    } on BackendError catch (e) {
      _snack(e.message);
    }
  }

  Future<void> _edit() async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => EditActivityPage(deps: widget.deps, id: widget.id),
      ),
    );
    if (!mounted) return;
    if (changed == true) {
      // A split or merge replaced this activity, so there is nothing left to show here.
      widget.onDeleted();
    } else {
      setState(() {
        _all = null;
        _future = widget.deps.backend.get(widget.id);
      });
    }
  }

  void _shareCard(ActivitySummary s) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            ShareCardPage(deps: widget.deps, summary: s, id: widget.id),
      ),
    );
  }

  Future<void> _share(String format) async {
    try {
      await showShareActivityFile(
        context,
        widget.deps.backend,
        widget.id,
        format,
      );
    } on BackendError catch (e) {
      _snack(e.message);
    }
  }

  void _snack(String m) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<ActivitySummary>(
      future: _future,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const _DetailSkeleton();
        }
        if (snap.hasError) {
          return Padding(
            padding: const EdgeInsets.all(Sp.l),
            child: NoticeBanner(
              'Could not open this activity: ${snap.error}',
              tone: PillTone.danger,
              icon: WpIcons.error,
            ),
          );
        }
        return ListenableBuilder(
          listenable: widget.deps.settings,
          builder: (context, _) {
            final s = snap.data!;
            final body = _content(context, s, widget.deps.settings.imperial);
            final post = _post;
            if (post == null) return body;
            return Column(
              children: [
                Expanded(child: body),
                _ActionBar(
                  deps: widget.deps,
                  post: post,
                  onChanged: (p) => setState(() => _post = p),
                  onComments: () async {
                    await Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => PostPage(deps: widget.deps, post: post),
                      ),
                    );
                    if (mounted) await _loadPost();
                  },
                  onShare: () => _shareCard(s),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _content(BuildContext context, ActivitySummary s, bool imp) {
    final hasGps = s.track.length >= 2;
    return LayoutBuilder(
      builder: (context, box) {
        final insets = MediaQuery.paddingOf(context);
        // Layers (redesign option C): the map fills the top with the key numbers on it, the
        // controls float over it, and the panel with everything else sits over the map. The
        // panel rests at three heights (ADR 0025): Default (the map takes 38%), Collapsed (pulled
        // down by its top, the map nearly full screen) and Expanded (its top just under the
        // Back, Share and More row, the map covered).
        final mapH = (box.maxHeight * 0.38).clamp(180.0, 440.0);
        final peekH =
            Sp.xl + MediaQuery.textScalerOf(context).scale(52) + insets.bottom;
        final range = math.max(1.0, box.maxHeight - peekH - mapH);
        final expandedTop = insets.top + Sp.s + _floatingRowH + Sp.s;
        // A two-pane window (tablet) and a screen too short to fit it keep the two snaps.
        final canExpand =
            MediaQuery.sizeOf(context).width < twoPaneMinWidthDp &&
            expandedTop < mapH - Sp.xl;
        final di = canExpand ? 1 : 0;
        _sheetCtl.attach(
          [if (canExpand) expandedTop, mapH, mapH + range],
          reduceMotion: MediaQuery.disableAnimationsOf(context),
          initialIndex: di,
        );
        // Built once: only their place and fade change while the panel moves.
        // The map in its own layer, so the panel moving over it does not repaint it.
        final hero = RepaintBoundary(child: _hero(context, s));
        final chips = _chips(context, s, imp);
        return Stack(
          children: [
            Positioned.fill(
              child: AnimatedBuilder(
                animation: _sheetCtl.position,
                builder: (context, _) {
                  final top = _sheetCtl.top;
                  // The numbers fade as the panel leaves Default, up or down.
                  final fade = (1 - _sheetCtl.progressFrom(di).abs() * 3).clamp(
                    0.0,
                    1.0,
                  );
                  return Stack(
                    children: [
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        // Above Default the map stays as it is, covered by the panel.
                        height: math.max(top, mapH) + 28,
                        child: hero,
                      ),
                      Positioned(
                        left: Sp.l,
                        right: Sp.l,
                        top: top - 66,
                        child: IgnorePointer(
                          child: Opacity(opacity: fade, child: chips),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            _sheet(
              context,
              s,
              imp,
              height: box.maxHeight - (canExpand ? expandedTop : mapH),
              defaultIndex: di,
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(Sp.m, Sp.s, Sp.m, 0),
                  child: _floating(context, s, hasGps),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// The height of the Back, Share and More row (its buttons are 44 to 48 dp tall).
  static const double _floatingRowH = 48;

  /// The headline numbers as chips on the map.
  Widget _chips(BuildContext context, ActivitySummary s, bool imp) {
    // No distance (strength, yoga, a Health Connect workout without GPS): time only, never 0.00.
    final hasDistance = s.distanceM > 0;
    final unit = distanceUnit(imp);
    final items = [
      if (hasDistance) '${distance(s.distanceM, imp).split(' ').first} $unit',
      clock(s.manual || s.movingS <= 0 ? s.elapsedS : s.movingS),
      if (hasDistance && !s.manual)
        s.usesPace
            ? '${pace(s.distanceM, s.movingS, imp).replaceAll(RegExp(r' /.*'), '')} /$unit'
            : speed(s.distanceM, s.movingS, imp),
    ];
    final c = context.wp;
    return Row(
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(width: Sp.s),
          Flexible(
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: Sp.m,
                vertical: 7,
              ),
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(Rad.pill),
                boxShadow: context.wp.floatShadow,
                border: Border.all(color: context.wp.contour),
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  items[i],
                  maxLines: 1,
                  textHeightBehavior: const TextHeightBehavior(
                    applyHeightToFirstAscent: false,
                  ),
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    color: c.ink,
                    fontFeatures: wpTabular,
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// The top layer: the map with the route, or the route shape, or the sport for hand entries.
  Widget _hero(BuildContext context, ActivitySummary s) {
    final c = context.wp;
    if (s.track.length < 2) {
      return ColoredBox(
        color: c.surfaceAlt,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 28),
            child: SportBadge(s.sport, size: 72),
          ),
        ),
      );
    }
    return ListenableBuilder(
      listenable: widget.deps.maps,
      builder: (context, _) {
        final region = regionFor(widget.deps.maps.regions, s.track);
        if (region != null) {
          return OfflineMap(
            region: region,
            track: s.track,
            cursor: _cursor,
            height: null,
            framed: false,
            attributionBottom: 30,
          );
        }
        return ColoredBox(
          color: c.surfaceAlt,
          child: LayoutBuilder(
            builder: (context, box) => Padding(
              padding: const EdgeInsets.fromLTRB(Sp.l, 64, Sp.l, 76),
              child: RouteView(
                track: s.track,
                cursor: _cursor,
                height: (box.maxHeight - 140).clamp(80.0, 900.0),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Back, Share and More float over the map.
  Widget _floating(BuildContext context, ActivitySummary s, bool hasGps) {
    final c = context.wp;
    return Row(
      children: [
        if (widget.showBack)
          FloatingAction(
            label: 'Back',
            icon: WpIcons.back,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        const Spacer(),
        FloatingAction(
          label: 'Share',
          icon: WpIcons.share,
          primary: true,
          onPressed: () => _shareCard(s),
        ),
        const SizedBox(width: Sp.s),
        Container(
          decoration: BoxDecoration(
            color: c.surface,
            shape: BoxShape.circle,
            border: Border.all(color: c.contour),
          ),
          child: WpMenuButton<String>(
            items: [
              const WpMenuItem('edit', 'Edit'),
              const WpMenuItem('share', 'Share'),
              if (hasGps) const WpMenuItem('route', 'Save as route'),
              const WpMenuItem('gpx', 'Export GPX file'),
              const WpMenuItem('tcx', 'Export TCX file'),
              const WpMenuItem('fit', 'Export FIT file'),
              const WpMenuItem(
                'delete',
                'Delete',
                destructive: true,
                dividerBefore: true,
              ),
            ],
            onSelected: (v) {
              switch (v) {
                case 'edit':
                  _edit();
                case 'share':
                  _shareCard(s);
                case 'route':
                  _saveAsRoute(s.name);
                case 'delete':
                  _delete();
                default:
                  _share(v);
              }
            },
          ),
        ),
      ],
    );
  }

  /// The panel: a grab bar and the name (the part you pull), who can see it, then the tabs.
  Widget _sheet(
    BuildContext context,
    ActivitySummary s,
    bool imp, {
    required double height,
    required int defaultIndex,
  }) {
    final theme = Theme.of(context);
    final c = context.wp;
    final unit = distanceUnit(imp);
    final numbers = [
      if (s.distanceM > 0)
        '${distance(s.distanceM, imp).split(' ').first} $unit',
      clock(s.manual || s.movingS <= 0 ? s.elapsedS : s.movingS),
      if (!s.manual && s.distanceM > 0 && s.usesPace)
        '${pace(s.distanceM, s.movingS, imp).replaceAll(RegExp(r' /.*'), '')} /$unit',
    ].join(' · ');
    final (curve, duration) = WpMotion.curve(context, WpMotion.spatialFast);
    Widget header(BuildContext context, WpSnapSheetController ctl) {
      final collapsed = ctl.progressFrom(defaultIndex) > 0.5;
      return Row(
        children: [
          SportBadge(s.sport, size: 40),
          const SizedBox(width: Sp.m),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  collapsed
                      ? numbers
                      : '${sportLabelForKey(s.sport)} · ${dateTime(s.startMs)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFeatures: wpTabular,
                  ),
                ),
              ],
            ),
          ),
          // Points the way the next tap moves the panel.
          AnimatedRotation(
            turns: ctl.tapRises ? 0.25 : -0.25,
            duration: duration,
            curve: curve,
            child: Icon(WpIcons.backChevron, size: 18, color: c.inkMuted),
          ),
        ],
      );
    }

    return WpSnapSheet(
      controller: _sheetCtl,
      height: height,
      scrollHandOff: defaultIndex == 1,
      stateLabels: defaultIndex == 1
          ? const ['Expanded', 'Default', 'Collapsed']
          : const ['Default', 'Collapsed'],
      header: header,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.xs),
            child: Wrap(
              spacing: Sp.s,
              runSpacing: Sp.s,
              children: [
                AudienceChip(deps: widget.deps, item: LogItem(widget.id, s)),
                if (widget.deps.social.available) ...[
                  _SmallChip(
                    icon: WpIcons.photo,
                    label: widget.deps.extras.of(widget.id).media.isEmpty
                        ? 'Add photos'
                        : 'Photos ${widget.deps.extras.of(widget.id).media.length}',
                    onTap: () async {
                      await Navigator.of(context).push<bool>(
                        MaterialPageRoute(
                          builder: (_) => ActivityPhotosPage(
                            deps: widget.deps,
                            item: LogItem(widget.id, s),
                          ),
                        ),
                      );
                      if (mounted) setState(() {});
                    },
                  ),
                  _SmallChip(
                    icon: WpIcons.map,
                    label: 'Route and map',
                    onTap: () async {
                      await Navigator.of(context).push<bool>(
                        MaterialPageRoute(
                          builder: (_) => RouteAndMapPage(
                            deps: widget.deps,
                            item: LogItem(widget.id, s),
                          ),
                        ),
                      );
                      if (mounted) setState(() {});
                    },
                  ),
                ],
                if (s.manual) const Pill('Entered by hand', icon: WpIcons.edit),
              ],
            ),
          ),
          Expanded(
            child: WpTabs(
              tabs: [
                WpTab('Overview', (c) => _overview(c, s, imp)),
                WpTab('Charts', (c) => _chartsTab(c, s, imp)),
                // Splits and efforts on the same route need a distance (not a gym or a court).
                if (sportByKey(s.sport).showsDistance) ...[
                  WpTab('Splits', (c) => _splits(c, s, imp)),
                  WpTab('Compare', (c) => _compare(c, s, imp)),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Laps of a loop course (a track or circuit), shown only when the track clearly has them.
  Widget _lapsCard(BuildContext context, ActivitySummary s, bool imp) {
    final theme = Theme.of(context);
    final laps = s.laps;
    final best = laps
        .where((l) => l.complete)
        .fold<double?>(null, (m, l) => m == null || l.timeS < m ? l.timeS : m);
    TextStyle head() => theme.textTheme.labelMedium!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Laps found on this loop', style: theme.textTheme.titleMedium),
        const SizedBox(height: Sp.xs),
        Text(
          'Found automatically: the route returns to where it started. A lap is each time round.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: Sp.s),
        WpCard(
          padding: const EdgeInsets.symmetric(horizontal: Sp.l, vertical: Sp.s),
          child: Table(
            columnWidths: const {0: FixedColumnWidth(56)},
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            border: TableBorder(
              horizontalInside: BorderSide(color: theme.dividerColor),
            ),
            children: [
              TableRow(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: Sp.s),
                    child: Text('Lap', style: head()),
                  ),
                  Text('Time', style: head()),
                  Text('Pace /${distanceUnit(imp)}', style: head()),
                ],
              ),
              for (final l in laps)
                TableRow(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: Sp.m),
                      child: Text(
                        l.complete ? '${l.index}' : '${l.index} (part)',
                      ),
                    ),
                    Text(
                      clock(l.timeS),
                      style: TextStyle(
                        fontWeight: l.complete && l.timeS == best
                            ? FontWeight.w800
                            : null,
                      ),
                    ),
                    Text(
                      pace(
                        l.distanceM,
                        l.timeS,
                        imp,
                      ).replaceAll(RegExp(r' /.*'), ''),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }

  // ---- Overview ----

  Widget _overview(BuildContext context, ActivitySummary s, bool imp) {
    final theme = Theme.of(context);
    final c = context.wp;
    // Miles users see their best mile, not a kilometre.
    final splits = s.splitsFor(imp);
    final miles = imp && identical(splits, s.splitsMi);
    final fastest = fastestSplit(splits, unitM: miles ? 1609.344 : 1000);
    final fast = fastest == null
        ? null
        : splits.firstWhere((x) => x.index == fastest);
    // The same estimate as the live number, from the saved totals (calories.dart).
    final kcal = estimateCalories(
      sport: s.sport,
      distanceM: s.distanceM,
      climbM: s.elevationGainM,
      movingS: activeSeconds(s),
      avgHr: s.avgHr,
      body: widget.deps.settings.body,
      when: DateTime.fromMillisecondsSinceEpoch(s.startMs),
      variant: s.variant,
    );
    final kindLine = kcal == null
        ? null
        : kindCaloriesLine(sportByKey(s.sport), s.variant);
    final stats = <Widget>[
      // Climb only when something measured it: a GPS track, or a machine indoors (a stair
      // climber's own count, a treadmill's incline). Without either, "0 m" would be a guess.
      if (!s.manual && (s.track.length > 1 || s.elevationGainM > 0))
        _Tile(
          'Climb',
          elevation(s.elevationGainM, imp).split(' ').first,
          unit: imp ? 'ft' : 'm',
        ),
      // A pool swim: its lengths, the pool and the stroke, and pace per 100 (plan section 7).
      if (s.pool != null) ...[
        _Tile(
          'Pace',
          poolPace(
            s.distanceM,
            s.elapsedS,
            yards: s.pool!.inYards,
          ).split(' ').first,
          unit: s.pool!.inYards ? '/100 yd' : '/100 m',
        ),
        _Tile(
          'Lengths',
          '${s.pool!.laps}',
          unit: s.pool!.inYards
              ? '× ${(s.pool!.lengthM / 0.9144).round()} yd'
              : '× ${s.pool!.lengthM.toStringAsFixed(s.pool!.lengthM == s.pool!.lengthM.roundToDouble() ? 0 : 1)} m',
        ),
        if (strokeName(s.pool!.stroke).isNotEmpty)
          _Tile('Stroke', strokeName(s.pool!.stroke)),
      ],
      if (s.workout != null && s.setsDone > 0) ...[
        _Tile('Sets', '${s.setsDone}'),
        _Tile('Volume', weightNumber(s.volumeKg, imp), unit: weightUnit(imp)),
      ],
      if (s.avgHr != null)
        _Tile('Heart rate', '${s.avgHr!.round()}', unit: 'bpm'),
      if (!s.manual) _Tile('Elapsed', clock(s.elapsedS)),
      if (fast != null && s.usesPace)
        _Tile(
          miles ? 'Best mile' : 'Best km',
          pace(
            fast.distanceM,
            fast.timeS,
            miles,
          ).replaceAll(RegExp(r' /.*'), ''),
          unit: miles ? '/mi' : '/km',
        ),
      if (s.maxHr != null) _Tile('Max heart rate', '${s.maxHr}', unit: 'bpm'),
      if (kcal != null) _Tile('Calories', '${kcal.kcal.round()}', unit: 'kcal'),
      if (s.avgCadence != null)
        _Tile(
          'Cadence',
          '${cadenceShown(s.sport, s.avgCadence!).round()}',
          unit: cadenceUnit(s.sport),
        ),
      if (!s.manual && s.track.length > 1)
        _Tile(
          'Descent',
          elevation(s.elevationLossM, imp).split(' ').first,
          unit: imp ? 'ft' : 'm',
        ),
      if (s.avgPower != null)
        _Tile('Power', '${s.avgPower!.round()}', unit: 'W'),
      // How hard it felt, as you rated it (1 to 10).
      if (s.effort != null) _Tile('How hard', '${s.effort}', unit: 'of 10'),
      if (s.manual && s.distanceM > 0)
        _Tile(
          'Distance',
          distance(s.distanceM, imp).split(' ').first,
          unit: distanceUnit(imp),
        ),
    ];
    return ListView(
      key: const PageStorageKey('overview'),
      padding: const EdgeInsets.all(Sp.l),
      children: [
        if (stats.isNotEmpty)
          // Tonal tiles, two to a row: the label on top and the number large beneath it.
          Column(
            children: [
              for (var i = 0; i < stats.length; i += 2) ...[
                if (i > 0) const SizedBox(height: 6),
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: stats[i]),
                      const SizedBox(width: 6),
                      Expanded(
                        child: i + 1 < stats.length
                            ? stats[i + 1]
                            : const SizedBox(),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        if (kindLine != null) ...[
          const SizedBox(height: Sp.s),
          Text(kindLine, style: theme.textTheme.bodySmall),
        ],
        if (s.sport == 'vr' && s.avgHr != null) ...[
          const SizedBox(height: Sp.s),
          const VrHeartRateNote(),
        ],
        // Its own training load, in easy time (ADR 0022).
        ActivityLoadRow(deps: widget.deps, id: widget.id),
        if (s.workout != null)
          WorkoutSection(deps: widget.deps, workout: s.workout!, name: s.name),
        if (s.records.isNotEmpty) ...[
          const SizedBox(height: Sp.m),
          Container(
            padding: const EdgeInsets.fromLTRB(Sp.l, Sp.m, Sp.l, Sp.s),
            decoration: BoxDecoration(
              color: Color.alphaBlend(
                c.primary.withValues(alpha: 0.07),
                c.surface,
              ),
              borderRadius: BorderRadius.circular(Rad.card),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      WpIcons.filled(WpIcons.trophy),
                      size: 20,
                      color: c.primary,
                    ),
                    const SizedBox(width: Sp.s),
                    Text(
                      s.records.length == 1
                          ? '1 best effort'
                          : '${s.records.length} best efforts',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
                for (final r in s.records)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: Sp.s),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(r.label, style: theme.textTheme.bodyLarge),
                        Text(
                          clock(r.timeS),
                          style: theme.textTheme.bodyLarge?.copyWith(
                            fontWeight: FontWeight.w800,
                            fontFeatures: wpTabular,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
        SegmentsSection(deps: widget.deps, activityId: widget.id),
        if (s.notes.trim().isNotEmpty) ...[
          const SectionHeader('Notes'),
          Text(s.notes),
        ],
        const SizedBox(height: Sp.m),
        Text(
          s.source.isEmpty
              ? distanceSourceText(s.distanceSource)
              : 'From ${s.source}, as it was recorded there',
          style: theme.textTheme.bodySmall,
        ),
        if (s.joined.isNotEmpty)
          Text(
            // One workout, one entry: the copy is part of this one now (core same.rs).
            'Joined with its copy from ${s.joined.join(' and ')}, which added what this one lacked.',
            style: theme.textTheme.bodySmall,
          ),
        if (s.quality.isNotEmpty && !_warningsHidden) ...[
          const SizedBox(height: Sp.s),
          _WarningNote(
            lines: [
              for (final q in s.quality) 'Data warning: ${qualityText(q)}',
            ],
            onDismiss: _hideWarnings,
          ),
        ],
        if (s.track.length >= 2) ...[
          const SizedBox(height: Sp.m),
          _mapNote(context, s),
        ],
        const SizedBox(height: Sp.l),
        Text(
          'Exported files are not encrypted. Anyone you send them to can read them.',
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
  }

  /// What the map above is showing, in words.
  Widget _mapNote(BuildContext context, ActivitySummary s) {
    final style = Theme.of(context).textTheme.bodySmall;
    return ListenableBuilder(
      listenable: widget.deps.maps,
      builder: (context, _) {
        final regions = widget.deps.maps.regions;
        final region = regionFor(regions, s.track);
        if (region != null) {
          return Text(
            region.coversAll(s.track)
                ? 'Offline map: ${region.label}'
                : 'Offline map: ${region.label}. Part of this route is outside the map and is not drawn.',
            style: style,
          );
        }
        return Text(
          regions.isEmpty
              ? 'Route shape only. Add an offline map in the Maps tab to see it on a map.'
              : 'Route shape only. None of your offline maps covers this route (route area: ${_area(s.track)}).',
          style: style,
        );
      },
    );
  }

  // ---- Charts ----

  void _openChart(ActivitySummary s, ChartSeries series, bool imp) {
    final heart = widget.deps.heartZones.value;
    final zones = zoneTimes(s, heart);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChartAnalysisPage(
          summary: s,
          seriesKey: series.key,
          imperial: imp,
          heartZones: heart,
          zones: zones == null ? null : _ZonesCard(zones),
        ),
      ),
    );
  }

  Widget _chartsTab(BuildContext context, ActivitySummary s, bool imp) =>
      ValueListenableBuilder<HeartZones>(
        valueListenable: widget.deps.heartZones,
        builder: (context, heart, _) => _charts(context, s, imp, heart),
      );

  Widget _charts(
    BuildContext context,
    ActivitySummary s,
    bool imp,
    HeartZones heart,
  ) {
    final theme = Theme.of(context);
    if (s.manual || s.charts.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(Sp.l),
        children: [
          EmptyState(
            s.manual
                ? 'This activity was typed in by hand, so there is no recorded data to chart.'
                : 'Not enough data to chart.',
          ),
        ],
      );
    }
    final zones = zoneTimes(s, heart);
    return ListView(
      key: const PageStorageKey('charts'),
      padding: const EdgeInsets.all(Sp.l),
      children: [
        LinkedCharts(
          summary: s,
          cursor: _cursor,
          imperial: imp,
          heartZones: heart,
          onOpen: (series) => _openChart(s, series, imp),
        ),
        const SizedBox(height: Sp.m),
        Text(
          'Drag across a chart: the line follows on every chart and the map, and the reading shows on the one you touch. Tap a chart for its analysis.',
          style: theme.textTheme.bodySmall,
        ),
        if (zones != null) ...[
          const SectionHeader('Heart-rate zones'),
          _ZonesCard(zones),
          const SizedBox(height: Sp.s),
          Text(zoneNote(heart), style: theme.textTheme.bodySmall),
        ],
      ],
    );
  }

  // ---- Splits ----

  Widget _splits(BuildContext context, ActivitySummary s, bool imp) {
    final theme = Theme.of(context);
    if (s.splitsKm.isEmpty && s.laps.isNotEmpty) {
      return ListView(
        key: const PageStorageKey('splits'),
        padding: const EdgeInsets.all(Sp.l),
        children: [_lapsCard(context, s, imp)],
      );
    }
    final splits = s.splitsFor(imp);
    final miles = imp && identical(splits, s.splitsMi);
    final unit = miles ? 'mi' : 'km';
    if (splits.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(Sp.l),
        children: [
          EmptyState(
            s.manual
                ? 'A hand-entered activity has no splits.'
                : 'Splits appear once an activity covers at least one ${miles || imp ? 'mile' : 'kilometre'}.',
          ),
        ],
      );
    }
    final fastest = fastestSplit(splits, unitM: miles ? 1609.344 : 1000);
    TextStyle head() => theme.textTheme.labelMedium!;
    return ListView(
      key: const PageStorageKey('splits'),
      padding: const EdgeInsets.all(Sp.l),
      children: [
        if (s.laps.isNotEmpty) ...[
          _lapsCard(context, s, imp),
          SectionHeader(miles ? 'Every mile' : 'Every kilometre'),
        ],
        WpCard(
          padding: const EdgeInsets.symmetric(horizontal: Sp.l, vertical: Sp.s),
          child: Table(
            columnWidths: const {
              0: FixedColumnWidth(48),
              3: FixedColumnWidth(84),
            },
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            border: TableBorder(
              horizontalInside: BorderSide(color: theme.dividerColor),
            ),
            children: [
              TableRow(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: Sp.s),
                    child: Text(unit, style: head()),
                  ),
                  Text('Time', style: head()),
                  Text('Pace /$unit', style: head()),
                  const SizedBox.shrink(),
                ],
              ),
              for (final sp in splits)
                TableRow(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: Sp.m),
                      child: Text('${sp.index}'),
                    ),
                    Text(
                      clock(sp.timeS),
                      style: TextStyle(
                        fontWeight: sp.index == fastest
                            ? FontWeight.w800
                            : null,
                      ),
                    ),
                    Text(
                      pace(
                        sp.distanceM,
                        sp.timeS,
                        miles,
                      ).replaceAll(' /$unit', ''),
                      style: TextStyle(
                        fontWeight: sp.index == fastest
                            ? FontWeight.w800
                            : null,
                      ),
                    ),
                    sp.index == fastest
                        ? const Align(
                            alignment: Alignment.centerRight,
                            child: Pill('Fastest', tone: PillTone.positive),
                          )
                        : const SizedBox.shrink(),
                  ],
                ),
            ],
          ),
        ),
        const SizedBox(height: Sp.s),
        Text(
          'Splits are per kilometre. The last split may be shorter than a kilometre.',
          style: theme.textTheme.bodySmall,
        ),
      ],
    );
  }

  // ---- Compare ----

  Widget _compare(BuildContext context, ActivitySummary s, bool imp) {
    _all ??= widget.deps.backend.list();
    return FutureBuilder<List<LogItem>>(
      future: _all,
      builder: (context, snap) {
        final theme = Theme.of(context);
        if (snap.connectionState != ConnectionState.done) {
          return const Center(child: WpLoading());
        }
        if (snap.hasError) {
          return ListView(
            padding: const EdgeInsets.all(Sp.l),
            children: [
              NoticeBanner(
                'Could not load your other activities: ${snap.error}',
                tone: PillTone.danger,
                icon: WpIcons.error,
              ),
            ],
          );
        }
        final same = sameRoute(widget.id, s, snap.data!);
        if (same.isEmpty) {
          return ListView(
            padding: const EdgeInsets.all(Sp.l),
            children: [
              EmptyState(
                s.manual || s.track.length < 2
                    ? 'Only recorded GPS activities can be compared.'
                    : 'No other ${sportLabelForKey(s.sport).toLowerCase()} on this route yet. Efforts that start and end within 150 m of this one and are about the same length show up here.',
              ),
            ],
          );
        }
        return ListView(
          key: const PageStorageKey('compare'),
          padding: const EdgeInsets.all(Sp.l),
          children: [
            Text(
              '${same.length} other ${same.length == 1 ? 'effort' : 'efforts'} on this route',
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: Sp.s),
            for (final it in same)
              Padding(
                padding: const EdgeInsets.only(bottom: Sp.s),
                child: WpCard(
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => DetailPage(deps: widget.deps, id: it.id),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              it.summary.name,
                              style: theme.textTheme.titleSmall,
                            ),
                            Text(
                              dateTime(it.summary.startMs),
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            clock(it.summary.movingS),
                            style: theme.textTheme.titleMedium,
                          ),
                          Text(
                            _delta(s.movingS, it.summary.movingS),
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: Sp.s),
            Text(
              'Times are moving time. The difference is compared with the activity you opened.',
              style: theme.textTheme.bodySmall,
            ),
          ],
        );
      },
    );
  }
}

/// "1:05 faster than this", from the other activity's point of view. Under a minute it says seconds.
String _delta(double mine, double other) {
  final d = (mine - other).round();
  if (d == 0) return 'Same time';
  // 2 s, 1:15, 1:02:03: no leading zero on the first unit, so it reads as a duration.
  String span(int s) {
    if (s < 60) return '$s s';
    final h = s ~/ 3600, m = (s ~/ 60) % 60;
    return h > 0 ? '$h:${two(m)}:${two(s % 60)}' : '$m:${two(s % 60)}';
  }

  return d > 0 ? '${span(d)} faster than this' : '${span(-d)} slower than this';
}

/// How the zones were placed, in a sentence under the card.
String zoneNote(HeartZones z) {
  final max = switch (z.source) {
    MaxHrSource.yours => 'your maximum of ${z.maxHr} bpm',
    MaxHrSource.recorded =>
      'the highest you recorded this year, ${z.maxHr} bpm',
    MaxHrSource.age => 'a maximum of ${z.maxHr} bpm estimated from your age',
    MaxHrSource.standard => 'a standard maximum of ${z.maxHr} bpm',
  };
  final rest = z.usesReserve ? ' and your resting ${z.restingHr} bpm' : '';
  return z.source == MaxHrSource.yours && z.usesReserve
      ? 'Zones from $max$rest.'
      : 'Zones from $max$rest. Set yours in Settings, Your body, for zones that fit you.';
}

class _ZonesCard extends StatelessWidget {
  const _ZonesCard(this.times);
  final ZoneTimes times;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final z = times.zones;
    final counted = times.seconds[1] + times.seconds[2] + times.seconds[3];
    const names = ['Light', 'Easy', 'Moderate', 'Hard'];
    String range(int i) => switch (i) {
      1 => '${z.easyFrom}\u2013${z.moderateFrom - 1}',
      2 => '${z.moderateFrom}\u2013${z.hardFrom - 1}',
      _ => '${z.hardFrom}+',
    };
    return WpCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 1; i <= 3; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Semantics(
                label:
                    '${names[i]}, ${range(i)} beats per minute, ${clock(times.seconds[i])}',
                excludeSemantics: true,
                child: Row(
                  children: [
                    SizedBox(
                      width: 76,
                      child: Text(names[i], style: t.textTheme.labelMedium),
                    ),
                    Expanded(
                      child: Stack(
                        children: [
                          Container(
                            height: 18,
                            decoration: BoxDecoration(
                              color: c.surfaceAlt,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                          FractionallySizedBox(
                            widthFactor: counted <= 0
                                ? 0
                                : (times.seconds[i] / counted).clamp(0.0, 1.0),
                            child: Container(
                              height: 18,
                              decoration: BoxDecoration(
                                color: zoneColor(context, i),
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: Sp.s),
                    SizedBox(
                      width: 116,
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: clock(times.seconds[i]),
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: c.ink,
                              ),
                            ),
                            TextSpan(text: '  ${range(i)}'),
                          ],
                        ),
                        textAlign: TextAlign.right,
                        style: t.textTheme.bodySmall?.copyWith(
                          fontFeatures: tabularFigures,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (times.seconds[0] >= 60)
            Padding(
              padding: const EdgeInsets.only(top: Sp.xs),
              child: Text(
                'Light, under ${z.easyFrom} bpm: ${clock(times.seconds[0])}, not counted',
                style: t.textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }
}

class _DetailSkeleton extends StatelessWidget {
  const _DetailSkeleton();

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    Widget bar(double w, double h) => Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(Rad.mark),
      ),
    );
    return Padding(
      padding: const EdgeInsets.all(Sp.l),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          bar(220, 24),
          const SizedBox(height: Sp.s),
          bar(140, 14),
          const SizedBox(height: Sp.l),
          bar(double.infinity, 96),
          const SizedBox(height: Sp.l),
          bar(double.infinity, 200),
        ],
      ),
    );
  }
}

/// Plain-words bounding box of a route, for explaining why no installed map covers it.
String _area(List<(double, double)> track) {
  if (track.isEmpty) return 'unknown';
  var la0 = track.first.$1, la1 = la0, lo0 = track.first.$2, lo1 = lo0;
  for (final (la, lo) in track) {
    if (la < la0) la0 = la;
    if (la > la1) la1 = la;
    if (lo < lo0) lo0 = lo;
    if (lo > lo1) lo1 = lo;
  }
  String f(double v) => v.toStringAsFixed(3);
  return 'latitude ${f(la0)} to ${f(la1)}, longitude ${f(lo0)} to ${f(lo1)}';
}

/// A data warning as a small note, with a close button; dismissed, it stays away for that
/// activity.
class _WarningNote extends StatelessWidget {
  const _WarningNote({required this.lines, required this.onDismiss});
  final List<String> lines;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Container(
      padding: const EdgeInsets.fromLTRB(Sp.m, Sp.s, Sp.xs, Sp.s),
      decoration: BoxDecoration(
        color: Color.alphaBlend(c.warning.withValues(alpha: 0.1), c.surface),
        borderRadius: BorderRadius.circular(Rad.inner),
        border: Border.all(color: c.warning.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(WpIcons.warning, size: 16, color: c.warning),
          ),
          const SizedBox(width: Sp.s),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final l in lines)
                  Text(l, style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
          WpIconButton(
            tooltip: 'Dismiss',
            icon: Icon(WpIcons.close, size: 16, color: c.inkMuted),
            onPressed: onDismiss,
          ),
        ],
      ),
    );
  }
}

/// A small rounded button beside the audience chip on the activity page.
class _SmallChip extends StatelessWidget {
  const _SmallChip({
    required this.icon,
    required this.label,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: WpPress(
        onTap: () {
          WpHaptics.play(WpHaptic.tap);
          onTap();
        },
        child: Container(
          // 48: Android's touch target (accessibility proposal 1).
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: Sp.m),
          decoration: c.card(radius: 99),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: c.ink),
              const SizedBox(width: 6),
              Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
            ],
          ),
        ),
      ),
    );
  }
}

/// One number in a tonal tile: its name on top, the value large under it.
class _Tile extends StatelessWidget {
  const _Tile(this.label, this.value, {this.unit});
  final String label;
  final String value;
  final String? unit;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Semantics(
      label: '$label $value ${unit ?? ''}',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 14),
        decoration: c.card(radius: Rad.tile),
        child: WpStat(label, value, unit: unit, size: WpStatSize.large),
      ),
    );
  }
}

/// The bar at the foot of a shared activity: cheers, comments and Share, in a rounded tonal pill.
class _ActionBar extends StatelessWidget {
  const _ActionBar({
    required this.deps,
    required this.post,
    required this.onChanged,
    required this.onComments,
    required this.onShare,
  });
  final AppDeps deps;
  final FeedPost post;
  final ValueChanged<FeedPost> onChanged;
  final VoidCallback onComments;
  final VoidCallback onShare;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final bottom = MediaQuery.paddingOf(context).bottom;
    Widget tap(String label, IconData icon, String text, VoidCallback onTap) =>
        Semantics(
          button: true,
          label: label,
          excludeSemantics: true,
          onTap: onTap,
          child: WpPress(
            scale: 0.92,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 52, minWidth: 52),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 28, color: c.ink),
                  if (text.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Text(
                      text,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
    return Padding(
      padding: EdgeInsets.fromLTRB(12, 6, 12, 10 + bottom),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 4),
        decoration: BoxDecoration(
          color: c.surfaceAlt,
          borderRadius: BorderRadius.circular(Rad.pill),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            CheerButton(
              cheered: post.cheered,
              count: post.cheers,
              onChanged: (on) async =>
                  onChanged(await deps.social.cheer(post, on)),
              onCount: () => showCheersSheet(context, deps, post),
            ),
            tap(
              '${post.comments} ${post.comments == 1 ? 'comment' : 'comments'}. Open',
              WpIcons.comment,
              post.comments > 0 ? '${post.comments}' : '',
              onComments,
            ),
            tap('Share', WpIcons.share, 'Share', onShare),
          ],
        ),
      ),
    );
  }
}
