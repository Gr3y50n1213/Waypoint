import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import 'backend.dart';
import 'deps.dart';
import 'design/components.dart';
import 'design/motion.dart';
import 'design/wp_controls.dart';
import 'design/wp_haptics.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'map_regions.dart';
import 'privacy_zones.dart';
import 'theme.dart';
import 'track_map.dart';
import 'world_tiles.dart';
import 'design/wp_loading.dart';

/// A spot chosen on the map, with a size when the pin marks an area (a privacy zone).
class DroppedPin {
  const DroppedPin(this.lat, this.lon, {this.radiusM});
  final double lat, lon;
  final double? radiusM;
}

/// Dropping a pin: the pin stays in the middle and you move the map under it (or long-press a
/// spot to jump there). The pin lifts while the map moves and settles with a tick. For an area,
/// a circle shows its size and a slider changes it.
class PinPickerPage extends StatefulWidget {
  const PinPickerPage({
    super.key,
    required this.deps,
    required this.title,
    this.initial,
    this.radiusM,
    this.confirm = 'Use this spot',
    this.hint = 'Move the map to put the pin on the spot.',
  });

  final AppDeps deps;
  final String title;
  final (double, double)? initial;

  /// Set to choose an area of this size (a privacy zone); null for a single spot.
  final double? radiusM;
  final String confirm;
  final String hint;

  @override
  State<PinPickerPage> createState() => _PinPickerPageState();
}

class _PinPickerPageState extends State<PinPickerPage> {
  final _map = MapController();
  (double, double)? _start;
  (double, double)? _centre;
  bool _moving = false;
  bool _locating = false;
  late double? _radius = widget.radiusM;
  bool _ready = false;

  AppDeps get _d => widget.deps;

  @override
  void initState() {
    super.initState();
    _begin();
  }

  Future<void> _begin() async {
    var at = widget.initial;
    if (at == null) {
      try {
        final l = await _d.backend.lastLocation();
        if (l != null) at = (l.lat, l.lon);
      } on BackendError {
        // No location: start from the map on this phone.
      }
    }
    if (at == null && _d.maps.regions.isNotEmpty) {
      final r = _d.maps.regions.first;
      at = (r.centerLat, r.centerLon);
    }
    if (!mounted) return;
    setState(() {
      _start = at;
      _centre = at;
      _ready = true;
    });
  }

  MapRegion? get _region {
    final s = _start;
    if (s == null) return _d.onlineMaps != null ? worldRegion : null;
    return regionFor(_d.maps.regions, [s]) ??
        (_d.onlineMaps != null
            ? worldRegion
            : (_d.maps.regions.isEmpty ? null : _d.maps.regions.first));
  }

  void _viewChanged(LatLngBounds b, bool byUser) {
    final c = b.center;
    setState(() {
      _centre = (c.latitude, c.longitude);
      if (byUser && !_moving) _moving = true;
    });
    _settle?.cancel();
    _settle = Timer(const Duration(milliseconds: 160), () {
      if (!mounted || !_moving) return;
      WpHaptics.play(WpHaptic.threshold);
      setState(() => _moving = false);
    });
  }

  Timer? _settle;

  @override
  void dispose() {
    _settle?.cancel();
    super.dispose();
  }

