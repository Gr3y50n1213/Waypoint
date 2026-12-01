import 'package:material_ui/material_ui.dart';

import 'privacy_policy_page.dart';
import 'design/wp_controls.dart';
import 'design/wp_layout.dart';
import 'design/wp_loading.dart';
import 'design/wp_overlays.dart';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import 'account_service.dart' show StorageUse, Allowance;
import 'backend.dart';
import 'deps.dart';
import 'format.dart' show Settings, dateOnly, dateTime;
import 'map_store.dart';
import 'privacy_page.dart';
import 'profile_screens.dart';
import 'diagnostics.dart';
import 'design/components.dart';
import 'theme.dart';
import 'design/wp_icons.dart';
import 'design/wp_haptics.dart';
import 'health_connect_mark.dart';
import 'health_connect_page.dart';
import 'strava_import_page.dart';
import 'sensors_card.dart';

const appVersion = '1.0.0';

class _PageScaffold extends StatelessWidget {
  const _PageScaffold(this.title, this.children);
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) =>
      WpPage(title: title, children: children);
}

/// One row of plain words: a statement and who or what it is about.
class _Fact extends StatelessWidget {
  const _Fact(
    this.title,
    this.body, {
    this.icon = WpIcons.done,
    this.tone = PillTone.positive,
  });
  final String title;
  final String body;
  final IconData icon;
  final PillTone tone;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final color = tone == PillTone.warning
        ? c.warning
        : tone == PillTone.neutral
        ? c.inkMuted
        : c.positive;
    return Padding(
      padding: const EdgeInsets.only(bottom: Sp.m),
      child: WpCard(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: color),
            const SizedBox(width: Sp.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: 2),
                  Text(body),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class PrivacyCenterPage extends StatelessWidget {
  const PrivacyCenterPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  Widget build(BuildContext context) {
    // Settings that need accounts say when they arrive instead of showing a value that does
    // nothing. Each row opens a plain explanation.
    Widget row(String label, String value, String why) => WpGroupRow(
      label,
      value: value,
      onTap: () => showWpSheet<void>(
        context,
        tall: true,
        builder: (c) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(Sp.xl, 0, Sp.xl, Sp.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: Theme.of(c).textTheme.titleLarge),
                const SizedBox(height: Sp.s),
                Text(why, style: Theme.of(c).textTheme.bodyLarge),
              ],
            ),
          ),
        ),
      ),
    );
    final me = deps.profile.available ? deps.profile.mine : null;
    void open(Widget page) {
      WpHaptics.play(WpHaptic.tap);
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));
    }

    const signIn = 'Sign in first';
    return _PageScaffold('Privacy center', [
      WpGroup([
        row(
          'Default audience',
          'Only you',
          'Every activity starts as Only you. You choose who sees each one when you save it or later from its page: Followers or Anyone. Posts of words and photos ask each time.',
        ),
        WpGroupRow(
          'Privacy zones',
          value: deps.sync.placesBroken
              ? 'Sharing paused'
              : deps.privacy.zones.isEmpty
              ? (deps.privacy.endsM > 0 ? 'Start and end hidden' : 'Off')
              : '${deps.privacy.zones.length} ${deps.privacy.zones.length == 1 ? 'zone' : 'zones'}',
          onTap: () => open(PrivacyZonesPage(deps: deps)),
        ),
        if (me == null) ...[
          row(
            'Who can follow me',
            signIn,
            'Once you have an account you choose: anyone, or only people you approve.',
          ),
          row(
            'Findable by name',
            signIn,
            'Once you have an account you choose whether people can find you by searching.',
          ),
        ] else ...[
          WpGroupRow(
            'Who can follow me',
            value: me.isPublic ? 'Anyone' : 'People I approve',
            onTap: () => open(EditProfilePage(deps: deps)),
          ),
          WpGroupRow(
            'Findable by name',
            value: me.findable ? 'On' : 'Off',
            onTap: () => open(EditProfilePage(deps: deps)),
          ),
        ],
      ]),
      const SizedBox(height: Sp.l),
      WpGroup([
        if (me == null)
          row(
            'Blocked people',
            signIn,
            'Blocking needs an account: a blocked person cannot see, find, cheer, comment on or message you.',
          )
        else
          WpGroupRow(
            'Blocked people',
            value: 'See and unblock',
            onTap: () => open(PeoplePage(deps: deps, kind: PeopleKind.blocked)),
          ),
        if (me != null)
          WpGroupRow(
            'Messages you stopped',
            value: 'See and undo',
            onTap: () => open(MessageStopsPage(deps: deps)),
          ),
        row(
          'Delayed sharing',
          'Not yet',
          'Posting an activity a while after you finish is planned. For now, share it when you are ready from its page.',
        ),
        row(
          'Live share',
          'You choose each time',
          'On Record, before you start, turn on Live share and pick who can follow that recording as it happens. Nobody else can, and it stops when you finish.',
        ),
        row(
          'App lock',
          'Not yet',
          'Locking Waypoint with your fingerprint or PIN is planned. Your activities are already stored encrypted on this phone.',
        ),
      ]),
      const SizedBox(height: Sp.l),
      WpGroup([
        WpGroupRow(
          'Privacy policy',
          onTap: () => open(const PrivacyPolicyPage()),
        ),
        row(
          'What can the server see?',
          'Almost nothing',
          'Your activities, routes, messages, locked posts and their photos and videos are locked on this phone before they are sent; the server keeps scrambled data it has no key for. It sees your username, who follows whom, when you sync and roughly how much, and anything you make public. Your privacy zones never leave this phone.',
        ),
      ]),
    ]);
  }
}

