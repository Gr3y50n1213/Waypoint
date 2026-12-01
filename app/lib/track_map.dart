import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'design/motion.dart';
import 'design/wp_icons.dart';
import 'design/wp_overlays.dart';
import 'theme.dart';

import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:vector_map_tiles/vector_map_tiles.dart';
import 'package:vector_map_tiles_pmtiles/vector_map_tiles_pmtiles.dart';

import 'charts.dart';
import 'map_regions.dart';
import 'map_store.dart';
import 'map_theme.dart';
import 'stored_tiles.dart';
import 'world_tiles.dart';
import 'design/wp_loading.dart';

/// The white line under every route on every map, light or dark (ADR 0014, decision 43): it
/// keeps the route apart from the map and from colours near the route's own.
const routeCasing = Color(0xFFFFFFFF);

/// OpenStreetMap data licence requires this credit wherever the map is shown (PLAN.md section 2).
const osmAttribution = '© OpenStreetMap contributors';

/// Credit for the Terrain and Satellite layers in the United States (public domain, credit
/// requested).
const usgsAttribution = 'USGS The National Map';

/// Satellite outside the United States (CC BY 4.0 requires this wording).
const eoxAttribution =
    'EOxCloudless 2016 by EOX IT Services GmbH (Contains modified Copernicus Sentinel data 2016), CC BY 4.0';

/// Terrain outside the United States: drawn by your server from the Terrain Tiles on AWS.
const terrainAttribution =
    'Elevation from Terrain Tiles on AWS (Mapzen): 3DEP, SRTM and GMTED2010 data courtesy of the U.S. Geological Survey; ETOPO1 from the U.S. National Oceanic and Atmospheric Administration; EU-DEM produced using Copernicus data and information funded by the European Union; and national data from Australia, Austria, Canada, Mexico, New Zealand, Norway and the United Kingdom (full list in You, Settings, About Waypoint)';

/// The credits for a map: the standard map always, and the picture layer's sources when shown.
List<(String, String)> mapCredits(String? raster) => [
  ('Map data', '$osmAttribution, ODbL. Map tiles built with Protomaps.'),
  if (raster == 'topo')
    (
      'Terrain',
      'In the United States: $usgsAttribution. Elsewhere: $terrainAttribution.',
    ),
  if (raster == 'satellite')
    (
      'Satellite',
      'In the United States: $usgsAttribution. Elsewhere: $eoxAttribution.',
    ),
];

/// Opens a map file. Replaced in tests so no real file access happens inside widget tests.
typedef TileProviderLoader = Future<PmTilesVectorTileProvider> Function(
  String path,
);

final _noCursor = ChartCursor();

/// A route drawn on the map as an overlay (for example a candidate route on the Maps tab).
/// How a line over the map is drawn: a route, one of your own activities, or a heatmap stroke.
enum MapLineStyle { route, mine, heat }

class MapRoute {
  const MapRoute(
    this.id,
    this.points, {
    this.selected = false,
    this.style = MapLineStyle.route,
  });
  final String id;
  final List<(double, double)> points;
  final bool selected;
  final MapLineStyle style;
}

/// Your own activities on the map (a muted blue) and the heatmap (a warm, see-through stroke
/// that grows brighter where many activities overlap).
const _mineColour = Color(0xFF3D7BD9);
const _heatColour = Color(0xFFF2552C);

/// An offline vector map (Standard style) with routes and the activity route on top.
///
/// Light or dark follows the app theme, which follows the phone's system setting. The map is
/// read entirely from a local PMTiles file; nothing is requested from the network. Only the
/// parts of a route that lie inside the map's area are drawn; the camera never leaves it.
class OfflineMap extends StatefulWidget {
  const OfflineMap({
    super.key,
    required this.region,
    this.track = const [],
    this.cursor,
    this.height = 280,
    this.interactive = true,
    this.framed = true,
    this.controller,
    this.overlays = const [],
    this.draft = const [],
    this.me,
    this.onTap,
    this.onViewChanged,
    this.attributionBottom = 2,
    this.online,
    this.allRegions = const [],
    this.raster,
    this.pieces = const [],
    this.circles = const [],
    this.dashedCircles = const [],
    this.pins = const [],
    this.center,
    this.fitTo = const [],
    this.credits = true,
  });

