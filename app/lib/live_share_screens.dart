import 'dart:async';

import 'account_screens.dart' show agoText;

import 'package:material_ui/material_ui.dart';

import 'deps.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'design/wp_profile.dart';
import 'diagnostics.dart';
import 'format.dart';
import 'map_regions.dart';
import 'models.dart';
import 'profile_service.dart';
import 'social_service.dart';
import 'theme.dart';
import 'track_map.dart';
import 'world_tiles.dart';

/// Record, a sport's options, Live share: on or off, and who sees you. Only people who follow
/// you and whom you follow can be chosen (docs/adr/0009-live-share.md).
Future<void> showLiveShareSheet(
  BuildContext context,
  AppDeps deps,
  int sport,
) => showWpSheet<void>(
  context,
  tall: true,
  builder: (c) => _LiveShareSheet(deps: deps, sport: sport),
);

class _LiveShareSheet extends StatefulWidget {
  const _LiveShareSheet({required this.deps, required this.sport});
  final AppDeps deps;
  final int sport;

  @override
  State<_LiveShareSheet> createState() => _LiveShareSheetState();
}

class _LiveShareSheetState extends State<_LiveShareSheet> {
  List<PersonEntry>? _people;
  String? _problem;

  Settings get _settings => widget.deps.settings;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await widget.deps.live.candidates();
      if (mounted) setState(() => _people = p);
    } on SocialException catch (e) {
      if (mounted) setState(() => _problem = e.message);
    }
  }

  void _set({bool? on, List<String>? to}) {
    final o = _settings.optionsFor(widget.sport);
    _settings.setOptions(widget.sport, o.copyWith(liveOn: on, liveTo: to));
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final k = context.wp;
    final o = _settings.optionsFor(widget.sport);
    final chosen = o.liveTo.toSet();
    final people = _people;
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
                  'Live share',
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
                'While you record, the people you pick see where you are, how far you have gone and for how long. Only while you record, never at any other time, and it ends when you finish. Your server only passes on locked updates it cannot read, and deletes them at the end.',
                style: TextStyle(fontSize: 16, color: k.inkMuted),
              ),
            ),
            WpGroup([
              WpGroupSwitch(
                'Share live when I record',
                subtitle: chosen.isEmpty
                    ? 'Pick at least one person below'
                    : '${sportLabels[widget.sport]}, with ${chosen.length} ${chosen.length == 1 ? 'person' : 'people'}',
                value: o.liveOn && chosen.isNotEmpty,
                onChanged: chosen.isEmpty ? null : (v) => _set(on: v),
              ),
              WpGroupSwitch(
                'Hide my privacy zones',
                subtitle: 'Watchers see "In a private area" there',
                value: _settings.liveHidesZones,
                onChanged: (v) => setState(() => _settings.liveHidesZones = v),
              ),
            ]),
            const SizedBox(height: Sp.m),
            const WpGroupLabel('Who sees you'),
            if (_problem != null)
              NoticeBanner(
                _problem!,
                icon: WpIcons.error,
                tone: PillTone.danger,
              )
            else if (people == null)
              const Padding(
                padding: EdgeInsets.all(Sp.l),
                child: Center(child: WpSpinner(size: 28)),
              )
            else if (people.isEmpty)
              const EmptyState(
                'Live share is only for people who follow you and whom you follow. Follow each other first, from the Feed.',
                icon: WpIcons.findPeople,
              )
            else
              WpGroup([
                for (final p in people)
                  Semantics(
                    selected: chosen.contains(p.username),
                    child: WpGroupRow(
                      p.displayName.isEmpty ? p.username : p.displayName,
                      subtitle: '@${p.username}',
                      leading: WpAvatar(
                        name: p.displayName.isEmpty
                            ? p.username
                            : p.displayName,
                        size: 36,
                      ),
                      trailing: chosen.contains(p.username)
                          ? Icon(WpIcons.filled(WpIcons.done), color: k.primary)
                          : Icon(WpIcons.dot, color: k.contour),
                      onTap: () {
                        final next = [...o.liveTo];
                        if (!next.remove(p.username) && next.length < 20) {
                          next.add(p.username);
                        }
                        _set(to: next, on: next.isEmpty ? false : null);
                      },
                    ),
                  ),
              ]),
          ],
        ),
      ),
    );
  }
}

