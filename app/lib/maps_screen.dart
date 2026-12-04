import 'social_service.dart';
import 'segment_screens.dart';
import 'route_follow.dart';
import 'public_routes.dart';
import 'maps_modes.dart';

import 'dart:async';

import 'package:flutter/services.dart' show SystemUiOverlayStyle;

import 'package:material_ui/material_ui.dart';

import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';

import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import 'adaptive.dart';
import 'diagnostics.dart';
import 'backend.dart';
import 'charts.dart' show tabularFigures;
import 'deps.dart';
import 'format.dart';
import 'map_regions.dart';
import 'name_dialog.dart';
import 'models.dart';
import 'route_draft.dart';
import 'route_filters.dart';
import 'route_page.dart';
import 'route_widgets.dart';
import 'theme.dart';
import 'track_map.dart';
import 'world_tiles.dart';
import 'design/wp_icons.dart';
import 'design/wp_press.dart';
import 'design/wp_snap_sheet.dart';
import 'safety_sheets.dart';

// The sport key picks the icon (the gear set, or figures when chosen in Appearance).
const _sports = <(int, String, String)>[
  (0, 'Run', 'run'),
  (1, 'Ride', 'ride'),
  (2, 'Walk', 'walk'),
  (3, 'Hike', 'hike'),
];

/// The Maps tab. The map fills the screen; a sport picker, search and filter chips float over
/// it; routes are listed in a bottom sheet (a side panel on tablets). See docs/design/lessons.md.
class MapsScreen extends StatefulWidget {
  const MapsScreen({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<MapsScreen> createState() => MapsScreenState();
}

class MapsScreenState extends State<MapsScreen>
    with SingleTickerProviderStateMixin {
  final _controller = MapController();

  /// The route list sheet on a phone: small, medium (where it opens) and big.
  late final WpSnapSheetController _sheetCtl = WpSnapSheetController(
    vsync: this,
    initialIndex: 1,
  );
  final _draft = RouteDraft();
  final _search = TextEditingController();

  List<RouteItem> _routes = const [];
  bool _routesLoaded = false;
  int _sport = 0;
  LengthBand _length = LengthBand.any;
  ClimbBand _climb = ClimbBand.any;
  Difficulty? _difficulty;
  Area? _areaFilter;
  LatLngBounds? _view;
  bool _moved = false;
  bool _showRoutesOnMap = true;
  String? _selectedId;
  String? _regionPath;
  bool _drawing = false;

  /// Drawing follows real paths between taps (BRouter on the phone), unless turned off.
  bool _followPaths = true;
  bool _routing = false;
  String? _routingNote;

  /// Taps made while the way to an earlier tap is still being found: added in order after it,
  /// so quick taps never make a zig-zag.
  final _waiting = <(double, double)>[];

  /// A tap while drawing: along paths from the last tap when that is on and the data is here,
  /// otherwise a straight line, saying why.
  Future<void> _drawTap(double lat, double lon) async {
    if (_routing) {
      setState(() => _waiting.add((lat, lon)));
      return;
    }
    await _addTap(lat, lon);
    while (_waiting.isNotEmpty && mounted && _drawing) {
      final next = _waiting.removeAt(0);
      await _addTap(next.$1, next.$2);
    }
  }

  Future<void> _addTap(double lat, double lon) async {
    final last = _draft.taps.isEmpty ? null : _draft.taps.last;
    final sport = _sport <= 3 ? _sport : 0;
    if (!_followPaths || last == null) {
      _draft.add(lat, lon);
      return;
    }
    setState(() {
      _routing = true;
      _routingNote = null;
    });
    try {
      final way = await _d.backend.routeOnPaths([last, (lat, lon)], sport);
      _draft.addRouted(lat, lon, way.points, heights: way.elevations);
    } on RoutingDataMissing catch (e) {
      _draft.add(lat, lon);
      _routingNote = e.message;
    } on BackendError catch (e) {
      _draft.add(lat, lon);
      _routingNote = '${e.message} A straight line was used.';
    } finally {
      if (mounted) setState(() => _routing = false);
    }
  }

  (double, double)? _me;
  bool _busy = false;

  // ---- Explore and Segments (ADR 0008): only with an account ----
  MapMode _mode = MapMode.routes;
  ExploreOrder _order = ExploreOrder.closest;

  /// The middle of the area last searched, for ordering by closeness.
  (double, double)? _searchedMiddle;
  List<PublicRouteListing>? _explore;
  List<Segment>? _segments;
  String? _modeError;
  bool _modeLoading = false;
  String? _loadingPublicId;
  PublicRoute? _publicChosen;
  String? _segmentChosen;

  AppDeps get _d => widget.deps;

  // ---- your own activities and the heatmap, drawn from this phone's log only ----
  bool _showMine = false;
  bool _showHeat = false;
  List<(String, List<(double, double)>)>? _myTracks;

  /// Each activity's track thinned to at most this many points: enough to see the way you went,
  /// few enough that hundreds of activities draw smoothly.
  static const _layerPoints = 120;

  Future<void> _loadLayerPrefs() async {
    try {
      final p = await _d.backend.prefsGet();
      if (!mounted) return;
      setState(() {
        _showMine = p['maps.mine'] == '1';
        _showHeat = p['maps.heat'] == '1';
      });
      if (_showMine || _showHeat) await _loadMyTracks();
    } on BackendError catch (e) {
      AppLog.add('map layers', e);
    }
  }

  Future<void> _loadMyTracks() async {
    if (!_showMine && !_showHeat) return;
    try {
      final items = await _d.logItems();
      final out = <(String, List<(double, double)>)>[];
      for (final it in items) {
        final tr = it.summary.track;
        if (tr.length < 2) continue;
        final step = (tr.length / _layerPoints).ceil().clamp(1, 1 << 20);
        out.add((
          it.id,
          [
            for (var i = 0; i < tr.length; i += step) tr[i],
            if ((tr.length - 1) % step != 0) tr.last,
          ],
        ));
      }
      if (mounted) setState(() => _myTracks = out);
    } on BackendError catch (e) {
      AppLog.add('map layers', e);
    }
  }

  void _setLayer({bool? mine, bool? heat}) {
    setState(() {
      if (mine != null) _showMine = mine;
      if (heat != null) _showHeat = heat;
    });
    if (mine != null) {
      unawaited(_d.backend.prefsSet('maps.mine', mine ? '1' : '0'));
    }
    if (heat != null) {
      unawaited(_d.backend.prefsSet('maps.heat', heat ? '1' : '0'));
    }
    if (_myTracks == null) unawaited(_loadMyTracks());
  }

  /// The same list while nothing changed, so the map can keep the lines it drew.
  List<MapRoute> _personal = const [];
  Object? _personalKey;

  List<MapRoute> get _personalLines {
    final key = (_showMine, _showHeat, _myTracks);
    if (key == _personalKey) return _personal;
    _personalKey = key;
    return _personal = [
      if (_showHeat)
        for (final (id, pts)
            in _myTracks ?? const <(String, List<(double, double)>)>[])
          MapRoute('heat:$id', pts, style: MapLineStyle.heat),
      if (_showMine)
        for (final (id, pts)
            in _myTracks ?? const <(String, List<(double, double)>)>[])
          MapRoute('mine:$id', pts, style: MapLineStyle.mine),
    ];
  }

  bool get _hasModes => _d.clubs.available;
  MapMode get _activeMode => _hasModes ? _mode : MapMode.routes;

  /// The area to ask the server about: what the map shows, at least about 5 km across and at
  /// most 1.8 degrees. The club service rounds it to whole cells of about 5 km before sending, so
  /// the server is never told exactly where the map is centred.
  (double, double, double, double)? _modeBox(MapRegion region) {
    final v = _view;
    if (v != null) {
      final cLat = (v.south + v.north) / 2, cLon = (v.west + v.east) / 2;
      final h = ((v.north - v.south) / 2).clamp(0.025, 0.9);
      final w = ((v.east - v.west) / 2).clamp(0.025, 0.9);
      return (cLat - h, cLon - w, cLat + h, cLon + w);
    }
    // No view yet: the middle of a small map file, but not of the whole world.
    if (region.maxLat - region.minLat > 4 ||
        region.maxLon - region.minLon > 4) {
      return null;
    }
    return (
      region.centerLat - 0.05,
      region.centerLon - 0.05,
      region.centerLat + 0.05,
      region.centerLon + 0.05,
    );
  }

  void _setMode(MapMode m, MapRegion region) {
    if (m == _mode) return;
    setState(() {
      _mode = m;
      _modeError = null;
      _publicChosen = null;
      _segmentChosen = null;
    });
    if (m != MapMode.routes) unawaited(_loadMode(region));
  }

  Future<void> _loadMode(MapRegion region) async {
    final box = _modeBox(region);
    if (box == null) {
      setState(
        () => _modeError =
            'Move the map to the area you want first, then search again.',
      );
      return;
    }
    setState(() {
      _modeLoading = true;
      _modeError = null;
      _searchedMiddle = ((box.$1 + box.$3) / 2, (box.$2 + box.$4) / 2);
    });
    try {
      if (_mode == MapMode.explore) {
        final list = await _d.clubs.publicRoutesIn(box);
        if (mounted) setState(() => _explore = list);
      } else if (_mode == MapMode.segments) {
        final list = await _d.clubs.segmentsIn(box);
        if (mounted) setState(() => _segments = list);
      }
    } on SocialException catch (e) {
      if (mounted) setState(() => _modeError = e.message);
    } finally {
      if (mounted) setState(() => _modeLoading = false);
    }
  }

  Future<void> _choosePublic(PublicRouteListing r) async {
    if (_publicChosen?.listing.id == r.id) {
      setState(() => _publicChosen = null);
      return;
    }
    setState(() => _loadingPublicId = r.id);
    try {
      final full = await _d.clubs.publicRoute(r.id);
      if (mounted) setState(() => _publicChosen = full);
    } on SocialException catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _loadingPublicId = null);
    }
  }

