part of 'social_service.dart';

// Live share (docs/adr/0009-live-share.md). While you record, the people you chose see where you
// are. A fresh key for each recording, sealed to each chosen person with the hybrid envelope
// already used for follower and club keys; every update locked with it. Only people who follow
// you and whom you follow can be chosen (the server checks too). It runs only while a
// recording runs, and ending it deletes it and every update on the server.

/// One update, before it is locked. Position is left out when it is hidden (a privacy zone).
class LiveUpdate {
  const LiveUpdate({
    required this.timeMs,
    required this.distanceM,
    required this.movingS,
    required this.paused,
    this.lat,
    this.lon,
    this.hidden = false,
  });
  final int timeMs;
  final double distanceM;
  final int movingS;
  final bool paused;
  final double? lat, lon;

  /// In a privacy zone (or the first metres): watchers see "In a private area".
  final bool hidden;

  Map<String, Object?> toJson() => {
    'v': 1,
    't': timeMs,
    'd': (distanceM * 10).round() / 10,
    'm': movingS,
    'p': paused,
    if (hidden) 'h': true,
    if (!hidden && lat != null && lon != null) ...{
      // About a metre: plenty for a map, no more than needed.
      'lat': (lat! * 100000).round() / 100000,
      'lon': (lon! * 100000).round() / 100000,
    },
  };

  static LiveUpdate? fromJson(Object? j) {
    if (j is! Map || j['v'] != 1) return null;
    return LiveUpdate(
      timeMs: (j['t'] as num?)?.toInt() ?? 0,
      distanceM: (j['d'] as num?)?.toDouble() ?? 0,
      movingS: (j['m'] as num?)?.toInt() ?? 0,
      paused: j['p'] == true,
      hidden: j['h'] == true,
      lat: (j['lat'] as num?)?.toDouble(),
      lon: (j['lon'] as num?)?.toDouble(),
    );
  }
}

/// Your live share while you record.
class LiveSession {
  LiveSession(this.id, this.viewers);
  final String id;

  /// The usernames the server accepted.
  final List<String> viewers;
  int seq = 0;

  String get scope => 'live/$id';
}

/// A live share someone shares with you.
class LiveWatch {
  const LiveWatch({
    required this.id,
    required this.owner,
    required this.ownerAccountId,
    required this.envelope,
    required this.startedMs,
    required this.lastMs,
  });
  final String id;
  final String owner;
  final String ownerAccountId;
  final String envelope;
  final int startedMs;
  final int lastMs;

  static LiveWatch fromJson(Map<String, dynamic> j) => LiveWatch(
    id: j['id'] as String,
    owner: j['owner'] as String? ?? '',
    ownerAccountId: j['owner_account_id'] as String? ?? '',
    envelope: j['envelope'] as String? ?? '',
    startedMs: (j['started_ms'] as num?)?.toInt() ?? 0,
    lastMs: (j['last_ms'] as num?)?.toInt() ?? 0,
  );
}

abstract class LiveShareService extends ChangeNotifier {
  bool get available;

  /// The people who may be chosen: they follow you and you follow them.
  Future<List<PersonEntry>> candidates();

  /// Starts sharing with [usernames]; throws a SocialException when nobody can be chosen.
  Future<LiveSession> start(List<String> usernames);

  /// Sends one update (locked on this phone).
  Future<void> send(LiveSession s, LiveUpdate u);

  /// Ends the share; the server deletes it and every update.
  Future<void> end(LiveSession s);

  /// Whether this phone still holds the share's key, so updates can go on (the key lives in the
  /// Rust core while the app's process lives; live_resume.dart).
  Future<bool> holdsKey(LiveSession s);

  /// The live shares you may watch now.
  Future<List<LiveWatch>> watching();

  /// Updates after [after], unlocked, with their numbers. Null: the share has ended (or you may
  /// no longer watch it).
  Future<List<(int, LiveUpdate)>?> updates(LiveWatch w, {int after = 0});
}

class NoLiveShare extends LiveShareService {
  static SocialException _no() =>
      const SocialException('Live share needs an account.');
  @override
  bool get available => false;
  @override
  Future<List<PersonEntry>> candidates() async => const [];
  @override
  Future<LiveSession> start(List<String> usernames) async => throw _no();
  @override
  Future<void> send(LiveSession s, LiveUpdate u) async {}
  @override
  Future<void> end(LiveSession s) async {}
  @override
  Future<bool> holdsKey(LiveSession s) async => false;
  @override
  Future<List<LiveWatch>> watching() async => const [];
  @override
  Future<List<(int, LiveUpdate)>?> updates(
    LiveWatch w, {
    int after = 0,
  }) async => null;
}

class ServerLiveShare extends LiveShareService {
  ServerLiveShare(this._social);
  final ServerSocialService _social;

  @override
  bool get available => _social.available;

