import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'backend.dart';
import 'deps.dart';
import 'design/components.dart';
import 'design/motion.dart';
import 'design/wp_controls.dart';
import 'design/wp_haptics.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_press.dart';
import 'diagnostics.dart';
import 'format.dart';
import 'map_regions.dart';
import 'media_widgets.dart';
import 'models.dart';
import 'post_media.dart';
import 'privacy_zones.dart' show privateRoute;
import 'social_service.dart';
import 'theme.dart';
import 'track_map.dart';
import 'world_tiles.dart';

/// Route and map (docs/design/wireframes/photos-video.html, section 4): what a shared activity
/// shows of its route, with a live preview of the post at the top that redraws on every choice.
class RouteAndMapPage extends StatefulWidget {
  const RouteAndMapPage({
    super.key,
    required this.deps,
    required this.item,
    this.unsaved,
    this.name,
  });

  /// The name typed so far, for an activity not saved yet.
  final String? name;
  final AppDeps deps;
  final LogItem item;

  /// For an activity not saved yet (the finish screen): its photos and choice so far. Done then
  /// returns the new [ActivityExtras] instead of saving or sharing anything.
  final ActivityExtras? unsaved;

  @override
  State<RouteAndMapPage> createState() => _RouteAndMapPageState();
}

class _RouteAndMapPageState extends State<RouteAndMapPage> {
  AppDeps get _d => widget.deps;
  late ActivityExtras _x = widget.unsaved ?? _d.extras.of(widget.item.id);
  late RouteShow _show =
      _x.isEmpty || (widget.unsaved != null && _x.show == const RouteShow())
      ? _d.extras.defaultShow(widget.item.summary.sport)
      : _x.show;
  bool _busy = false;
  List<(double, double)> get _track => widget.item.summary.track;
  late List<List<(double, double)>> _route =
      _d.privacy.isReadyFor(widget.item.id, _track)
      ? _d.privacy.apply(_track, widget.item.id)
      : const [];

  @override
  void initState() {
    super.initState();
    Future.wait([
      _d.extras.load(),
      _d.privacy.readyFor(widget.item.id, _track),
    ]).then((_) {
      if (!mounted) return;
      setState(() {
        if (widget.unsaved == null) {
          _x = _d.extras.of(widget.item.id);
          if (!_x.isEmpty) _show = _x.show;
        }
        // Shown only once the places and this activity's circles are known (fail closed;
        // second review of ADR 0031, #4).
        _route = _d.privacy.isReadyFor(widget.item.id, _track)
            ? _d.privacy.apply(_track, widget.item.id)
            : const [];
      });
    });
  }

  bool get _hasPhotos => _x.media.isNotEmpty;
  bool get _hasRoute => _route.isNotEmpty;

  void _set(RouteShow s) {
    if (s == _show) return;
    WpHaptics.play(WpHaptic.select);
    setState(() => _show = s);
  }

