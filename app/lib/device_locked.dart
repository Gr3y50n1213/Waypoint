import 'package:material_ui/material_ui.dart';

import 'account_screens.dart';
import 'deps.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_overlays.dart';
import 'theme.dart';

/// Shown where locked things appear (Messages, a chat, the Feed) when this device is signed in
/// but does not hold the account's key: messages, private posts and private clubs are locked to
/// the account, and stay shut here until the password or a passkey opens the key once (it is
/// then kept in the phone's secure storage, so this is asked only once). Hidden otherwise.
class DeviceLockedBanner extends StatelessWidget {
  const DeviceLockedBanner({super.key, required this.deps, this.onOpened});
  final AppDeps deps;

  /// Run after the key has been opened, to load what was locked.
  final VoidCallback? onOpened;

  /// Whether this device has the account but not its key.
  static bool lockedOn(AppDeps d) =>
      d.account.session != null && !d.account.canSync;

  /// Asks for the password (or a passkey where the phone has one) and opens the key. True when
  /// it opened.
  static Future<bool> unlock(BuildContext context, AppDeps d) async {
    final passkeys = await d.account.passkeysSupported();
    if (!context.mounted) return false;
    final done = await showWpSheet<bool>(
      context,
      tall: true,
      builder: (_) => PasswordSheet(
        title: 'Unlock this device',
        body: 'Your messages, private posts and private clubs are locked to your account. Enter your password once on this device to open them; it is kept in the phone\'s secure storage after that.',
        button: 'Unlock',
        busy: 'Checking',
        onSubmit: (pw) async {
          await d.account.reopenKey(pw);
          return true;
        },
        onPasskey: passkeys
            ? () async {
                await d.account.logInWithPasskey();
                return true;
              }
            : null,
      ),
    );
    return done == true;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: deps.account,
    builder: (context, _) {
      if (!lockedOn(deps)) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: Sp.m),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const NoticeBanner(
              'This device cannot open your messages and private posts yet. Unlock it once with your password or a passkey.',
              icon: WpIcons.lock,
              tone: PillTone.warning,
            ),
            const SizedBox(height: Sp.s),
            WpButton.primary(
              onPressed: () async {
                if (await unlock(context, deps)) onOpened?.call();
              },
              child: const Text('Unlock this device'),
            ),
          ],
        ),
      );
    },
  );
}
