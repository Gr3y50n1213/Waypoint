import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import 'account_screens.dart';
import 'account_service.dart';
import 'backend.dart';
import 'deps.dart';
import 'diagnostics.dart';
import 'ledger_join.dart';
import 'secret_screen.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'design/wp_qr.dart';
import 'profile_screens.dart';
import 'profile_service.dart';
import 'theme.dart';

// Devices, adding a device, and approving one (docs/design/wireframes/device-screens.html). The
// secret work (keys, sealing the master key) happens in the Rust core; these screens show the
// steps and ask the person to confirm.

void _message(BuildContext context, String m) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(m)));

// ---------------------------------------------------------------------------------------------
// Devices
// ---------------------------------------------------------------------------------------------

class LinkedDevicesPage extends StatefulWidget {
  const LinkedDevicesPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<LinkedDevicesPage> createState() => _LinkedDevicesPageState();
}

class _LinkedDevicesPageState extends State<LinkedDevicesPage> {
  List<DeviceInfo>? _devices;
  String? _error;
  bool _removing = false;

  AccountService get _a => widget.deps.account;
  LedgerJoin? get _ledger => _a.ledger;

  @override
  void initState() {
    super.initState();
    _ledger?.addListener(_changed);
    _load();
    _checkIfOld();
  }

