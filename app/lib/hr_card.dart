import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'design/wp_controls.dart';

import 'backend.dart';
import 'design/components.dart';
import 'diagnostics.dart';
import 'models.dart';
import 'design/wp_icons.dart';

/// Connect a Bluetooth heart-rate strap. Heart rate is recorded with each GPS point.
class HeartRateCard extends StatefulWidget {
  const HeartRateCard({
    super.key,
    required this.backend,
    this.pollEvery = const Duration(seconds: 2),
  });
  final Backend backend;
  final Duration pollEvery;

  @override
  State<HeartRateCard> createState() => _HeartRateCardState();
}

class _HeartRateCardState extends State<HeartRateCard> {
  HrStatus _status = HrStatus.none;
  HrDevice? _saved;
  List<HrDevice>? _found;
  bool _scanning = false;
  String? _error;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(widget.pollEvery, (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final s = await widget.backend.hrStatus();
      final saved = await widget.backend.hrSaved();
      if (!mounted) return;
      setState(() {
        _status = s;
        _saved = saved;
      });
    } on BackendError catch (e) {
      // A background refresh; the scan button reports errors the user must see.
      AppLog.add('strap status', e);
    }
  }

  Future<void> _scan() async {
    setState(() {
      _scanning = true;
      _error = null;
      _found = null;
    });
    try {
      if (!await widget.backend.hrPermission() &&
          !await widget.backend.hrRequestPermission()) {
        throw BackendError(
          'Bluetooth access is off. Allow it for Waypoint in the phone settings to find a strap.',
        );
      }
      final devices = await widget.backend.hrScan();
      if (mounted) setState(() => _found = devices);
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _connect(HrDevice d) async {
    try {
      await widget.backend.hrConnect(d.address, d.name);
      if (mounted) setState(() => _found = null);
      await _refresh();
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _disconnect() async {
    await widget.backend.hrDisconnect();
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final connected = _status.connected || _status.connecting;
    return WpCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Heart-rate strap', style: t.textTheme.titleSmall),
          const SizedBox(height: 4),
          if (connected)
            Text(
              _status.connecting
                  ? 'Connecting to ${_status.name ?? 'strap'}...'
                  : '${_status.name ?? 'Strap'} connected${_status.bpm == null ? '' : ', ${_status.bpm} bpm'}',
            )
          else
            Text(
              _saved == null
                  ? 'Optional. Wear a Bluetooth heart-rate strap and its beats are saved with your activity.'
                  : 'Not connected. ${_saved!.name} reconnects when you start recording.',
              style: t.textTheme.bodySmall,
            ),
          if (_error != null) ...[
            const SizedBox(height: 4),
            Text(_error!, style: TextStyle(color: t.colorScheme.error)),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (connected)
                WpButton.secondaryIcon(
                  onPressed: _disconnect,
                  icon: const Icon(WpIcons.bluetoothOff),
                  label: const Text('Disconnect'),
                )
              else
                WpButton.secondaryIcon(
                  onPressed: _scanning ? null : _scan,
                  icon: const Icon(WpIcons.bluetooth),
                  label: Text(
                    _scanning ? 'Looking for straps...' : 'Find a strap',
                  ),
                ),
            ],
          ),
          if (_found != null) ...[
            const SizedBox(height: 8),
            if (_found!.isEmpty)
              const Text(
                'No strap found. Put it on, wet the contacts, and try again.',
              )
            else
              for (final d in _found!)
                WpRow(
                  contentPadding: EdgeInsets.zero,
                  title: Text(d.name),
                  subtitle: Text('Signal ${d.rssi} dBm'),
                  trailing: WpButton.primary(
                    onPressed: () => _connect(d),
                    child: const Text('Connect'),
                  ),
                ),
          ],
        ],
      ),
    );
  }
}