class BackupHealthPage extends StatefulWidget {
  const BackupHealthPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<BackupHealthPage> createState() => _BackupHealthPageState();
}

class _BackupHealthPageState extends State<BackupHealthPage> {
  AppDeps get deps => widget.deps;
  StorageUse? _storage;

  @override
  void initState() {
    super.initState();
    if (deps.account.session != null) {
      deps.account.storage().then((s) {
        if (mounted) setState(() => _storage = s);
      });
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([deps.account, deps.sync]),
    builder: (context, _) {
      final signedIn = deps.account.session != null && deps.sync.available;
      final last = deps.sync.lastSynced;
      final problem = deps.sync.problem;
      return _PageScaffold('Backup health', [
        const _Fact(
          'On this phone',
          'Your activities are saved here the moment you finish recording, and a recording in progress survives the app being closed.',
        ),
        if (!signedIn)
          const _Fact(
            'On your server',
            'Not signed in. Sign in or create an account in You to keep a locked copy of your activities on your server.',
            icon: WpIcons.offline,
            tone: PillTone.neutral,
          )
        else if (problem != null)
          _Fact(
            'On your server',
            'The last backup did not finish: $problem It tries again by itself.',
            icon: WpIcons.warning,
            tone: PillTone.warning,
          )
        else
          _Fact(
            'On your server',
            last == null
                ? 'Signed in. The first backup runs soon; your activities are locked on this phone before they are sent.'
                : 'Backed up ${dateTime(last.millisecondsSinceEpoch)}. Your activities are locked on this phone before they are sent, so the server cannot read them.',
          ),
        if (signedIn && _storage != null) StorageCard(_storage!),
        const _Fact(
          'Across the network',
          'Not set up. Backup to other servers arrives in a later version.',
          icon: WpIcons.offline,
          tone: PillTone.neutral,
        ),
        signedIn
            ? const _Fact(
                'What this means today',
                'If you lose this phone, sign in on a new one with your password and recovery key, and your activities come back from your server.',
                icon: WpIcons.info,
                tone: PillTone.neutral,
              )
            : const _Fact(
                'What this means today',
                'If you uninstall the app or clear its data, your activities are gone. Use Export on an activity to keep a copy as a GPX, TCX or FIT file.',
                icon: WpIcons.warning,
                tone: PillTone.warning,
              ),
      ]);
    },
  );
}

/// Storage on your server (mock-up approved 2026-11-16): each allowance as used of limit with a
/// bar, and a note on the one that is getting full.
class StorageCard extends StatelessWidget {
  const StorageCard(this.use, {super.key});
  final StorageUse use;