  /// Shows the map credits button in the bottom corner; off where the screen puts it elsewhere
  /// (the Maps tab on a phone, where the route list covers the bottom).
  final bool credits;

  /// Extra points the camera keeps in view (nothing is drawn for them).
  final List<(double, double)> fitTo;

  /// Where the map opens, close in (dropping a pin), instead of fitting the route.
  final (double, double)? center;

  /// The route in separate pieces (privacy zones hide the parts between); used instead of
  /// [track] when given, so no line is drawn across a hidden part.
  final List<List<(double, double)>> pieces;

  /// Circles to show (privacy zones): centre and radius in metres.
  final List<(double, double, double)> circles;

  /// Circles drawn lighter with a dashed edge (the areas made for you, ADR 0032).
  final List<(double, double, double)> dashedCircles;

  /// Places marked with a pin (an event's meeting point).
  final List<(double, double)> pins;

  List<(double, double)> get _route =>
      pieces.isEmpty ? track : [for (final p in pieces) ...p];

  /// The account's server: while set, the map has no edge (the server fills in everything no
  /// map file on this phone covers) and the camera may go anywhere.
  final OnlineMaps? online;

  /// Every map file on this phone, so moving from one downloaded square to the next shows no
  /// seam. Empty uses [region] alone.
  final List<MapRegion> allRegions;

  /// A picture layer over the map: "topo" or "satellite" (needs [online]).
  final String? raster;

  final MapRegion region;
  final List<(double, double)> track;
  final ChartCursor? cursor;

  /// Null makes the map fill its parent.
  final double? height;
  final bool interactive;

  /// Draws a border and rounded corners (for maps embedded in a page).
  final bool framed;
  final MapController? controller;
  final List<MapRoute> overlays;

  /// A route being drawn by the user (straight lines between taps).
  final List<(double, double)> draft;

  /// The phone's position, if known and inside the map.
  final (double, double)? me;
  final void Function(LatLng point)? onTap;

  /// Called when the visible area changes; `byUser` is true for pans and zooms by touch.
  final void Function(LatLngBounds bounds, bool byUser)? onViewChanged;
  final double attributionBottom;

  /// How map files are opened. Tests replace this.
  static TileProviderLoader loader = PmTilesVectorTileProvider.fromSource;

  /// How standard tiles are fetched from the server. Tests replace this.
  static WorldFetch Function(OnlineMaps online) worldFetch = httpWorldFetch;

  /// Terrain and Satellite pictures kept on this phone (set by the app at start; none in tests).
  static MapStore? tileStore;

  /// How Terrain and Satellite pictures are fetched from the server. Tests replace this.
  static PictureFetch Function(OnlineMaps online) pictureFetch =
      httpPictureFetch;

  @override
  State<OfflineMap> createState() => _OfflineMapState();
}

class _OfflineMapState extends State<OfflineMap> {
  late Future<VectorTileProvider> _provider;

  bool get _world => widget.online != null || widget.allRegions.isNotEmpty;

  Future<VectorTileProvider> _open() async {
    if (!_world) return OfflineMap.loader(widget.region.path);
    final files = widget.allRegions.isNotEmpty
        ? widget.allRegions
        : [if (widget.region.path.isNotEmpty) widget.region];
    final local = <(MapRegion, VectorTileProvider)>[];
    for (final r in files) {
      try {
        local.add((r, await OfflineMap.loader(r.path)));
      } on Object catch (e) {
        // A file that cannot be opened is left out; the server or the other files cover it.
        // Debug builds only, and only the kind of error: its text names the file, whose name is a
        // map square near the person (security check 2026-11-17, L14).
        assert(() {
          debugPrint('map file left out: ${e.runtimeType}');
          return true;
        }());
      }
    }
    final online = widget.online;
    return WorldTileProvider(
      local: local,
      fetch: online == null ? null : OfflineMap.worldFetch(online),
    );
  }

