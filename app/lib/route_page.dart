import 'social_service.dart';
import 'design/components.dart';
import 'diagnostics.dart';
import 'public_routes.dart';

import 'package:material_ui/material_ui.dart';

import 'design/wp_layout.dart';
import 'theme.dart';

import 'design/wp_controls.dart';
import 'design/wp_overlays.dart';

import 'adaptive.dart';
import 'backend.dart';
import 'share_actions.dart';
import 'charts.dart';
import 'deps.dart';
import 'segment_screens.dart';
import 'format.dart';
import 'map_regions.dart';
import 'models.dart';
import 'route_filters.dart';
import 'route_widgets.dart';
import 'track_map.dart';
import 'design/wp_icons.dart';
import 'design/wp_loading.dart';

/// Full details of one route: map, numbers, how the estimates are made, share and delete.
class RoutePage extends StatefulWidget {
  const RoutePage({super.key, required this.deps, required this.id});
  final AppDeps deps;
  final String id;

  @override
  State<RoutePage> createState() => _RoutePageState();
}

class _RoutePageState extends State<RoutePage> {
  late final Future<RouteDetail> _future = widget.deps.backend.route(widget.id);
  final _cursor = ChartCursor();

  /// The id this route has on the server while it is shared with everyone, kept on this phone.
  String? _publicId;

  /// Why the route cannot be shared, in plain words, until something changes.
  String? _shareProblem;
  bool _sharing = false;

  String get _prefKey => 'pubroute.${widget.id}';

  @override
  void initState() {
    super.initState();
    _loadShared();
  }

  Future<void> _loadShared() async {
    try {
      final prefs = await widget.deps.backend.prefsGet();
      final id = prefs[_prefKey];
      if (mounted && id != null && id.isNotEmpty) {
        setState(() => _publicId = id);
      }
    } on BackendError catch (e) {
      AppLog.add('shared route', e);
    }
  }

