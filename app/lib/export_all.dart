import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'backend.dart';
import 'deps.dart';
import 'design/wp_haptics.dart';
import 'design/wp_overlays.dart';

/// Export all: every activity in one .zip, saved where the person chooses. The file is made on
/// the phone; nothing is sent anywhere unless the person picks a cloud folder to save it in.
Future<void> exportAllActivities(BuildContext context, AppDeps deps) async {
  final format = await showWpChoiceSheet<String>(
    context,
    title: 'Export all activities',
    options: const [('fit', 'FIT'), ('gpx', 'GPX'), ('tcx', 'TCX')],
    details: const {
      'fit': 'Keeps heart rate, laps and sensors. Opens in Strava, Garmin and most apps.',
      'gpx': 'The route and times. Opens in map and route apps.',
      'tcx': 'For older training apps.',
    },
    selected: 'fit',
  );
  if (format == null || !context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  void say(String m) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(m)));
  try {
    final n = await deps.backend.exportAll(format);
    if (n == null) return; // cancelled in the save picker
    WpHaptics.play(WpHaptic.success);
    say(
      n == 1
          ? 'Saved 1 activity.'
          : 'Saved $n activities, with a list of all of them (activities.csv).',
    );
  } on BackendError catch (e) {
    WpHaptics.play(WpHaptic.reject);
    say('Could not export: ${e.message}');
  }
}

/// Everything the server holds about you, in one file to keep (GDPR article 15 and 20; approved
/// mock-up 4). Locked items stay locked: only your phones hold their keys.
Future<void> downloadServerData(BuildContext context, AppDeps deps) async {
  final messenger = ScaffoldMessenger.of(context);
  void say(String m) => messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(m)));
  final data = await deps.account.serverExport();
  if (data == null) {
    WpHaptics.play(WpHaptic.reject);
    say('Could not reach the server. Try again when you are online.');
    return;
  }
  final text = const JsonEncoder.withIndent('  ').convert(data);
  try {
    final saved = await deps.backend.saveText('waypoint-server-data.json', text);
    if (!saved) return; // cancelled in the save picker
    WpHaptics.play(WpHaptic.success);
    say('Saved what the server holds about you.');
  } on BackendError catch (e) {
    WpHaptics.play(WpHaptic.reject);
    say('Could not save: ${e.message}');
  }
}
