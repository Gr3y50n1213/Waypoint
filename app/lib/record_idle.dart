import 'interval_sheet.dart';
import 'live_share_screens.dart';
import 'route_follow.dart';
import 'live_fields_sheets.dart';

import 'package:material_ui/material_ui.dart';

import 'backend.dart';
import 'share_actions.dart';
import 'deps.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_haptics.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'design/wp_press.dart';
import 'diagnostics.dart';
import 'record_cards.dart';
import 'streak.dart';
import 'streak_sheet.dart';
import 'week_summary.dart';
import 'design/wp_shapes.dart';

import 'design/motion.dart';
import 'format.dart';
import 'sensors_card.dart';
import 'sport_def.dart';
import 'sport_picker.dart';
import 'models.dart';
import 'theme.dart';
import 'design/wp_icons.dart';
import 'session_plan.dart';

/// The sport Start would record, and what it needs: shared by the ready check and the dock.
({int sport, bool gps, bool indoor, bool noLocation, bool needsLocation})
recordStartInfo(Settings settings, PermissionState? permission) {
  final sport = settings.recentSports.first;
  final def = sportByCode(sport);
  final noLocation = permission != null && !permission.location;
  // Indoors: the sport never uses GPS (a gym, a court), or it can go either way and Indoors is
  // on (a treadmill, a trainer). No GPS, so location is not needed to start.
  final indoor =
      def.indoorOnly ||
      (def.records == 'either' && settings.optionsFor(sport).indoor);
  // Every sport records live (outdoors with GPS, indoors as a timer with heart rate), except a
  // pool swim, entered afterwards: phones cannot count laps in a pool. ("gps" here means Start
  // records live rather than adding by hand.)
  final live = !(def.key == 'swim' && indoor);
  return (
    sport: sport,
    gps: live,
    indoor: indoor,
    noLocation: noLocation,
    needsLocation: noLocation && live && !indoor,
  );
}

/// Heart-rate straps, footpods, treadmills and bikes: pair or choose one.
void showSensorsSheet(BuildContext context, Backend backend) =>
    showWpSheet<void>(
      context,
      tall: true,
      builder: (c) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
          child: SensorsCard(backend: backend),
        ),
      ),
    );

/// Which part of the ready-to-start screen a [RecordIdle] draws. Options, Start and Sensor are
/// not part of it: they are the Record dock (record_dock.dart, ADR 0024), which stays in place
/// underneath and becomes the recording controls.
enum IdlePane {
  /// A phone: everything in one column.
  all,

  /// A wide window, left: the sport and its options, above the dock.
  choose,

  /// A wide window, right: the ready check, your week, streak and last activity.
  status,
}

/// Record, before you start (ADR 0007, the approved prototype): a ready check, your sports as a
/// connected row, the chosen sport large, your week and your last activity, above the raised
/// dock with Options, one scalloped Start and the heart-rate sensor. No map until you are
/// recording.
class RecordIdle extends StatefulWidget {
  const RecordIdle({
    super.key,
    required this.deps,
    required this.permission,
    this.gpsFix,
    required this.strap,
    required this.battery,
    required this.message,
    this.pane = IdlePane.all,
    this.batteryRestricted,
    this.onAllowBackground,
    this.onOpenActivity,
    this.clock,
  });

  final AppDeps deps;
  final PermissionState? permission;

  /// Location on, and the latest fix's quality; null where the phone cannot say.
  final GpsState? gpsFix;
  final HrStatus strap;
  final int? battery;
  final Widget? message;
  final IdlePane pane;

  /// True when Android may stop Waypoint in the background (battery optimisation).
  final bool? batteryRestricted;
  final VoidCallback? onAllowBackground;

  /// Opens a logged activity (the Last activity card). Without it the card is not tappable.
  final void Function(LogItem item)? onOpenActivity;

  /// "Now", for tests; production uses the real time.
  final DateTime Function()? clock;

  @override
  State<RecordIdle> createState() => _RecordIdleState();
}

class _RecordIdleState extends State<RecordIdle> {
  List<LogItem>? _items;
  AppDeps get deps => widget.deps;

