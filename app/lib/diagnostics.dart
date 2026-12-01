import 'package:flutter/foundation.dart';

/// A short log, kept in memory only, of things that went wrong quietly (a poll that failed,
/// a setting that could not be saved). Nothing here is sent anywhere. You can read it in
/// You > About > Diagnostics and copy it yourself if you choose to report a problem.
///
/// It holds no activity data: only a place name, a time and a short error message, with
/// anything that looks like a coordinate or a long number removed by construction.
class AppLog {
  /// Also printed to the system log (adb logcat) in debug builds, and in release builds made for
  /// testing with `--dart-define=WAYPOINT_LOGCAT=true`; never in a store release.
  static const _print = bool.fromEnvironment(
    'WAYPOINT_LOGCAT',
    defaultValue: !kReleaseMode,
  );

  static const _maxEntries = 200;
  static const _maxLength = 160;
  static final _entries = <String>[];

  static List<String> get entries => List.unmodifiable(_entries);

  static void add(String where, Object error) {
    final line = '${DateTime.now().toIso8601String()}  $where: ${clean(error)}';
    _entries.add(line);
    if (_entries.length > _maxEntries) _entries.removeAt(0);
    if (_print) debugPrint(line);
  }

  static void clear() => _entries.clear();

  /// Shortens a message and removes decimal numbers with three or more places (coordinates),
  /// long digit runs (ids, timestamps) and file paths.
  @visibleForTesting
  static String clean(Object error) {
    var m = error.toString().replaceAll('\n', ' ').trim();
    m = m.replaceAll(RegExp(r'-?\d+\.\d{3,}'), '#');
    m = m.replaceAll(RegExp(r'\d{6,}'), '#');
    // Windows paths first, so the drive letter is not eaten by the other pattern.
    m = m.replaceAll(RegExp(r'[A-Za-z]:\\[^\s]+'), '<path>');
    m = m.replaceAll(RegExp(r'(/[^\s/]+){2,}'), '<path>');
    return m.length > _maxLength ? '${m.substring(0, _maxLength)}...' : m;
  }
}