  Future<void> _here() async {
    WpHaptics.play(WpHaptic.tap);
    setState(() => _locating = true);
    try {
      final l =
          await _d.backend.freshLocation() ?? await _d.backend.lastLocation();
      if (!mounted) return;
      if (l == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Your location is not known right now.'),
          ),
        );
      } else {
        _map.move(
          LatLng(l.lat, l.lon),
          _map.camera.zoom < 14 ? 15 : _map.camera.zoom,
        );
      }
    } on BackendError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not find you: ${e.message}')),
        );
      }
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  void _done() {
    final c = _centre;
    if (c == null) return;
    WpHaptics.play(WpHaptic.success);
    Navigator.of(context).pop(DroppedPin(c.$1, c.$2, radiusM: _radius));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final region = _region;
    final centre = _centre;
    final zone = _radius != null;
    return Scaffold(
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            WpTopBar(title: widget.title),
            Expanded(
              child: !_ready
                  ? const Center(child: WpLoading())
                  : region == null
                  ? Padding(
                      padding: const EdgeInsets.all(Sp.l),
                      child: EmptyState(
                        'There is no map on this phone yet. Go online, or download a map from Maps, to drop a pin.',
                        icon: WpIcons.map,
                      ),
                    )
                  : Stack(
                      children: [
                        Positioned.fill(
                          child: OfflineMap(
                            region: region,
                            controller: _map,
                            center: _start,
                            height: null,
                            framed: false,
                            online: _d.onlineMaps,
                            allRegions: _d.maps.regions,
                            onViewChanged: _viewChanged,
                            onTap: null,
                            circles: zone && centre != null
                                ? [(centre.$1, centre.$2, _radius!)]
                                : const [],
                          ),
                        ),
                        // The pin's tip is the middle of the map.
                        IgnorePointer(
                          child: Center(
                            child: Transform.translate(
                              offset: const Offset(0, -24),
                              child: MapPin(color: c.primary, lifted: _moving),
                            ),
                          ),
                        ),
                        Positioned(
                          right: Sp.m,
                          bottom: Sp.xl,
                          child: Material(
                            color: c.surface,
                            shape: CircleBorder(
                              side: BorderSide(color: c.contour),
                            ),
                            child: WpPlainIconButton(
                              tooltip: 'Go to my location',
                              onPressed: _locating ? null : _here,
                              icon: _locating
                                  ? const WpSpinner(size: 18)
                                  : const Icon(WpIcons.myLocation),
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
            Container(
              decoration: BoxDecoration(
                color: c.surface,
                border: Border(top: BorderSide(color: c.contour)),
              ),
              padding: const EdgeInsets.fromLTRB(Sp.l, Sp.m, Sp.l, Sp.l),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AnimatedSwitcher(
                    duration: WpMotion.of(
                      context,
                      const Duration(milliseconds: 180),
                    ),
                    child: Text(
                      _moving ? 'Let go to drop the pin.' : widget.hint,
                      key: ValueKey(_moving),
                      style: t.textTheme.bodySmall,
                    ),
                  ),
                  if (zone) ...[
                    const SizedBox(height: Sp.s),
                    Row(
                      children: [
                        Text('Size', style: t.textTheme.titleSmall),
                        Expanded(
                          child: WpSlider(
                            value: _radius!,
                            min: zoneMinM,
                            max: zoneMaxM,
                            divisions: ((zoneMaxM - zoneMinM) / zoneStepM)
                                .round(),
                            label: '${_radius!.round()} m',
                            semanticFormatterCallback: (v) =>
                                '${v.round()} metres across ${(v * 2).round()}',
                            onChanged: (v) {
                              if (v != _radius) WpHaptics.play(WpHaptic.select);
                              setState(() => _radius = v);
                            },
                          ),
                        ),
                        SizedBox(
                          width: 64,
                          child: Text(
                            '${_radius!.round()} m',
                            textAlign: TextAlign.end,
                            style: t.textTheme.titleSmall,
                          ),
                        ),
                      ],
                    ),
                    Text(
                      'When you save, the circle moves a little at random, so its middle never shows where your pin was.',
                      style: t.textTheme.bodySmall,
                    ),
                  ],
                  const SizedBox(height: Sp.m),
                  WpButton.primary(
                    onPressed: centre == null || _moving ? null : _done,
                    haptic: null,
                    child: Text(widget.confirm),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Opens the phone's maps app at a spot (for directions to a meeting point). Only that spot and
/// its label go to the other app, and only when you tap. False if no app could open it.
Future<bool> openInMapsApp(double lat, double lon, String label) async {
  try {
    return await const MethodChannel('org.waypoint/native').invokeMethod<bool>(
          'openGeo',
          {'lat': lat, 'lon': lon, 'label': label},
        ) ??
        false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}