  /// From here a note says the allowance is getting full.
  static const fullFrom = 0.85;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = context.wp;
    Widget row(String label, Allowance a, String fullNote) {
      final full = a.share >= fullFrom;
      final color = full ? c.warning : c.positive;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: Sp.s),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(child: Text(label, style: t.titleSmall)),
                const SizedBox(width: Sp.s),
                Text('${bytesText(a.used)} of ${bytesText(a.limit)}', style: t.bodyMedium),
              ],
            ),
            const SizedBox(height: Sp.s),
            Semantics(
              label: '${(a.share * 100).round()} percent used',
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: a.used > 0 ? a.share.clamp(0.02, 1.0) : 0,
                  minHeight: 8,
                  color: color,
                  backgroundColor: color.withValues(alpha: 0.16),
                ),
              ),
            ),
            if (full) ...[
              const SizedBox(height: Sp.s),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(WpIcons.warning, size: 16, color: c.warning),
                  const SizedBox(width: Sp.s),
                  Expanded(child: Text(fullNote, style: t.bodySmall)),
                ],
              ),
            ],
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: Sp.m),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const WpGroupLabel('Storage on your server'),
          WpCard(
            child: Column(
              children: [
                row(
                  'Activities and routes',
                  use.backups,
                  'Getting full. When it is full, new activities stay on this phone until there is room.',
                ),
                row(
                  'Photos and videos',
                  use.media,
                  'Getting full. Deleting old posts with videos frees space here. Nothing is removed for you.',
                ),
                row(
                  'Posts and messages',
                  use.written,
                  'Getting full. Deleting old posts frees space here. Nothing is removed for you.',
                ),
              ],
            ),
          ),
          const SizedBox(height: Sp.s),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Sp.s),
            child: Text(
              'The same allowance for everyone. When your backup space is full, new activities stay on this phone and go up once there is room. Nothing is ever deleted to make space.',
              style: t.bodySmall?.copyWith(color: c.inkMuted),
            ),
          ),
        ],
      ),
    );
  }
}

/// "212 MB", "1.7 GB", "3 MB" (powers of 1024, as the server's limits are set).
String bytesText(int b) {
  const mb = 1024 * 1024, gb = 1024 * mb;
  if (b >= gb) {
    final v = b / gb;
    return '${v >= 10 || v == v.roundToDouble() ? v.round() : v.toStringAsFixed(1)} GB';
  }
  if (b >= mb) return '${(b / mb).round()} MB';
  if (b > 0) return '${(b / 1024).ceil()} KB';
  return '0 MB';
}

/// What connects to Waypoint on this phone: Bluetooth sensors, apps (Health Connect, the Strava
/// archive) and files. Not the phones and tablets your account is signed in on: those are under
/// Account, Linked devices.
class SensorsAndAppsPage extends StatelessWidget {
  const SensorsAndAppsPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  Widget build(BuildContext context) => _PageScaffold('Sensors and apps', [
    const WpGroupLabel('Sensors'),
    SensorsCard(backend: deps.backend),
    const SizedBox(height: Sp.l),
    const WpGroupLabel('Apps'),
    WpGroup([
      WpGroupRow(
        'Health Connect',
        subtitle: 'Samsung Health, Fitbit and more',
        leading: HealthConnectMark(backend: deps.backend),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => HealthConnectPage(deps: deps),
          ),
        ),
      ),
      WpGroupRow(
        'Strava archive',
        subtitle: 'Bring in your past workouts',
        leading: const Icon(WpIcons.upload),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(builder: (_) => StravaImportPage(deps: deps)),
        ),
      ),
    ]),
    const SizedBox(height: Sp.l),
    const WpGroupLabel('Files'),
    const WpGroup([
      WpGroupRow(
        'GPX, TCX and FIT files',
        subtitle: 'Add them from the Log tab',
        leading: Icon(WpIcons.upload),
      ),
    ]),
    const SizedBox(height: Sp.l),
    const WpGroupLabel('Coming later'),
    const WpGroup([
      WpGroupRow(
        'Garmin, Polar, Suunto, COROS',
        subtitle: 'Once each maker approves Waypoint',
        leading: Icon(WpIcons.time),
      ),
    ]),
  ]);
}

/// Offline maps and their storage: what is kept on this phone, why, and for how long.
class OfflineMapsPage extends StatefulWidget {
  const OfflineMapsPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<OfflineMapsPage> createState() => _OfflineMapsPageState();
}

class _OfflineMapsPageState extends State<OfflineMapsPage> {
  String? _message;

  /// The message is a failure (import refused), shown in the warning colour, not the green.
  bool _messageBad = false;
  List<MapArea>? _areas;
  int _total = 0;

  AppDeps get _d => widget.deps;

  @override
  void initState() {
    super.initState();
    _d.mapStore.addListener(_load);
    _d.maps.addListener(_load);
    _load(rescan: true);
  }