  @override
  void dispose() {
    _ledger?.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// The record is checked at every start of the app; here again when the last check is more
  /// than a day old.
  void _checkIfOld() {
    final l = _ledger, s = _a.session;
    if (l == null || s == null) return;
    final at = l.record?.checkedAt;
    if (at == null || DateTime.now().difference(at) > const Duration(days: 1)) {
      unawaited(l.run(s, fresh: _a.freshSignIn));
    }
  }

  Future<void> _load() async {
    try {
      final d = await _a.devices();
      if (mounted) {
        setState(() {
          _devices = d;
          _error = null;
        });
      }
    } on AccountException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _signOut(DeviceInfo d) async {
    final ok = await showWpSheet<bool>(
      context,
      tall: true,
      builder: (_) => _ConfirmSheet(
        title: 'Sign out ${d.name}?',
        body: 'It stops syncing and can no longer open your activities until you sign in on it again with your password.',
        confirm: 'Sign out device',
      ),
    );
    if (ok != true) return;
    try {
      await _a.revokeDevice(d.id);
      if (mounted) _message(context, 'Signed out ${d.name}.');
      await _load();
    } on AccountException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _remove(LedgerDevice d) async {
    final l = _ledger, s = _a.session;
    if (l == null || s == null || _removing) return;
    final ok = await showWpSheet<bool>(
      context,
      tall: true,
      builder: (_) => _ConfirmSheet(
        title: 'Remove key ending ${d.code}?',
        body: 'It is taken out of your account record, so its key no longer works for your account. To use that device again, sign in on it with your password.',
        confirm: 'Remove device',
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _removing = true);
    try {
      try {
        await l.removeDevice(s, d.device);
      } on AccountException catch (e) {
        if (e.problem != AccountProblem.freshLogin || !mounted) rethrow;
        // Taking a device out needs a recent password or passkey, so a phone someone picked
        // up unlocked cannot remove yours.
        final done = await showWpSheet<bool>(
          context,
          tall: true,
          builder: (_) => PasswordSheet(
            title: 'Enter your password',
            body: 'Removing a device changes your account record, so Waypoint asks for your password first.',
            button: 'Remove device',
            busy: 'Checking',
            onSubmit: (pw) async {
              await _a.reopenKey(pw);
              return true;
            },
          ),
        );
        if (done != true) return;
        final again = _a.session;
        if (again == null) return;
        await l.removeDevice(again, d.device);
      }
      if (mounted) _message(context, 'Removed the key ending ${d.code}.');
      await _load();
    } on AccountException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on BackendError {
      if (mounted) setState(() => _error = 'That device could not be removed. Try again.');
    } on LedgerRefused {
      if (mounted) setState(() => _error = 'The server did not take the change. Try again.');
    } finally {
      if (mounted) setState(() => _removing = false);
    }
  }

  Future<void> _add() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => ScanPage(deps: widget.deps)),
    );
    await _load();
  }

  void _openWarning() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => RecordWarningPage(deps: widget.deps)),
    );
  }

  Widget _recordBanner() {
    final l = _ledger;
    if (l == null || _a.session == null) return const SizedBox.shrink();
    final Widget banner;
    if (l.doesNotCheckOut) {
      banner = Semantics(
        button: true,
        child: InkWell(
          onTap: _openWarning,
          borderRadius: BorderRadius.circular(Rad.field + 4),
          child: const NoticeBanner(
            'Your account record does not check out. Tap to see what this means.',
            tone: PillTone.danger,
            icon: WpIcons.shieldWarning,
          ),
        ),
      );
    } else if (l.record != null && l.lastProblem == null) {
      banner = NoticeBanner(
        'Your account record checks out. Checked ${_when(l.record!.checkedAt)}.',
        tone: PillTone.positive,
        icon: WpIcons.lock,
      );
    } else if (l.lastProblem != null) {
      banner = const NoticeBanner(
        'Your account record could not be checked just now. It is checked again the next time the app starts.',
        tone: PillTone.neutral,
        icon: WpIcons.info,
      );
    } else {
      return const SizedBox.shrink();
    }
    return Padding(padding: const EdgeInsets.only(bottom: Sp.m), child: banner);
  }

  @override
  Widget build(BuildContext context) {
    final devices = _devices;
    final record = _ledger?.record;
    final here = devices?.where((d) => d.current).toList() ?? const [];
    final others = devices?.where((d) => !d.current).toList() ?? const [];
    // In the record with no session here: signed out, or signed in on another server.
    final signedIn = {for (final d in devices ?? const <DeviceInfo>[]) d.device};
    final away = record == null || devices == null
        ? const <LedgerDevice>[]
        : record.devices.where((d) => !d.isThis && !signedIn.contains(d.device)).toList();
    final now = DateTime.now();
    String inRecord(DeviceInfo d, {required String rest}) {
      if (record == null) return rest;
      final r = d.current ? record.devices.where((x) => x.isThis).firstOrNull : record.byKey(d.device);
      if (r == null) return 'Joins your record at its next sign-in';
      final since = r.since;
      if (d.current) return since == null ? 'In your record' : 'In your record since ${_day(since)}';
      return 'In your record · $rest';
    }

    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: context.wp.inkMuted);
    return WpPage(
      title: 'Linked devices',
      bottom: SizedBox(
        width: double.infinity,
        child: WpButton.primary(
          onPressed: devices == null ? null : _add,
          child: const Text('Add a device'),
        ),
      ),
      children: [
        _recordBanner(),
        if (_error != null) ...[
          NoticeBanner(_error!),
          const SizedBox(height: Sp.m),
        ],
        if (devices == null && _error == null)
          const Padding(
            padding: EdgeInsets.all(Sp.xl),
            child: Center(child: WpSpinner(size: 28)),
          ),
        if (devices != null) ...[
          const WpGroupLabel('This phone'),
          WpGroup([
            for (final d in here)
              WpGroupRow(
                d.name,
                subtitle: inRecord(
                  d,
                  rest: agoText(DateTime.fromMillisecondsSinceEpoch(d.lastSeenMs), now),
                ),
                trailing: const Pill('This phone', tone: PillTone.positive),
              ),
          ]),
          const WpGroupLabel('Signed in elsewhere'),
          if (others.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Sp.s),
              child: Text(
                'No other devices are signed in.',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            )
          else
            WpGroup([
              for (final d in others)
                WpGroupRow(
                  d.name,
                  subtitle: inRecord(
                    d,
                    rest: 'active ${agoText(DateTime.fromMillisecondsSinceEpoch(d.lastSeenMs), now).toLowerCase()}',
                  ),
                  onTap: () => _signOut(d),
                ),
            ]),
          if (away.isNotEmpty) ...[
            const WpGroupLabel('In your record, not signed in'),
            WpGroup([
              for (final d in away)
                WpGroupRow(
                  'A device that signed out',
                  subtitle: d.since == null
                      ? 'Key ending ${d.code}'
                      : 'Key ending ${d.code} · in your record since ${_day(d.since!)}',
                  trailing: WpButton.secondary(
                    compact: true,
                    onPressed: _removing ? null : () => _remove(d),
                    child: const Text('Remove'),
                  ),
                ),
            ]),
          ],
          const SizedBox(height: Sp.m),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Sp.s),
            child: Text(
              'Signing a device out ends its access; it can sign in again with your password. '
              'Your account record is the signed list of the devices allowed to act for you. '
              'Every phone checks it, so a device only counts once it is in the record. Remove '
              'any you no longer use.',
              style: muted,
            ),
          ),
        ],
      ],
    );
  }
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "13 Nov" (the day a device joined the record, in UTC as the record keeps it).
String _day(DateTime d) => '${d.day} ${_months[d.month - 1]}';