  // One picture source per layer and sign-in: a new provider would make the map reload every
  // picture.
  String? _picturesKey;
  StoredTileProvider? _pictures;

  StoredTileProvider? get _pictureLayer {
    final raster = widget.raster;
    final online = widget.online;
    final store = OfflineMap.tileStore;
    if (raster == null || (online == null && store == null)) return null;
    final key = '$raster|${online?.token}|${identityHashCode(store)}';
    if (key != _picturesKey) {
      _picturesKey = key;
      _pictures = StoredTileProvider(
        layer: raster,
        store: store,
        fetch: online == null ? null : OfflineMap.pictureFetch(online),
      );
    }
    return _pictures;
  }

  /// The ground under the map before its tiles arrive: the colour of land in the style, so a
  /// loading map never shows grey squares.
  Color _ground(bool dark) => switch (widget.raster) {
    'satellite' => const Color(0xFF20251C),
    _ => dark ? const Color(0xFF1F1F1F) : const Color(0xFFE0E0E0),
  };

  // Themes are built once; the layer is keyed by brightness so a system light/dark change
  // re-renders the tiles instead of reusing cached ones.
  final _lightTheme = buildMapTheme(dark: false);
  late final _darkTheme = buildMapTheme(dark: true);

  // Built once (and again only when the region or route changes). Rebuilding the options on
  // every frame made flutter_map re-check its constraint and assert on narrow phones.
  late MapOptions _options;

  MapOptions _buildOptions() {
    final r = widget.region;
    final inside = [
      for (final p in widget._route)
        if (r.containsPoint(p.$1, p.$2)) LatLng(p.$1, p.$2),
      for (final p in widget.pins) LatLng(p.$1, p.$2),
      for (final p in widget.fitTo) LatLng(p.$1, p.$2),
    ];
    final c = widget.center;
    final fit = c != null
        ? CameraFit.coordinates(
            coordinates: [LatLng(c.$1, c.$2)],
            maxZoom: 15,
            minZoom: 15,
          )
        : inside.length >= 2
        ? CameraFit.bounds(
            bounds: LatLngBounds.fromPoints(inside),
            padding: const EdgeInsets.all(36),
            maxZoom: 17,
          )
        : inside.length == 1
        ? CameraFit.coordinates(coordinates: inside, maxZoom: 15, minZoom: 15)
        : CameraFit.bounds(bounds: _regionBounds);
    return MapOptions(
      // flutter_map first checks a default camera against the constraint, before the fit below
      // is applied. Its built-in default is a fixed spot far from our area, so give it a start
      // inside the region.
      initialCenter: LatLng(r.centerLat, r.centerLon),
      initialZoom: 12,
      initialCameraFit: fit,
      // The ground colour is painted under the map instead (it follows light and dark).
      backgroundColor: const Color(0x00000000),
      minZoom: widget.online != null ? 1 : r.minZoom.toDouble(),
      maxZoom: 18,
      // Offline, only the centre has to stay in the area: always satisfiable, whatever the
      // screen size. Online the whole world is there.
      cameraConstraint: widget.online != null
          ? const CameraConstraint.unconstrained()
          : CameraConstraint.containCenter(bounds: _regionBounds),
      interactionOptions: InteractionOptions(
        flags: widget.interactive
            ? InteractiveFlag.all & ~InteractiveFlag.rotate
            : InteractiveFlag.none,
      ),
      onTap: (_, point) => widget.onTap?.call(point),
      onPositionChanged: (camera, byUser) =>
          widget.onViewChanged?.call(camera.visibleBounds, byUser),
    );
  }