  @override
  void dispose() {
    _d.mapStore.removeListener(_load);
    _d.maps.removeListener(_load);
    super.dispose();
  }

  Future<void> _load({bool rescan = false}) async {
    try {
      // Counted again on opening, so the sizes are right even after a crash.
      if (rescan) await _d.mapStore.rescan();
      final areas = await _d.mapStore.areas();
      final total = await _d.mapStore.totalBytes();
      if (mounted) {
        setState(() {
          _areas = areas;
          _total = total;
        });
      }
    } on Object catch (e) {
      AppLog.add('offline maps page', e);
      if (mounted) setState(() => _areas = const []);
    }
  }

  Future<void> _add() async {
    try {
      final name = await _d.backend.importMap();
      if (name != null) {
        await _d.maps.refresh();
        setState(() {
          _message = 'Added $name.';
          _messageBad = false;
        });
      }
    } on BackendError catch (e) {
      setState(() {
        _message = 'Could not add that map: ${e.message}';
        _messageBad = true;
      });
    }
  }

  Future<void> _chooseLimit() async {
    final s = _d.settings;
    final v = await showWpChoiceSheet<int>(
      context,
      title: 'Storage limit',
      options: [
        for (final mb in Settings.mapsLimits)
          (mb, storageSize(mb * 1000 * 1000)),
      ],
      selected: s.mapsLimitMb,
    );
    if (v == null) return;
    s.mapsLimitMb = v;
    await _d.autoMaps.tidy();
    await _load();
  }

  Future<void> _areaActions(MapArea a) async {
    final v = await showWpActions<String>(
      context,
      title: a.label,
      subtitle: storageSize(a.bytes),
      actions: [
        if (!a.home)
          const WpAction('home', 'Make this my home area', WpIcons.pin),
        const WpAction(
          'remove',
          'Remove from this phone',
          WpIcons.delete,
          destructive: true,
        ),
      ],
    );
    if (!mounted || v == null) return;
    if (v == 'home') {
      await _d.mapStore.chooseHome(a.square);
    } else if (v == 'remove') {
      await _remove(a);
    }
  }

  Future<void> _remove(MapArea a) async {
    final ok = await showWpConfirm(
      context,
      title: 'Remove ${a.label}?',
      message: a.home
          ? 'This is your home area. Its maps are deleted from this phone and come back the next time they are needed.'
          : 'Its maps are deleted from this phone and come back the next time they are needed.',
      cancel: 'Keep',
      confirm: 'Remove',
      destructive: true,
    );
    if (!ok) return;
    await _d.mapStore.remove(a.square, onMapRemoved: _d.maps.refresh);
  }

  String _why(MapArea a) {
    if (a.home) return 'Home area, always kept';
    final days = DateTime.now()
        .difference(DateTime.fromMillisecondsSinceEpoch(a.usedMs))
        .inDays;
    final used = days <= 0
        ? 'Used today'
        : days == 1
        ? 'Used yesterday'
        : 'Used $days days ago';
    return '$used, kept until ${dateOnly(a.removedAfter()!.millisecondsSinceEpoch)}';
  }

