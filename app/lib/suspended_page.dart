import 'package:material_ui/material_ui.dart';

import 'account_screens.dart' show AccountPage;
import 'deps.dart';
import 'design/wp_controls.dart';
import 'design/wp_layout.dart';
import 'design/wp_loading.dart';
import 'export_all.dart';
import 'hidden_post_page.dart';
import 'social_service.dart';
import 'theme.dart';

/// "Your account is paused" (safety review M6, docs/api/suspended-session.md): with four warnings
/// the server lets the account do only a few things: see why, ask for a second look on each
/// warning, download its data and delete the account. Everything on this phone stays the
/// member's own, so recording and the Log still work; this page says so and does not lock them
/// out. Shown once per app run when the account is suspended (main.dart).
class SuspendedPage extends StatefulWidget {
  const SuspendedPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<SuspendedPage> createState() => _SuspendedPageState();
}

class _SuspendedPageState extends State<SuspendedPage> {
  ModStanding? _standing;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final s = await widget.deps.social.standing();
      if (mounted) setState(() => _standing = s);
    } on SocialException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  static String _day(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.day} ${_months[d.month - 1]}';
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final strikes = _standing?.strikes ?? const <Strike>[];
    return WpPage(
      title: 'Your account is paused',
      children: [
        Text(
          'Members reported things you shared, and you now have four warnings. Sharing, following and messages are paused until fewer than four count: each one stops counting 90 days after it was given, or sooner if a second look puts the item back.',
          style: t.textTheme.bodyLarge,
        ),
        const SizedBox(height: Sp.s),
        Text(
          'You can still record, and everything on this phone stays yours.',
          style: t.textTheme.bodyLarge,
        ),
        const SizedBox(height: Sp.l),
        const WpGroupLabel('Your warnings'),
        if (_loading)
          const Center(child: WpLoading())
        else if (_error != null)
          Text(_error!, style: t.textTheme.bodySmall?.copyWith(color: context.wp.danger))
        else
          WpGroup([
            for (final s in strikes)
              WpGroupRow(
                'Your ${itemWord(s.kind)}: ${ruleName(s.rule)}',
                subtitle: s.appealUntilMs != null
                    ? 'Stops counting on ${_day(s.endsMs)}. You can ask for a second look until ${_day(s.appealUntilMs!)}.'
                    : 'Stops counting on ${_day(s.endsMs)}.',
                onTap: () => Navigator.of(context)
                    .push(
                      MaterialPageRoute<void>(
                        builder: (_) => HiddenPostPage(deps: widget.deps, target: '${s.kind}:${s.id}'),
                      ),
                    )
                    .then((_) => _load()),
              ),
          ]),
        const SizedBox(height: Sp.l),
        const WpGroupLabel('Your data'),
        WpGroup([
          WpGroupRow(
            'Download what the server holds',
            subtitle: 'Everything about your account, in one file. Locked items stay locked.',
            onTap: () => downloadServerData(context, widget.deps),
          ),
          WpGroupRow(
            'Account',
            subtitle: 'Sign out, or delete your account',
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => AccountPage(deps: widget.deps)),
            ),
          ),
        ]),
        const SizedBox(height: Sp.xl),
        WpButton.secondary(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Back to your activities'),
        ),
      ],
    );
  }
}