/// "today at 16:52", "yesterday at 09:10", or "13 Nov at 16:52".
String _when(DateTime t) {
  final now = DateTime.now();
  final hm = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  final days = DateTime(now.year, now.month, now.day).difference(DateTime(t.year, t.month, t.day)).inDays;
  if (days == 0) return 'today at $hm';
  if (days == 1) return 'yesterday at $hm';
  return '${_day(t)} at $hm';
}

/// When the account record does not check out (mock-up approved 2026-11-16): what the phone does
/// now and what it can mean, with a way to check again and the details to pass on.
class RecordWarningPage extends StatefulWidget {
  const RecordWarningPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<RecordWarningPage> createState() => _RecordWarningPageState();
}

class _RecordWarningPageState extends State<RecordWarningPage> {
  bool _checking = false;

  LedgerJoin? get _ledger => widget.deps.account.ledger;

  Future<void> _again() async {
    final l = _ledger, s = widget.deps.account.session;
    if (l == null || s == null) return;
    setState(() => _checking = true);
    await l.run(s, fresh: widget.deps.account.freshSignIn);
    if (!mounted) return;
    setState(() => _checking = false);
    if (!l.doesNotCheckOut) {
      _message(context, l.lastProblem == null ? 'Your account record checks out again.' : 'It could not be checked just now. Try again later.');
      if (l.lastProblem == null) Navigator.of(context).pop();
    }
  }

  Future<void> _copy() async {
    final l = _ledger;
    // Only the check's code and the time: nothing about the account or its devices.
    final at = l?.problemAt?.toUtc().toIso8601String() ?? '';
    await Clipboard.setData(ClipboardData(text: 'Waypoint account record check: ${l?.lastProblem ?? 'none'} at $at'));
    if (mounted) _message(context, 'Copied.');
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = context.wp;
    Widget line(String s) => Padding(
      padding: const EdgeInsets.symmetric(vertical: Sp.s),
      child: Text(s, style: t.bodyMedium),
    );
    return WpPage(
      title: 'Account',
      bottom: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: double.infinity,
            child: WpButton.primary(
              onPressed: _checking ? null : _again,
              child: Text(_checking ? 'Checking' : 'Check again'),
            ),
          ),
          const SizedBox(height: Sp.s),
          SizedBox(
            width: double.infinity,
            child: WpButton.secondary(
              onPressed: _copy,
              child: const Text("Copy details for the server's owner"),
            ),
          ),
        ],
      ),
      children: [
        Container(
          padding: const EdgeInsets.all(Sp.l),
          decoration: BoxDecoration(
            color: Color.alphaBlend(c.danger.withValues(alpha: 0.16), c.surface),
            borderRadius: BorderRadius.circular(Rad.field + 4),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(WpIcons.shieldWarning, color: c.danger),
                  const SizedBox(width: Sp.s),
                  Expanded(
                    child: Text('Your account record does not check out', style: t.titleMedium),
                  ),
                ],
              ),
              const SizedBox(height: Sp.s),
              Text(
                'The server showed a record of your devices that does not match what this phone saw before: an entry it had is missing, or one is signed by a key that is not yours.',
                style: t.bodyMedium,
              ),
            ],
          ),
        ),
        const WpGroupLabel('What this phone does now'),
        WpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              line('Approves no new device until the record checks out again.'),
              line('Keeps your activities, as always, on this phone.'),
              line('Checks again by itself each time the app starts.'),
            ],
          ),
        ),
        const WpGroupLabel('What it can mean'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Sp.s),
          child: Text(
            'A fault on the server, or someone trying to add a device to your account. Do not approve a device you do not know, and keep your recovery key safe.',
            style: t.bodyMedium,
          ),
        ),
      ],
    );
  }
}