  String _what(MapArea a) => [
    if (a.mapBytes > 0) 'map',
    if (a.pictureBytes > 0) 'Terrain and Satellite',
  ].join(' with ');

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([_d.maps, _d.settings, _d.autoMaps]),
      builder: (context, _) {
        final s = _d.settings;
        final added = [
          for (final r in _d.maps.regions)
            if (!r.name.startsWith('auto_')) r,
        ];
        final areas = _areas;
        final limit = s.mapsLimitMb * 1000 * 1000;
        final status = _d.autoMaps.status;
        return _PageScaffold('Offline maps', [
          Text(
            'Maps for the places you go are kept on this phone, so the standard map, Terrain and Satellite work with no signal. '
            'They come from your server with no account and are checked for newer map data every week. The server is told only which areas to send; where exactly you are stays on this phone.',
            style: t.textTheme.bodyMedium,
          ),
          const SizedBox(height: Sp.m),
          if (_d.autoMaps.available) ...[
            WpGroup([
              WpGroupSwitch(
                'Download maps automatically',
                subtitle: 'Your home area, the places you usually go, where you are, and the area around you while you record, even with signal.',
                value: s.autoMaps,
                onChanged: (v) {
                  s.autoMaps = v;
                  if (v) _d.autoMaps.run();
                },
              ),
              WpGroupSwitch(
                'Only on Wi-Fi',
                subtitle: 'Wait for Wi-Fi so mobile data is never used.',
                value: s.mapsWifiOnly,
                onChanged: s.autoMaps
                    ? (v) {
                        s.mapsWifiOnly = v;
                        _d.autoMaps.run();
                      }
                    : null,
              ),
            ]),
            if (status != null) ...[
              const SizedBox(height: Sp.s),
              Row(
                children: [
                  if (_d.autoMaps.running) ...[
                    const WpSpinner(size: 14),
                    const SizedBox(width: Sp.s),
                  ],
                  Expanded(child: Text(status, style: t.textTheme.bodySmall)),
                ],
              ),
            ],
          ],
          if (_message != null) ...[
            const SizedBox(height: Sp.m),
            NoticeBanner(
              _message!,
              icon: _messageBad ? WpIcons.warning : WpIcons.info,
              tone: _messageBad ? PillTone.warning : PillTone.positive,
            ),
          ],
          const WpGroupLabel('Storage'),
          WpCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${storageSize(_total)} of ${storageSize(limit)}',
                  style: t.textTheme.titleMedium,
                ),
                const SizedBox(height: Sp.s),
                Semantics(
                  label:
                      'Maps use ${storageSize(_total)} of ${storageSize(limit)}',
                  // The sentence says it; the bar itself is not read out.
                  child: ExcludeSemantics(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: limit == 0
                            ? 0
                            : (_total / limit).clamp(0.0, 1.0),
                        minHeight: 8,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: Sp.s),
                Text(
                  'An area you have not used for 30 days is removed by itself; your home area never is. At the limit, the areas used longest ago go first. A place you travel to is kept while you are there and for 30 days after.',
                  style: t.textTheme.bodySmall,
                ),
              ],
            ),
          ),
          const SizedBox(height: Sp.m),
          WpGroup([
            WpGroupRow(
              'Storage limit',
              value: storageSize(limit),
              onTap: _chooseLimit,
            ),
          ]),
          const WpGroupLabel('Areas on this phone'),
          if (areas == null)
            Text(
              'Counting the maps on this phone.',
              style: t.textTheme.bodySmall,
            )
          else if (areas.isEmpty && added.isEmpty)
            const EmptyState(
              'No offline map installed yet. Maps arrive by themselves once Waypoint knows where you go, or add a .pmtiles map file.',
              icon: WpIcons.map,
            )
          else if (areas.isEmpty)
            Text('None downloaded yet.', style: t.textTheme.bodySmall)
          else
            WpGroup([
              for (final a in areas)
                WpGroupRow(
                  a.nameFrom(
                    areas.where((x) => x.home).firstOrNull,
                    imperial: s.imperial,
                  ),
                  subtitle:
                      '${storageSize(a.bytes)}, ${_what(a)}. ${_why(a)}. Square ${a.label}.',
                  onTap: () => _areaActions(a),
                  onLongPress: () => _areaActions(a),
                  trailing: WpIconButton(
                    tooltip:
                        'Remove ${a.nameFrom(areas.where((x) => x.home).firstOrNull, imperial: s.imperial)}',
                    icon: const Icon(WpIcons.delete),
                    onPressed: () => _remove(a),
                  ),
                ),
            ]),
          if (added.isNotEmpty) ...[
            const WpGroupLabel('Map files you added'),
            WpGroup([
              for (final r in added)
                WpGroupRow(
                  r.label,
                  subtitle:
                      '${storageSize(r.bytes)}, zoom ${r.minZoom} to ${r.maxZoom}. Kept until you remove it; not counted in the limit.',
                  trailing: WpIconButton(
                    tooltip: 'Remove ${r.label}',
                    icon: const Icon(WpIcons.delete),
                    onPressed: () => _d.maps.delete(r),
                  ),
                ),
            ]),
          ],
          const SizedBox(height: Sp.m),
          WpButton.secondaryIcon(
            onPressed: _add,
            icon: const Icon(WpIcons.add),
            label: const Text('Add a map file'),
          ),
        ]);
      },
    );
  }
}