  /// The sport-choosing half shows nothing from the log, so it does not read it.
  bool get _usesLog => widget.pane != IdlePane.choose;

  @override
  void initState() {
    super.initState();
    if (_usesLog) {
      deps.logRevision.addListener(_load);
      _load();
    }
  }

  @override
  void dispose() {
    deps.logRevision.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final items = await deps.logItems();
      if (mounted) setState(() => _items = items);
    } on BackendError catch (e) {
      AppLog.add('record week and last activity', e);
    }
  }

  void _strapSheet(BuildContext context) =>
      showSensorsSheet(context, deps.backend);

  Future<void> _otherSports(BuildContext context) async {
    final s = await pickSport(
      context,
      deps.settings,
      title: 'More sports',
      selected: deps.settings.recentSports.first,
    );
    if (s != null) deps.settings.useSport(s);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([deps.settings, deps.goals, deps.maps]),
      builder: (context, _) {
        final settings = deps.settings;
        final recent = settings.recentSports;
        final info = recordStartInfo(settings, widget.permission);
        final sport = info.sport;
        final noLocation = info.noLocation;
        final gps = info.gps;
        final options = settings.optionsFor(sport);
        final indoor = info.indoor;
        final needsLocation = info.needsLocation;
        // The row keeps a steady order (by sport), so choosing one never shuffles it.
        final row = [...recent.take(3)]..sort();
        final now = (widget.clock ?? DateTime.now)();
        final items = _items ?? const <LogItem>[];
        LogItem? last;
        for (final i in items) {
          if (last == null || i.summary.startMs > last.summary.startMs) {
            last = i;
          }
        }
        final strap = widget.strap;
        final battery = widget.battery;
        // What the phone is ready with: the message, battery notice and the four tiles.
        final statusKids = <Widget>[
          if (widget.message != null) ...[
            widget.message!,
            const SizedBox(height: Sp.s),
          ],
          if (widget.batteryRestricted == true) ...[
            _BatteryNotice(onAllow: widget.onAllowBackground),
            const SizedBox(height: Sp.s),
          ],
          // The two tiles in a row are always the same height, even when one value wraps.
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: ReadyTile(
                    icon: WpIcons.crosshair,
                    label: 'GPS',
                    value: indoor
                        ? 'Off indoors'
                        : noLocation
                        ? 'Location off'
                        : widget.gpsFix != null
                        ? widget.gpsFix!.words
                        : (widget.permission == null ? 'Checking' : 'Ready'),
                    warn:
                        needsLocation ||
                        (!indoor &&
                            widget.gpsFix != null &&
                            !widget.gpsFix!.enabled),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ReadyTile(
                    icon: strap.connected
                        ? WpIcons.filled(WpIcons.heartRate)
                        : WpIcons.heartRate,
                    label: 'Sensor',
                    value: strap.connected
                        ? (strap.name ?? 'Connected')
                        : 'None',
                    onTap: () => _strapSheet(context),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          // The two tiles in a row are always the same height, even when one value wraps.
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: ReadyTile(
                    icon: WpIcons.map,
                    label: 'Map',
                    value: deps.maps.regions.isEmpty ? 'Online' : 'Offline',
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ReadyTile(
                    icon: WpIcons.batteryFull,
                    label: 'Battery',
                    value: battery == null ? '--' : '$battery%',
                    warn: battery != null && battery < 20,
                  ),
                ),
              ],
            ),
          ),
        ];
        // What you choose before Start: the sport and its options.
        final chooseKids = <Widget>[
          _SportPicker(
            sports: row,
            selected: sport,
            onPick: (s) {
              WpHaptics.play(WpHaptic.select);
              settings.useSport(s);
            },
            onOptions: (s) =>
                showSportOptions(context, s, settings, deps: deps),
            onMore: () => _otherSports(context),
          ),
          _SportHero(sport: sport, options: options, gps: gps),
          if (sportByCode(sport).records == 'either') ...[
            const SizedBox(height: 18),
            WpSegmented<bool>(
              segments: const [
                WpSegment(false, 'Outdoors'),
                WpSegment(true, 'Indoors'),
              ],
              selected: indoor,
              onChanged: (v) =>
                  settings.setOptions(sport, options.copyWith(indoor: v)),
            ),
            if (indoor) ...[
              const SizedBox(height: Sp.s),
              Text(
                indoorNote(sportByCode(sport)),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ] else ...[
              const SizedBox(height: 18),
              RouteToFollowCard(deps: deps, sport: sport),
            ],
          ],
          // Always indoors (a gym, a court): say plainly what is measured.
          if (sportByCode(sport).indoorOnly) ...[
            const SizedBox(height: Sp.m),
            Text(
              indoorNote(sportByCode(sport)),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ];
        final topKids = <Widget>[
          ...statusKids,
          const SizedBox(height: 16),
          ...chooseKids,
        ];
        final bottomKids = <Widget>[
          if (items.isNotEmpty) ...[
            const SizedBox(height: 18),
            WeekCard(
              week: WeekSummary.of(items, now, deps.goals.goals),
              imperial: settings.imperial,
            ),
            const SizedBox(height: 16),
            StreakCard(
              info: StreakInfo.of(items, now, settings.streakTarget),
              seen: settings.streakSeen,
              onShown: (n) => settings.streakSeen = n,
              onTap: () => showStreakSheet(
                context,
                settings: settings,
                info: () => StreakInfo.of(items, now, settings.streakTarget),
                onShare: (png) =>
                    showSharePicture(context, deps.backend, png, 'Streak'),
              ),
            ),
          ],
          if (last != null) ...[
            const SizedBox(height: 31),
            const _GroupLabel('Last activity'),
            const SizedBox(height: 10),
            LastActivityCard(
              item: last,
              imperial: settings.imperial,
              now: now,
              onTap: () => widget.onOpenActivity?.call(last!),
            ),
          ],
        ];
        Widget scroll(List<Widget> kids) => SingleChildScrollView(
          // The dock rises over the end of the list: the last card scrolls clear of it.
          padding: const EdgeInsets.fromLTRB(20, 13, 20, 45),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: kids,
          ),
        );
        Widget column(List<Widget> kids) => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(
              children: [
                Semantics(
                  header: true,
                  label: 'Record',
                  child: const SizedBox(),
                ),
                Expanded(child: scroll(kids)),
              ],
            ),
          ),
        );
        switch (widget.pane) {
          case IdlePane.choose:
            return column(chooseKids);
          case IdlePane.status:
            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                // Nothing recorded yet: say what will be here instead of an empty half.
                child: scroll([
                  const SizedBox(height: 4),
                  ...statusKids,
                  if (bottomKids.isEmpty) ...[
                    const SizedBox(height: 40),
                    EmptyState(
                      needsLocation
                          ? 'Allow location to record outdoors: Start asks for it. Your week, your streak and your last activity show here once you have recorded something.'
                          : 'Your week, your streak and your last activity show here once you have recorded something.',
                      icon: WpIcons.activities,
                    ),
                  ] else
                    ...bottomKids,
                ]),
              ),
            );
          case IdlePane.all:
            return SafeArea(
              bottom: false,
              child: column([...topKids, ...bottomKids]),
            );
        }
      },
    );
  }
}

