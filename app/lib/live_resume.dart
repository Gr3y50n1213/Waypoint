import 'dart:convert';

import 'backend.dart';
import 'diagnostics.dart';
import 'social_service.dart';

/// Live share that outlives the Record screen (full review 2026-11-17, app-logic MEDIUM).
///
/// The share runs from the Record screen, and Android can tear that screen down while the
/// recording goes on in its service (the app swiped away). So the share is kept in the sealed
/// settings. When the screen comes back during the same recording, and this phone still holds
/// the share's key (it lives in the Rust core for as long as the recording service keeps the
/// app's process), updates carry on where they stopped. Otherwise (the recording ended, a new one
/// began, or Android ended the process and the key with it) the share is ended on the server,
/// so nobody is left watching an old place.
///
/// The kept share notes its account: on a phone two people share, another account's share is
/// never carried on or touched (it cannot be ended without that account's sign-in; the server
/// ends it after 12 hours of silence, or its own account does at its next pick-up).
class LiveResume {
  LiveResume(this._backend, this._live, [String? Function()? account])
    : _account = account ?? (() => null);
  final Backend _backend;
  final LiveShareService _live;
  final String? Function() _account;

  /// The sealed setting that holds the share (Backend.sealedPref).
  static const prefKey = 'live.share';

  /// How far apart two readings of one recording's start may be (clock steps, slow polls).
  static const sameRecordingMs = 120000;

  /// Keeps [s] for the recording that started at [startedMs] (wall clock, milliseconds).
  Future<void> save(LiveSession s, int startedMs) => _backend.prefsSet(
    prefKey,
    jsonEncode({
      'id': s.id,
      'viewers': s.viewers,
      'seq': s.seq,
      'started': startedMs,
      'account': ?_account(),
    }),
  );

  Future<void> clear() => _backend.prefsSet(prefKey, '');

  /// A new recording starts: a share kept from before is never carried on into it (independent
  /// review 2026-11-25, A6). It is ended on the server; if that fails (offline), it stays kept
  /// but marked retired, so a later pick-up only tries to end it again.
  Future<void> retire() async {
    final raw = (await _backend.prefsGet())[prefKey];
    if (raw == null || raw.isEmpty) return;
    final Map<String, dynamic> j;
    try {
      j = jsonDecode(raw) as Map<String, dynamic>;
    } on FormatException {
      await clear();
      return;
    }
    if (j['account'] != _account()) return;
    try {
      await _live.end(LiveSession(j['id'] as String, const []));
      await clear();
    } on Object catch (e) {
      AppLog.add('live share end', e);
      await _backend.prefsSet(prefKey, jsonEncode({...j, 'retired': true}));
    }
  }

  /// The kept share to carry on for the recording running now, which started at [startedMs]
  /// (null: no recording runs), and whether a kept share had to be ended instead.
  Future<(LiveSession?, bool)> pickUp(int? startedMs) async {
    final raw = (await _backend.prefsGet())[prefKey];
    if (raw == null || raw.isEmpty) return (null, false);
    final Map<String, dynamic> j;
    try {
      j = jsonDecode(raw) as Map<String, dynamic>;
    } on FormatException catch (e) {
      AppLog.add('live share kept', e);
      await clear();
      return (null, false);
    }
    if (j['account'] != _account()) return (null, false);
    final s = LiveSession(j['id'] as String, [
      for (final v in (j['viewers'] as List? ?? const [])) '$v',
    ]);
    // One number is skipped: an update sent just before the screen went may not have been kept
    // here, and the server ignores a number used twice.
    s.seq = ((j['seq'] as num?)?.toInt() ?? 0) + 1;
    final kept = (j['started'] as num?)?.toInt();
    final same =
        j['retired'] != true &&
        startedMs != null &&
        kept != null &&
        (startedMs - kept).abs() <= sameRecordingMs;
    if (same && await _live.holdsKey(s)) return (s, false);
    try {
      await _live.end(s);
      await clear();
    } on Object catch (e) {
      // Kept, so the next try ends it; until then the server ends it after 12 hours of silence.
      AppLog.add('live share end', e);
    }
    return (null, true);
  }
}