class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) => _PageScaffold('About Waypoint', [
    const _Fact(
      'Version',
      appVersion,
      icon: WpIcons.info,
      tone: PillTone.neutral,
    ),
    const _Fact(
      'Free, for everyone',
      'There is no paywall, no ads and no tracking. Waypoint is open source software under the AGPL licence.',
      icon: WpIcons.heart,
      tone: PillTone.neutral,
    ),
    const _Fact(
      'Map credits',
      'Map data from OpenStreetMap contributors (ODbL). Map tiles built from the Protomaps data build.',
      icon: WpIcons.map,
      tone: PillTone.neutral,
    ),
    WpButton.secondaryIcon(
      onPressed: () => showLicensePage(
        context: context,
        applicationName: 'Waypoint',
        applicationVersion: appVersion,
      ),
      icon: const Icon(WpIcons.file),
      label: const Text('Open source licences'),
    ),
    const SizedBox(height: Sp.m),
    const _Fact(
      'Terrain and Satellite',
      'In the United States: USGS The National Map (public domain). Satellite elsewhere: '
          'EOxCloudless 2016 by EOX IT Services GmbH (Contains modified Copernicus Sentinel data 2016), CC BY 4.0. '
          'Terrain elsewhere is drawn by your server from Terrain Tiles on AWS (Mapzen), made from: '
          '3DEP, SRTM and GMTED2010 data courtesy of the U.S. Geological Survey; '
          'ETOPO1 from the U.S. National Oceanic and Atmospheric Administration; '
          'EU-DEM, produced using Copernicus data and information funded by the European Union; '
          'ArcticDEM (DigitalGlobe imagery, NSF awards 1043681, 1559691 and 1542736); '
          '© Commonwealth of Australia (Geoscience Australia) 2017; '
          '© offene Daten Österreichs, Digitales Geländemodell (DGM) Österreich; '
          'information licensed under the Open Government Licence, Canada; '
          'INEGI, Continental relief, 2016 (Mexico); '
          'Crown copyright Land Information New Zealand and the New Zealand Government; '
          '© Kartverket (Norway); '
          '© Environment Agency copyright and/or database right 2015 (United Kingdom).',
      icon: WpIcons.map,
      tone: PillTone.neutral,
    ),
  ]);
}

/// The local diagnostics log (see diagnostics.dart). Read-only here; copying it is the user's choice.
class DiagnosticsPage extends StatefulWidget {
  const DiagnosticsPage({super.key});

  @override
  State<DiagnosticsPage> createState() => _DiagnosticsPageState();
}

class _DiagnosticsPageState extends State<DiagnosticsPage> {
  String? _copied;

  @override
  Widget build(BuildContext context) {
    final entries = AppLog.entries;
    final t = Theme.of(context);
    return _PageScaffold('Diagnostics', [
      Text(
        'A short list of things that went wrong without stopping the app. It is kept on this phone only and holds no activity data or places. If you report a problem you can copy it and read it first.',
        style: t.textTheme.bodyMedium,
      ),
      const SizedBox(height: Sp.m),
      if (_copied != null) ...[
        NoticeBanner(_copied!, tone: PillTone.positive),
        const SizedBox(height: Sp.m),
      ],
      if (entries.isEmpty)
        const EmptyState('Nothing has gone wrong since the app started.')
      else
        WpCard(
          child: SelectableText(
            entries.reversed.join('\n'),
            style: t.textTheme.bodySmall,
          ),
        ),
      const SizedBox(height: Sp.m),
      Wrap(
        spacing: Sp.s,
        runSpacing: Sp.s,
        children: [
          WpButton.secondaryIcon(
            onPressed: entries.isEmpty
                ? null
                : () async {
                    await Clipboard.setData(
                      ClipboardData(text: entries.reversed.join('\n')),
                    );
                    if (mounted) {
                      setState(
                        () => _copied = 'Copied. Nothing was sent anywhere.',
                      );
                    }
                  },
            icon: const Icon(WpIcons.copy),
            label: const Text('Copy the list'),
          ),
          WpButton.secondaryIcon(
            onPressed: entries.isEmpty
                ? null
                : () => setState(() {
                    AppLog.clear();
                    _copied = null;
                  }),
            icon: const Icon(WpIcons.delete),
            label: const Text('Clear the list'),
          ),
        ],
      ),
    ]);
  }
}