  /// Shares the route with everyone signed in, after saying exactly what that means.
  Future<void> _publish(RouteDetail d) async {
    final deps = widget.deps;
    // Nothing leaves the phone before your places are known and up to date (fail closed).
    final circles = await deps.privacy.circlesToShare(
      widget.id,
      d.points,
      use: 'public',
      minM: publicEndsM,
    );
    if (circles == null) {
      if (mounted) {
        setState(
          () => _shareProblem = deps.privacy.sharePaused('nothing was shared'),
        );
      }
      return;
    }
    if (!mounted) return;
    final trim = trimForPublic(d.points, circles: circles);
    if (!trim.ok) {
      setState(() => _shareProblem = trim.problem);
      return;
    }
    final me = deps.account.session?.username ?? 'you';
    final ok = await showWpConfirm(
      context,
      title: 'Share with everyone?',
      message:
          'The route "${d.summary.name}" and your username, $me, will be visible to everyone signed in to Waypoint, and anyone can save it or follow it. '
          'Your privacy zones and the first and last ${publicEndsM.round()} metres are left out.${trim.leftOut ? ' Part of this route passes through a privacy zone, so only the longest stretch outside it is shared.' : ''} '
          'Someone who knows where you run might still recognise it. You can stop sharing at any time.',
      cancel: 'Not now',
      confirm: 'Share',
    );
    if (ok != true) return;
    setState(() {
      _sharing = true;
      _shareProblem = null;
    });
    final id = newItemId();
    try {
      await deps.clubs.publishRoute(
        id,
        d.summary.name,
        d.summary.sport,
        trim.points,
      );
      await deps.backend.prefsSet(_prefKey, id);
      if (mounted) setState(() => _publicId = id);
      _snack('Shared with everyone.');
    } on SocialException catch (e) {
      if (mounted) setState(() => _shareProblem = e.message);
    } on BackendError catch (e) {
      if (mounted) setState(() => _shareProblem = e.message);
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  Future<void> _stopSharing() async {
    final id = _publicId;
    if (id == null) return;
    setState(() {
      _sharing = true;
      _shareProblem = null;
    });
    try {
      await widget.deps.clubs.withdrawRoute(id);
      await widget.deps.backend.prefsSet(_prefKey, '');
      if (mounted) setState(() => _publicId = null);
      _snack('No longer shared.');
    } on SocialException catch (e) {
      if (mounted) setState(() => _shareProblem = e.message);
    } on BackendError catch (e) {
      if (mounted) setState(() => _shareProblem = e.message);
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  @override
  void dispose() {
    _cursor.dispose();
    super.dispose();
  }

  void _snack(String m) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<void> _share() async {
    try {
      await showShareRouteFile(context, widget.deps.backend, widget.id);
    } on BackendError catch (e) {
      _snack(e.message);
    }
  }

  Future<void> _delete() async {
    final ok = await showWpConfirm(
      context,
      title: 'Delete this route?',
      message:
          'It is removed from this phone. Your activities are not affected.',
      cancel: 'Keep',
      confirm: 'Delete',
      destructive: true,
    );
    if (ok != true) return;
    try {
      await widget.deps.backend.deleteRoute(widget.id);
      widget.deps.routesRevision.value++;
      if (mounted) Navigator.of(context).pop();
    } on BackendError catch (e) {
      _snack(e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return WpPage(
      title: 'Route',
      maxWidth: double.infinity,
      body: ContentColumn(
        maxWidth: 840,
        child: FutureBuilder<RouteDetail>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Center(child: WpLoading());
            }
            if (snap.hasError) {
              return Padding(
                padding: const EdgeInsets.all(16),
                child: Text('Could not open this route: ${snap.error}'),
              );
            }
            return ListenableBuilder(
              listenable: Listenable.merge([
                widget.deps.settings,
                widget.deps.maps,
              ]),
              builder: (context, _) =>
                  _content(context, snap.data!, widget.deps.settings.imperial),
            );
          },
        ),
      ),
    );
  }

  Widget _content(BuildContext context, RouteDetail d, bool imp) {
    final t = Theme.of(context);
    final r = d.summary;
    final region = regionFor(widget.deps.maps.regions, d.points);

    Widget stat(String label, String value) => SizedBox(
      width: 150,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: t.textTheme.labelMedium),
          Text(
            value,
            style: t.textTheme.headlineSmall?.copyWith(
              fontFeatures: tabularFigures,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(r.name, style: t.textTheme.titleLarge),
        Text(
          '${sportLabelForKey(r.sport)}  |  ${routeSourceText(r.source)}',
          style: t.textTheme.bodyMedium,
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            DifficultyBadge(r.difficulty),
            const SizedBox(width: 8),
            Text('estimate', style: t.textTheme.bodySmall),
          ],
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 24,
          runSpacing: 16,
          children: [
            stat('Distance', distance(r.distanceM, imp)),
            stat(
              'Elevation gain',
              r.ascentM == null ? 'Unknown' : elevation(r.ascentM!, imp),
            ),
            stat('Estimated time', estimateText(r.estTimeS)),
          ],
        ),
        const SizedBox(height: 16),
        if (region != null)
          OfflineMap(
            region: region,
            track: d.points,
            cursor: _cursor,
            height: 320,
          )
        else
          Container(
            height: 240,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              border: Border.all(color: t.dividerColor),
              borderRadius: BorderRadius.circular(Rad.card),
            ),
            child: RouteThumb(shape: r.shape, size: 220),
          ),
        const SizedBox(height: 4),
        Text(
          region != null ? 'Offline map: ${region.label}' : 'Route shape only. Add an offline map that covers this area to see it on a map.',
          style: t.textTheme.bodySmall,
        ),
        if (r.ascentM == null) ...[
          const SizedBox(height: 12),
          Text(
            'This route has no elevation data, so the climb is unknown and the difficulty only uses distance. '
            'Elevation for drawn routes arrives with the elevation data pipeline.',
            style: t.textTheme.bodySmall,
          ),
        ],
        const SizedBox(height: 16),
        Text(
          'How difficulty and time are estimated',
          style: t.textTheme.titleSmall,
        ),
        const SizedBox(height: 4),
        const Text(
          'Effort is the distance plus the climb, counting every 100 m of climb as 1 km on foot (cycling distance counts about a third as much). '
          'Under 5 is easy, under 12 is moderate, above that is hard. Time uses a typical pace for the sport plus a climbing allowance. '
          'These are rough guides, not predictions for you.',
        ),
        const SizedBox(height: 24),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            WpButton.secondaryIcon(
              onPressed: _share,
              icon: const Icon(WpIcons.share),
              label: const Text('Share GPX file'),
            ),
            if (widget.deps.clubs.available)
              WpButton.secondaryIcon(
                onPressed: () => makeSegment(
                  context,
                  widget.deps,
                  suggested: r.name,
                  sport: r.sport,
                  points: d.points,
                ),
                icon: const Icon(WpIcons.medal),
                label: const Text('Make a segment'),
              ),
            if (widget.deps.clubs.available)
              WpButton.secondaryIcon(
                onPressed: _sharing
                    ? null
                    : (_publicId == null ? () => _publish(d) : _stopSharing),
                icon: Icon(_publicId == null ? WpIcons.public : WpIcons.close),
                label: Text(
                  _publicId == null ? 'Share with everyone' : 'Stop sharing',
                ),
              ),
            WpButton.secondaryIcon(
              onPressed: _delete,
              icon: const Icon(WpIcons.delete),
              label: const Text('Delete route'),
            ),
          ],
        ),
        if (_publicId != null) ...[
          const SizedBox(height: 8),
          Text(
            'Shared with everyone, with your username. Your privacy zones and the ends are left out.',
            style: t.textTheme.bodySmall,
          ),
        ],
        if (_shareProblem != null) ...[
          const SizedBox(height: 8),
          NoticeBanner(_shareProblem!, icon: WpIcons.warning),
        ],
        const SizedBox(height: 8),
        Text(
          'Exported files are not encrypted. Anyone you send them to can read them.',
          style: t.textTheme.bodySmall,
        ),
      ],
    );
  }
}