/// "Live now" cards at the top of the Feed: people sharing with you right now.
class LiveNowCards extends StatefulWidget {
  const LiveNowCards({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<LiveNowCards> createState() => _LiveNowCardsState();
}

class _LiveNowCardsState extends State<LiveNowCards> {
  List<LiveWatch> _live = const [];
  Timer? _timer;
  bool _visible = true;

  @override
  void initState() {
    super.initState();
    if (!widget.deps.live.available) return;
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A hidden tab (its animations paused) does not ask every 30 seconds.
    final was = _visible;
    _visible = TickerMode.valuesOf(context).enabled;
    if (widget.deps.live.available && (_timer != null && (!was || _first))) {
      _first = false;
      _load();
    }
  }

  bool _first = true;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (!_visible) return;
    try {
      final l = await widget.deps.live.watching();
      if (mounted) setState(() => _live = l);
    } on SocialException catch (e) {
      AppLog.add('live now', e);
    }
  }

  void _watch(LiveWatch w) => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => LiveWatchPage(deps: widget.deps, watch: w),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (_live.isEmpty) return const SizedBox.shrink();
    final c = context.wp;
    return Column(
      children: [
        for (final w in _live)
          Padding(
            padding: const EdgeInsets.only(bottom: Sp.s),
            child: Semantics(
              button: true,
              label: '${w.owner} is live. Watch',
              excludeSemantics: true,
              onTap: () => _watch(w),
              child: Material(
                color: c.selected,
                borderRadius: BorderRadius.circular(Rad.card),
                child: InkWell(
                  borderRadius: BorderRadius.circular(Rad.card),
                  onTap: () => _watch(w),
                  child: Padding(
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Icon(
                          WpIcons.filled(WpIcons.record),
                          color: c.danger,
                          size: 22,
                        ),
                        const SizedBox(width: Sp.m),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${w.owner.split('@').first} is live',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  color: c.onSelected,
                                ),
                              ),
                              Text(
                                'Started ${agoText(DateTime.fromMillisecondsSinceEpoch(w.startedMs), DateTime.now())}',
                                style: TextStyle(
                                  fontSize: 15,
                                  color: c.onSelected,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Text(
                          'Watch',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: c.onSelected,
                          ),
                        ),
                        Icon(WpIcons.forward, color: c.onSelected),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Watching someone live: their trail, distance, time and when the last update came. Asks every
/// 15 seconds; says Finished when the share ends.
class LiveWatchPage extends StatefulWidget {
  const LiveWatchPage({super.key, required this.deps, required this.watch});
  final AppDeps deps;
  final LiveWatch watch;

  @override
  State<LiveWatchPage> createState() => _LiveWatchPageState();
}

class _LiveWatchPageState extends State<LiveWatchPage> {
  final _updates = <LiveUpdate>[];
  int _after = 0;
  bool _ended = false;
  String? _problem;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => _load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (_ended) return;
    try {
      final got = await widget.deps.live.updates(widget.watch, after: _after);
      if (!mounted) return;
      setState(() {
        _problem = null;
        if (got == null) {
          _ended = true;
          _timer?.cancel();
          return;
        }
        for (final (seq, u) in got) {
          _after = seq > _after ? seq : _after;
          _updates.add(u);
        }
      });
    } on SocialException catch (e) {
      if (mounted) setState(() => _problem = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final imp = widget.deps.settings.imperial;
    final last = _updates.isEmpty ? null : _updates.last;
    final trail = [
      for (final u in _updates)
        if (!u.hidden && u.lat != null && u.lon != null) (u.lat!, u.lon!),
    ];
    final name = widget.watch.owner.split('@').first;
    final region = trail.isEmpty
        ? null
        : (regionFor(widget.deps.maps.regions, trail) ??
              (widget.deps.onlineMaps != null ? worldRegion : null));
    return WpPage(
      title: _ended ? '$name finished' : '$name is live',
      children: [
        if (_problem != null) ...[
          NoticeBanner(
            _problem!,
            icon: WpIcons.offline,
            tone: PillTone.warning,
          ),
          const SizedBox(height: Sp.m),
        ],
        if (_ended)
          NoticeBanner(
            'The live share has ended. Nothing of it is kept on the server.',
            icon: WpIcons.done,
          )
        else if (last == null)
          const EmptyState(
            'Waiting for the first update. It comes within a minute of the start.',
            icon: WpIcons.timer,
          )
        else ...[
          if (region != null)
            SizedBox(
              height: 320,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(Rad.card),
                child: OfflineMap(
                  key: ValueKey('live-${trail.length}'),
                  region: region,
                  track: trail,
                  height: null,
                  framed: false,
                  online: widget.deps.onlineMaps,
                  allRegions: widget.deps.maps.regions,
                ),
              ),
            )
          else
            Text(
              'Go online or download a map of the area to see where.',
              style: TextStyle(fontSize: 15, color: c.inkMuted),
            ),
          const SizedBox(height: Sp.m),
          if (last.hidden)
            NoticeBanner(
              'In a private area. Distance and time still count.',
              icon: WpIcons.lock,
            ),
          const SizedBox(height: Sp.m),
          WpGroup([
            WpGroupRow('Distance', value: distance(last.distanceM, imp)),
            WpGroupRow('Moving time', value: clock(last.movingS)),
            WpGroupRow(
              'Last update',
              value: agoText(
                DateTime.fromMillisecondsSinceEpoch(last.timeMs),
                DateTime.now(),
              ),
            ),
            if (last.paused) const WpGroupRow('Paused', value: 'Yes'),
          ]),
        ],
        const SizedBox(height: Sp.m),
        Text(
          'Only $name decides who sees this, and it stops when $name finishes.',
          style: TextStyle(fontSize: 14, color: c.inkMuted),
        ),
      ],
    );
  }
}
