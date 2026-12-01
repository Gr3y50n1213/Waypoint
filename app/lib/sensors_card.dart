import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'backend.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_loading.dart';
import 'design/wp_overlays.dart';
import 'diagnostics.dart';
import 'models.dart';
import 'theme.dart';

/// Every paired Bluetooth sensor, of any brand (SensorHub.kt): heart-rate straps and watches that
/// share heart rate, running footpods, cycling cadence and speed sensors, power meters, and smart
/// treadmills and indoor bikes. Each shows what it measures and, when connected, what it says now;
/// paired ones connect by themselves when a recording starts, and a tap connects one now. Finding
/// sensors again connects the paired ones it finds rather than hiding them.
class SensorsCard extends StatefulWidget {
  const SensorsCard({
    super.key,
    required this.backend,
    this.pollEvery = const Duration(seconds: 2),
  });
  final Backend backend;
  final Duration pollEvery;

  @override
  State<SensorsCard> createState() => _SensorsCardState();
}

class _SensorsCardState extends State<SensorsCard> {
  List<PairedSensor> _paired = const [];
  List<FoundSensor>? _found;

  /// Paired sensors the last search found again (and connected).
  List<String> _again = const [];
  bool _scanning = false;
  String? _error;
  Timer? _timer;

  Backend get _b => widget.backend;

  @override
  void initState() {
    super.initState();
    _refresh();
    if (widget.pollEvery > Duration.zero) {
      _timer = Timer.periodic(widget.pollEvery, (_) => _refresh());
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final p = await _b.sensorsStatus();
      if (mounted) setState(() => _paired = p);
    } on BackendError catch (e) {
      AppLog.add('sensor status', e);
    }
  }