  Future<void> _savePublic(PublicRoute p) async {
    final sport = sportKeys.indexOf(p.listing.sport);
    try {
      await _d.backend.saveRoute(
        p.listing.name,
        sport < 0 ? 0 : sport,
        p.points,
      );
      _d.routesRevision.value++;
      _snack('Saved to your routes.');
    } on BackendError catch (e) {
      _snack(e.message);
    }
  }

  void _followPublic(PublicRoute p) {
    _d.followRoute.value = FollowedRoute(
      p.listing.id,
      p.listing.name,
      p.points,
    );
    _snack('You will follow "${p.listing.name}" in your next recording.');
  }

  @override
  void initState() {
    super.initState();
    _d.routesRevision.addListener(_loadRoutes);
    _d.logRevision.addListener(_onLogChanged);
    _d.maps.refresh();
    _loadRoutes();
    _loadLayerPrefs();
  }

  /// A new or deleted activity: the layers draw from the log, so read it again (only if shown).
  void _onLogChanged() {
    if (_showMine || _showHeat) {
      unawaited(_loadMyTracks());
    } else {
      _myTracks = null;
    }
  }

  @override
  void dispose() {
    _d.routesRevision.removeListener(_loadRoutes);
    _d.logRevision.removeListener(_onLogChanged);
    _lookTimer?.cancel();
    _draft.dispose();
    _search.dispose();
    _sheetCtl.dispose();
    super.dispose();
  }

  /// For tests: adds a point as if the map had been tapped in drawing mode.
  @visibleForTesting
  void addDraftPoint(double lat, double lon) => _draft.add(lat, lon);

  /// Lengths offered for a suggested loop, by sport (kilometres; the ride's are longer).
  static List<int> loopLengthsKm(int sport) => sport == 1
      ? const [20, 30, 40, 60, 80, 100]
      : sport == 0
      ? const [3, 5, 8, 10, 15, 21]
      : const [2, 3, 5, 8, 12, 15];

  int _loopTries = 0;
  int? _loopKm;

  /// A suggested loop from the first point (or the middle of the map), along paths, worked out on
  /// this phone. "Try another" turns the way it heads out.
  Future<void> suggestLoop(int km) async {
    final first = _draft.taps.isEmpty ? null : _draft.taps.first;
    final v = _view;
    final start =
        first ??
        (v == null ? null : ((v.south + v.north) / 2, (v.west + v.east) / 2));
    if (start == null) {
      setState(
        () => _routingNote = 'Move the map to where the loop should start.',
      );
      return;
    }
    if (_loopKm != km) _loopTries = 0;
    _loopKm = km;
    final sport = _sport <= 3 ? _sport : 0;
    // A random first heading, then a quarter turn for each try.
    final direction = _loopTries == 0 ? null : (_loopTries * 90) % 360;
    _loopTries++;
    setState(() {
      _routing = true;
      _routingNote = null;
    });
    try {
      final way = await _d.backend.loopFrom(
        start.$1,
        start.$2,
        km * 1000,
        sport,
        direction: direction,
      );
      _draft.clear();
      _draft.add(start.$1, start.$2);
      _draft.addRouted(start.$1, start.$2, way.points, heights: way.elevations);
    } on BackendError catch (e) {
      _routingNote = e.message;
    } finally {
      if (mounted) setState(() => _routing = false);
    }
  }

