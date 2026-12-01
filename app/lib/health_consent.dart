import 'package:material_ui/material_ui.dart';

import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'privacy_policy_page.dart';
import 'theme.dart';

/// Asks before any health data is backed up (approved mock-up 2; GDPR article 9 and Washington's
/// health data law, docs/health-data.md). Pops true for yes, false for "on
/// this phone only", and nothing when closed: then nothing goes up and it is asked again later.
/// Changeable any time in Settings, Your data.
class HealthConsentPage extends StatelessWidget {
  const HealthConsentPage({super.key});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    Widget point(IconData icon, String text) => Padding(
      padding: const EdgeInsets.only(bottom: Sp.m),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 22, color: c.primary),
          const SizedBox(width: Sp.m),
          Expanded(child: Text(text, style: t.textTheme.bodyLarge)),
        ],
      ),
    );
    return WpPage(
      title: 'Your health data',
      children: [
        Semantics(
          header: true,
          child: Text(
            'Back up your workouts and heart rate?',
            style: t.textTheme.headlineSmall,
          ),
        ),
        const SizedBox(height: Sp.m),
        Text(
          'Your activities, routes, strength routines and heart rate are health information. Waypoint keeps them on this phone. If you say yes, a locked copy also goes to your server, so you can get them back on a new phone. Your follow list is backed up locked either way.',
          style: t.textTheme.bodyLarge,
        ),
        const SizedBox(height: Sp.l),
        point(WpIcons.lockSimple, 'Locked on this phone first: the server cannot read it.'),
        point(WpIcons.eye, 'Never sold, never used for ads.'),
        point(
          WpIcons.gear,
          'You can stop any time in Settings, Your data. The locked copies are then deleted from the server; your phones keep theirs.',
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: WpButton.text(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const PrivacyPolicyPage.healthData(),
              ),
            ),
            child: const Text('Read the health data policy'),
          ),
        ),
        const SizedBox(height: Sp.l),
        WpButton.primary(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Yes, back them up'),
        ),
        const SizedBox(height: Sp.s),
        WpButton.secondary(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Keep them on this phone only'),
        ),
      ],
    );
  }
}