  Future<void> _scan() async {
    setState(() {
      _scanning = true;
      _error = null;
      _found = null;
      _again = const [];
    });
    try {
      if (!await _b.hrPermission() && !await _b.hrRequestPermission()) {
        throw BackendError(
          'Bluetooth access is off. Allow it for Waypoint in the phone settings to find sensors.',
        );
      }
      final found = await _b.sensorsScan();
      // What is paired and connected now, not as of the last poll.
      await _refresh();
      final paired = {for (final p in _paired) p.address: p};
      // Found again: connect it now (or look at it again, if it is linked but quiet).
      final again = [
        for (final f in found)
          if (paired[f.address] case final p? when !p.connected) f,
      ];
      for (final f in again) {
        await _b.sensorsConnect(f);
      }
      if (again.isNotEmpty) await _refresh();
      if (mounted) {
        setState(() {
          _again = [
            for (final f in found)
              if (paired.containsKey(f.address)) paired[f.address]!.name,
          ];
          _found = [
            for (final f in found)
              if (!paired.containsKey(f.address)) f,
          ];
        });
      }
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _connect(FoundSensor s) async {
    try {
      await _b.sensorsConnect(s);
      if (mounted) setState(() => _found = null);
      await _refresh();
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  /// Connects a paired sensor now, or looks at it again when it is linked but quiet.
  Future<void> _reconnect(PairedSensor s) async {
    setState(() => _error = null);
    try {
      if (!await _b.hrPermission() && !await _b.hrRequestPermission()) {
        throw BackendError(
          'Bluetooth access is off. Allow it for Waypoint in the phone settings to connect sensors.',
        );
      }
      await _b.sensorsConnect(FoundSensor.paired(s));
      await _refresh();
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  /// What a paired sensor is doing, in words.
  static String stateText(PairedSensor s) {
    final now = _now(s);
    if (s.connected) return now.isEmpty ? 'Connected' : 'Connected: $now';
    if (s.connecting) return 'Connecting';
    if (s.waiting) {
      return s.kinds.contains('hr')
          ? 'Connected, no heart rate yet. Turn on heart-rate sharing on the watch or band, and allow it there if it asks.'
          : 'Connected, nothing coming yet. Wake it up.';
    }
    if (s.away) return 'Out of reach. It reconnects by itself when it is back.';
    if (s.unsupported) return 'Sends nothing Waypoint can read.';
    return 'Connects when you record. Tap to connect now.';
  }

  Future<void> _forget(PairedSensor s) async {
    final ok = await showWpConfirm(
      context,
      title: 'Forget ${s.name}?',
      message: 'You can pair it again any time.',
      confirm: 'Forget',
      destructive: true,
    );
    if (!ok) return;
    await _b.sensorsForget(s.address);
    await _refresh();
  }

  static IconData _icon(List<String> kinds) {
    if (kinds.contains('hr')) return WpIcons.heart;
    if (kinds.contains('footpod') || kinds.contains('treadmill')) {
      return sportIcon('run');
    }
    if (kinds.isEmpty) return WpIcons.bluetooth;
    return sportIcon('ride');
  }

  /// What a connected sensor says now, in words ("148 bpm, 172 spm").
  static String _now(PairedSensor s) {
    final v = s.values;
    final parts = [
      if (v['heart_bpm'] != null) '${v['heart_bpm']!.round()} bpm',
      if (v['cadence_spm'] != null)
        '${v['cadence_spm']!.round()} steps a minute',
      if (v['cadence_rpm'] != null) '${v['cadence_rpm']!.round()} rpm',
      if (v['power_w'] != null) '${v['power_w']!.round()} W',
      if (v['speed_ms'] != null)
        '${(v['speed_ms']! * 3.6).toStringAsFixed(1)} km/h',
      if (v['incline_pct'] != null)
        '${v['incline_pct']!.toStringAsFixed(1)} % incline',
      if (v['floors'] != null) '${v['floors']!.round()} floors',
    ];
    return parts.join(', ');
  }

  Widget _pairedRow(PairedSensor s) {
    final c = context.wp;
    final what = s.kinds.isEmpty
        ? 'Sensor'
        : s.kinds.map(sensorKindText).join(' · ');
    return WpGroupRow(
      s.name,
      subtitle: '$what\n${stateText(s)}',
      // Not connected: a tap connects it now (or looks again when it is linked but quiet).
      onTap: s.connected || s.connecting || s.unsupported
          ? null
          : () => _reconnect(s),
      leading: Icon(
        _icon(s.kinds),
        color: s.connected ? c.primary : c.inkMuted,
      ),
      trailing: WpIconButton(
        icon: const Icon(WpIcons.close),
        tooltip: 'Forget ${s.name}',
        onPressed: () => _forget(s),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final found = _found;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_paired.isNotEmpty) ...[
          WpGroup([for (final s in _paired) _pairedRow(s)]),
          const SizedBox(height: Sp.m),
        ] else ...[
          Text(
            'Heart rate, footpods, bike sensors, power meters, treadmills. Any brand.',
            style: t.textTheme.bodyMedium,
          ),
          const SizedBox(height: Sp.m),
        ],
        WpButton.secondaryIcon(
          onPressed: _scanning ? null : _scan,
          icon: _scanning
              ? const WpLoading(size: 20)
              : const Icon(WpIcons.bluetooth),
          label: Text(_scanning ? 'Looking for sensors' : 'Find a sensor'),
        ),
        if (_scanning) ...[
          const SizedBox(height: Sp.s),
          Text(
            'Wake your sensor up. On a watch, turn on heart-rate sharing.',
            style: t.textTheme.bodySmall,
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: Sp.s),
          NoticeBanner(_error!, icon: WpIcons.error, tone: PillTone.danger),
        ],
        if (found != null) ...[
          const SizedBox(height: Sp.m),
          if (_again.isNotEmpty)
            Text(
              'Found ${_again.join(', ')} again: it is paired, so it is connecting.',
              style: t.textTheme.bodyMedium,
            ),
          if (found.isEmpty && _again.isEmpty)
            Text(
              'Nothing found. Wake it up, close other apps using it, and try again.',
              style: t.textTheme.bodyMedium,
            )
          else
            WpGroup([
              for (final f in found)
                WpGroupRow(
                  f.name,
                  subtitle: f.kinds.isEmpty
                      ? 'Sensor'
                      : f.kinds.map(sensorKindText).join(' · '),
                  leading: Icon(_icon(f.kinds)),
                  trailing: WpButton.primary(
                    compact: true,
                    onPressed: () => _connect(f),
                    child: const Text('Pair'),
                  ),
                ),
            ]),
        ],
      ],
    );
  }
}