  Future<void> _chooseLoop() async {
    final imp = _d.settings.imperial;
    final km = await showWpChoiceSheet<int>(
      context,
      title: 'Suggest a loop',
      options: [
        for (final k in loopLengthsKm(_sport))
          (k, 'About ${distance(k * 1000.0, imp)}'),
      ],
      selected: _loopKm ?? loopLengthsKm(_sport)[1],
    );
    if (km != null) await suggestLoop(km);
  }

  /// For tests: a tap on the map while drawing, routed as a real tap is.
  @visibleForTesting
  Future<void> tapWhileDrawing(double lat, double lon) => _drawTap(lat, lon);

  Future<void> _loadRoutes() async {
    try {
      final r = await _d.backend.routes();
      if (!mounted) return;
      setState(() {
        _routes = r;
        _routesLoaded = true;
        if (_selectedId != null && !r.any((i) => i.id == _selectedId)) {
          _selectedId = null;
        }
      });
    } on BackendError catch (e) {
      if (mounted) {
        setState(() => _routesLoaded = true);
        _snack('Could not load your routes: ${e.message}');
      }
    }
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(m)));
  }

  List<RouteItem> get _visible => filterRoutes(
    _routes,
    sportKey: sportKeys[_sport],
    query: _search.text,
    length: _length,
    climb: _climb,
    difficulty: _difficulty,
    area: _areaFilter,
    imperial: _d.settings.imperial,
  );

  bool get _anyFilter =>
      _length != LengthBand.any ||
      _climb != ClimbBand.any ||
      _difficulty != null ||
      _areaFilter != null ||
      _search.text.trim().isNotEmpty;

  void _clearFilters() => setState(() {
    _length = LengthBand.any;
    _climb = ClimbBand.any;
    _difficulty = null;
    _areaFilter = null;
    _search.clear();
  });

  MapRegion? _activeRegion(List<MapRegion> regions) {
    if (regions.isEmpty) return null;
    for (final r in regions) {
      if (r.path == _regionPath) return r;
    }
    return regions.first;
  }

  // ---- actions ----

  void _select(RouteItem it, MapRegion? region) {
    setState(() => _selectedId = it.id);
    final s = it.summary;
    if (region != null &&
        s.intersects(
          region.minLat,
          region.minLon,
          region.maxLat,
          region.maxLon,
        )) {
      try {
        _controller.fitCamera(
          CameraFit.bounds(
            bounds: LatLngBounds(
              LatLng(s.minLat, s.minLon),
              LatLng(s.maxLat, s.maxLon),
            ),
            padding: const EdgeInsets.fromLTRB(40, 200, 40, 320),
            maxZoom: 16,
          ),
        );
      } catch (e) {
        // The map is not on screen yet; selecting still works.
        AppLog.add('map move', e);
      }
    }
  }

  Future<void> _openDetails(RouteItem it) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RoutePage(deps: _d, id: it.id),
      ),
    );
    await _loadRoutes();
  }

  Future<void> _importRoute() async {
    setState(() => _busy = true);
    try {
      final id = await _d.backend.importRoute();
      if (id != null) {
        _d.routesRevision.value++;
        _snack('Route added.');
      }
    } on BackendError catch (e) {
      _snack('Import failed: ${e.message}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addMapFile() async {
    setState(() => _busy = true);
    try {
      final name = await _d.backend.importMap();
      if (name != null) {
        await _d.maps.refresh();
        _snack('Added $name.');
      }
    } on BackendError catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Timer? _lookTimer;

  /// A place the person settles on (zoomed in, still for two seconds) gets its map downloaded
  /// for offline use, like the places they go.
  void _lookedAt(LatLngBounds b) {
    _lookTimer?.cancel();
    if (_d.onlineMaps == null) return;
    // Only an area, not a whole country: about two degrees across or less.
    if ((b.north - b.south) > 2 || (b.east - b.west) > 2) return;
    _lookTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted) return;
      _d.autoMaps.want((b.north + b.south) / 2, (b.east + b.west) / 2);
    });
  }

  /// Locate: the phone's last known place at once when there is one, then a fresh fix when that
  /// one is more than half a minute old, so the map ends up where you are now.
  Future<void> _locate(MapRegion region) async {
    try {
      final (allowed, known) = await _tryLocation();
      if (!allowed) return;
      if (known != null) _showMe(known, region);
      if (known == null || known.ageS > 30) {
        final fresh = await _d.backend.freshLocation();
        if (!mounted) return;
        if (fresh != null) {
          _showMe(fresh, region);
        } else if (known == null) {
          _snack(
            'Could not find where you are. Check that location is on, then try again.',
          );
        }
      }
    } on BackendError catch (e) {
      _snack(e.message);
    }
  }

  void _showMe(PhoneLocation loc, MapRegion region) {
    // Online the map has no edge; offline it only has the files on this phone.
    if (_d.onlineMaps == null && !region.containsPoint(loc.lat, loc.lon)) {
      _snack('You are outside the area of this offline map.');
      return;
    }
    // Wherever you are gets a map for offline use too.
    _d.autoMaps.want(loc.lat, loc.lon);
    setState(() => _me = (loc.lat, loc.lon));
    try {
      _controller.move(LatLng(loc.lat, loc.lon), 15);
    } catch (e) {
      AppLog.add('map move to you', e);
    }
  }

  /// Whether location access is on (said once when it is off), and the last known place, if any.
  Future<(bool, PhoneLocation?)> _tryLocation() async {
    try {
      return (true, await _d.backend.lastLocation());
    } on BackendError {
      final perm = await _d.backend.requestPermissions();
      if (!perm.location) {
        _snack(
          'Location access is off for Waypoint. Turn it on in your phone settings to use this.',
        );
        return (false, null);
      }
      return (true, await _d.backend.lastLocation());
    }
  }

  Future<T?> _pick<T>(
    String title,
    List<T> values,
    String Function(T) label,
    T? current,
  ) {
    return showWpSheet<T>(
      context,
      builder: (c) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(title, style: Theme.of(c).textTheme.titleMedium),
            ),
            for (final v in values)
              WpRow(
                title: Text(label(v)),
                trailing: v == current ? const Icon(WpIcons.check) : null,
                onTap: () => Navigator.pop(c, v),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _lengthChip() async {
    final imp = _d.settings.imperial;
    final v = await _pick<LengthBand>(
      'Length',
      LengthBand.values,
      (b) => lengthBandLabel(b, imp),
      _length,
    );
    if (v != null) setState(() => _length = v);
  }

  Future<void> _climbChip() async {
    final imp = _d.settings.imperial;
    final v = await _pick<ClimbBand>(
      'Elevation',
      ClimbBand.values,
      (b) => climbBandLabel(b, imp),
      _climb,
    );
    if (v != null) setState(() => _climb = v);
  }

  Future<void> _difficultyChip() async {
    // "Any" is its own choice, so a closed sheet (null) leaves the filter as it was.
    final v = await _pick<Object>(
      'Difficulty',
      <Object>['any', ...Difficulty.values],
      (d) => d is Difficulty ? difficultyLabel(d) : 'Any difficulty',
      _difficulty ?? 'any',
    );
    if (v == null) return;
    setState(() => _difficulty = v is Difficulty ? v : null);
  }

  Future<void> _sportChip() async {
    final v = await _pick<int>(
      'Sport',
      [for (final s in _sports) s.$1],
      (i) => _sports.firstWhere((s) => s.$1 == i).$2,
      _sport,
    );
    if (v != null) setState(() => _sport = v);
  }

  /// How many filters are on (the sport is always chosen, so it does not count).
  int get _filterCount =>
      (_length != LengthBand.any ? 1 : 0) +
      (_climb != ClimbBand.any ? 1 : 0) +
      (_difficulty != null ? 1 : 0) +
      (_areaFilter != null ? 1 : 0);

  void _resetFilters() => setState(() {
    _length = LengthBand.any;
    _climb = ClimbBand.any;
    _difficulty = null;
    _areaFilter = null;
  });

  /// Sport, distance, climb, difficulty and surface in one sheet, so only one button sits on the
  /// map (the visionary's choice, 2026-11-07).
  Future<void> _openFilters() => showWpSheet<void>(
    context,
    tall: true,
    builder: (c) => StatefulBuilder(
      builder: (c, setSheet) {
        final imp = _d.settings.imperial;
        final t = Theme.of(c);
        Future<void> pick(Future<void> Function() f) async {
          await f();
          setSheet(() {});
        }

        final n = _visible.length;
        final sport = _sports.firstWhere(
          (s) => s.$1 == _sport,
          orElse: () => _sports.first,
        );
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text('Filters', style: t.textTheme.titleLarge),
                  ),
                  if (_filterCount > 0)
                    WpButton.text(
                      onPressed: () {
                        _resetFilters();
                        setSheet(() {});
                      },
                      child: const Text('Reset'),
                    ),
                ],
              ),
              const SizedBox(height: Sp.s),
              WpGroup([
                WpGroupRow(
                  'Sport',
                  icon: WpIcons.sport(sport.$3),
                  value: sport.$2,
                  onTap: () => pick(_sportChip),
                ),
                WpGroupRow(
                  'Distance',
                  value: _length == LengthBand.any
                      ? 'Any'
                      : lengthBandLabel(_length, imp),
                  onTap: () => pick(_lengthChip),
                ),
                WpGroupRow(
                  'Climb',
                  value: _climb == ClimbBand.any
                      ? 'Any'
                      : climbBandLabel(_climb, imp).split(' (').first,
                  onTap: () => pick(_climbChip),
                ),
                WpGroupRow(
                  'Difficulty',
                  value: _difficulty == null
                      ? 'Any'
                      : difficultyLabel(_difficulty!),
                  onTap: () => pick(_difficultyChip),
                ),
                const WpGroupRow(
                  'Surface',
                  value: 'Later',
                  dim: true,
                  subtitle: 'Paved, gravel or trail needs surface data for the paths; it is not built yet.',
                ),
                if (_areaFilter != null)
                  WpGroupRow(
                    'Only this map area',
                    value: 'On',
                    subtitle: 'Tap to show routes everywhere',
                    onTap: () {
                      setState(() => _areaFilter = null);
                      setSheet(() {});
                    },
                  ),
              ]),
              const SizedBox(height: Sp.l),
              WpButton.primary(
                onPressed: () => Navigator.pop(c),
                child: Text(n == 1 ? 'Show 1 route' : 'Show $n routes'),
              ),
            ],
          ),
        );
      },
    ),
  );

  void _showLayers(List<MapRegion> regions, MapRegion active) {
    showWpSheet<void>(
      context,
      tall: true,
      builder: (c) => StatefulBuilder(
        builder: (c, setSheet) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(16),
            children: [
              Text('Map', style: Theme.of(c).textTheme.titleLarge),
              const SizedBox(height: Sp.m),
              WpSegmented<int>(
                segments: const [
                  WpSegment(0, 'Standard'),
                  WpSegment(1, 'Terrain'),
                  WpSegment(2, 'Satellite'),
                ],
                selected: _d.onlineMaps == null ? 0 : _d.settings.mapLayer,
                disabled: _d.onlineMaps == null ? const {1, 2} : const {},
                onChanged: (v) {
                  _d.settings.mapLayer = v;
                  setSheet(() {});
                },
              ),
              const SizedBox(height: Sp.xs),
              Text(
                _d.onlineMaps == null
                    ? 'Standard follows light and dark and shows the maps on this phone. The whole world, Terrain and Satellite come from your server when it can be reached.'
                    : 'Online the map covers the whole world; offline it shows the maps downloaded for where you go. Terrain and Satellite are saved too, for your home area, your usual places, where you are and wherever you record. In the United States they come from the US Geological Survey; elsewhere Satellite is Sentinel-2 imagery (10 m) and Terrain is drawn by your server from open elevation data.',
                style: Theme.of(c).textTheme.bodySmall,
              ),
              const SizedBox(height: Sp.m),
              WpGroup([
                WpGroupSwitch(
                  'My activities',
                  subtitle: 'Your recorded tracks, from this phone',
                  value: _showMine,
                  onChanged: (v) {
                    _setLayer(mine: v);
                    setSheet(() {});
                  },
                ),
                WpGroupSwitch(
                  'Routes',
                  value: _showRoutesOnMap,
                  onChanged: (v) {
                    setState(() => _showRoutesOnMap = v);
                    setSheet(() {});
                  },
                ),
                if (_hasModes)
                  WpGroupRow(
                    'Segments',
                    subtitle: 'Leaderboard stretches in the map area',
                    value: 'Show',
                    onTap: () {
                      Navigator.of(c).pop();
                      _setMode(MapMode.segments, active);
                    },
                  )
                else
                  const WpGroupRow('Segments', subtitle: 'Needs an account'),
                WpGroupSwitch(
                  'Heatmap',
                  subtitle: 'Where you go most, from your own activities. Nothing leaves this phone.',
                  value: _showHeat,
                  onChanged: (v) {
                    _setLayer(heat: v);
                    setSheet(() {});
                  },
                ),
              ]),
              const WpGroupLabel('Offline maps'),
              WpGroup([
                for (final r in regions)
                  WpGroupRow(
                    r.label,
                    subtitle:
                        '${(r.bytes / 1e6).toStringAsFixed(1)} MB, zoom ${r.minZoom} to ${r.maxZoom}${r.path == active.path ? ', showing now' : ''}',
                    onTap: () {
                      setState(() => _regionPath = r.path);
                      Navigator.pop(c);
                    },
                    trailing: WpIconButton(
                      tooltip: 'Remove ${r.label}',
                      icon: const Icon(WpIcons.delete),
                      onPressed: () async {
                        Navigator.pop(c);
                        await _removeRegion(r);
                      },
                    ),
                  ),
              ]),
              const SizedBox(height: Sp.m),
              Align(
                alignment: Alignment.centerLeft,
                child: WpButton.secondaryIcon(
                  onPressed: () {
                    Navigator.pop(c);
                    _addMapFile();
                  },
                  icon: const Icon(WpIcons.add),
                  label: const Text('Add map file'),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Map data: $osmAttribution. Map files are only read from this phone.',
                style: Theme.of(c).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _removeRegion(MapRegion r) async {
    final ok = await showWpConfirm(
      context,
      title: 'Remove ${r.label}?',
      message: 'The map file is deleted from this phone. You can add it again later.',
      cancel: 'Keep',
      confirm: 'Remove',
      destructive: true,
    );
    if (ok != true) return;
    await _d.maps.delete(r);
    if (mounted && _regionPath == r.path) setState(() => _regionPath = null);
  }

  // ---- drawing ----

  void _startDrawing() => setState(() {
    _drawing = true;
    _selectedId = null;
    _draft.clear();
  });

  /// Cancel: asks first when there is a route drawn, so it is not thrown away by a slip.
  Future<void> _stopDrawing() async {
    if (!_draft.isEmpty) {
      final ok = await showWpConfirm(
        context,
        title: 'Stop drawing?',
        message: 'The route you drew is not saved.',
        confirm: 'Stop and discard',
        cancel: 'Keep drawing',
        destructive: true,
      );
      if (!ok || !mounted) return;
    }
    setState(() {
      _drawing = false;
      _waiting.clear();
      _draft.clear();
    });
  }

  /// Clear: asks first, then starts the drawing again from nothing.
  Future<void> _clearDraft() async {
    final ok = await showWpConfirm(
      context,
      title: 'Clear the route?',
      message: 'Every point you added is removed. Undo takes back one point at a time instead.',
      confirm: 'Clear',
      cancel: 'Keep it',
      destructive: true,
    );
    if (!ok || !mounted) return;
    setState(() {
      _waiting.clear();
      _draft.clear();
    });
  }

  Future<void> _saveDraft() async {
    final name = await askForName(
      context,
      title: 'Save route',
      label: 'Route name',
      initial: 'My ${sportLabels[_sport].toLowerCase()} route',
    );
    if (name == null) return;
    try {
      final id = await _d.backend.saveRoute(
        name,
        _sport,
        _draft.points,
        elevations: _draft.elevations,
      );
      _d.routesRevision.value++;
      setState(() {
        _drawing = false;
        _selectedId = id;
        _draft.clear();
      });
      _snack('Route saved.');
    } on BackendError catch (e) {
      _snack('Could not save the route: ${e.message}');
    }
  }

  // ---- build ----

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_d.maps, _d.settings, _draft, _d.account]),
      builder: (context, _) {
        final regions = _d.maps.regions;
        // Online the map has no edge, so it shows even before any map file is on this phone.
        final region =
            _activeRegion(regions) ??
            (_d.onlineMaps != null ? worldRegion : null);
        if (region == null) return _noMap(context);
        return LayoutBuilder(
          builder: (context, c) {
            final wide = c.maxWidth >= twoPaneMinWidthDp;
            return wide
                ? _wide(context, regions, region)
                : _narrow(context, regions, region);
          },
        );
      },
    );
  }

  /// The picture layer shown over the map, or null for the standard map alone.
  String? get _raster {
    if (_d.onlineMaps == null) return null;
    return switch (_d.settings.mapLayer) {
      1 => 'topo',
      2 => 'satellite',
      _ => null,
    };
  }

  /// The lines of the mode in use: a chosen shared route, the segments, or your routes.
  List<MapRoute> _modeLines(List<RouteItem> visible) =>
      _activeMode == MapMode.explore
      ? [
          if (_publicChosen != null)
            MapRoute(
              _publicChosen!.listing.id,
              _publicChosen!.points,
              selected: true,
            ),
        ]
      : _activeMode == MapMode.segments
      ? [
          for (final s in _segments ?? const <Segment>[])
            if (s.points.length >= 2)
              MapRoute(s.id, s.points, selected: s.id == _segmentChosen),
        ]
      : _showRoutesOnMap
      ? [
          for (final it in visible)
            MapRoute(it.id, it.summary.shape, selected: it.id == _selectedId),
        ]
      : const [];

  Widget _mapView(
    MapRegion region, {
    double attributionBottom = 2,
    bool credits = true,
  }) {
    final visible = _visible;
    final online = _d.onlineMaps;
    return OfflineMap(
      // Signing in or out builds a fresh map: online it has no edge, offline it keeps to the
      // files on this phone.
      key: ValueKey('${region.path}|${online != null}'),
      region: region,
      online: online,
      allRegions: online != null ? _d.maps.regions : const [],
      raster: _raster,
      credits: credits,
      framed: false,
      height: null,
      controller: _controller,
      overlays: _drawing
          ? const []
          : [..._personalLines, ..._modeLines(visible)],
      draft: _drawing ? _draft.points : const [],
      me: _me,
      attributionBottom: attributionBottom,
      onTap: (p) {
        if (_drawing) unawaited(_drawTap(p.latitude, p.longitude));
      },
      onViewChanged: (b, byUser) {
        _view = b;
        if (byUser) _lookedAt(b);
        if (byUser && !_moved && !_drawing && mounted) {
          setState(() => _moved = true);
        }
      },
    );
  }

  Widget _narrow(
    BuildContext context,
    List<MapRegion> regions,
    MapRegion region,
  ) {
    final stack = Stack(
      children: [
        // The route list covers the bottom, so the credits sit with the map buttons.
        Positioned.fill(child: _mapView(region, credits: false)),
        if (!_drawing)
          ..._topControls(context, regions, region)
        else
          _drawBar(context),
        if (!_drawing)
          // The list sheet runs down to the screen's edge, behind the floating bottom bar, so no
          // map shows under it; its sizes count only the part above the bar.
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, box) {
                final under = MediaQuery.paddingOf(context).bottom;
                final h = box.maxHeight;
                // The sheet's size as a part of the height: 0.14, 0.32 and 0.9 of the part
                // above the bar.
                double size(double part) => h <= 0
                    ? part
                    : ((under + part * (h - under)) / h).clamp(0.05, 0.95);
                final tops = [
                  h * (1 - size(0.9)),
                  h * (1 - size(0.32)),
                  h * (1 - size(0.14)),
                ];
                _sheetCtl.attach(
                  tops,
                  reduceMotion: MediaQuery.disableAnimationsOf(context),
                  initialIndex: 1,
                );
                return Stack(
                  children: [
                    WpSnapSheet(
                      controller: _sheetCtl,
                      height: h - tops.first,
                      color: context.wp.surface,
                      contentDrags: true,
                      stateLabels: const ['Big', 'Medium', 'Small'],
                      child: Builder(
                        builder: (context) => _sheet(context, region),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
      ],
    );
    // The map runs under the status bar: over dark Satellite pictures its icons turn light.
    return _raster == 'satellite'
        ? AnnotatedRegion<SystemUiOverlayStyle>(
            value: systemBars(Brightness.dark),
            child: stack,
          )
        : stack;
  }

  Widget _wide(
    BuildContext context,
    List<MapRegion> regions,
    MapRegion region,
  ) {
    // Wireframe "Panel and map": search, filters and routes in the panel; the map keeps only
    // its own controls.
    final panel = _drawing
        ? _drawPanel(context)
        : SafeArea(
            right: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                  child: _topBar(context),
                ),
                if (_hasModes)
                  MapModeRow(
                    mode: _mode,
                    onChanged: (v) => _setMode(v, region),
                    trailing: _activeMode == MapMode.routes
                        ? _filtersButton(context)
                        : null,
                  )
                else if (_activeMode == MapMode.routes)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: _filtersButton(context),
                    ),
                  ),
                Expanded(child: _listBody(context, false, region)),
              ],
            ),
          );
    return TwoPane(
      listWidth: 400,
      list: panel,
      detail: Stack(
        children: [
          Positioned.fill(child: _mapView(region)),
          if (!_drawing)
            ..._topControls(context, regions, region, inPanel: true),
        ],
      ),
    );
  }

  List<Widget> _topControls(
    BuildContext context,
    List<MapRegion> regions,
    MapRegion region, {
    // True when search and filters are in the side panel (wide windows).
    bool inPanel = false,
  }) {
    Widget pill(String label, IconData icon, String tip, VoidCallback onTap) =>
        Tooltip(
          message: tip,
          child: FloatingAction(label: label, icon: icon, onPressed: onTap),
        );
    final top = MediaQuery.paddingOf(context).top;
    // Below the search bar and chips, or at the top when they are in the panel.
    final below = inPanel
        ? top + 8
        : top + (_hasModes || _activeMode == MapMode.routes ? 124 : 66);

    return [
      if (!inPanel) ...[
        Positioned(top: top + 8, left: 12, right: 12, child: _topBar(context)),
        if (_hasModes)
          Positioned(
            top: top + 62,
            left: 0,
            right: 0,
            child: MapModeRow(
              mode: _mode,
              onChanged: (v) => _setMode(v, region),
              trailing: _activeMode == MapMode.routes
                  ? _filtersButton(context)
                  : null,
            ),
          )
        else if (_activeMode == MapMode.routes)
          Positioned(top: top + 66, left: 12, child: _filtersButton(context)),
      ],
      if (_moved)
        Positioned(
          top: below,
          left: 0,
          right: 0,
          child: Center(
            child: WpButton.primary(
              onPressed: () {
                final b = _view;
                if (b == null) return;
                setState(() {
                  _areaFilter = Area(b.south, b.west, b.north, b.east);
                  _moved = false;
                });
              },
              child: const Text('Find routes in this area'),
            ),
          ),
        ),
      Positioned(
        right: 12,
        top: below + (_moved ? 58 : 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            pill(
              'Layers',
              WpIcons.layers,
              'Map layers and offline maps',
              () => _showLayers(regions, region),
            ),
            const SizedBox(height: 8),
            pill(
              'Locate',
              WpIcons.myLocation,
              'Show my location',
              () => _locate(region),
            ),
            if (!inPanel) MapCreditsButton(raster: _raster),
          ],
        ),
      ),
    ];
  }

  Widget _topBar(BuildContext context) {
    final c = context.wp;
    return Container(
      height: 52,
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(26),
        boxShadow: context.wp.floatShadow,
        border: Border.all(color: context.wp.contour),
      ),
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 16),
            child: Icon(WpIcons.search, color: c.inkMuted),
          ),
          Expanded(
            child: WpTextField(
              controller: _search,
              onChanged: (_) => setState(() {}),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: switch (_activeMode) {
                  MapMode.explore => 'Search shared routes',
                  MapMode.segments => 'Search segments',
                  MapMode.routes => 'Search your routes',
                },
                // The pill around it is the field; no second box inside.
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : WpIconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(WpIcons.close),
                        onPressed: () => setState(() => _search.clear()),
                      ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// One button in place of a row of filter chips: a count when filters are on, and the word
  /// "Filters" where there is room for it.
  Widget _filtersButton(BuildContext context) {
    final c = context.wp;
    final n = _filterCount;
    final on = n > 0;
    final roomy = MediaQuery.sizeOf(context).width >= 480;
    return Semantics(
      button: true,
      label: on ? 'Filters, $n on' : 'Filters',
      excludeSemantics: true,
      onTap: _openFilters,
      child: WpPress(
        scale: 0.96,
        onTap: _openFilters,
        child: Container(
          height: 42,
          padding: EdgeInsets.symmetric(horizontal: roomy ? 16 : 12),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? c.selected : c.surface,
            borderRadius: BorderRadius.circular(Rad.pill),
            boxShadow: on
                ? null
                : const [
                    BoxShadow(
                      color: Color(0x14000000),
                      blurRadius: 6,
                      offset: Offset(0, 1),
                    ),
                  ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(WpIcons.filters, size: 20, color: on ? c.onSelected : c.ink),
              if (roomy) ...[
                const SizedBox(width: 6),
                Text(
                  'Filters',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: on ? c.onSelected : c.ink,
                  ),
                ),
              ],
              if (on) ...[
                const SizedBox(width: 6),
                Container(
                  constraints: const BoxConstraints(minWidth: 20),
                  height: 20,
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: c.primary,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '$n',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: c.onPrimary,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _sheet(BuildContext context, MapRegion region) =>
      _listBody(context, true, region);

  /// The lists for Explore and Segments, in the same sheet or panel.
  Widget _modeBody(BuildContext context, bool inSheet, MapRegion region) {
    final t = Theme.of(context);
    final c = context.wp;
    final imp = _d.settings.imperial;
    final explore = _activeMode == MapMode.explore;
    final sportKey = sportKeys[_sport];
    final closeness = canOrderByCloseness(_explore ?? const []);
    // Older servers do not say where routes are; Closest then falls back to Shortest.
    final order = _order == ExploreOrder.closest && !closeness
        ? ExploreOrder.shortest
        : _order;
    final routes = explore
        ? orderExplore(
            [
              for (final r in _explore ?? const <PublicRouteListing>[])
                if (r.sport == sportKey &&
                    (_search.text.trim().isEmpty ||
                        r.name.toLowerCase().contains(
                          _search.text.trim().toLowerCase(),
                        ) ||
                        r.owner.toLowerCase().contains(
                          _search.text.trim().toLowerCase(),
                        )))
                  r,
            ],
            order,
            from: _searchedMiddle,
          )
        : const <PublicRouteListing>[];
    final segments = [
      for (final s in _segments ?? const <Segment>[])
        if (s.sport == sportKey &&
            (_search.text.trim().isEmpty ||
                s.name.toLowerCase().contains(
                  _search.text.trim().toLowerCase(),
                )))
          s,
    ];
    final loaded = explore ? _explore != null : _segments != null;
    return ListView(
      // In the sheet, a drag first moves the sheet; the sheet says when the list may scroll.
      physics: inSheet ? WpSnapSheet.physicsOf(context) : null,
      // In the sheet, the last row scrolls clear of the floating bottom bar.
      padding: EdgeInsets.fromLTRB(
        16,
        8,
        16,
        24 + (inSheet ? MediaQuery.paddingOf(context).bottom : 0),
      ),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                explore
                    ? (loaded
                          ? 'Shared routes ${routes.length}'
                          : 'Shared routes')
                    : (loaded ? 'Segments ${segments.length}' : 'Segments'),
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  color: c.ink,
                ),
              ),
            ),
            if (explore)
              WpChooser<ExploreOrder>(
                tooltip: 'Order the routes',
                selected: order,
                onSelected: (v) => setState(() => _order = v),
                items: [
                  for (final o in ExploreOrder.values)
                    if (o != ExploreOrder.closest || closeness)
                      WpMenuItem(o, exploreOrderLabel(o)),
                ],
                child: Container(
                  height: 40,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: BoxDecoration(
                    color: c.surfaceAlt,
                    borderRadius: BorderRadius.circular(Rad.pill),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        exploreOrderLabel(order),
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: c.ink,
                        ),
                      ),
                      Icon(WpIcons.expand, size: 20, color: c.ink),
                    ],
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          explore
              ? 'Routes people have shared with everyone, inside the area on the map. Each shows who shared it.'
              : 'Named stretches with leaderboards, inside the area on the map.',
          style: t.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            WpChooser<int>(
              tooltip: 'Choose sport',
              selected: _sport,
              onSelected: (v) => setState(() => _sport = v),
              items: [
                for (final s in _sports)
                  WpMenuItem(s.$1, s.$2, icon: WpIcons.sport(s.$3)),
              ],
              child: Container(
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                decoration: BoxDecoration(
                  color: c.surfaceAlt,
                  borderRadius: BorderRadius.circular(Rad.pill),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      sportLabels[_sport],
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: c.ink,
                      ),
                    ),
                    Icon(WpIcons.expand, size: 20, color: c.ink),
                  ],
                ),
              ),
            ),
            WpButton.secondaryIcon(
              onPressed: _modeLoading ? null : () => _loadMode(region),
              icon: const Icon(WpIcons.myLocation),
              label: const Text('Search this area'),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_modeError != null)
          NoticeBanner(_modeError!, icon: WpIcons.error, tone: PillTone.danger)
        else if (_modeLoading)
          const Padding(
            padding: EdgeInsets.all(Sp.l),
            child: Center(child: WpSpinner(size: 28)),
          )
        else if (!loaded)
          _note(
            context,
            explore
                ? 'Choose Search this area to see the routes people have shared here.'
                : 'Choose Search this area to see the segments here.',
          )
        else if (explore && routes.isEmpty)
          _note(
            context,
            'No shared ${sportLabels[_sport].toLowerCase()} routes in this area yet. Share one of yours from its page and it will show here.',
          )
        else if (!explore && segments.isEmpty)
          _note(
            context,
            'No ${sportLabels[_sport].toLowerCase()} segments in this area yet. Make one from a route or an activity.',
          ),
        if (explore)
          for (final r in routes)
            ExploreRow(
              route: r,
              imperial: imp,
              selected: _publicChosen?.listing.id == r.id,
              loading: _loadingPublicId == r.id,
              shape: _publicChosen?.listing.id == r.id
                  ? _publicChosen!.points
                  : null,
              onTap: () => _choosePublic(r),
              onSave: () => _savePublic(_publicChosen!),
              onFollow: () => _followPublic(_publicChosen!),
              onReport: r.owner == _d.account.session?.username
                  ? null
                  : () => showReport(
                      context,
                      _d,
                      kind: ReportKind.route,
                      id: r.id,
                      owner: r.owner,
                    ),
            )
        else
          for (final s in segments)
            WpGroupRow(
              s.name,
              subtitle:
                  '${sportLabelForKey(s.sport)} · ${distance(s.distanceM, imp)}${s.createdBy == null ? '' : ' · made by ${s.createdBy}'}',
              icon: WpIcons.medal,
              onTap: () {
                setState(() => _segmentChosen = s.id);
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => SegmentPage(deps: _d, segment: s),
                  ),
                );
              },
            ),
      ],
    );
  }

  /// The list of routes with its header. Used in the bottom sheet and in the tablet side panel.
  Widget _listBody(BuildContext context, bool inSheet, MapRegion region) {
    final t = Theme.of(context);
    final imp = _d.settings.imperial;
    final visible = _visible;
    if (_activeMode != MapMode.routes) {
      return _modeBody(context, inSheet, region);
    }
    return ListView(
      // In the sheet, a drag first moves the sheet; the sheet says when the list may scroll.
      physics: inSheet ? WpSnapSheet.physicsOf(context) : null,
      // In the sheet, the last row scrolls clear of the floating bottom bar.
      padding: EdgeInsets.fromLTRB(
        16,
        8,
        16,
        24 + (inSheet ? MediaQuery.paddingOf(context).bottom : 0),
      ),
      children: [
        Row(
          children: [
            Expanded(
              child: WpGroupLabel(
                _routesLoaded
                    ? 'Your ${sportLabels[_sport].toLowerCase()} routes (${visible.length})'
                    : 'Your routes',
              ),
            ),
            WpButton.secondaryIcon(
              onPressed: _startDrawing,
              icon: const Icon(WpIcons.edit),
              label: const Text('Draw a route'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          _hasModes
              ? 'Routes from your activities, drawn by you, or imported. Routes shared by others are under Explore.'
              : 'Routes from your activities, drawn by you, or imported. Routes shared by others need an account.',
          style: t.textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            WpButton.secondaryIcon(
              onPressed: _busy ? null : _importRoute,
              icon: const Icon(WpIcons.upload),
              label: const Text('Import route file'),
            ),
            if (_anyFilter)
              WpButton.text(
                onPressed: _clearFilters,
                child: const Text('Clear filters'),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (_routes.isEmpty && _routesLoaded)
          _note(
            context,
            'No routes yet. Draw one on the map, import a GPX file, or open an activity in the Log and choose Save as route.',
          )
        else if (visible.isEmpty && _routesLoaded)
          _note(context, 'No routes match. Change the sport or the filters.'),
        for (final it in visible)
          RouteCard(
            item: it,
            imperial: imp,
            selected: it.id == _selectedId,
            onTap: () => _select(it, region),
            onOpen: () => _openDetails(it),
          ),
      ],
    );
  }

  Widget _note(BuildContext context, String text) => Container(
    padding: const EdgeInsets.all(18),
    margin: const EdgeInsets.only(bottom: 8),
    decoration: context.wp.card(),
    child: Text(text),
  );

  Widget _drawBar(BuildContext context) {
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Material(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: SafeArea(top: false, child: _drawPanel(context)),
      ),
    );
  }

  Widget _drawPanel(BuildContext context) {
    final t = Theme.of(context);
    final imp = _d.settings.imperial;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: t.dividerColor, width: 2)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Draw a ${sportLabels[_sport].toLowerCase()} route',
            style: t.textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(
            _followPaths
                ? 'Tap the map to add points. The route follows paths and roads between them, worked out on this phone.'
                : 'Tap the map to add points. The route follows straight lines between them.',
          ),
          WpGroupSwitch(
            'Follow paths',
            subtitle: sportLabels[_sport] == 'Ride'
                ? 'Quiet roads and cycleways'
                : 'Footpaths, trails and quiet streets',
            value: _followPaths,
            onChanged: (v) => setState(() {
              _followPaths = v;
              _routingNote = null;
            }),
          ),
          if (_routing)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  const WpSpinner(size: 18),
                  const SizedBox(width: 8),
                  const Text('Finding the way...'),
                  if (_waiting.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    Text('${_waiting.length} more to add'),
                  ],
                ],
              ),
            ),
          if (_routingNote != null) ...[
            const SizedBox(height: 4),
            NoticeBanner(_routingNote!, icon: WpIcons.info),
          ],
          const SizedBox(height: 8),
          Text(
            '${_draft.taps.length} points, ${distance(_draft.distanceM, imp)}',
            style: t.textTheme.titleLarge?.copyWith(
              fontFeatures: tabularFigures,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (_followPaths)
                WpButton.secondaryIcon(
                  onPressed: _routing
                      ? null
                      : (_loopKm == null
                            ? _chooseLoop
                            : () => suggestLoop(_loopKm!)),
                  icon: const Icon(WpIcons.route),
                  label: Text(
                    _loopKm == null ? 'Suggest a loop' : 'Try another',
                  ),
                ),
              if (_followPaths && _loopKm != null)
                WpButton.secondary(
                  onPressed: _routing ? null : _chooseLoop,
                  child: const Text('Other length'),
                ),
              // Not while a way is being found: the points would change under it.
              WpButton.secondary(
                onPressed: _draft.isEmpty || _routing ? null : _draft.undo,
                child: const Text('Undo'),
              ),
              WpButton.secondary(
                onPressed: _draft.isEmpty || _routing ? null : _clearDraft,
                child: const Text('Clear'),
              ),
              WpButton.secondary(
                onPressed: _stopDrawing,
                child: const Text('Cancel'),
              ),
              WpButton.primary(
                onPressed: _draft.canSave ? _saveDraft : null,
                child: const Text('Save route'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// No offline map is installed: the routes list still works, with shape previews.
  Widget _noMap(BuildContext context) {
    final t = Theme.of(context);
    final imp = _d.settings.imperial;
    final visible = _visible;
    return ContentColumn(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const WpLargeTitle(
            'Maps',
            padding: EdgeInsets.fromLTRB(Sp.xs, Sp.m, 0, Sp.m),
          ),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: context.wp.card(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'No offline map yet',
                  style: t.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Maps are stored on your phone, so they work without signal and nothing about where you go is sent anywhere. '
                  'Add a regional map file (.pmtiles) to see the map and your routes on it. Online, the map covers the whole world, and maps for the places you go are saved for offline use by themselves.',
                ),
                const SizedBox(height: 12),
                WpButton.secondaryIcon(
                  onPressed: _busy ? null : _addMapFile,
                  icon: const Icon(WpIcons.add),
                  label: const Text('Add map file'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final s in _sports)
                WpChip(
                  label: Text(s.$2),
                  avatar: Icon(WpIcons.sport(s.$3), size: 18),
                  selected: _sport == s.$1,
                  onSelected: (_) => setState(() => _sport = s.$1),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Your ${sportLabels[_sport].toLowerCase()} routes (${visible.length})',
                  style: t.textTheme.titleMedium,
                ),
              ),
              WpButton.secondaryIcon(
                onPressed: _busy ? null : _importRoute,
                icon: const Icon(WpIcons.upload),
                label: const Text('Import route file'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (_routes.isEmpty && _routesLoaded)
            _note(
              context,
              'No routes yet. Open an activity in the Log and choose Save as route, or import a GPX file. Drawing routes needs an offline map.',
            )
          else if (visible.isEmpty && _routesLoaded)
            _note(context, 'No routes match this sport.'),
          for (final it in visible)
            RouteCard(
              item: it,
              imperial: imp,
              selected: it.id == _selectedId,
              onTap: () => _openDetails(it),
            ),
        ],
      ),
    );
  }
}
