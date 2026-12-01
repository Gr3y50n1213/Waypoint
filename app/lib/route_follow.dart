import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'deps.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'design/wp_press.dart';
import 'design/wp_shapes.dart';
import 'diagnostics.dart';
import 'backend.dart';
import 'models.dart';
import 'route_widgets.dart';
import 'theme.dart';

/// A saved route chosen to follow while recording: the route and its full path.
class FollowedRoute {
  const FollowedRoute(this.id, this.name, this.points);
  final String id;
  final String name;
  final List<(double, double)> points;
}

/// Metres from ([lat], [lon]) to the nearest point on the path [pts] (null for a path with
/// fewer than two points). Flat-earth maths around the point, good to well under a metre over
/// the few hundred metres that matter here.
double? distanceToRoute(List<(double, double)> pts, double lat, double lon) {
  if (pts.length < 2) return null;
  const mPerDegLat = 111195.0;
  final mPerDegLon = mPerDegLat * math.cos(lat * math.pi / 180);
  double? best;
  for (var i = 1; i < pts.length; i++) {
    final ax = (pts[i - 1].$2 - lon) * mPerDegLon;
    final ay = (pts[i - 1].$1 - lat) * mPerDegLat;
    final bx = (pts[i].$2 - lon) * mPerDegLon;
    final by = (pts[i].$1 - lat) * mPerDegLat;
    final dx = bx - ax, dy = by - ay;
    final len2 = dx * dx + dy * dy;
    // Where along the segment the point projects (0 to 1), then the distance to that spot.
    final t = len2 == 0 ? 0.0 : ((-ax * dx - ay * dy) / len2).clamp(0.0, 1.0);
    final px = ax + t * dx, py = ay + t * dy;
    final d = math.sqrt(px * px + py * py);
    if (best == null || d < best) best = d;
  }
  return best;
}

/// How close counts as being on the route (GPS is only good to a few metres).
const onRouteWithinM = 30.0;

/// Farther than this counts as off the route; back within [onRouteWithinM] counts as on it
/// again. The gap keeps a GPS wobble near the edge from saying "off" and "back" over and over.
const offRouteBeyondM = 50.0;

/// Metres left along [pts] from the point on it nearest ([lat], [lon]) to its end (null for a
/// path with fewer than two points).
double? routeLeftM(List<(double, double)> pts, double lat, double lon) {
  if (pts.length < 2) return null;
  const mPerDegLat = 111195.0;
  final mPerDegLon = mPerDegLat * math.cos(lat * math.pi / 180);
  double seg(int i) {
    final dx = (pts[i].$2 - pts[i - 1].$2) * mPerDegLon;
    final dy = (pts[i].$1 - pts[i - 1].$1) * mPerDegLat;
    return math.sqrt(dx * dx + dy * dy);
  }

  var best = double.infinity;
  var bestI = 1;
  var bestT = 0.0;
  for (var i = 1; i < pts.length; i++) {
    final ax = (pts[i - 1].$2 - lon) * mPerDegLon;
    final ay = (pts[i - 1].$1 - lat) * mPerDegLat;
    final bx = (pts[i].$2 - lon) * mPerDegLon;
    final by = (pts[i].$1 - lat) * mPerDegLat;
    final dx = bx - ax, dy = by - ay;
    final len2 = dx * dx + dy * dy;
    final t = len2 == 0 ? 0.0 : ((-ax * dx - ay * dy) / len2).clamp(0.0, 1.0);
    final px = ax + t * dx, py = ay + t * dy;
    final d = px * px + py * py;
    if (d < best) {
      best = d;
      bestI = i;
      bestT = t;
    }
  }
  var left = seg(bestI) * (1 - bestT);
  for (var i = bestI + 1; i < pts.length; i++) {
    left += seg(i);
  }
  return left;
}

/// What the live map chip says while following a route, and whether you are on it.
({String text, bool ok}) routeChipText(
  String name,
  double? offM,
  bool imperial,
) {
  if (offM == null) return (text: 'Route: $name', ok: true);
  if (offM <= onRouteWithinM) return (text: 'On route: $name', ok: true);
  final far = imperial ? '${(offM * 3.28084).round()} ft' : '${offM.round()} m';
  return (text: 'Off route: $far', ok: false);
}

/// Loads the full path of a saved route to follow it.
Future<FollowedRoute?> loadFollowedRoute(Backend b, RouteItem item) async {
  try {
    final d = await b.route(item.id);
    return FollowedRoute(item.id, item.summary.name, d.points);
  } on BackendError catch (e) {
    AppLog.add('route to follow', e);
    return null;
  }
}

