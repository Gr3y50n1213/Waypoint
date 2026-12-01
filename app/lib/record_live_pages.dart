import 'route_follow.dart';
import 'calories.dart';
import 'live_fields_sheets.dart';
import 'live_fields.dart';

import 'package:flutter_map/flutter_map.dart' show MapController;
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';

import 'deps.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_press.dart';
import 'design/wp_stats.dart';
import 'diagnostics.dart';
import 'format.dart';
import 'live_trail.dart';
import 'models.dart';
import 'theme.dart';
import 'track_map.dart';
import 'world_tiles.dart';
import 'sport_def.dart';

/// Recording, Auto-paused or Paused on the left; the live heart rate on the right. Recording is a
/// red dot and a word; the paused states sit on a soft pill so they are noticed.
class LiveStateRow extends StatelessWidget {
  const LiveStateRow({
    super.key,
    required this.status,
    required this.hr,
    this.hrLost = false,
  });
  final LiveStatus status;
  final int? hr;

  /// The heart-rate sensor stopped sending: said, not a frozen number.
  final bool hrLost;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final recording = status.state == RunState.moving;
    final label = switch (status.state) {
      RunState.moving => 'Recording',
      RunState.autoPaused => 'Auto-paused',
      RunState.paused => 'Paused',
    };
    final dot = Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: recording ? c.danger : c.warning,
      ),
    );
    final word = Flexible(
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          color: c.ink,
        ),
      ),
    );
    return Row(
      children: [
        Expanded(
          // Said aloud when it changes (Recording, Paused, Auto-paused), so someone who
          // cannot see the screen knows the recording stopped or started again.
          child: Semantics(
            container: true,
            liveRegion: true,
            label: label,
            excludeSemantics: true,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: recording
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [dot, const SizedBox(width: 11), word],
                    )
                  : Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: c.surfaceAlt,
                        borderRadius: BorderRadius.circular(Rad.pill),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [dot, const SizedBox(width: 11), word],
                      ),
                    ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        if (hrLost)
          Flexible(
            child: Semantics(
              liveRegion: true,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(WpIcons.heartRate, size: 19, color: c.warning),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      'Heart rate lost',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          )
        else if (hr != null)
          Flexible(
            child: Semantics(
              label: 'Heart rate $hr',
              excludeSemantics: true,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(WpIcons.heartRate, size: 19, color: c.inkMuted),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      '$hr bpm',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: c.inkMuted,
                        fontFeatures: wpTabular,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// A label over one large number with its unit. Scales down to fit rather than wrap, and never
/// bounces: live numbers stay calm (skill section 6).
class LiveBig extends StatelessWidget {
  const LiveBig(
    this.label,
    this.value, {
    super.key,
    this.unit,
    required this.size,
    required this.color,
  });
  final String label;
  final String value;
  final String? unit;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Semantics(
      label: '$label: $value${unit == null ? '' : ' $unit'}',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: c.inkMuted,
            ),
          ),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(
                  value,
                  textScaler: TextScaler.noScaling,
                  style: TextStyle(
                    fontSize: size,
                    height: 1.04,
                    fontWeight: FontWeight.w700,
                    color: color,
                    fontFeatures: wpTabular,
                  ),
                ),
                if (unit != null) ...[
                  const SizedBox(width: 6),
                  Text(
                    unit!,
                    textScaler: TextScaler.noScaling,
                    style: TextStyle(
                      fontSize: size * 0.5,
                      fontWeight: FontWeight.w600,
                      color: c.inkMuted,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One of the smaller numbers on the recording page: the value, then what it is. Holding it asks
/// to swap it for another number.
class LiveTile extends StatelessWidget {
  const LiveTile(
    this.value,
    this.label, {
    super.key,
    required this.color,
    this.onHold,
  });
  final String value;
  final String label;
  final Color color;

  /// Holding the tile asks to swap this number for another.
  final VoidCallback? onHold;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Semantics(
      label: '$label: $value',
      hint: onHold == null ? null : 'Hold to change this number',
      onLongPress: onHold,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPress: onHold,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
          decoration: c.card(radius: Rad.tile),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  value,
                  textScaler: TextScaler.noScaling,
                  style: TextStyle(
                    fontSize: 25,
                    height: 1.2,
                    fontWeight: FontWeight.w700,
                    color: color,
                    fontFeatures: wpTabular,
                  ),
                ),
              ),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.25,
                  fontWeight: FontWeight.w600,
                  color: c.inkMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The numbers page: time and distance large, the smaller numbers you chose, and the
/// screen-on switch. Time and distance are the first things you see; when paused the numbers go
/// quiet and stay still.
class LiveNumbers extends StatelessWidget {
  const LiveNumbers({
    super.key,
    required this.status,
    required this.strap,
    required this.imperial,
    required this.trail,
    required this.awake,
    required this.onAwake,
    this.fields = defaultLiveFields,
    this.onChangeField,
    this.nowAt,
    this.body = const BodyInfo(),
    this.sport = 'run',
  });

  /// For calories and cadence.
  final BodyInfo body;
  final String sport;
  final LiveStatus status;
  final HrStatus strap;
  final bool imperial;
  final LiveTrail trail;
  final bool awake;
  final ValueChanged<bool> onAwake;

  /// The smaller numbers to show, in order (see live_fields.dart).
  final List<String> fields;

  /// Called with the position of a number that was held, to choose another.
  final ValueChanged<int>? onChangeField;

  /// "Now", for tests.
  final DateTime Function()? nowAt;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final s = status;
    final unit = distanceUnit(imperial);
    final moving = s.state == RunState.moving;
    final ink = moving ? c.ink : c.inkMuted;
    // A strap that is (re)connecting, or connected but silent, has lost the heart rate: never
    // show its last number as if it were live.
    final hrLost = strap.connecting || (strap.connected && strap.bpm == null);
    final hr = hrLost ? null : (strap.bpm ?? s.lastHr);
    final now = (nowAt ?? DateTime.now)();
    final tiles = [
      for (final (i, key) in fields.indexed)
        () {
          final r = liveFieldReading(
            key,
            status: s,
            hr: hr,
            trail: trail,
            imperial: imperial,
            now: now,
            body: body,
            sport: sport,
          );
          return LiveTile(
            r.value,
            r.label,
            color: ink,
            onHold: onChangeField == null ? null : () => onChangeField!(i),
          );
        }(),
    ];
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // The state row says Auto-paused; no sentence pushes the numbers down at a stop.
              LiveStateRow(status: s, hr: hr, hrLost: hrLost),
              const SizedBox(height: 6),
              // Moving time: it stops while paused or standing still; the total is a tile.
              LiveBig('Time', clock(s.movingMs / 1000), size: 64, color: ink),
              // No distance where the sport cannot measure it (a gym, a court).
              if (sportByKey(sport).showsDistance) ...[
                const SizedBox(height: 4),
                LiveBig(
                  'Distance',
                  (imperial ? s.distanceM / 1609.344 : s.distanceM / 1000)
                      .toStringAsFixed(2),
                  unit: unit,
                  size: 47,
                  color: ink,
                ),
              ],
              const SizedBox(height: 18),
              for (var i = 0; i < tiles.length; i += 2) ...[
                if (i > 0) const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: tiles[i]),
                    const SizedBox(width: 8),
                    Expanded(
                      child: i + 1 < tiles.length
                          ? tiles[i + 1]
                          : const SizedBox(),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 16),
              if (onChangeField != null) ...[
                Center(
                  child: Text(
                    'Hold a number to swap it',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                const SizedBox(height: 4),
              ],
              WpSwitchRow(
                title: const Text('Keep the screen on'),
                value: awake,
                onChanged: onAwake,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The laps page: the lap you are in, the laps you marked, and a split for each whole
/// kilometre or mile.
class LiveLaps extends StatelessWidget {
  const LiveLaps({
    super.key,
    required this.status,
    required this.trail,
    required this.imperial,
  });
  final LiveStatus status;
  final LiveTrail trail;
  final bool imperial;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final unit = distanceUnit(imperial);
    final unitM = imperial ? 1609.344 : 1000.0;
    final splits = trail.splits(unitM);
    final current = status.movingMs - trail.lapStartMs;
    Widget label(String t, {double top = 21}) => Padding(
      padding: EdgeInsets.only(top: top, bottom: 10),
      child: Semantics(
        header: true,
        child: Text(
          t.toUpperCase(),
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.84,
            color: c.inkMuted,
          ),
        ),
      ),
    );
    String paceOf(double m, int ms) =>
        shortPace(pace(m, ms / 1000, imperial).replaceAll(RegExp(r' /.*'), ''));
    // The lap you are in first, then the ones you marked, newest first: one connected list.
    final laps = <_LapRow>[
      _LapRow(
        'Lap ${trail.laps.length + 1}',
        clock(current / 1000),
        'now',
        current: true,
      ),
      for (final l in trail.laps.reversed)
        _LapRow(
          'Lap ${l.number}',
          clock(l.movingMs / 1000),
          '${paceOf(l.distanceM, l.movingMs)} /$unit',
        ),
    ];
    final miles = <_LapRow>[
      for (var i = 0; i < splits.length; i++)
        _LapRow(
          '${imperial ? 'Mile' : 'Km'} ${i + 1}',
          shortPace(clock(splits[i] / 1000)),
          '/$unit',
        ),
    ];
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          label('Laps', top: 0),
          for (var i = 0; i < laps.length; i++)
            _LapRowView(laps[i], first: i == 0, last: i == laps.length - 1),
          if (trail.laps.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Text(
                'Press Lap to mark a lap.',
                style: TextStyle(fontSize: 16, color: c.inkMuted),
              ),
            ),
          if (miles.isNotEmpty) ...[
            label(imperial ? 'Miles' : 'Kilometres'),
            for (var i = 0; i < miles.length; i++)
              _LapRowView(miles[i], first: i == 0, last: i == miles.length - 1),
          ],
        ],
      ),
    );
  }
}

class _LapRow {
  const _LapRow(this.name, this.time, this.suffix, {this.current = false});
  final String name, time;
  final String? suffix;
  final bool current;
}

/// A row in a connected list: the first row is round on top, the last round at the bottom, the
/// ones between tight, the chosen one (the lap you are in) in the selected colour.
class _LapRowView extends StatelessWidget {
  const _LapRowView(this.row, {required this.first, required this.last});
  final _LapRow row;
  final bool first, last;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final current = row.current;
    final fg = current ? c.onSelected : c.ink;
    const big = Radius.circular(26), small = Radius.circular(8);
    return Container(
      margin: EdgeInsets.only(bottom: last ? 0 : 3),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
      decoration: BoxDecoration(
        color: current ? c.selected : c.surface,
        borderRadius: BorderRadius.vertical(
          top: first ? big : small,
          bottom: last ? big : small,
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 80,
            child: Text(
              row.name,
              style: TextStyle(
                fontSize: 17,
                fontWeight: current ? FontWeight.w700 : FontWeight.w500,
                color: fg,
              ),
            ),
          ),
          Text(
            row.time,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: fg,
              fontFeatures: wpTabular,
            ),
          ),
          const Spacer(),
          if (row.suffix != null)
            Text(
              row.suffix!,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: current ? c.onSelected : c.inkMuted,
              ),
            ),
        ],
      ),
    );
  }
}

/// The three numbers on the map page, in a floating card.
class LiveMapCard extends StatelessWidget {
  const LiveMapCard({
    super.key,
    required this.status,
    required this.imperial,
    required this.paceFor,
  });
  final LiveStatus status;
  final bool imperial;
  final String paceFor;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final s = status;
    final unit = distanceUnit(imperial);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(31),
        boxShadow: context.wp.floatShadow,
        border: Border.all(color: context.wp.contour),
      ),
      child: WpStatRow([
        WpStat('Time', clock(s.movingMs / 1000)),
        WpStat(
          'Distance',
          (imperial ? s.distanceM / 1609.344 : s.distanceM / 1000)
              .toStringAsFixed(2),
          unit: unit,
        ),
        WpStat('Avg pace', paceFor, unit: '/$unit'),
      ]),
    );
  }
}

