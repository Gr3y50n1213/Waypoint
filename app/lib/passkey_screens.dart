import 'package:material_ui/material_ui.dart';

import 'account_screens.dart';
import 'account_service.dart';
import 'deps.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'theme.dart';

// Passkeys (docs/adr/0012-passkeys.md): You, Account, Passkeys. A passkey signs in with the
// phone's fingerprint, face or screen lock and also unlocks the account's data; the secret
// work happens in Credential Manager and the Rust core.

void _message(BuildContext context, String m) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(m)));

class PasskeysPage extends StatefulWidget {
  const PasskeysPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<PasskeysPage> createState() => _PasskeysPageState();
}

class _PasskeysPageState extends State<PasskeysPage> {
  List<PasskeyInfo>? _list;
  String? _notice;
  bool _adding = false;

  AccountService get _a => widget.deps.account;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final l = await _a.passkeys();
      if (mounted) setState(() => _list = l);
    } on AccountException catch (e) {
      if (mounted) setState(() => _notice = e.message);
    }
  }

  Future<void> _add() async {
    if (_adding) return;
    setState(() => _notice = null);
    // The passkey seals the master key, so the key must be open on this phone first; and the
    // server takes a new passkey only right after a password sign-in, so a phone someone
    // picked up cannot add theirs.
    if (!_a.canSync || !_a.freshSignIn) {
      final ok = await showWpSheet<Object?>(
        context,
        tall: true,
        builder: (_) => PasswordSheet(
          title: 'Enter your password',
          body: 'Your password opens your data on this phone, so the new passkey can unlock it too.',
          button: 'Continue',
          busy: 'Checking',
          onSubmit: _a.reopenKey,
        ),
      );
      if (ok == null || !mounted) return;
    }
    setState(() => _adding = true);
    try {
      final p = await _a.addPasskey();
      if (!mounted) return;
      _message(context, 'Passkey added: ${p.name}.');
      await _load();
    } on AccountException catch (e) {
      if (mounted && e.problem != AccountProblem.passkeyCancelled) {
        setState(() => _notice = e.message);
      }
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _remove(PasskeyInfo p) async {
    final ok = await showWpConfirm(
      context,
      title: 'Remove ${p.name}?',
      message: 'It can no longer sign in to Waypoint or unlock your data. To delete it from the phone too, remove it in your password manager.',
      confirm: 'Remove passkey',
      destructive: true,
    );
    if (!ok || !mounted) return;
    if (!_a.freshSignIn) {
      final again = await showWpSheet<Object?>(
        context,
        tall: true,
        builder: (_) => PasswordSheet(
          title: 'Enter your password',
          body: 'Removing a passkey changes how you sign in, so Waypoint asks for your password first.',
          button: 'Remove passkey',
          busy: 'Checking',
          onSubmit: _a.reopenKey,
        ),
      );
      if (again == null || !mounted) return;
    }
    try {
      await _a.removePasskey(p.id);
      if (mounted) _message(context, 'Removed ${p.name}.');
      await _load();
    } on AccountException catch (e) {
      if (mounted) setState(() => _notice = e.message);
    }
  }

  String _when(PasskeyInfo p, DateTime now) {
    final added = agoText(
      DateTime.fromMillisecondsSinceEpoch(p.createdMs),
      now,
    );
    if (p.lastUsedMs == 0) return 'Added $added. Not used to sign in yet';
    final used = agoText(
      DateTime.fromMillisecondsSinceEpoch(p.lastUsedMs),
      now,
    );
    return 'Added $added. Last used $used';
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final list = _list;
    final now = DateTime.now();
    return WpPage(
      title: 'Passkeys',
      bottom: SizedBox(
        width: double.infinity,
        child: WpButton.primary(
          onPressed: list == null || _adding ? null : _add,
          child: _adding
              ? const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    WpSpinner(),
                    SizedBox(width: Sp.s),
                    Text('Waiting for your passkey'),
                  ],
                )
              : const Text('Add a passkey'),
        ),
      ),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Sp.s),
          child: Text(
            'A passkey signs you in with your fingerprint, face or screen lock instead of your password, and unlocks your data on a new phone. Google Password Manager keeps it, so it also works on your other Android devices that use the same Google account.',
            style: t.textTheme.bodyMedium,
          ),
        ),
        const SizedBox(height: Sp.m),
        if (_notice != null) ...[
          NoticeBanner(_notice!),
          const SizedBox(height: Sp.m),
        ],
        if (list == null && _notice == null)
          const Padding(
            padding: EdgeInsets.all(Sp.xl),
            child: Center(child: WpSpinner(size: 28)),
          ),
        if (list != null) ...[
          const WpGroupLabel('Your passkeys'),
          if (list.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Sp.s),
              child: Text('No passkeys yet.', style: t.textTheme.bodyMedium),
            )
          else
            WpGroup([
              for (final p in list)
                WpGroupRow(
                  p.name,
                  icon: WpIcons.key,
                  subtitle: _when(p, now),
                  onTap: () => _remove(p),
                ),
            ]),
          const SizedBox(height: Sp.m),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Sp.s),
            child: Text(
              'Your password and recovery key keep working. The server keeps only a lock that your passkey opens; it cannot open it itself.',
              style: t.textTheme.bodySmall?.copyWith(color: c.inkMuted),
            ),
          ),
        ],
      ],
    );
  }
}
