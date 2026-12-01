import 'package:material_ui/material_ui.dart';

import 'design/wp_overlays.dart';
import 'training_load.dart' show effortWords;

/// "How hard was it?": 1 (very easy) to 10 (maximal), the Borg CR-10 scale, with words for each.
/// Returns the rating, 0 to clear it, or null when dismissed.
Future<int?> pickEffort(BuildContext context, int? current) =>
    showWpChoiceSheet<int>(
      context,
      title: 'How hard was it?',
      options: [
        for (var i = 1; i <= 10; i++) (i, '$i · ${effortWords(i)}'),
        (0, 'Not set'),
      ],
      selected: current ?? 0,
    );