class _GroupLabel extends StatelessWidget {
  const _GroupLabel(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Text(
      text.toUpperCase(),
      style: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.84,
        color: context.wp.inkMuted,
      ),
    ),
  );
}

/// The chosen sport, large: its icon tile changes calmly when you pick another, with how it
/// will record underneath.
class _SportHero extends StatelessWidget {
  const _SportHero({
    required this.sport,
    required this.options,
    required this.gps,
  });
  final int sport;
  final SportOptions options;
  final bool gps;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final key = sportKeys[sport];
    final (curve, duration) = WpMotion.curve(context, WpMotion.effectsDefault);
    final how = !sportByCode(sport).showsDistance
        ? 'Time and heart rate'
        : gps && options.indoor
        ? 'Indoors · Auto-pause ${options.autoPause ? 'on' : 'off'}'
        : gps
        ? (options.liveOn && options.liveTo.isNotEmpty
              ? 'Live share on · ${options.intervalsOn ? 'Intervals ${options.intervals.short}' : 'Auto-pause ${options.autoPause ? 'on' : 'off'}'}'
              : options.intervalsOn
              ? 'Intervals ${options.intervals.short}'
              : 'Auto-pause ${options.autoPause ? 'on' : 'off'} · Cues ${options.cues ? 'on' : 'off'}')
        : 'Entered by hand';
    return Padding(
      padding: const EdgeInsets.only(top: 21),
      child: Row(
        children: [
          AnimatedSwitcher(
            duration: duration,
            switchInCurve: curve,
            switchOutCurve: curve,
            child: WpIconTile(
              key: ValueKey(key),
              icon: sportIcon(key),
              size: 81,
              radius: 29,
              iconSize: 39,
            ),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    sportLabels[sport],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 44,
                      height: 1.1,
                      fontWeight: FontWeight.w700,
                      color: c.ink,
                    ),
                  ),
                  Text(
                    how,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                      color: c.inkMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Your sports as one connected row: the outer ends are round, the joins tight, and the chosen
/// one rounds all four corners and takes the selected colour. More lists every sport. Holding a
/// sport opens its options.
class _SportPicker extends StatelessWidget {
  const _SportPicker({
    required this.sports,
    required this.selected,
    required this.onPick,
    required this.onOptions,
    required this.onMore,
  });
  final List<int> sports;
  final int selected;
  final ValueChanged<int> onPick;
  final ValueChanged<int> onOptions;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final n = sports.length + 1;
    return Row(
      children: [
        for (var i = 0; i < sports.length; i++) ...[
          if (i > 0) const SizedBox(width: 4),
          Expanded(
            child: _PickerItem(
              icon: sportIcon(sportKeys[sports[i]]),
              label: sportLabels[sports[i]],
              on: sports[i] == selected,
              first: i == 0,
              last: false,
              onTap: () => onPick(sports[i]),
              onLongPress: () => onOptions(sports[i]),
            ),
          ),
        ],
        const SizedBox(width: 4),
        Expanded(
          child: _PickerItem(
            icon: WpIcons.moreHorizontal,
            label: 'More',
            semantics: 'More sports',
            on: false,
            first: n == 1,
            last: true,
            onTap: onMore,
          ),
        ),
      ],
    );
  }
}

class _PickerItem extends StatelessWidget {
  const _PickerItem({
    required this.icon,
    required this.label,
    required this.on,
    required this.first,
    required this.last,
    required this.onTap,
    this.onLongPress,
    this.semantics,
  });
  final IconData icon;
  final String label;
  final bool on, first, last;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final String? semantics;

  static const _round = Radius.circular(31), _tight = Radius.circular(10);

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final (curve, duration) = WpMotion.curve(context, WpMotion.effectsDefault);
    final radius = on
        ? const BorderRadius.all(_round)
        : BorderRadius.horizontal(
            left: first ? _round : _tight,
            right: last ? _round : _tight,
          );
    return Semantics(
      button: true,
      selected: on,
      label: semantics ?? label,
      excludeSemantics: true,
      onTap: onTap,
      onLongPress: onLongPress,
      child: WpPress(
        onTap: onTap,
        onLongPress: onLongPress,
        haptic: null,
        scale: 0.97,
        child: AnimatedContainer(
          duration: duration,
          curve: curve,
          height: 82,
          decoration: BoxDecoration(
            color: on ? c.selected : null,
            borderRadius: radius,
            border: Border.all(color: on ? const Color(0x00000000) : c.outline),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                WpIcons.bold(icon),
                size: 29,
                color: on ? c.onSelected : c.ink,
              ),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.2,
                  fontWeight: FontWeight.w600,
                  color: on ? c.onSelected : c.ink,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The options sheet for one sport, opened from Options on its card. Auto-pause, countdown and
/// sound cues work; the rest are listed so you know they are coming, and say so.
Future<void> showSportOptions(
  BuildContext context,
  int sport,
  Settings settings, {
  AppDeps? deps,
}) => showWpSheet<void>(
  context,
  tall: true,
  builder: (c) => ListenableBuilder(
    listenable: settings,
    builder: (c, _) {
      final o = settings.optionsFor(sport);
      final unit = settings.imperial ? 'mile' : 'kilometre';
      return SafeArea(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(left: Sp.xs, bottom: Sp.m),
                  child: Text(
                    '${sportLabels[sport]} options',
                    style: Theme.of(c).textTheme.titleLarge,
                  ),
                ),
                WpGroup([
                  // Only where movement is measured: a gym or a court has nothing to pause on
                  // and no distance to announce.
                  if (sportByCode(sport).showsDistance)
                    WpGroupSwitch(
                      'Auto-pause',
                      subtitle: 'Moving time stops when you stop',
                      value: o.autoPause,
                      onChanged: (v) =>
                          settings.setOptions(sport, o.copyWith(autoPause: v)),
                    ),
                  if (sportByCode(sport).showsDistance)
                    WpGroupSwitch(
                      'Sound cues',
                      subtitle:
                          'Every $unit: distance, time and that $unit\'s time',
                      value: o.cues,
                      onChanged: (v) =>
                          settings.setOptions(sport, o.copyWith(cues: v)),
                    ),
                  WpGroupRow(
                    'Countdown',
                    value: o.countdownS == 0 ? 'Off' : '${o.countdownS} s',
                    onTap: () async {
                      final v = await showWpChoiceSheet<int>(
                        c,
                        title: 'Countdown',
                        options: [
                          for (final s in SportOptions.countdownChoices)
                            (s, s == 0 ? 'Off' : '$s seconds'),
                        ],
                        selected: o.countdownS,
                      );
                      if (v != null) {
                        settings.setOptions(sport, o.copyWith(countdownS: v));
                      }
                    },
                  ),
                  WpGroupRow(
                    'Data fields',
                    value: '${o.fields.length} shown',
                    onTap: () => showDataFields(
                      c,
                      settings,
                      sport,
                      askSteps: deps?.backend.stepsRequestPermission,
                    ),
                  ),
                  if (sportByCode(sport).usesGps && deps != null)
                    ValueListenableBuilder<FollowedRoute?>(
                      valueListenable: deps.followRoute,
                      builder: (context, route, _) => WpGroupRow(
                        'Route to follow',
                        value: route?.name ?? 'None',
                        onTap: () => showRoutePicker(c, deps, sport),
                      ),
                    ),
                  if (takesSessionPlan(sport) && deps != null)
                    ListenableBuilder(
                      listenable: deps.strength,
                      builder: (context, _) => WpGroupRow(
                        'Session plan',
                        value:
                            deps.strength
                                .plan(settings.sessionPlanFor(sport))
                                ?.name ??
                            'None',
                        onTap: () => showSessionPlanSheet(c, deps, sport),
                      ),
                    )
                  else
                    WpGroupRow(
                      'Interval workout',
                      value: o.intervalsOn ? o.intervals.short : 'Off',
                      onTap: () => showIntervalSheet(c, settings, sport),
                    ),
                  if (sportByCode(sport).usesGps &&
                      deps != null &&
                      deps.live.available)
                    WpGroupRow(
                      'Live share',
                      value: o.liveOn && o.liveTo.isNotEmpty
                          ? 'On, ${o.liveTo.length} ${o.liveTo.length == 1 ? 'person' : 'people'}'
                          : 'Off',
                      onTap: () => showLiveShareSheet(c, deps, sport),
                    ),
                ]),
              ],
            ),
          ),
        ),
      );
    },
  ),
);

/// Shown when Android may stop Waypoint in the background, which can end a long recording.
class _BatteryNotice extends StatelessWidget {
  const _BatteryNotice({required this.onAllow});
  final VoidCallback? onAllow;

  @override
  Widget build(BuildContext context) => WpCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(WpIcons.batteryLow, color: context.wp.warning),
            const SizedBox(width: Sp.s),
            Expanded(
              child: Text(
                'Android may stop long recordings to save battery.',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
          ],
        ),
        const SizedBox(height: Sp.s),
        WpButton.secondary(
          onPressed: onAllow,
          child: const Text('Allow background recording'),
        ),
      ],
    ),
  );
}