  @override
  Future<List<PersonEntry>> candidates() async {
    try {
      final followers = await _social._profile.followers();
      final following = {
        for (final p in await _social._profile.following()) p.username,
      };
      return [
        for (final p in followers)
          if (following.contains(p.username)) p,
      ]..sort(
        (a, b) =>
            a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()),
      );
    } on ProfileException catch (e) {
      throw SocialException(e.message);
    }
  }

  @override
  Future<LiveSession> start(List<String> usernames) async {
    final s = _social._s;
    final id = newItemId();
    final scope = 'live/$id';
    await _social._identityReady();
    await _social._step('account_group_new', {'scope': scope, 'epoch': 1});
    final recipients = <Map<String, Object?>>[];
    for (final u in usernames) {
      final r = await _social._recipient(u);
      if (r != null) recipients.add(r);
    }
    if (recipients.isEmpty) {
      throw const SocialException(
        'None of the people you chose can be shared with right now: their keys could not be checked.',
      );
    }
    final sealed = await _social._step('account_group_seal', {
      'scope': scope,
      'epoch': 1,
      'account_id': s.accountId,
      'recipients': recipients,
    });
    final envelopes = [
      for (final e
          in (sealed['envelopes'] as List).cast<Map<String, dynamic>>())
        {'username': e['username'], 'envelope': e['envelope']},
    ];
    final r = await _social._call(
      'POST',
      '/v1/live',
      body: {'id': id, 'viewers': envelopes},
    );
    if (r.status == 403) {
      throw const SocialException(
        'Live share is only for people who follow you and whom you follow.',
      );
    }
    if (r.status != 200) throw _social._failed(r, 'live share');
    return LiveSession(id, [
      for (final v in (r.body['viewers'] as List? ?? const [])) '$v',
    ]);
  }

  @override
  Future<void> send(LiveSession s, LiveUpdate u) async {
    final seq = ++s.seq;
    final sealed = await _social._step('account_content_seal', {
      'scope': s.scope,
      'epoch': 1,
      'item': '${s.id}/$seq',
      'body': base64Encode(utf8.encode(jsonEncode(u.toJson()))),
    });
    final r = await _social._call(
      'PUT',
      '/v1/live/${s.id}/updates/$seq',
      body: {'body': sealed['sealed']},
    );
    if (r.status != 204 && r.status != 200) {
      throw _social._failed(r, 'live share');
    }
  }

  @override
  Future<void> end(LiveSession s) async {
    final r = await _social._call('DELETE', '/v1/live/${s.id}');
    // Already gone counts as ended.
    if (r.status != 204 && r.status != 200 && r.status != 404) {
      throw _social._failed(r, 'live share');
    }
    // Its key leaves the phone's memory: nothing more is sealed under it (review A6).
    try {
      await _social._step('account_group_forget', {'scope': s.scope});
    } on BackendError catch (e) {
      AppLog.add('live share key', e);
    }
  }

  @override
  Future<bool> holdsKey(LiveSession s) async {
    final has = await _social._step('account_group_has', {
      'scope': s.scope,
      'epoch': 1,
    });
    return has['has'] == true;
  }

  @override
  Future<List<LiveWatch>> watching() async {
    final b = await _social._ok('GET', '/v1/live', 'live share');
    // With follows on the phone (plan-d4-follows.md), the server no longer checks that a share
    // comes from someone you follow both ways, so this phone does: anyone else's is not shown.
    Set<String>? mutual;
    final pf = _social._profile.follows;
    if (pf != null && pf.moved) {
      final entries = await pf.entries();
      bool has(FollowDirection d, String u) =>
          entries.any((e) => e.direction == d && e.username == u && e.state == FollowState.accepted);
      mutual = {
        for (final e in entries)
          if (has(FollowDirection.following, e.username) && has(FollowDirection.follower, e.username))
            e.username,
      };
    }
    final out = <LiveWatch>[];
    for (final j
        in (b['live'] as List? ?? const []).cast<Map<String, dynamic>>()) {
      final w = LiveWatch.fromJson(j);
      if (mutual != null && !mutual.contains(w.owner)) continue;
      if (await _open(w)) out.add(w);
    }
    return out;
  }

  /// Opens the share's key from its envelope once, checking who sealed it.
  Future<bool> _open(LiveWatch w) async {
    final scope = 'live/${w.id}';
    final has = await _social._step('account_group_has', {
      'scope': scope,
      'epoch': 1,
    });
    if (has['has'] == true) return true;
    final keys = await _social._keysOf(w.owner);
    if (keys == null || !keys.trusted || keys.accountId != w.ownerAccountId) return false;
    try {
      await _social._identityReady();
      await _social._backend.accountStep('account_group_open', {
        'scope': scope,
        'epoch': 1,
        'account_id': _social._s.accountId,
        'sender_account_id': w.ownerAccountId,
        'sender_public': keys.public,
        'envelope': w.envelope,
      });
      return true;
    } on BackendError catch (e) {
      AppLog.add('open live share', e);
      return false;
    }
  }

  @override
  Future<List<(int, LiveUpdate)>?> updates(LiveWatch w, {int after = 0}) async {
    final r = await _social._call('GET', '/v1/live/${w.id}?after=$after');
    if (r.status == 404) return null;
    if (r.status != 200) throw _social._failed(r, 'live share');
    final out = <(int, LiveUpdate)>[];
    for (final u
        in (r.body['updates'] as List? ?? const [])
            .cast<Map<String, dynamic>>()) {
      final seq = (u['seq'] as num).toInt();
      try {
        final opened = await _social._backend.accountStep(
          'account_content_open',
          {
            'scope': 'live/${w.id}',
            'epoch': 1,
            'item': '${w.id}/$seq',
            'sealed': u['body'],
          },
        );
        final up = LiveUpdate.fromJson(
          jsonDecode(utf8.decode(base64Decode(opened['body'] as String))),
        );
        if (up != null) out.add((seq, up));
      } on BackendError catch (e) {
        // One that does not open (tampered, or not for this key) is skipped, never shown.
        AppLog.add('live update', e);
      }
    }
    return out;
  }
}