  @override
  void initState() {
    super.initState();
    _provider = _open();
    _options = _buildOptions();
  }

  @override
  void didUpdateWidget(OfflineMap old) {
    super.didUpdateWidget(old);
    if (old.region.path != widget.region.path ||
        old.online?.token != widget.online?.token ||
        old.allRegions.length != widget.allRegions.length) {
      _provider = _open();
    }
    // Signing in after the map was built (the app restores the sign-in while the tabs are first
    // drawn) frees the camera; signing out holds it inside the files on this phone again.
    if ((old.online == null) != (widget.online == null)) {
      _options = _buildOptions();
    }
  }

  LatLngBounds get _regionBounds => LatLngBounds(
    LatLng(widget.region.minLat, widget.region.minLon),
    LatLng(widget.region.maxLat, widget.region.maxLon),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final r = widget.region;
    final all = [for (final p in widget._route) LatLng(p.$1, p.$2)];
    final isInside = [
      for (final p in widget._route) r.containsPoint(p.$1, p.$2),
    ];
    // Where one piece ends and the next begins, the line must break.
    final breaks = <int>{};
    if (widget.pieces.isNotEmpty) {
      var at = 0;
      for (final p in widget.pieces) {
        at += p.length;
        breaks.add(at);
      }
    }
    final runs = widget.pieces.isEmpty
        ? _runs(all, isInside)
        : [
            for (final run in _runs(all, [
              for (var i = 0; i < all.length; i++) isInside[i],
            ], breaks: breaks))
              run,
          ];
    final inside = [
      for (var i = 0; i < all.length; i++)
        if (isInside[i]) all[i],
    ];

    final content = FutureBuilder<VectorTileProvider>(
      future: _provider,
      builder: (context, snap) {
        if (snap.hasError) {
          return Center(
            child: Text(
              'This map file could not be opened.',
              style: theme.textTheme.bodyMedium,
            ),
          );
        }
        if (!snap.hasData) {
          return const Center(child: WpLoading());
        }
        final pictures = _pictureLayer;
        return Stack(
          children: [
            Positioned.fill(child: ColoredBox(color: _ground(dark))),
            FlutterMap(
              mapController: widget.controller,
              options: _options,
              children: [
                VectorTileLayer(
                  // A new source (signed in, a map file added) needs a fresh layer: the layer
                  // keeps the providers it started with.
                  key: ValueKey(
                    '${dark ? 'dark' : 'light'}|${widget.online != null}|${widget.allRegions.length}',
                  ),
                  theme: dark ? _darkTheme : _lightTheme,
                  tileProviders: TileProviders({'protomaps': snap.data!}),
                  // Map files are already on this phone; tiles from the server are kept a while.
                  fileCacheTtl: widget.online != null
                      ? const Duration(days: 30)
                      : Duration.zero,
                ),
                if (pictures != null)
                  TileLayer(
                    key: ValueKey(_picturesKey),
                    tileProvider: pictures,
                    maxNativeZoom: 16,
                    // Pictures ease in, and the farther-out ones stay until sharper ones arrive.
                    tileDisplay: const TileDisplay.fadeIn(
                      duration: Duration(milliseconds: 220),
                    ),
                    keepBuffer: 3,
                    panBuffer: 1,
                  ),
                if (widget.overlays.isNotEmpty)
                  PolylineLayer(polylines: _overlayLines(theme)),
                if (inside.length >= 2)
                  PolylineLayer(
                    polylines: [
                      for (final run in runs) ...[
                        Polyline(
                          points: run,
                          strokeWidth: 8,
                          color: routeCasing,
                        ),
                        Polyline(
                          points: run,
                          strokeWidth: 4,
                          color: context.wp.route,
                        ),
                      ],
                    ],
                  ),
                if (widget.draft.isNotEmpty) ..._draftLayers(theme),
                if (inside.length >= 2)
                  ListenableBuilder(
                    listenable: widget.cursor ?? _noCursor,
                    builder: (_, _) => MarkerLayer(
                      markers: _markers(all, isInside, inside, theme),
                    ),
                  ),
                if (widget.circles.isNotEmpty)
                  CircleLayer(
                    circles: [
                      for (final (lat, lon, m) in widget.circles)
                        CircleMarker(
                          point: LatLng(lat, lon),
                          radius: m,
                          useRadiusInMeter: true,
                          color: theme.colorScheme.primary.withValues(
                            alpha: 0.16,
                          ),
                          borderColor: theme.colorScheme.primary,
                          borderStrokeWidth: 2,
                        ),
                    ],
                  ),
                if (widget.dashedCircles.isNotEmpty) ...[
                  CircleLayer(
                    circles: [
                      for (final (lat, lon, m) in widget.dashedCircles)
                        CircleMarker(
                          point: LatLng(lat, lon),
                          radius: m,
                          useRadiusInMeter: true,
                          color: theme.colorScheme.primary.withValues(
                            alpha: 0.08,
                          ),
                        ),
                    ],
                  ),
                  // The map package draws no dashed circle edge: the edge is a dashed line.
                  PolylineLayer(
                    polylines: [
                      for (final (lat, lon, m) in widget.dashedCircles)
                        Polyline(
                          points: _ring(lat, lon, m),
                          strokeWidth: 2,
                          color: theme.colorScheme.primary,
                          pattern: StrokePattern.dashed(segments: const [6, 5]),
                        ),
                    ],
                  ),
                ],
                if (widget.pins.isNotEmpty)
                  MarkerLayer(
                    markers: [
                      for (final (lat, lon) in widget.pins)
                        Marker(
                          point: LatLng(lat, lon),
                          width: 40,
                          height: 48,
                          alignment: Alignment.topCenter,
                          child: MapPin(color: theme.colorScheme.primary),
                        ),
                    ],
                  ),
                if (widget.me != null)
                  MarkerLayer(markers: [_meMarker(widget.me!, theme)]),
              ],
            ),
            if (widget.credits)
              Positioned(
                right: 2,
                bottom: widget.attributionBottom - 6,
                child: MapCreditsButton(
                  raster: pictures == null ? null : widget.raster,
                ),
              ),
          ],
        );
      },
    );

    return Semantics(
      label: 'Offline map, ${r.label}',
      child: widget.framed
          ? Container(
              height: widget.height,
              width: double.infinity,
              decoration: BoxDecoration(
                border: Border.all(color: theme.dividerColor),
                borderRadius: BorderRadius.circular(Rad.card),
              ),
              clipBehavior: Clip.antiAlias,
              child: content,
            )
          : SizedBox(
              height: widget.height,
              width: double.infinity,
              child: content,
            ),
    );
  }