/// The routes for [sport] (a sport index), or all of them with no sport, newest first.
List<RouteItem> routesForSport(List<RouteItem> all, String sportKey) => [
  for (final r in all)
    if (r.summary.sport == sportKey) r,
]..sort((a, b) => b.summary.createdMs.compareTo(a.summary.createdMs));

/// Choose a saved route to follow, or Free recording to follow none.
Future<void> showRoutePicker(BuildContext context, AppDeps deps, int sport) =>
    showWpSheet<void>(
      context,
      tall: true,
      builder: (c) => _RoutePicker(deps: deps, sport: sport),
    );

class _RoutePicker extends StatefulWidget {
  const _RoutePicker({required this.deps, required this.sport});
  final AppDeps deps;
  final int sport;

  @override
  State<_RoutePicker> createState() => _RoutePickerState();
}

class _RoutePickerState extends State<_RoutePicker> {
  List<RouteItem>? _routes;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final all = await widget.deps.backend.routes();
      if (mounted) {
        setState(() => _routes = routesForSport(all, sportKeys[widget.sport]));
      }
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _pick(RouteItem item) async {
    setState(() => _busy = true);
    final f = await loadFollowedRoute(widget.deps.backend, item);
    if (!mounted) return;
    if (f == null) {
      setState(() {
        _busy = false;
        _error = 'Could not open that route.';
      });
      return;
    }
    widget.deps.followRoute.value = f;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final k = context.wp;
    final imp = widget.deps.settings.imperial;
    final routes = _routes;
    final current = widget.deps.followRoute.value;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: Sp.xs),
              child: Semantics(
                header: true,
                child: Text(
                  'Route to follow',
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
                'Your saved ${sportLabels[widget.sport].toLowerCase()} routes. The map shows the route and tells you if you wander off it.',
                style: TextStyle(fontSize: 16, color: k.inkMuted),
              ),
            ),
            if (_error != null) ...[
              NoticeBanner(_error!, icon: WpIcons.error, tone: PillTone.danger),
              const SizedBox(height: Sp.s),
            ],
            WpGroup([
              WpGroupRow(
                'Free recording',
                subtitle: 'No route; record wherever you go',
                icon: WpIcons.activities,
                trailing: current == null
                    ? Icon(WpIcons.check, color: k.ink)
                    : null,
                onTap: () {
                  widget.deps.followRoute.value = null;
                  Navigator.of(context).pop();
                },
              ),
              if (routes != null)
                for (final r in routes)
                  WpGroupRow(
                    r.summary.name,
                    subtitle: routeStatsLine(r.summary, imp),
                    leading: SizedBox(
                      width: 44,
                      height: 44,
                      child: RouteThumb(shape: r.summary.shape, size: 44),
                    ),
                    trailing: current?.id == r.id
                        ? Icon(WpIcons.check, color: k.ink)
                        : null,
                    onTap: _busy ? null : () => _pick(r),
                  ),
            ]),
            if (routes == null && _error == null)
              const Padding(
                padding: EdgeInsets.all(Sp.l),
                child: Center(child: WpSpinner(size: 28)),
              ),
            if (routes != null && routes.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: Sp.m, left: Sp.xs),
                child: Text(
                  'No saved ${sportLabels[widget.sport].toLowerCase()} routes yet. Open an activity in the Log and choose Save as route, or import a file in the Maps tab.',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// The card on the ready screen: Free recording, or the route you picked.
class RouteToFollowCard extends StatelessWidget {
  const RouteToFollowCard({super.key, required this.deps, required this.sport});
  final AppDeps deps;
  final int sport;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return ValueListenableBuilder<FollowedRoute?>(
      valueListenable: deps.followRoute,
      builder: (context, route, _) => Semantics(
        button: true,
        label: route == null
            ? 'Free recording. Choose a route to follow'
            : 'Following ${route.name}. Change route',
        excludeSemantics: true,
        onTap: () => showRoutePicker(context, deps, sport),
        child: WpPress(
          scale: 0.985,
          onTap: () => showRoutePicker(context, deps, sport),
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
            decoration: c.card(),
            child: Row(
              children: [
                WpIconTile(
                  icon: WpIcons.route,
                  size: 52,
                  radius: 18,
                  iconSize: 26,
                ),
                const SizedBox(width: Sp.m),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        route?.name ?? 'Free recording',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w800,
                          color: c.ink,
                        ),
                      ),
                      Text(
                        route == null
                            ? 'Choose a route to follow'
                            : 'Following this route',
                        style: TextStyle(fontSize: 15, color: c.inkMuted),
                      ),
                    ],
                  ),
                ),
                Icon(WpIcons.forward, color: c.inkMuted),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