/// The live map: your path so far, following you until you move the map yourself, with a chip
/// that says so and one grouped set of map buttons.
class LiveMap extends StatefulWidget {
  const LiveMap({
    super.key,
    required this.deps,
    required this.trail,
    this.rounded = false,
    this.topInset = 0,
    this.bottomInset = 0,
  });
  final AppDeps deps;
  final LiveTrail trail;
  final bool rounded;

  /// Room at the top taken by the status bar or camera cut-out, so the buttons stay clear.
  final double topInset;

  /// Room at the bottom covered by the card, so the map credit stays visible above it.
  final double bottomInset;

  @override
  State<LiveMap> createState() => _LiveMapState();
}

class _LiveMapState extends State<LiveMap> {
  final _controller = MapController();
  bool _follow = true;
  double _zoom = 16;

  (double, double)? get _me =>
      widget.trail.points.isEmpty ? null : widget.trail.points.last;

  void _recenter() {
    final me = _me;
    if (me == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      try {
        _controller.move(LatLng(me.$1, me.$2), _zoom);
      } catch (e) {
        // Not laid out yet; the next update tries again.
        AppLog.add('live map move', e);
      }
    });
  }

  void _zoomBy(double d) {
    try {
      final cam = _controller.camera;
      _zoom = (cam.zoom + d).clamp(3, 18).toDouble();
      _controller.move(cam.center, _zoom);
    } catch (e) {
      AppLog.add('live map zoom', e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final deps = widget.deps;
    final me = _me;
    final c = context.wp;
    final followed = deps.followRoute.value;
    final off = followed == null || me == null
        ? null
        : distanceToRoute(followed.points, me.$1, me.$2);
    var chip = followed == null
        ? null
        : routeChipText(followed.name, off, deps.settings.imperial);
    // On the route with a turn coming: the chip says the turn ("Left in 150 m").
    final turn = deps.routeTurn.value;
    if (chip != null && chip.ok && off != null && turn != null) {
      chip = (text: turn, ok: true);
    }
    final map = ListenableBuilder(
      listenable: deps.maps,
      builder: (context, _) {
        final regions = deps.maps.regions;
        final online = deps.onlineMaps;
        final region =
            (me == null
                ? null
                : regions
                      .where((r) => r.containsPoint(me.$1, me.$2))
                      .firstOrNull) ??
            (online != null ? worldRegion : regions.firstOrNull);
        if (region == null) return const MapPlaceholder();
        if (_follow) _recenter();
        return OfflineMap(
          key: ValueKey('${region.path}|${online != null}'),
          region: region,
          online: online,
          allRegions: online != null ? regions : const [],
          height: null,
          framed: false,
          controller: _controller,
          track: widget.trail.points,
          overlays: [
            if (followed != null)
              MapRoute('follow', followed.points, selected: true),
          ],
          me: me,
          attributionBottom: widget.bottomInset + 2,
          onViewChanged: (b, byUser) {
            if (byUser && _follow && mounted) setState(() => _follow = false);
          },
        );
      },
    );
    Widget cell(
      IconData icon,
      String label,
      VoidCallback onTap, {
      Color? tint,
    }) => Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: WpPress(
        onTap: onTap,
        scale: 0.9,
        child: SizedBox(
          width: 52,
          height: 52,
          child: Icon(icon, size: 24, color: tint ?? c.ink),
        ),
      ),
    );
    final hair = Container(width: 52, height: 1, color: c.contour);
    final stack = Stack(
      children: [
        Positioned.fill(child: map),
        PositionedDirectional(
          start: 16,
          top: widget.topInset + 16,
          child: Container(
            height: 42,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(Rad.pill),
              boxShadow: context.wp.floatShadow,
              border: Border.all(color: context.wp.contour),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 9,
                  height: 9,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: followed != null
                        ? (chip!.ok ? c.primary : c.warning)
                        : (_follow ? c.primary : null),
                    border: followed == null && !_follow
                        ? Border.all(color: c.inkMuted, width: 2)
                        : null,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  followed != null
                      ? chip!.text
                      : (_follow ? 'Following you' : 'Map moved'),
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
              ],
            ),
          ),
        ),
        PositionedDirectional(
          end: 16,
          top: widget.topInset + 16,
          child: Container(
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(26),
              boxShadow: context.wp.floatShadow,
              border: Border.all(color: context.wp.contour),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                cell(WpIcons.add, 'Zoom in', () => _zoomBy(1)),
                hair,
                cell(WpIcons.remove, 'Zoom out', () => _zoomBy(-1)),
                hair,
                cell(
                  WpIcons.crosshair,
                  _follow ? 'Following you' : 'Follow me',
                  () {
                    setState(() => _follow = true);
                    _recenter();
                  },
                  tint: _follow ? c.primary : null,
                ),
              ],
            ),
          ),
        ),
      ],
    );
    return widget.rounded
        ? ClipRRect(borderRadius: BorderRadius.circular(Rad.card), child: stack)
        : stack;
  }
}

/// [LiveNumbers] for the sport being recorded: it follows that sport's chosen numbers and opens
/// the chooser when one is held.
class LiveNumbersBound extends StatelessWidget {
  const LiveNumbersBound({
    super.key,
    required this.deps,
    required this.status,
    required this.strap,
    required this.imperial,
    required this.trail,
    required this.awake,
    required this.onAwake,
  });
  final AppDeps deps;
  final LiveStatus status;
  final HrStatus strap;
  final bool imperial;
  final LiveTrail trail;
  final bool awake;
  final ValueChanged<bool> onAwake;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: deps.settings,
    builder: (context, _) {
      final sport = deps.settings.recentSports.first;
      return LiveNumbers(
        status: status,
        strap: strap,
        imperial: imperial,
        trail: trail,
        awake: awake,
        onAwake: onAwake,
        fields: deps.settings.optionsFor(sport).fields,
        body: deps.settings.body,
        sport: sportKeys[sport],
        onChangeField: (slot) => showFieldChooser(
          context,
          deps.settings,
          sport,
          slot,
          askSteps: deps.backend.stepsRequestPermission,
        ),
      );
    },
  );
}
