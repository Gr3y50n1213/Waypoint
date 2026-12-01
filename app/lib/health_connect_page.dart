import 'package:material_ui/material_ui.dart';

import 'privacy_policy_page.dart';
import 'backend.dart';
import 'deps.dart';
import 'diagnostics.dart' show AppLog;
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_loading.dart';
import 'format.dart';
import 'log_weeks.dart' show hoursMinutes;
import 'models.dart';
import 'theme.dart';

/// Health Connect (docs/health-sync-plan.md): workouts that Samsung Health, Fitbit and other apps
/// keep there, brought into the Log when the person chooses, with their heart rate, distance and
/// route. Reading only, in this version; nothing is written to Health Connect.
class HealthConnectPage extends StatefulWidget {
  const HealthConnectPage({super.key, required this.deps, this.now});
  final AppDeps deps;

  /// The clock, for tests.
  final DateTime Function()? now;

  /// How far back it looks: Health Connect gives other apps' data for 30 days without the
  /// separate history permission.
  static const days = 30;

  static const exercise = 'android.permission.health.READ_EXERCISE';
  static const routes = 'android.permission.health.READ_EXERCISE_ROUTES';

  @override
  State<HealthConnectPage> createState() => _HealthConnectPageState();
}

class _HealthConnectPageState extends State<HealthConnectPage>
    with WidgetsBindingObserver {
  String? _status;
  List<String> _granted = const [];
  List<HealthWorkout>? _workouts;
  Set<String> _imported = const {};
  final Set<String> _chosen = {};
  bool _busy = false;
  HealthWrite _write = const HealthWrite();
  String? _writeNote;

  /// After asking to read (or for routes): Health Connect did not allow it.
  String? _readNote;

  /// Whether this Health Connect can grant other apps' routes at all.
  bool _routesPossible = true;
  String? _message;
  String? _error;

  Backend get _b => widget.deps.backend;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Back from the store or from Health Connect's own settings: look again.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  bool get _connected => _granted.contains(HealthConnectPage.exercise);

  /// Workouts not yet in the Log that have a route Health Connect does not share with Waypoint.
  /// Ones with no route at all (common with bands and watches) are nothing to fix.
  int get _routesHeldBack => (_workouts ?? const <HealthWorkout>[])
      .where((w) => w.route == 'blocked' && !_imported.contains(w.sourceId))
      .length;

  Future<void> _load() async {
    try {
      final status = await _b.healthStatus();
      final granted = status == 'available'
          ? await _b.healthGranted()
          : const <String>[];
      final write = status == 'available'
          ? await _b.healthWriteSettings()
          : const HealthWrite();
      final routesPossible =
          status == 'available' && await _b.healthRoutesPossible();
      List<HealthWorkout>? list;
      Set<String> imported = const {};
      if (granted.contains(HealthConnectPage.exercise)) {
        final now = widget.now?.call() ?? DateTime.now();
        final since = now.subtract(
          const Duration(days: HealthConnectPage.days),
        );
        list = await _b.healthWorkouts(since.millisecondsSinceEpoch);
        imported = await _b.importedIds();
      }
      if (!mounted) return;
      setState(() {
        _status = status;
        _granted = granted;
        _routesPossible = routesPossible;
        _write = write;
        _workouts = list;
        _imported = imported;
        // Everything not yet in the Log is chosen to start with.
        _chosen
          ..clear()
          ..addAll([
            for (final w in list ?? const <HealthWorkout>[])
              if (!imported.contains(w.sourceId)) w.id,
          ]);
      });
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = _plain(e, 'load'));
    }
  }

  /// What went wrong, in words a person can act on. The raw message goes to the app log only.
  String _plain(BackendError e, String doing) {
    AppLog.add('health connect $doing', e.detail);
    return e.detail.contains('could not show its question') ||
            e.detail.contains('No Activity')
        ? 'Health Connect\'s question did not open. Open Health Connect and allow Waypoint there.'
        : 'Health Connect did not answer. Try again in a moment.';
  }

  /// Asks Health Connect to let Waypoint read ([routes]: the routes too, already connected).
  Future<void> _connect({bool routes = false}) async {
    setState(() {
      _busy = true;
      _error = null;
      _readNote = null;
    });
    try {
      await _b.healthRequest();
      await _load();
      if (!mounted) return;
      setState(() {
        _readNote = !_connected
            ? 'Health Connect did not allow reading. If it did not ask, Android stops asking after two refusals: open Health Connect and allow Waypoint there.'
            : routes && _routesHeldBack > 0
            ? 'Health Connect still does not share those routes. Open Health Connect to allow them.'
            : null;
      });
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = _plain(e, 'ask'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _manage() async {
    final ok = await _b.healthManage();
    if (!ok && mounted) {
      setState(
        () => _error = 'Health Connect did not open. Open it from your phone\'s Settings, then allow Waypoint there.',
      );
    }
  }

  Future<void> _install() async {
    final ok = await _b.healthInstall();
    if (!ok && mounted) {
      setState(
        () => _error = 'Google Play did not open. Install Health Connect from Google Play yourself, then come back here.',
      );
    }
  }

  /// A note with the way out: Health Connect's own page for Waypoint.
  List<Widget> _noteWithManage(String note) => [
    NoticeBanner(note, icon: WpIcons.info),
    const SizedBox(height: Sp.s),
    WpButton.secondary(
      onPressed: _manage,
      child: const Text('Open Health Connect'),
    ),
  ];

  /// Saving to Health Connect on or off, and the route. Turning on asks Health Connect first;
  /// nothing is saved until it allows it.
  Future<void> _setWrite({required bool on, required bool route}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      var w = await _b.healthWriteSettings();
      if (on && (!w.allowed || (route && !w.routeAllowed))) {
        await _b.healthWriteRequest(route: route);
        w = await _b.healthWriteSettings();
      }
      final ok = !on || w.allowed;
      final withRoute = route && w.routeAllowed;
      await _b.healthWriteSet(on: on && ok, route: on && ok && withRoute);
      final now = await _b.healthWriteSettings();
      if (!mounted) return;
      setState(() {
        _write = now;
        _writeNote = !ok
            ? 'Health Connect did not allow saving, so nothing is saved there. If it did not ask, open Health Connect and allow Waypoint there.'
            : on && route && !withRoute
            ? 'Saving is on, without the route: Health Connect did not allow routes.'
            : null;
      });
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = _plain(e, 'save setting'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<Widget> _writeSection(BuildContext context) {
    final t = Theme.of(context);
    final w = _write;
    return [
      const SizedBox(height: Sp.xl),
      const WpGroupLabel('Save to Health Connect'),
      if (_writeNote != null) ...[
        ..._noteWithManage(_writeNote!),
        const SizedBox(height: Sp.m),
      ],
      WpGroup([
        WpGroupSwitch(
          'Save your recordings there',
          subtitle: 'So Samsung Health, Fitbit and others can count them',
          value: w.on,
          onChanged: _busy ? null : (v) => _setWrite(on: v, route: w.route),
        ),
        WpGroupSwitch(
          'Include the route',
          subtitle: 'Any app you allow in Health Connect can read it. Your privacy zones and the start and end are left out.',
          value: w.on && w.route,
          onChanged: _busy || !w.on
              ? null
              : (v) => _setWrite(on: true, route: v),
        ),
      ]),
      const SizedBox(height: Sp.s),
      Text(
        'Only workouts recorded in Waypoint. Turning this off keeps what is already there.',
        style: t.textTheme.bodySmall,
      ),
      const SizedBox(height: Sp.xl),
      WpGroup([
        WpGroupRow(
          'Waypoint in Health Connect',
          subtitle: 'See or change what Waypoint may read and save',
          trailing: WpButton.tonal(
            onPressed: _manage,
            child: const Text('Open'),
          ),
        ),
        WpGroupRow(
          'How Waypoint uses this data',
          subtitle: 'Kept on this phone, locked before any backup, never sold',
          onTap: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) =>
                  const PrivacyPolicyPage(section: 'Health Connect'),
            ),
          ),
        ),
      ]),
    ];
  }

  Future<void> _bringIn() async {
    final list = _workouts ?? const <HealthWorkout>[];
    final ids = [
      for (final w in list)
        if (_chosen.contains(w.id)) w.id,
    ];
    if (ids.isEmpty) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    var added = 0, there = 0, failed = 0, enriched = 0;
    for (final id in ids) {
      try {
        final r = await _b.healthImport(id);
        if (r.added) {
          added++;
        } else {
          there++;
          if (r.filled.isNotEmpty) enriched++;
        }
      } on BackendError {
        failed++;
      }
    }
    // The Log, the Feed and Progress show what came in.
    widget.deps.logRevision.value++;
    final parts = [
      if (added > 0) 'Added $added to your Log.',
      if (there > 0)
        '$there ${there == 1 ? 'was' : 'were'} already there (recorded here or brought in before)${enriched > 0 ? '; $enriched gained heart rate or other data from the copy' : ''}.',
      if (failed > 0) '$failed could not be read from Health Connect.',
    ];
    await _load();
    if (mounted) {
      setState(() {
        _busy = false;
        _message = parts.join(' ');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return WpPage(title: 'Health Connect', children: _content(context));
  }

  List<Widget> _content(BuildContext context) {
    final status = _status;
    if (status == null) {
      if (_error == null) return const [Center(child: WpLoading())];
      return [
        NoticeBanner(_error!, icon: WpIcons.error, tone: PillTone.danger),
        const SizedBox(height: Sp.m),
        WpButton.secondary(onPressed: _load, child: const Text('Try again')),
      ];
    }
    return [
      if (_error != null) ...[
        NoticeBanner(_error!, icon: WpIcons.error, tone: PillTone.danger),
        const SizedBox(height: Sp.l),
      ],
      ..._body(context, status),
    ];
  }

  List<Widget> _body(BuildContext context, String status) {
    final t = Theme.of(context);
    final about = Text(
      'Bring in workouts from Samsung Health, Fitbit and other apps. What Waypoint reads stays on this phone, encrypted. Nothing is written to Health Connect unless you turn on saving.',
      style: t.textTheme.bodyLarge,
    );
    switch (status) {
      case 'none':
        return const [
          EmptyState(
            'Health Connect needs Android 9 or newer, so this phone cannot use it.',
            icon: WpIcons.devices,
          ),
        ];
      case 'missing' || 'update':
        return [
          about,
          const SizedBox(height: Sp.l),
          NoticeBanner(
            status == 'missing'
                ? 'On this phone, Health Connect is a separate app from Google. Install it from Google Play (it is free), then come back here.'
                : 'Health Connect needs an update from Google Play before Waypoint can use it.',
            icon: WpIcons.info,
          ),
          const SizedBox(height: Sp.m),
          WpButton.primary(
            onPressed: _install,
            child: Text(
              status == 'missing'
                  ? 'Get Health Connect on Google Play'
                  : 'Update on Google Play',
            ),
          ),
          const SizedBox(height: Sp.s),
          Text(
            'Waypoint looks again when you come back. Android 14 and newer have Health Connect built in.',
            style: t.textTheme.bodySmall,
          ),
        ];
    }
    if (!_connected) {
      return [
        about,
        const SizedBox(height: Sp.l),
        WpButton.primary(
          onPressed: _busy ? null : _connect,
          child: const Text('Connect Health Connect'),
        ),
        const SizedBox(height: Sp.s),
        Text(
          'Health Connect asks you what Waypoint may read. You can change it there any time.',
          style: t.textTheme.bodySmall,
        ),
        if (_readNote != null) ...[
          const SizedBox(height: Sp.m),
          ..._noteWithManage(_readNote!),
        ],
        ..._writeSection(context),
      ];
    }
    final list = _workouts ?? const <HealthWorkout>[];
    final waiting = list.where((w) => !_imported.contains(w.sourceId)).toList();
    final chosen = waiting.where((w) => _chosen.contains(w.id)).length;
    return [
      if (_readNote != null) ...[
        ..._noteWithManage(_readNote!),
        const SizedBox(height: Sp.l),
      ] else if (_routesHeldBack > 0 && _routesPossible) ...[
        NoticeBanner(
          _routesHeldBack == 1
              ? '1 workout has a route that Health Connect does not share with Waypoint yet, so it would come in without its map.'
              : '$_routesHeldBack workouts have a route that Health Connect does not share with Waypoint yet, so they would come in without their map.',
          icon: WpIcons.route,
        ),
        const SizedBox(height: Sp.s),
        WpButton.secondary(
          onPressed: _busy ? null : () => _connect(routes: true),
          child: const Text('Allow routes'),
        ),
        const SizedBox(height: Sp.l),
      ] else if (_routesHeldBack > 0) ...[
        NoticeBanner(
          'Health Connect on this phone shares a route only with the app that recorded it, so ${_routesHeldBack == 1 ? '1 workout comes' : '$_routesHeldBack workouts come'} in without its map. A Health Connect update or Android 15 changes this.',
          icon: WpIcons.route,
        ),
        const SizedBox(height: Sp.l),
      ],
      if (_message != null) ...[
        NoticeBanner(_message!, icon: WpIcons.check, tone: PillTone.positive),
        const SizedBox(height: Sp.m),
      ],
      if (list.isEmpty)
        const EmptyState(
          'No workouts from other apps in the last 30 days. They show up once those apps sync.',
          icon: WpIcons.activities,
        )
      else ...[
        WpGroupLabel('Last ${HealthConnectPage.days} days'),
        WpGroup([for (final w in list) _row(context, w)]),
        const SizedBox(height: Sp.l),
        if (waiting.isNotEmpty)
          WpButton.primary(
            onPressed: _busy || chosen == 0 ? null : _bringIn,
            child: _busy
                ? const WpLoading(size: 20)
                : Text(
                    chosen == 1
                        ? 'Add 1 workout to your Log'
                        : 'Add $chosen workouts to your Log',
                  ),
          ),
      ],
      const SizedBox(height: Sp.m),
      Text(
        'Workouts already in your Log are never added twice.',
        style: t.textTheme.bodySmall,
      ),
      ..._writeSection(context),
    ];
  }

  Widget _row(BuildContext context, HealthWorkout w) {
    final c = context.wp;
    final there = _imported.contains(w.sourceId);
    final start = DateTime.fromMillisecondsSinceEpoch(w.startMs);
    final minutes = ((w.endMs - w.startMs) / 60000).round();
    final name = w.title.isNotEmpty
        ? w.title
        : '${sportLabelForKey(w.sport)} from ${w.app}';
    final when =
        '${monthName(start.month).substring(0, 3)} ${start.day} · ${hoursMinutes(minutes * 60.0)}${w.indoor ? ' · indoors' : ''}${w.route == 'yes' ? ' · with route' : ''} · ${w.app}';
    return WpGroupRow(
      name,
      subtitle: when,
      leading: Icon(sportIcon(w.sport), color: c.ink),
      trailing: there
          ? Pill('In your Log', icon: WpIcons.check, tone: PillTone.positive)
          : WpCheckbox(
              value: _chosen.contains(w.id),
              semanticLabel: 'Add $name',
              onChanged: _busy
                  ? null
                  : (v) => setState(() {
                      if (v) {
                        _chosen.add(w.id);
                      } else {
                        _chosen.remove(w.id);
                      }
                    }),
            ),
      onTap: there || _busy
          ? null
          : () => setState(() {
              if (!_chosen.remove(w.id)) _chosen.add(w.id);
            }),
    );
  }
}