/// A question with a main button and a way out.
class _ConfirmSheet extends StatelessWidget {
  const _ConfirmSheet({
    required this.title,
    required this.body,
    required this.confirm,
    this.cancel = 'Cancel',
  });
  final String title;
  final String body;
  final String confirm;
  final String cancel;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: Sp.s),
          Text(body, style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: Sp.l),
          WpButton.primary(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(confirm),
          ),
          const SizedBox(height: Sp.s),
          WpButton.secondary(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(cancel),
          ),
        ],
      ),
    ),
  );
}

// ---------------------------------------------------------------------------------------------
// The new device: shows the code
// ---------------------------------------------------------------------------------------------

class PairShowPage extends StatefulWidget {
  const PairShowPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<PairShowPage> createState() => _PairShowPageState();
}

class _PairShowPageState extends State<PairShowPage> {
  PairingHandle? _handle;
  String? _problem;
  bool _starting = true;
  int _secondsLeft = 0;
  Timer? _tick;

  /// Shown when the phone and the server take passkeys: with the same Google account, the
  /// passkey is already on this device, so no code is needed (ADR 0012).
  bool _passkeys = false;
  bool _viaPasskey = false;

  AccountService get _a => widget.deps.account;

  @override
  void initState() {
    super.initState();
    SecretScreen.hold(widget.deps.backend);
    _begin();
    _a.passkeysSupported().then((v) {
      if (mounted && v) setState(() => _passkeys = true);
    });
  }

  Future<void> _passkey() async {
    if (_viaPasskey) return;
    setState(() {
      _viaPasskey = true;
      _problem = null;
    });
    try {
      await _a.logInWithPasskey();
      _handle?.cancelled = true;
      if (!mounted) return;
      Navigator.of(context).popUntil((r) => r.isFirst);
    } on AccountException catch (e) {
      if (mounted && e.problem != AccountProblem.passkeyCancelled) {
        setState(() => _problem = e.message);
      }
    } finally {
      if (mounted) setState(() => _viaPasskey = false);
    }
  }

  @override
  void dispose() {
    SecretScreen.release(widget.deps.backend);
    _tick?.cancel();
    _handle?.cancelled = true;
    super.dispose();
  }

  Future<void> _begin() async {
    _handle?.cancelled = true;
    setState(() {
      _starting = true;
      _problem = null;
      _handle = null;
    });
    try {
      final h = await _a.startPairing();
      if (!mounted) return;
      setState(() {
        _handle = h;
        _starting = false;
      });
      _startClock(h);
      final joined = await _a.completePairing(h);
      if (!mounted || !joined) return;
      Navigator.of(context).popUntil((r) => r.isFirst);
    } on AccountException catch (e) {
      if (mounted) {
        setState(() {
          _problem = e.message;
          _starting = false;
        });
      }
    }
  }