  Future<void> _done() async {
    if (_busy) return;
    setState(() => _busy = true);
    WpHaptics.play(WpHaptic.confirm);
    var maps = const <LocalMedia>[];
    var mapsStamp = '';
    final ready = _d.privacy.isReadyFor(widget.item.id, _track);
    if (_show.kind == RouteShowKind.map && _hasRoute && ready) {
      // One set of circles gives both the route drawn and its stamp, so a change to the places
      // while this page is open never stamps a picture with circles it was not drawn with
      // (review of 5ff2cab, 1).
      final ac = await _d.privacy.circlesFor(widget.item.id, _track);
      if (!mounted) return;
      final route = ac == null
          ? const <List<(double, double)>>[]
          : privateRoute(_track, circles: ac, maxPoints: 400);
      try {
        if (route.isNotEmpty) maps = await renderMapPictures(context, _d, route, _show.style);
        mapsStamp = maps.isEmpty ? '' : ac!.stamp;
      } on BackendError catch (e) {
        AppLog.add('map picture', e);
      }
      if (!mounted) return;
      if (maps.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'No map of this area is on this phone yet, so the post shows the route alone.',
            ),
          ),
        );
      }
    }
    // The same pictures with the larger circles of a post anyone can read, so such a post can
    // carry them too (ADR 0032 follow-up). Drawn only with circles that are known; without, such
    // a post goes without its map pictures, as before (fail closed).
    var publicMaps = const <LocalMedia>[];
    var publicStamp = '';
    if (maps.isNotEmpty && mounted) {
      final pc = await _d.privacy.circlesFor(
        widget.item.id,
        _track,
        use: 'public',
        minM: SharedActivity.hiddenEnds,
      );
      if (pc != null && mounted) {
        final route = privateRoute(_track, circles: pc, maxPoints: SharedActivity.maxPoints);
        try {
          if (route.isNotEmpty) {
            publicMaps = await renderMapPictures(context, _d, route, _show.style);
          }
          publicStamp = publicMaps.isEmpty ? '' : pc.stamp;
        } on BackendError catch (e) {
          AppLog.add('map picture', e);
        }
      }
      if (!mounted) return;
    }
    final x = _x.copyWith(
      show: _show,
      maps: maps,
      mapsStamp: mapsStamp,
      publicMaps: publicMaps,
      publicMapsStamp: publicStamp,
    );
    if (widget.unsaved != null) {
      if (mounted) Navigator.of(context).pop(x);
      return;
    }
    await _d.extras.put(widget.item.id, x, sport: widget.item.summary.sport);
    // Already shared: the post updates with the new choice.
    final a = _d.social.audienceOf(widget.item.id);
    if (a != Audience.onlyYou) {
      try {
        await _d.social.share(widget.item, a);
      } on SocialException catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Saved here. The post did not update yet: ${e.message}',
              ),
            ),
          );
        }
      }
    }
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final s = widget.item.summary;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const WpTopBar(title: 'Route and map'),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, Sp.l),
                    children: [
                      _Preview(
                        name: widget.name,
                        deps: _d,
                        summary: s,
                        route: _route,
                        show: _show,
                        extras: _x,
                      ),
                      const SizedBox(height: Sp.l),
                      Semantics(
                        container: true,
                        label: 'The post shows',
                        child: Row(
                          children: [
                            Expanded(
                              child: _ShowTile(
                                label: 'With map',
                                on: _show.kind == RouteShowKind.map,
                                enabled: _hasRoute,
                                onTap: () => _set(
                                  _show.copyWith(kind: RouteShowKind.map),
                                ),
                                child: _MiniMap(
                                  route: _route,
                                  style: _show.style,
                                ),
                              ),
                            ),
                            const SizedBox(width: Sp.s),
                            Expanded(
                              child: _ShowTile(
                                label: 'Route only',
                                on: _show.kind == RouteShowKind.route,
                                enabled: _hasRoute,
                                onTap: () => _set(
                                  _show.copyWith(kind: RouteShowKind.route),
                                ),
                                child: TrackThumb(
                                  const [],
                                  segments: _route,
                                  height: null,
                                  framed: false,
                                ),
                              ),
                            ),
                            const SizedBox(width: Sp.s),
                            Expanded(
                              child: _ShowTile(
                                label: 'No route',
                                on: _show.kind == RouteShowKind.none,
                                onTap: () => _set(
                                  _show.copyWith(kind: RouteShowKind.none),
                                ),
                                child: Icon(WpIcons.chart, color: c.inkMuted),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (!_hasRoute && s.track.length > 1) ...[
                        const SizedBox(height: Sp.s),
                        Text(
                          'With your privacy zones and hidden start and end, nothing of this route is left to show.',
                          style: t.textTheme.bodySmall,
                        ),
                      ],
                      const SizedBox(height: Sp.l),
                      const WpGroupLabel('Map style'),
                      Row(
                        children: [
                          for (final (i, st)
                              in MapStyleChoice.values.indexed) ...[
                            if (i > 0) const SizedBox(width: Sp.s),
                            Expanded(
                              child: _StyleTile(
                                style: st,
                                on: _show.style == st,
                                enabled:
                                    _show.kind == RouteShowKind.map &&
                                    (st == MapStyleChoice.standard ||
                                        _d.onlineMaps != null),
                                onTap: () => _set(_show.copyWith(style: st)),
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (_show.kind == RouteShowKind.map &&
                          _d.onlineMaps == null) ...[
                        const SizedBox(height: Sp.xs),
                        Text(
                          'Terrain and Satellite need you to be signed in.',
                          style: t.textTheme.bodySmall,
                        ),
                      ],
                      const SizedBox(height: Sp.l),
                      const WpGroupLabel('First in the post'),
                      WpSegmented<bool>(
                        pill: true,
                        segments: const [
                          WpSegment(false, 'Map first'),
                          WpSegment(true, 'Photo first'),
                        ],
                        disabled: {
                          if (_show.kind == RouteShowKind.none || !_hasRoute)
                            false,
                          if (!_hasPhotos) true,
                        },
                        selected: _show.effectivePhotoFirst && _hasPhotos,
                        // The control plays its own tick.
                        onChanged: (v) => setState(
                          () => _show = _show.copyWith(photoFirst: v),
                        ),
                      ),
                      if (!_hasPhotos) ...[
                        const SizedBox(height: Sp.xs),
                        Text(
                          'Add photos to the activity to put one first.',
                          style: t.textTheme.bodySmall,
                        ),
                      ],
                      const SizedBox(height: Sp.l),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(WpIcons.lock, size: 16, color: c.primary),
                          const SizedBox(width: Sp.s),
                          Expanded(
                            child: Text(
                              'The start and end are always hidden (${_d.privacy.endsM.round()} m), and so are your privacy zones, in the preview too. People who see the post get a picture of the map, never the map data.',
                              style: t.textTheme.bodySmall,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
                  child: WpButton.primary(
                    onPressed: _busy ? null : _done,
                    haptic: null,
                    child: _busy
                        ? const WpSpinner(size: 20)
                        : const Text('Done'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The post as people will see it, redrawn on every choice (with a short cross-fade).
class _Preview extends StatelessWidget {
  const _Preview({
    this.name,
    required this.deps,
    required this.summary,
    required this.route,
    required this.show,
    required this.extras,
  });
  final AppDeps deps;
  final ActivitySummary summary;
  final List<List<(double, double)>> route;
  final RouteShow show;
  final ActivityExtras extras;
  final String? name;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final title = (name ?? summary.name).trim().isNotEmpty
        ? (name ?? summary.name).trim()
        : sportLabelForKey(summary.sport);
    final c = context.wp;
    final imp = deps.settings.imperial;
    final photoFirst = show.effectivePhotoFirst && extras.media.isNotEmpty;
    final Widget media;
    final count =
        extras.media.length +
        (show.kind == RouteShowKind.none || route.isEmpty ? 0 : 1);
    if (photoFirst || show.kind == RouteShowKind.none || route.isEmpty) {
      media = extras.media.isEmpty
          ? Container(
              color: c.surfaceAlt,
              alignment: Alignment.center,
              child: Text('Stats only', style: t.textTheme.bodySmall),
            )
          : MediaPicture(
              deps: deps,
              slot: MediaSlot.local(extras.media.first),
              poster: true,
            );
    } else if (show.kind == RouteShowKind.route) {
      media = TrackThumb(
        const [],
        segments: route,
        height: null,
        framed: false,
      );
    } else {
      media = RouteMapView(deps: deps, route: route, style: show.style);
    }
    return Semantics(
      label: 'Preview of your post',
      child: WpCard(
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Sp.m, Sp.m, Sp.m, Sp.s),
              child: Row(
                children: [
                  SportBadge(summary.sport, size: 28),
                  const SizedBox(width: Sp.s),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.textTheme.titleSmall,
                        ),
                        Text(
                          '${distance(summary.distanceM, imp)} · ${clock(summary.movingS)}',
                          style: t.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            AspectRatio(
              aspectRatio: 2,
              child: AnimatedSwitcher(
                duration: WpMotion.of(
                  context,
                  const Duration(milliseconds: 250),
                ),
                child: KeyedSubtree(
                  key: ValueKey('${show.kind}|${show.style}|$photoFirst'),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      media,
                      if (count > 1)
                        Positioned(
                          top: Sp.s,
                          right: Sp.s,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0x80000000),
                              borderRadius: BorderRadius.circular(Rad.pill),
                            ),
                            child: Text(
                              '1 / $count',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                fontFeatures: wpTabular,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (count > 1)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: Sp.s),
                child: PageDots(
                  count: count,
                  on: 0,
                  color: c.primary,
                  off: c.contour,
                ),
              )
            else
              const SizedBox(height: Sp.s),
          ],
        ),
      ),
    );
  }
}

/// The route on a map in the chosen style, still (not interactive).
class RouteMapView extends StatelessWidget {
  const RouteMapView({
    super.key,
    required this.deps,
    required this.route,
    required this.style,
    this.attributionBottom = 2,
  });
  final AppDeps deps;
  final List<List<(double, double)>> route;
  final MapStyleChoice style;
  final double attributionBottom;

  @override
  Widget build(BuildContext context) {
    final flat = [for (final p in route) ...p];
    final region =
        regionFor(deps.maps.regions, flat) ??
        (deps.onlineMaps != null ? worldRegion : null);
    if (region == null) {
      return TrackThumb(const [], segments: route, height: null, framed: false);
    }
    return OfflineMap(
      key: ValueKey('${style.name}|${route.length}'),
      region: region,
      pieces: route,
      height: null,
      interactive: false,
      framed: false,
      online: deps.onlineMaps,
      allRegions: deps.maps.regions,
      raster: style.raster,
      attributionBottom: attributionBottom,
    );
  }
}

class _ShowTile extends StatelessWidget {
  const _ShowTile({
    required this.label,
    required this.on,
    required this.onTap,
    required this.child,
    this.enabled = true,
  });
  final String label;
  final bool on, enabled;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Semantics(
      container: true,
      excludeSemantics: true,
      onTap: enabled ? onTap : null,
      inMutuallyExclusiveGroup: true,
      checked: on,
      enabled: enabled,
      button: true,
      label: label,
      child: Opacity(
        opacity: enabled ? 1 : 0.4,
        child: WpPress(
          onTap: enabled ? onTap : null,
          child: AnimatedContainer(
            duration: WpMotion.of(context, const Duration(milliseconds: 160)),
            padding: const EdgeInsets.all(5),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(Rad.inner + 2),
              border: Border.all(
                color: on ? c.primary : c.contour,
                width: on ? 2 : 1,
              ),
            ),
            child: Column(
              children: [
                AspectRatio(
                  aspectRatio: 2,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(Rad.inner - 3),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ColoredBox(
                          color: c.surfaceAlt,
                          child: Center(child: child),
                        ),
                        if (on)
                          Positioned(
                            top: 4,
                            right: 4,
                            child: _Tick(color: c.primary),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: on ? c.primary : c.ink,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A filled circle with the check cut out of it.
class _Tick extends StatelessWidget {
  const _Tick({required this.color});
  final Color color;
  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: const Size.square(16), painter: _TickPainter(color));
}

class _TickPainter extends CustomPainter {
  _TickPainter(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final r = size.width / 2;
    canvas.saveLayer(Offset.zero & size, Paint());
    canvas.drawCircle(Offset(r, r), r, Paint()..color = color);
    final p = ui.Path()
      ..moveTo(size.width * 0.27, size.height * 0.53)
      ..lineTo(size.width * 0.43, size.height * 0.68)
      ..lineTo(size.width * 0.74, size.height * 0.36);
    canvas.drawPath(
      p,
      Paint()
        ..blendMode = BlendMode.clear
        ..style = PaintingStyle.stroke
        ..strokeWidth = size.width * 0.13
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _TickPainter old) => old.color != color;
}

class _MiniMap extends StatelessWidget {
  const _MiniMap({required this.route, required this.style});
  final List<List<(double, double)>> route;
  final MapStyleChoice style;
  @override
  Widget build(BuildContext context) => _StyleArt(style: style, route: route);
}

class _StyleTile extends StatelessWidget {
  const _StyleTile({
    required this.style,
    required this.on,
    required this.onTap,
    required this.enabled,
  });
  final MapStyleChoice style;
  final bool on, enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Semantics(
      container: true,
      excludeSemantics: true,
      onTap: enabled ? onTap : null,
      inMutuallyExclusiveGroup: true,
      checked: on,
      enabled: enabled,
      button: true,
      label: 'Map style ${style.label}',
      child: Opacity(
        opacity: enabled ? 1 : 0.35,
        child: WpPress(
          onTap: enabled ? onTap : null,
          child: Column(
            children: [
              AnimatedContainer(
                duration: WpMotion.of(
                  context,
                  const Duration(milliseconds: 160),
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(Rad.inner),
                  border: Border.all(
                    color: on && enabled ? c.primary : Colors.transparent,
                    width: 2,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(Rad.inner - 2),
                  child: AspectRatio(
                    aspectRatio: 2,
                    child: _StyleArt(style: style),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                style.label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: on && enabled ? c.primary : c.inkMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A small drawing of each map style (not a real map), so the choice is clear at a glance.
class _StyleArt extends StatelessWidget {
  const _StyleArt({required this.style, this.route = const []});
  final MapStyleChoice style;
  final List<List<(double, double)>> route;
  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _StylePainter(
      style,
      Theme.of(context).brightness == Brightness.dark,
      context.wp.route,
    ),
    child: const SizedBox.expand(),
  );
}

class _StylePainter extends CustomPainter {
  _StylePainter(this.style, this.dark, this.route);
  final MapStyleChoice style;
  final bool dark;
  final Color route;

  @override
  void paint(Canvas canvas, Size s) {
    final land = switch (style) {
      MapStyleChoice.standard =>
        dark ? const Color(0xFF23271F) : const Color(0xFFEAE6D8),
      MapStyleChoice.terrain =>
        dark ? const Color(0xFF1F241E) : const Color(0xFFE9E3D2),
      MapStyleChoice.satellite => const Color(0xFF4B5A3E),
    };
    canvas.drawRect(Offset.zero & s, Paint()..color = land);
    final water = Paint()
      ..color = style == MapStyleChoice.satellite
          ? const Color(0xFF2F4A57)
          : (dark ? const Color(0xFF1E3440) : const Color(0xFFB9D3DE));
    canvas.drawPath(
      ui.Path()
        ..moveTo(0, s.height * 0.8)
        ..quadraticBezierTo(
          s.width * 0.5,
          s.height * 0.65,
          s.width,
          s.height * 0.82,
        )
        ..lineTo(s.width, s.height)
        ..lineTo(0, s.height)
        ..close(),
      water,
    );
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    switch (style) {
      case MapStyleChoice.standard:
        line
          ..color = dark ? const Color(0xFF3A4036) : Colors.white
          ..strokeWidth = 2.5;
        canvas.drawLine(
          Offset(0, s.height * 0.35),
          Offset(s.width, s.height * 0.35),
          line,
        );
        canvas.drawLine(
          Offset(s.width * 0.3, 0),
          Offset(s.width * 0.3, s.height),
          line,
        );
        canvas.drawLine(
          Offset(s.width * 0.7, 0),
          Offset(s.width * 0.75, s.height),
          line,
        );
      case MapStyleChoice.terrain:
        line.color = dark ? const Color(0xFF3E463B) : const Color(0xFFC9BE9F);
        for (var i = 1; i < 6; i++) {
          final y = s.height * i / 6;
          canvas.drawPath(
            ui.Path()
              ..moveTo(0, y)
              ..quadraticBezierTo(
                s.width * 0.4,
                y - s.height * 0.12,
                s.width,
                y + s.height * 0.05,
              ),
            line,
          );
        }
      case MapStyleChoice.satellite:
        canvas.drawRect(
          Rect.fromLTWH(0, 0, s.width * 0.38, s.height * 0.5),
          Paint()..color = const Color(0xFF5E6B47),
        );
        canvas.drawRect(
          Rect.fromLTWH(
            s.width * 0.6,
            s.height * 0.1,
            s.width * 0.4,
            s.height * 0.45,
          ),
          Paint()..color = const Color(0xFF3E4D35),
        );
    }
    canvas.drawPath(
      ui.Path()
        ..moveTo(s.width * 0.12, s.height * 0.7)
        ..cubicTo(
          s.width * 0.3,
          s.height * 0.1,
          s.width * 0.55,
          s.height * 0.2,
          s.width * 0.6,
          s.height * 0.45,
        )
        ..quadraticBezierTo(
          s.width * 0.75,
          s.height * 0.75,
          s.width * 0.9,
          s.height * 0.25,
        ),
      Paint()
        ..color = route
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _StylePainter old) =>
      old.style != style || old.dark != dark;
}

/// Draws the route on the map in [style] off screen, once in light and once in dark, and keeps
/// each as a JPEG to send (people who see the post get only these pictures, never the map data
/// or the route's exact points beyond what the post already has). Returns an empty list when
/// there is no map of the area.
Future<List<LocalMedia>> renderMapPictures(
  BuildContext context,
  AppDeps deps,
  List<List<(double, double)>> route,
  MapStyleChoice style,
) async {
  final flat = [for (final p in route) ...p];
  final region =
      regionFor(deps.maps.regions, flat) ??
      (deps.onlineMaps != null ? worldRegion : null);
  if (region == null || flat.length < 2) return const [];
  final overlay = Overlay.of(context, rootOverlay: true);
  final out = <LocalMedia>[];
  for (final dark in [false, true]) {
    final key = GlobalKey();
    final colors = dark ? WaypointColors.dark : WaypointColors.light;
    final entry = OverlayEntry(
      builder: (_) => Positioned(
        left: -4000,
        top: 0,
        width: 480,
        height: 360,
        child: IgnorePointer(
          child: Theme(
            data: buildTheme(colors, dark ? Brightness.dark : Brightness.light),
            child: RepaintBoundary(
              key: key,
              child: SizedBox(
                width: 480,
                height: 360,
                child: RouteMapView(deps: deps, route: route, style: style),
              ),
            ),
          ),
        ),
      ),
    );
    overlay.insert(entry);
    try {
      final png = await _settledPicture(key);
      if (png != null) out.add(await deps.mediaNative.fromImage(png));
    } finally {
      entry.remove();
    }
  }
  return out;
}

/// Captures [key] once the map has drawn: the picture has map detail (not one flat colour)
/// and two looks in a row match. Gives up after about 12 seconds and returns null, so a post
/// never carries a map picture with no map in it.
Future<Uint8List?> _settledPicture(GlobalKey key) async {
  int? lastSig;
  for (var i = 0; i < 24; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final b = key.currentContext?.findRenderObject();
    if (b is! RenderRepaintBoundary || b.debugNeedsPaint) continue;
    final probe = await b.toImage(pixelRatio: 0.5);
    final raw = await probe.toByteData(format: ui.ImageByteFormat.rawRgba);
    probe.dispose();
    if (raw == null) continue;
    final (colours, sig) = _look(raw);
    // A blank map is one or two colours (the background and the route).
    if (colours < 24) {
      lastSig = null;
      continue;
    }
    if (sig == lastSig) {
      final img = await b.toImage(pixelRatio: 2.5);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      return data?.buffer.asUint8List();
    }
    lastSig = sig;
  }
  return null;
}

/// How many distinct colours a picture has (sampled), and a fingerprint of it.
(int, int) _look(ByteData raw) {
  final n = raw.lengthInBytes ~/ 4;
  final seen = <int>{};
  var sig = 17;
  final step = (n / 997).ceil().clamp(1, n);
  for (var p = 0; p < n; p += step) {
    final v = raw.getUint32(p * 4);
    // Near colours count as one (anti-aliased edges of the route).
    seen.add(v & 0xF0F0F0F0);
    sig = (sig * 31 + v) & 0x3fffffff;
  }
  return (seen.length, sig);
}