/// Which news shows as a notification while Waypoint is closed. Waypoint checks your server
/// for news about every 15 minutes; a notification names who did what, never message words.
class NotificationsPage extends StatefulWidget {
  const NotificationsPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends State<NotificationsPage>
    with WidgetsBindingObserver {
  late final Future<String?> _pushApp = deps.phone.pushApp();
  AppDeps get deps => widget.deps;

  /// Whether Android lets Waypoint show notifications; asked again on coming back from
  /// Android's settings.
  bool? _allowed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    try {
      final p = await deps.backend.permissions();
      if (mounted) setState(() => _allowed = p.notifications);
    } on BackendError catch (e) {
      AppLog.add('notification permission', e);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: deps.settings,
    builder: (context, _) => _PageScaffold('Notifications', [
      if (_allowed == false) ...[
        const NoticeBanner(
          'Android has notifications from Waypoint turned off, so none of these arrive. Allow them in Android\'s settings.',
          icon: WpIcons.bell,
          tone: PillTone.warning,
        ),
        const SizedBox(height: Sp.s),
        Align(
          alignment: Alignment.centerLeft,
          child: WpButton.tonal(
            onPressed: () => deps.backend.openNotificationSettings(),
            child: const Text('Open Android settings'),
          ),
        ),
        const SizedBox(height: Sp.m),
      ],
      const WpGroupLabel('Tell me about'),
      WpGroup([
        for (final (kind, label) in Settings.notifyKinds)
          WpGroupSwitch(
            label,
            value: deps.settings.notifyOn(kind),
            onChanged: (v) => deps.settings.setNotify(kind, v),
          ),
      ]),
      const SizedBox(height: Sp.l),
      const _Fact(
        'What a notification shows',
        'Who did what, like "sam cheered your activity". Message words and post words stay locked in the app. On a locked screen it only says there is something new.',
        icon: WpIcons.lock,
        tone: PillTone.neutral,
      ),
      FutureBuilder<String?>(
        future: _pushApp,
        builder: (context, snap) {
          final app = snap.data;
          return app == null
              ? const _Fact(
                  'About every 15 minutes',
                  'While the app is closed, Waypoint checks your server for news about every 15 minutes, when the phone allows it. For news right away without a Google account, install a UnifiedPush app such as ntfy, then open Waypoint once.',
                  icon: WpIcons.info,
                  tone: PillTone.neutral,
                )
              : _Fact(
                  'Right away, through $app',
                  'Your server wakes the phone through $app when there is news. The wake-up itself says nothing; the phone then asks your server what is new.',
                );
        },
      ),
      const _Fact(
        'Your phone has the last word',
        'Android\'s own notification settings for Waypoint can also turn each kind off.',
        icon: WpIcons.info,
        tone: PillTone.neutral,
      ),
    ]),
  );
}

/// People you reported a message from: neither of you can message the other until you undo it
/// here (server/src/moderation.rs, message stops). Undoing tells nobody.
class MessageStopsPage extends StatefulWidget {
  const MessageStopsPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<MessageStopsPage> createState() => _MessageStopsPageState();
}

class _MessageStopsPageState extends State<MessageStopsPage> {
  List<String>? _people;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p = await widget.deps.social.messageStops();
      if (mounted) setState(() => _people = p);
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not load the list. Try again when you are online.');
    }
  }

  Future<void> _lift(String username) async {
    try {
      await widget.deps.social.liftMessageStop(username);
      WpHaptics.play(WpHaptic.success);
      if (!mounted) return;
      setState(() => _people = [...?_people]..remove(username));
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('You and @$username can message each other again.')));
    } catch (e) {
      WpHaptics.play(WpHaptic.reject);
      if (mounted) setState(() => _error = 'Could not undo it. Try again when you are online.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final people = _people;
    return WpPage(
      title: 'Messages you stopped',
      children: [
        Text(
          'When you report a message, neither of you can message the other. Only you can undo it, and nobody is told.',
          style: t.textTheme.bodyMedium,
        ),
        const SizedBox(height: Sp.l),
        if (_error != null) Text(_error!, style: t.textTheme.bodySmall?.copyWith(color: context.wp.danger)),
        if (people == null && _error == null)
          const Center(child: WpLoading())
        else if (people != null && people.isEmpty)
          const EmptyState('Nobody. Reporting a message from someone puts them here.', icon: WpIcons.send)
        else if (people != null)
          WpGroup([
            for (final u in people)
              WpGroupRow('@$u', value: 'Undo', onTap: () => _lift(u)),
          ]),
      ],
    );
  }
}