  /// The overlays last drawn and their lines: a map that redraws with the same lines (typing in
  /// the search, a sheet opening) does not rebuild hundreds of them.
  List<MapRoute>? _linesFor;
  List<Polyline> _lines = const [];
  bool? _linesDark;

  bool _sameOverlays(List<MapRoute> a, List<MapRoute> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i], y = b[i];
      if (x.id != y.id ||
          x.selected != y.selected ||
          x.style != y.style ||
          !identical(x.points, y.points)) {
        return false;
      }
    }
    return true;
  }

  List<Polyline> _overlayLines(ThemeData theme) {
    final dark = theme.brightness == Brightness.dark;
    final last = _linesFor;
    if (last != null &&
        _linesDark == dark &&
        _sameOverlays(last, widget.overlays)) {
      return _lines;
    }
    _linesFor = widget.overlays;
    _linesDark = dark;
    return _lines = _buildOverlayLines(theme);
  }

  List<Polyline> _buildOverlayLines(ThemeData theme) {
    final lines = <Polyline>[];
    // The heatmap underneath, then your activities, then routes, the selected one on top.
    final ordered = [
      ...widget.overlays.where((o) => o.style == MapLineStyle.heat),
      ...widget.overlays.where((o) => o.style == MapLineStyle.mine),
      ...widget.overlays.where(
        (o) => o.style == MapLineStyle.route && !o.selected,
      ),
      ...widget.overlays.where(
        (o) => o.style == MapLineStyle.route && o.selected,
      ),
    ];
    for (final o in ordered) {
      final pts = [for (final p in o.points) LatLng(p.$1, p.$2)];
      if (pts.length < 2) continue;
      if (o.style == MapLineStyle.heat) {
        lines.add(
          Polyline(
            points: pts,
            strokeWidth: 6,
            color: _heatColour.withValues(alpha: 0.2),
          ),
        );
        continue;
      }
      if (o.style == MapLineStyle.mine) {
        lines.add(
          Polyline(
            points: pts,
            strokeWidth: 2.5,
            color: _mineColour.withValues(alpha: 0.75),
          ),
        );
        continue;
      }
      if (o.selected) {
        lines.add(Polyline(points: pts, strokeWidth: 9, color: routeCasing));
        lines.add(
          Polyline(points: pts, strokeWidth: 5, color: context.wp.route),
        );
      } else {
        // The others thinner, with a thinner casing, so the chosen one leads.
        lines.add(
          Polyline(
            points: pts,
            strokeWidth: 5,
            color: routeCasing.withValues(alpha: 0.8),
          ),
        );
        lines.add(
          Polyline(
            points: pts,
            strokeWidth: 3,
            color: context.wp.route.withValues(alpha: 0.85),
          ),
        );
      }
    }
    return lines;
  }

  List<Widget> _draftLayers(ThemeData theme) {
    final pts = [for (final p in widget.draft) LatLng(p.$1, p.$2)];
    return [
      if (pts.length >= 2)
        PolylineLayer(
          polylines: [
            Polyline(points: pts, strokeWidth: 8, color: routeCasing),
            Polyline(
              points: pts,
              strokeWidth: 4,
              color: context.wp.route,
              pattern: StrokePattern.dashed(segments: const [10, 6]),
            ),
          ],
        ),
      MarkerLayer(
        markers: [
          for (var i = 0; i < pts.length; i++)
            Marker(
              point: pts[i],
              width: 18,
              height: 18,
              child: Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: i == 0 ? context.wp.route : theme.colorScheme.surface,
                  border: Border.all(color: context.wp.route, width: 3),
                ),
              ),
            ),
        ],
      ),
    ];
  }

  Marker _meMarker((double, double) p, ThemeData theme) => Marker(
    point: LatLng(p.$1, p.$2),
    width: 22,
    height: 22,
    child: Container(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: theme.colorScheme.onSurface,
        border: Border.all(color: theme.colorScheme.surface, width: 3),
      ),
    ),
  );

  /// Contiguous stretches of the route that lie inside the map, so a point far away never
  /// draws a long line across the map.
  List<List<LatLng>> _runs(
    List<LatLng> all,
    List<bool> isInside, {
    Set<int> breaks = const {},
  }) {
    final runs = <List<LatLng>>[];
    var cur = <LatLng>[];
    for (var i = 0; i < all.length; i++) {
      if (breaks.contains(i) && cur.isNotEmpty) {
        if (cur.length >= 2) runs.add(cur);
        cur = <LatLng>[];
      }
      if (isInside[i]) {
        cur.add(all[i]);
      } else if (cur.isNotEmpty) {
        if (cur.length >= 2) runs.add(cur);
        cur = <LatLng>[];
      }
    }
    if (cur.length >= 2) runs.add(cur);
    return runs;
  }

  List<Marker> _markers(
    List<LatLng> all,
    List<bool> isInside,
    List<LatLng> inside,
    ThemeData theme,
  ) {
    Marker dot(LatLng p, Color fill, {bool ring = false}) => Marker(
      point: p,
      width: 16,
      height: 16,
      child: Container(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: ring ? Colors.transparent : fill,
          border: Border.all(
            color: ring ? fill : theme.colorScheme.surface,
            width: ring ? 3 : 2,
          ),
        ),
      ),
    );

    final markers = [
      dot(inside.first, theme.colorScheme.onSurface),
      dot(inside.last, context.wp.route, ring: true),
    ];
    final f = widget.cursor?.value;
    if (f != null && all.length > 1) {
      final i = (f * (all.length - 1)).round().clamp(0, all.length - 1);
      if (isInside[i]) markers.add(dot(all[i], theme.colorScheme.onSurface));
    }
    return markers;
  }
}

