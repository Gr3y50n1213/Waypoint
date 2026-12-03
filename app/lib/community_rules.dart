import 'package:material_ui/material_ui.dart';

import 'design/wp_layout.dart';
import 'theme.dart';

/// The community rules (mock-ups approved 2026-11-16, canvas "Waypoint community safety"):
/// shown and agreed to at sign-up, and readable from Account at any time.
const communityRules = [
  ('Be kind', "No harassment, threats or hate, about anyone's body, pace, age or background."),
  (
    'Keep people safe',
    'Never post where someone else lives or trains without asking them. No content that sexualises children, ever: it is removed and reported to the authorities.',
  ),
  ('Nothing explicit or violent', 'No nudity, sexual content or gore in posts, photos, profiles or club pages.'),
  ('Be real', 'No fake activities on leaderboards, no pretending to be someone else, no spam or selling.'),
  ('Post only what is yours', 'Your own photos and words, or ones you have the right to share.'),
];

class CommunityRulesPage extends StatelessWidget {
  const CommunityRulesPage({super.key});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    return WpPage(
      title: 'Community rules',
      body: ListView(
        padding: const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, Sp.xl),
        children: [
          Text(
            'Waypoint is for moving, and for cheering each other on. Keep it that way.',
            style: t.textTheme.bodyLarge?.copyWith(color: c.inkMuted),
          ),
          const SizedBox(height: Sp.l),
          WpGroup([
            for (final (title, text) in communityRules) WpGroupRow(title, subtitle: text),
          ]),
          const SizedBox(height: Sp.l),
          const WpGroupLabel('When something breaks them'),
          Text(
            'Reports from members are weighed by how long they have been here and how often their reports were right. A post may be blurred or hidden. You are always told why, and you can appeal. Warnings fade after 90 days.',
            style: t.textTheme.bodyMedium?.copyWith(color: c.inkMuted),
          ),
        ],
      ),
    );
  }
}

/// The youngest age that may use Waypoint, everywhere: adults only (chosen 2026-12-03; the
/// terms and privacy policy say the same).
const minimumAge = 18;

/// Whether someone born in [year] is surely [minimum] or older on [today]. Only the year is
/// asked, so a birthday later in the year is assumed not to have come yet: someone who turns
/// the minimum age this year waits until next year, never the other way round.
bool oldEnough(int year, DateTime today, int minimum) => today.year - year - 1 >= minimum;
