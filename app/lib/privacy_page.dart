import 'package:material_ui/material_ui.dart';

import 'deps.dart';
import 'backend.dart' show BackendError;
import 'format.dart' show shortDate, shortLength;
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_haptics.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'map_regions.dart';
import 'pin_picker.dart';
import 'privacy_zones.dart';
import 'theme.dart';
import 'track_map.dart';
import 'world_tiles.dart';

/// Privacy zones, the areas made for you, and the hidden start and end of every shared route
/// (ADR 0032). Kept on your phones and in your locked backup, and applied before anything leaves
/// the phone: posts, map pictures, share pictures, files and Health Connect.
class PrivacyZonesPage extends StatefulWidget {
  const PrivacyZonesPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<PrivacyZonesPage> createState() => _PrivacyZonesPageState();
}

class _PrivacyZonesPageState extends State<PrivacyZonesPage> {
  PrivacyStore get _p => widget.deps.privacy;

  @override
  void initState() {
    super.initState();
    _p.addListener(_changed);
    widget.deps.sync.addListener(_changed);
    _p.load();
  }

  @override
  void dispose() {
    _p.removeListener(_changed);
    widget.deps.sync.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _add() async {
    WpHaptics.play(WpHaptic.tap);
    final pin = await Navigator.of(context).push<DroppedPin>(
      MaterialPageRoute(
        builder: (_) => PinPickerPage(
          deps: widget.deps,
          title: 'New privacy zone',
          radiusM: 400,
          confirm: 'Save zone',
          hint: 'Put the pin on the place to hide, such as home.',
        ),
      ),
    );
    if (pin == null || !mounted) return;
    final asked = pin.radiusM ?? 400;
    PrivacyZone? made;
    await _try(() async => made = await _p.add(pin.lat, pin.lon, asked));
    final z = made;
    if (z == null || !mounted) return;
    // On a place an area already hid, the zone takes that area's place, widened so the place
    // is well inside it: one circle for the place, not two (ADR 0032, point 10).
    final say = z.radiusM > asked + 1
        ? 'Zone saved, widened to ${shortLength(z.radiusM, widget.deps.settings.imperial)} so it covers the area already hiding this place.'
        : 'Zone saved. Routes you share from now on leave it out.';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(say)));
  }

  /// Runs a change to the places list and says plainly when it did not work.
  Future<void> _try(Future<void> Function() change, {String? done}) async {
    String? say = done;
    try {
      await change();
    } on BackendError catch (e) {
      say = e.message;
    }
    if (mounted && say != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(say)));
    }
  }

  bool _replacing = false;

  /// The places copy in the backup cannot be opened here: replaced with this phone's list, after
  /// the person confirms (ADR 0032 follow-up; mock-up places-replace.html).
  Future<void> _replace() async {
    final yes = await showWpConfirm(
      context,
      title: "Replace your backup's copy?",
      message: 'Your backup gets the zones and areas on this phone. Your other phones keep their own and add them back at their next sync. Until then, a zone added on another phone since this one last synced does not hide anything you share from here.\n\nThe copy that could not be opened is not read, so anything that was only in it is lost.',
      confirm: 'Replace',
      cancel: 'Cancel',
    );
    if (!yes || !mounted) return;
    WpHaptics.play(WpHaptic.tap);
    setState(() => _replacing = true);
    final ok = await widget.deps.sync.replacePlaces();
    if (!mounted) return;
    setState(() => _replacing = false);
    final problem = widget.deps.sync.problem;
    final say = ok
        ? 'Replaced. Sharing works again.'
        : problem != null
        ? 'Nothing was changed. $problem'
        : 'Nothing was changed: your backup could not be brought up to date. Try again in a moment.';
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(say)));
  }

  Future<void> _resize(PrivacyZone z) async {
    var r = z.radiusM;
    final ok = await showWpSheet<bool>(
      context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Zone size', style: Theme.of(c).textTheme.titleLarge),
                const SizedBox(height: Sp.s),
                WpSlider(
                  value: r,
                  min: zoneMinM,
                  max: zoneMaxM,
                  divisions: ((zoneMaxM - zoneMinM) / zoneStepM).round(),
                  label: shortLength(r, widget.deps.settings.imperial),
                  onChanged: (v) {
                    if (v != r) WpHaptics.play(WpHaptic.select);
                    set(() => r = v);
                  },
                ),
                Text(
                  '${shortLength(r, widget.deps.settings.imperial)} around the place',
                  textAlign: TextAlign.center,
                  style: Theme.of(c).textTheme.titleMedium,
                ),
                const SizedBox(height: Sp.l),
                WpButton.primary(
                  onPressed: () => Navigator.of(c).pop(true),
                  child: const Text('Save'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (ok == true) await _try(() => _p.update(z, radiusM: r));
  }

  Future<void> _delete(PrivacyZone z) async {
    final yes = await showWpConfirm(
      context,
      title: 'Delete this zone?',
      message: 'Routes you share after this can show this place again. Posts you already shared stay as they are.',
      confirm: 'Delete',
      cancel: 'Keep',
      destructive: true,
    );
    if (yes) {
      WpHaptics.play(WpHaptic.heavy);
      await _try(() => _p.remove(z));
    }
  }

  Future<void> _forget(PlaceArea a) async {
    final yes = await showWpConfirm(
      context,
      title: 'Forget this area?',
      message: 'Routes you share from there after this get a new area. Anyone who kept your earlier routes from there would then see two different gaps, which narrows the place down. Posts you already shared stay as they are.\n\nTo keep a place hidden for good, add a zone there instead.',
      confirm: 'Forget',
      cancel: 'Keep',
      destructive: true,
    );
    if (yes) {
      WpHaptics.play(WpHaptic.heavy);
      await _try(() => _p.forget(a));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final zones = _p.zones, areas = _p.areas;
    final d = widget.deps;
    String len(double m) => shortLength(m, d.settings.imperial);
    final all = [
      for (final z in zones) (z.lat, z.lon, z.radiusM),
      for (final a in areas) (a.lat, a.lon, a.radiusM),
    ];
    final region = all.isEmpty
        ? null
        : regionFor(d.maps.regions, [
                for (final (lat, lon, _) in all) (lat, lon),
              ]) ??
              (d.onlineMaps != null ? worldRegion : null);
    return WpPage(
      title: 'Privacy zones',
      children: [
        if (widget.deps.sync.placesBroken) ...[
          NoticeBanner(
            widget.deps.sync.placesReplaceable
                ? 'The copy of your places in your backup could not be opened, so nothing is shared until it is fixed. The zones on this phone are fine.'
                : 'The copy of your places in your backup could not be opened, so nothing is shared until it is fixed. This phone has not had your places list yet, so it cannot replace that copy: open Privacy zones on a phone that has, and replace it there.',
            title: 'Sharing is paused',
            icon: WpIcons.warning,
            actionBelow: widget.deps.sync.placesReplaceable,
            action: widget.deps.sync.placesReplaceable
                ? WpButton.tonal(
                    onPressed: _replacing ? null : _replace,
                    child: Text(_replacing ? 'Replacing' : "Use this phone's list"),
                  )
                : null,
          ),
          const SizedBox(height: Sp.m),
        ],
        Text(
          'Places a shared route never shows, such as home. They are kept on your phones and in your locked backup, and applied before anything leaves the phone: posts, map pictures, share pictures, files and Health Connect.',
          style: t.textTheme.bodyMedium,
        ),
        const WpGroupLabel('Start and end of every route'),
        WpSegmented<double>(
          pill: true,
          segments: [
            for (final m in endsChoicesM) WpSegment(m, m == 0 ? 'Off' : len(m)),
          ],
          selected: endsChoicesM.contains(_p.endsM) ? _p.endsM : defaultEndsM,
          onChanged: (m) => _try(() => _p.setEnds(m)),
        ),
        const SizedBox(height: Sp.xs),
        Text(
          _p.endsM == 0
              ? 'Off: the exact start and end of a route are shown, except in posts for Anyone and open clubs. Your zones still apply.'
              : 'Hidden within about ${len(_p.endsM)} of where you start and finish, in a circle that is not centred on the spot. Raising it later widens the circles of places already made; it does not move them.',
          style: t.textTheme.bodySmall,
        ),
        const WpGroupLabel('Your zones and areas'),
        if (region != null)
          Padding(
            padding: const EdgeInsets.only(bottom: Sp.m),
            child: OfflineMap(
              region: region,
              circles: [for (final z in zones) (z.lat, z.lon, z.radiusM)],
              dashedCircles: [for (final a in areas) (a.lat, a.lon, a.radiusM)],
              // Each whole circle in view.
              fitTo: [
                for (final (lat, lon, r) in all)
                  for (final b in const [0.0, 1.5708, 3.1416, 4.7124])
                    moveBy(lat, lon, r * 1.2, b),
              ],
              height: 180,
              interactive: false,
              online: d.onlineMaps,
              allRegions: d.maps.regions,
            ),
          ),
        if (zones.isEmpty)
          Text(
            'No zones yet. The start and end of each route are still hidden as chosen above.',
            style: t.textTheme.bodySmall,
          ),
        for (final (i, z) in zones.indexed)
          _Row(
            icon: WpIcons.lock,
            title: z.name.isEmpty ? 'Zone ${i + 1}' : z.name,
            detail: '${len(z.radiusM)} around the place',
            actions: [
              WpIconButton(
                icon: const Icon(WpIcons.edit),
                tooltip: 'Change size',
                onPressed: () => _resize(z),
              ),
              WpIconButton(
                icon: const Icon(WpIcons.delete),
                tooltip: 'Delete zone',
                onPressed: () => _delete(z),
              ),
            ],
          ),
        const SizedBox(height: Sp.s),
        WpButton.primaryIcon(
          onPressed: _add,
          icon: const Icon(WpIcons.pin),
          label: const Text('Add a zone'),
        ),
        const WpGroupLabel('Made for you'),
        Text(
          'Where a route starts or ends outside your zones, Waypoint hides it with an area of its own, so every route from that place shows the same gap, wherever you share it. An area no route uses any more is removed.',
          style: t.textTheme.bodyMedium,
        ),
        const SizedBox(height: Sp.s),
        if (areas.isEmpty) Text('None yet.', style: t.textTheme.bodySmall),
        for (final (i, a) in areas.indexed)
          _Row(
            icon: WpIcons.area,
            title: 'Area ${i + 1}',
            detail:
                'Made ${shortDate(DateTime.fromMillisecondsSinceEpoch(a.madeMs).toIso8601String().substring(0, 10))}, hides ${len(a.radiusM)} around',
            actions: [
              WpButton.text(
                onPressed: () => _forget(a),
                child: const Text('Forget'),
              ),
            ],
          ),
        const SizedBox(height: Sp.xs),
        for (final tip in const [
          'Tip: a zone where you start most is the strongest choice. Drawn on a place an area already hides, the zone takes its place (widened if need be), so routes you already shared from there keep their gap.',
          'With health backup off, each of your phones keeps its own areas, so one place can get two different gaps.',
          'Hundreds of routes from exactly the same spot can still narrow it down to tens of metres, by where they leave the circle. A larger distance above keeps more of it hidden.',
        ])
          Padding(
            padding: const EdgeInsets.only(bottom: Sp.xs),
            child: Text(tip, style: t.textTheme.bodySmall),
          ),
      ],
    );
  }
}

/// One zone or area: its icon, name and size, and what can be done with it.
class _Row extends StatelessWidget {
  const _Row({
    required this.icon,
    required this.title,
    required this.detail,
    required this.actions,
  });
  final IconData icon;
  final String title, detail;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: Sp.s),
      child: WpCard(
        padding: const EdgeInsets.fromLTRB(Sp.m, Sp.s, Sp.xs, Sp.s),
        child: Row(
          children: [
            Icon(icon, color: context.wp.primary),
            const SizedBox(width: Sp.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: t.textTheme.titleSmall),
                  Text(detail, style: t.textTheme.bodySmall),
                ],
              ),
            ),
            ...actions,
          ],
        ),
      ),
    );
  }
}