/// A small, quiet ⓘ in the map's corner; tapped, it shows the map's full credits (OpenStreetMap's
/// attribution guidelines allow this on small screens).
class MapCreditsButton extends StatelessWidget {
  const MapCreditsButton({super.key, this.raster});
  final String? raster;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Semantics(
      button: true,
      label: 'Map credits',
      child: InkResponse(
        radius: 22,
        onTap: () => showWpSheet<void>(
          context,
          builder: (c) => SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Map credits', style: Theme.of(c).textTheme.titleLarge),
                  const SizedBox(height: Sp.m),
                  for (final (title, text) in mapCredits(raster)) ...[
                    Text(title, style: Theme.of(c).textTheme.titleSmall),
                    const SizedBox(height: Sp.xs),
                    Text(text, style: Theme.of(c).textTheme.bodyMedium),
                    const SizedBox(height: Sp.m),
                  ],
                ],
              ),
            ),
          ),
        ),
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: t.colorScheme.surface.withValues(alpha: 0.85),
              ),
              child: Icon(
                WpIcons.info,
                size: 16,
                color: t.colorScheme.onSurface.withValues(alpha: 0.7),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A dropped pin: a filled marker whose tip is the exact spot (at the bottom centre).
class MapPin extends StatelessWidget {
  const MapPin({
    super.key,
    required this.color,
    this.size = 40,
    this.lifted = false,
  });
  final Color color;
  final double size;

  /// Raised while the map moves under it, with its shadow left on the spot.
  final bool lifted;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      width: size,
      height: size * 1.2,
      child: Stack(
        alignment: Alignment.bottomCenter,
        children: [
          Container(
            width: lifted ? 10 : 6,
            height: lifted ? 4 : 3,
            decoration: BoxDecoration(
              color: const Color(0x55000000),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
          AnimatedPadding(
            // With "reduce motion" on, the pin jumps up instead of gliding.
            duration: WpMotion.of(context, const Duration(milliseconds: 140)),
            padding: EdgeInsets.only(bottom: lifted ? 10 : 0),
            child: CustomPaint(
              size: Size(size * 0.7, size),
              painter: _PinPainter(
                color,
                Theme.of(context).colorScheme.surface,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _PinPainter extends CustomPainter {
  _PinPainter(this.color, this.hole);
  final Color color, hole;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height, r = w / 2;
    final p = ui.Path()
      ..moveTo(w / 2, h)
      ..cubicTo(w * 0.32, h * 0.72, 0, h * 0.55, 0, r)
      ..arcToPoint(Offset(w, r), radius: Radius.circular(r))
      ..cubicTo(w, h * 0.55, w * 0.68, h * 0.72, w / 2, h)
      ..close();
    canvas.drawShadow(p, const Color(0xFF000000), 3, false);
    canvas.drawPath(p, Paint()..color = color);
    canvas.drawCircle(Offset(w / 2, r), r * 0.38, Paint()..color = hole);
  }

  @override
  bool shouldRepaint(covariant _PinPainter old) =>
      old.color != color || old.hole != hole;
}

/// Points around a circle of [m] metres, closed, for drawing its edge as a line.
List<LatLng> _ring(double lat, double lon, double m) {
  const n = 72;
  const dist = Distance();
  return [
    for (var i = 0; i <= n; i++) dist.offset(LatLng(lat, lon), m, i * 360 / n),
  ];
}