  void _startClock(PairingHandle h) {
    _tick?.cancel();
    void update() {
      final left =
          ((h.expiresMs - DateTime.now().millisecondsSinceEpoch) / 1000).ceil();
      if (mounted) setState(() => _secondsLeft = left < 0 ? 0 : left);
    }

    update();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => update());
  }

  bool get _expired =>
      _handle != null && _secondsLeft <= 0 && _handle!.expiresMs > 0;

  Future<void> _copy() async {
    final h = _handle;
    if (h == null) return;
    try {
      await widget.deps.backend.copySensitive(h.qrText);
      if (mounted) _message(context, 'Copied.');
    } on BackendError catch (e) {
      AppLog.add('copy link code', e.detail);
      if (mounted) _message(context, 'Could not copy. Try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final h = _handle;
    final dead = _problem != null || _expired;
    final minutes =
        '${_secondsLeft ~/ 60}:${(_secondsLeft % 60).toString().padLeft(2, '0')}';
    return WpPage(
      title: 'Sign in with another device',
      bottom: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (dead)
            WpButton.primary(
              onPressed: _starting ? null : _begin,
              child: const Text('Show a new code'),
            ),
          if (dead) const SizedBox(height: Sp.s),
          if (_passkeys) ...[
            WpButton.secondaryIcon(
              onPressed: _viaPasskey ? null : _passkey,
              icon: const Icon(WpIcons.key),
              label: Text(
                _viaPasskey
                    ? 'Waiting for your passkey'
                    : 'Sign in with a passkey instead',
              ),
            ),
            const SizedBox(height: Sp.s),
          ],
          WpButton.secondary(
            onPressed: () => Navigator.of(context).maybePop(),
            child: const Text('Cancel'),
          ),
        ],
      ),
      children: [
        Text(
          'On a device that is already signed in, open Account, Devices, Add a device, then point it at this code.',
          style: t.textTheme.bodyMedium,
        ),
        if (_passkeys) ...[
          const SizedBox(height: Sp.s),
          Text(
            'Same Google account on this device? Your passkey is already here: sign in with it instead, no code needed.',
            style: t.textTheme.bodySmall?.copyWith(color: c.inkMuted),
          ),
        ],
        const SizedBox(height: Sp.l),
        if (_problem != null) ...[
          NoticeBanner(_problem!),
          const SizedBox(height: Sp.l),
        ] else if (_expired) ...[
          const NoticeBanner('This code has expired. Show a new code.'),
          const SizedBox(height: Sp.l),
        ],
        if (_starting)
          const Padding(
            padding: EdgeInsets.all(Sp.xxl),
            child: Center(child: WpSpinner(size: 28)),
          )
        else if (h != null)
          Center(
            child: Opacity(
              opacity: dead ? 0.35 : 1,
              child: WpQrCode(data: h.qrText),
            ),
          ),
        if (h != null && !dead) ...[
          const SizedBox(height: Sp.m),
          Center(
            child: Text(
              'Waiting for approval. This code works for $minutes.',
              style: t.textTheme.bodySmall?.copyWith(color: c.inkMuted),
            ),
          ),
          Center(
            child: WpButton.text(
              onPressed: _copy,
              child: const Text('Copy the code as text'),
            ),
          ),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------------------------------------
// The signed-in device: scans the code and approves
// ---------------------------------------------------------------------------------------------

/// What a scanned code is for.
enum ScanMode {
  /// A new device's pairing code, to approve it.
  device,

  /// A friend's profile code, to open their profile.
  profile,
}

class ScanPage extends StatefulWidget {
  const ScanPage({super.key, required this.deps, this.mode = ScanMode.device});
  final AppDeps deps;
  final ScanMode mode;

  @override
  State<ScanPage> createState() => _ScanPageState();
}

enum _Camera { unknown, allowed, denied }

class _ScanPageState extends State<ScanPage> {
  _Camera _camera = _Camera.unknown;
  bool _busy = false;
  String? _error;
  bool _passkeys = false;

  AccountService get _a => widget.deps.account;

  @override
  void initState() {
    super.initState();
    _checkCamera();
    _a.passkeysSupported().then((v) {
      if (mounted && v) setState(() => _passkeys = true);
    });
  }

  Future<void> _checkCamera() async {
    try {
      final ok = await widget.deps.backend.cameraPermission();
      if (mounted) {
        setState(() => _camera = ok ? _Camera.allowed : _Camera.unknown);
      }
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _allow() async {
    try {
      final ok = await widget.deps.backend.requestCameraPermission();
      if (mounted) {
        setState(() => _camera = ok ? _Camera.allowed : _Camera.denied);
      }
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  /// A code was read, or pasted. Shows who is asking and offers to add them.
  Future<void> _code(String text) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    if (widget.mode == ScanMode.profile) {
      await _profileCode(text);
      return;
    }
    try {
      final r = await _a.inspectPairing(text.trim());
      if (!mounted) return;
      final add = await showWpSheet<bool>(
        context,
        tall: true,
        builder: (_) => _ConfirmSheet(
          title: 'Add ${r.deviceName}?',
          body: 'It will be able to read all your activities and routes. Only add a device you are holding.',
          confirm: 'Add device',
          cancel: 'Do not add',
        ),
      );
      if (!mounted) return;
      if (add == true) {
        await _approve(r);
      } else if (add == false) {
        await _a.denyPairing(r);
      }
    } on AccountException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// A friend's profile code: opens their profile in place of this screen.
  Future<void> _profileCode(String text) async {
    final navigator = Navigator.of(context);
    try {
      final code = widget.deps.profile.readCode(text);
      await navigator.pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => PersonPage(
            deps: widget.deps,
            username: code.username,
            expectedFingerprint: code.fingerprint,
          ),
        ),
      );
    } on ProfileException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _busy = false;
        });
      }
    }
  }

  Future<void> _approve(PairingRequest r) async {
    // While the account record does not check out, no new device is let in from this phone.
    if (_a.ledger?.doesNotCheckOut == true) {
      throw AccountException(
        AccountProblem.pairingFailed,
        'Your account record does not check out, so no device can be added now. See Linked devices.',
      );
    }
    try {
      await _a.approvePairing(r);
    } on AccountException catch (e) {
      // The new device receives the key to the data, so a recent password is needed. Ask for it,
      // open the key again, and try once more.
      if (e.problem != AccountProblem.freshLogin &&
          e.problem != AccountProblem.signInAgain) {
        rethrow;
      }
      if (!mounted) return;
      final done = await showWpSheet<bool>(
        context,
        tall: true,
        builder: (_) => PasswordSheet(
          title: 'Enter your password',
          body: 'The new device receives the key to your data, so Waypoint asks for your password first.',
          button: 'Add device',
          busy: 'Checking',
          onSubmit: (pw) async {
            await _a.reopenKey(pw);
            return true;
          },
          onPasskey: _passkeys
              ? () async {
                  await _a.logInWithPasskey();
                  return true;
                }
              : null,
        ),
      );
      if (done != true) return;
      await _a.approvePairing(r);
    }
    if (!mounted) return;
    _message(context, 'Added ${r.deviceName}.');
    Navigator.of(context).pop();
  }

  Future<void> _paste() async {
    final text = await showWpSheet<String>(
      context,
      tall: true,
      builder: (_) => _PasteSheet(
        body: widget.mode == ScanMode.profile
            ? 'Your friend can choose Share profile, then Copy the code as text. Paste it here.'
            : 'On the new device, choose Copy the code as text, then paste it here.',
      ),
    );
    if (text != null && text.trim().isNotEmpty) await _code(text);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    return WpPage(
      title: 'Scan a code',
      bottom: SizedBox(
        width: double.infinity,
        child: WpButton.secondary(
          onPressed: _busy ? null : _paste,
          child: const Text('Enter the code instead'),
        ),
      ),
      body: Padding(
        padding: const EdgeInsets.fromLTRB(Sp.l, Sp.xs, Sp.l, Sp.s),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_error != null) ...[
              NoticeBanner(_error!),
              const SizedBox(height: Sp.m),
            ],
            Expanded(
              child: switch (_camera) {
                _Camera.allowed => widget.deps.scanner(context, _code),
                _Camera.unknown => _CameraAsk(
                  text: 'Waypoint uses the camera only on this screen, to read the code. Nothing is saved or sent.',
                  button: 'Allow camera',
                  onTap: _allow,
                ),
                _Camera.denied => _CameraAsk(
                  text: 'The camera is not allowed, so this phone cannot read the code. You can enter the code instead, or allow the camera in Settings.',
                  button: 'Try again',
                  onTap: _allow,
                ),
              },
            ),
            const SizedBox(height: Sp.m),
            Center(
              child: Text(
                _busy
                    ? 'Checking the code'
                    : widget.mode == ScanMode.profile
                    ? "Point this phone at your friend's profile code."
                    : 'Point this phone at the code on the new device.',
                style: t.textTheme.bodySmall?.copyWith(color: c.inkMuted),
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CameraAsk extends StatelessWidget {
  const _CameraAsk({
    required this.text,
    required this.button,
    required this.onTap,
  });
  final String text;
  final String button;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(Sp.xl),
    decoration: context.wp.card(),
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          text,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: Sp.l),
        WpButton.primary(onPressed: onTap, child: Text(button)),
      ],
    ),
  );
}

class _PasteSheet extends StatefulWidget {
  const _PasteSheet({required this.body});
  final String body;

  @override
  State<_PasteSheet> createState() => _PasteSheetState();
}

class _PasteSheetState extends State<_PasteSheet> {
  // The sheet owns its text box, so it is only disposed once the sheet has gone.
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Enter the code',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: Sp.s),
            Text(widget.body, style: Theme.of(context).textTheme.bodyMedium),
            const SizedBox(height: Sp.m),
            WpTextField(
              controller: _controller,
              autocorrect: false,
              enableSuggestions: false,
              maxLines: 3,
              minLines: 2,
              keyboardType: TextInputType.visiblePassword,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(labelText: 'Code'),
            ),
            const SizedBox(height: Sp.l),
            WpButton.primary(
              onPressed: _controller.text.trim().isEmpty
                  ? null
                  : () => Navigator.of(context).pop(_controller.text),
              child: const Text('Continue'),
            ),
          ],
        ),
      ),
    ),
  );
}
