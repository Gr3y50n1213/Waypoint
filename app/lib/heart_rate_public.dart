import 'package:material_ui/material_ui.dart';

import 'design/wp_controls.dart';
import 'design/wp_overlays.dart';
import 'format.dart';
import 'social_service.dart';
import 'theme.dart';

/// Asked once, before the first public activity that has heart rate (approved mock-up 3,
/// docs/health-data.md). Heart rate is health information and a public
/// activity can be seen by anyone. Until the member answers, it is left out
/// ([ServerSocialService.heartRatePublic]); closing the sheet leaves it out and asks again next
/// time. Followers-only activities are locked and need no question.
Future<void> askHeartRateOnce(
  BuildContext context,
  Settings settings,
  Audience audience,
  double? avgHr,
) async {
  if (audience != Audience.anyone ||
      avgHr == null ||
      settings.heartRatePublic != null) {
    return;
  }
  final v = await showWpSheet<bool>(
    context,
    builder: (c) => const HeartRatePublicSheet(),
  );
  if (v != null) settings.heartRatePublic = v;
}

class HeartRatePublicSheet extends StatelessWidget {
  const HeartRatePublicSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(
                'Show your heart rate to everyone?',
                style: t.textTheme.titleLarge,
              ),
            ),
            const SizedBox(height: Sp.s),
            Text(
              'This activity is public. Heart rate is health information: anyone, including people without the app, could see it. Asked once; you can change it in Settings, Privacy.',
              style: t.textTheme.bodyMedium,
            ),
            const SizedBox(height: Sp.l),
            WpButton.primary(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Hide heart rate'),
            ),
            const SizedBox(height: Sp.s),
            WpButton.secondary(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Show it'),
            ),
          ],
        ),
      ),
    );
  }
}
