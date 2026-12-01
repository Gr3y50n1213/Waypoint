import 'dart:async';
import 'dart:math';

import 'account_service.dart';
import 'backend.dart';
import 'diagnostics.dart';

/// Which way a follow goes.
enum FollowDirection { following, follower }

/// Where a follow stands on this phone.
enum FollowState { requested, accepted }

/// One person on this phone's follow list (`core/src/follow_list.rs`, kept sealed on the phone
/// and in the backup; the server keeps no follow list: plan-d4-follows.md).
class FollowEntry {
  const FollowEntry({
    required this.direction,
    required this.accountId,
    required this.username,
    required this.mailbox,
    required this.state,
    required this.changedMs,
  });
  final FollowDirection direction;
  final String accountId;
  final String username;

  /// Where their follower key is left (64 hex), once agreed.
  final String mailbox;
  final FollowState state;
  final int changedMs;

  static FollowEntry? fromJson(Map<String, dynamic> j) {
    final d = switch (j['direction']) {
      'following' => FollowDirection.following,
      'follower' => FollowDirection.follower,
      _ => null,
    };
    final st = switch (j['state']) {
      'requested' => FollowState.requested,
      'accepted' => FollowState.accepted,
      _ => null,
    };
    final id = j['account_id'], name = j['username'], at = j['changed_ms'];
    if (d == null || st == null || id is! String || name is! String || at is! num) {
      return null;
    }
    return FollowEntry(
      direction: d,
      accountId: id,
      username: name,
      mailbox: j['mailbox'] is String ? j['mailbox'] as String : '',
      state: st,
      changedMs: at.toInt(),
    );
  }
}

/// Someone's published keys, as the server hands them out (checked by the core against their
/// claim before anything is sealed to them).
class PublishedKeys {
  const PublishedKeys({
    required this.username,
    required this.accountId,
    required this.public,
    required this.claim,
  });
  final String username;
  final String accountId;
  final String public;
  final String claim;
}

class FollowProblem implements Exception {
  const FollowProblem(this.message);
  final String message;
  @override
  String toString() => message;
}

/// **Follows the server cannot see** (plan-d4-follows.md, D4.4c), on this phone:
/// - asking to follow leaves a sealed note in their inbox **without sign-in**, naming a new
///   mailbox ID; the request completes when their phone next opens Waypoint;
/// - their phone reads its inbox, checks who sent each note, approves (at once for a public
///   profile) and leaves its follower key, sealed to you, under your mailbox ID;
/// - your phone collects it, again without sign-in, and reads their followers-only posts with a
///   feed token that does not say who you are;
/// - the lists live on your phones only.
///
/// Every call that names someone else (their keys, their profile, their posts, their mailbox)
/// goes **without sign-in** through [_anon] (its own connection, closed after each request) after
/// a random pause, so the server cannot tie it to your account or line it up with your signed-in
/// calls. Signed-in calls here are only about your own account (your inbox, your mailboxes, your
/// token). Keys and profiles are kept for the run, so each person is looked up once.
class PrivateFollows {
  PrivateFollows(
    this._backend,
    this._net,
    this._anon, {
    Duration Function()? pause,
    int Function()? now,
  }) : _pause = pause ?? _randomPause,
       _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  final Backend _backend;
  final AccountTransport _net;
  final AccountTransport _anon;
  final Duration Function() _pause;
  final int Function() _now;

  /// Whether keys fetched for someone you follow pass this phone's remembered keys and the
  /// ledger; set by the profile service. Unset, no follower key is opened (fail closed;
  /// review 2026-12-01, core 3).
  Future<bool> Function(PublishedKeys keys)? trust;

  static final _rand = Random.secure();
  static Duration _randomPause() =>
      Duration(milliseconds: 300 + _rand.nextInt(2700));

  Future<void> _wait() => Future<void>.delayed(_pause());

  /// The newest follower key epoch opened on this phone, per account you follow.
  final _newest = <String, int>{};

  /// Envelopes already opened this run ("account#epoch"), so collecting again skips them.
  final _opened = <String>{};
  bool _collectedOnce = false;
  final _keys = <String, PublishedKeys>{};

  /// Public profiles looked up, with when: kept five minutes, so a new photo or name shows soon.
  final _profiles = <String, (int, Map<String, dynamic>)>{};
  static const _profileFor = 5 * 60 * 1000;

  /// Accounts the server no longer has (deleted): dropped from the lists on this phone.
  final gone = <String>{};

  /// The move-over has run for this account on this phone (set by the profile service). Until
  /// then the server's old follow list still decides who chats with whom.
  bool moved = false;

  /// Forgets everything held for the account that was signed in (feed passes, opened keys,
  /// whether the move-over ran), so the next account on this phone starts clean (review LOW,
  /// 2026-11-25).
  void clear() {
    _newest.clear();
    _opened.clear();
    _collectedOnce = false;
    _keys.clear();
    _profiles.clear();
    _passes.clear();
    gone.clear();
    moved = false;
  }

  // ---- the list on this phone ----

  Future<List<FollowEntry>> entries() async {
    final r = await _backend.syncStep('sync_follows_get');
    final list = r['entries'];
    if (list is! List) return const [];
    return [
      for (final e in list.cast<Map<String, dynamic>>()) ?FollowEntry.fromJson(e),
    ];
  }

  /// Everyone ever on the list, removed ones too, as the core keeps them.
  Future<List<Map<String, dynamic>>> _all() async {
    final r = await _backend.syncStep('sync_follows_get', {'all': true});
    return (r['entries'] as List? ?? const []).cast<Map<String, dynamic>>();
  }

  Future<FollowEntry?> entryOf(FollowDirection d, String accountId) async {
    for (final e in await entries()) {
      if (e.direction == d && e.accountId == accountId) return e;
    }
    return null;
  }

  /// When a change made here is dated: now, but always after the last change held for that
  /// person, so a clock behind (or a note dated ahead) never makes a choice of yours vanish.
  Future<int> _after(FollowDirection d, String accountId) async {
    final dir = d == FollowDirection.following ? 'following' : 'follower';
    var last = 0;
    for (final e in await _all()) {
      if (e['direction'] == dir && e['account_id'] == accountId) {
        last = (e['changed_ms'] as num?)?.toInt() ?? 0;
      }
    }
    return max(_now(), last + 1);
  }

  Future<void> _set(
    FollowDirection d,
    String accountId,
    String username,
    String mailbox,
    String state, {
    int? at,
  }) async {
    await _backend.syncStep('sync_follows_set', {
      'direction': d == FollowDirection.following ? 'following' : 'follower',
      'account_id': accountId,
      'username': username,
      'mailbox': mailbox,
      'state': state,
      'changed_ms': at ?? await _after(d, accountId),
    });
  }

  /// Sets someone's state by hand (approving, declining or removing a follower).
  Future<void> setState(FollowEntry e, String state) =>
      _set(e.direction, e.accountId, e.username, e.mailbox, state);

  /// Takes someone off the list both ways (blocking).
  Future<void> forget(String accountId, String username) async {
    for (final d in FollowDirection.values) {
      final had = await entryOf(d, accountId);
      if (had != null) await _set(d, accountId, username, had.mailbox, 'removed');
    }
  }

  // ---- looking people up, without sign-in ----

  Future<PublishedKeys> keysOf(AccountSession me, String username) async {
    final known = _keys[username];
    if (known != null) return known;
    await _wait();
    final r = await _anon.send('GET', '/v1/people/${Uri.encodeComponent(username)}/identity');
    final b = r.body;
    if (r.status != 200 ||
        b['public'] is! String ||
        b['claim'] is! String ||
        b['account_id'] is! String) {
      // Only a passing failure (too many requests, the server down) is worth trying again;
      // anything else means this person cannot be looked up.
      if (r.status == 429 || r.status >= 500) {
        throw AccountException(AccountProblem.offline, 'Could not reach the server (${r.status}).');
      }
      throw const FollowProblem(
        'They have not set up their keys yet, so they cannot be followed. Try again later.',
      );
    }
    return _keys[username] = PublishedKeys(
      username: username,
      accountId: b['account_id'] as String,
      public: b['public'] as String,
      claim: b['claim'] as String,
    );
  }

  /// Someone's public profile (name, photo), read without sign-in, once a run.
  Future<Map<String, dynamic>?> profileOf(String username) async {
    final known = _profiles[username];
    if (known != null && _now() - known.$1 < _profileFor) return known.$2;
    await _wait();
    try {
      final r = await _anon.send('GET', '/v1/people/${Uri.encodeComponent(username)}');
      if (r.status == 404) gone.add(username);
      if (r.status != 200) return null;
      _profiles[username] = (_now(), r.body);
      return r.body;
    } on AccountException catch (e) {
      AppLog.add('profile lookup', e);
      return null;
    }
  }

  /// Someone's profile photo (a public profile's), read without sign-in. Null if unreachable.
  Future<ServerReply?> photoOf(String username, String kind) async {
    try {
      return await _anon.send('GET', '/v1/people/${Uri.encodeComponent(username)}/photo/$kind');
    } on AccountException catch (e) {
      AppLog.add('photo', e);
      return null;
    }
  }

  // ---- asking and leaving ----

  Future<void> _note(
    AccountSession me,
    PublishedKeys to,
    String kind,
    String mailbox,
  ) async {
    final sealed = await _backend.accountStep('account_note_seal', {
      'public': to.public,
      'claim': to.claim,
      'to_account': to.accountId,
      'username': to.username,
      'kind': kind,
      'account_id': me.accountId,
      'from_username': me.username,
      'mailbox': mailbox,
      'sent_ms': _now(),
    });
    await _wait();
    final r = await _anon.send(
      'POST',
      '/v1/inbox/${Uri.encodeComponent(to.username)}',
      body: {'note': sealed['note']},
    );
    if (r.status == 429) {
      throw const FollowProblem('Too many requests just now. Try again later.');
    }
    if (r.kept) throw const FollowProblem(stillCopying);
    if (r.status != 204) {
      throw FollowProblem('The server did not take it (${r.status}).');
    }
  }

  /// Asks to follow. For a public profile you follow at once (their public posts need no key);
  /// otherwise it waits for their approval.
  Future<FollowState> ask(
    AccountSession me,
    PublishedKeys theirs, {
    required bool theyArePublic,
  }) async {
    final m = await _backend.accountStep('account_note_mailbox');
    final mailbox = m['mailbox'] as String;
    await _note(me, theirs, 'follow_request', mailbox);
    final state = theyArePublic ? FollowState.accepted : FollowState.requested;
    await _set(
      FollowDirection.following,
      theirs.accountId,
      theirs.username,
      mailbox,
      state == FollowState.accepted ? 'accepted' : 'requested',
    );
    return state;
  }

  /// Stops following (or withdraws a request), and tells them.
  Future<void> leave(AccountSession me, PublishedKeys theirs) async {
    final had = await entryOf(FollowDirection.following, theirs.accountId);
    await _set(
      FollowDirection.following,
      theirs.accountId,
      theirs.username,
      had?.mailbox ?? '',
      'removed',
    );
    if (had == null || had.mailbox.isEmpty) return;
    try {
      await _note(me, theirs, 'unfollow', had.mailbox);
    } on Object catch (e) {
      // You no longer follow them either way; they learn of it when they next see the list.
      AppLog.add('unfollow note', e);
    }
  }

  // ---- your inbox (as the one being followed) ----

  /// Reads the notes left for this account: follow requests (approved at once when
  /// [imPublic]), unfollows, and mailbox IDs handed over by people you follow. A note whose
  /// sender's keys do not check, or that is older than what this phone has for them, changes
  /// nothing. A note that could not be handled for a passing reason (no connection) stays in the
  /// inbox for next time. [unfollowed] hears of each follower who left. Returns the follow
  /// requests now waiting for you.
  Future<int> readInbox(
    AccountSession me, {
    required bool imPublic,
    required Future<void> Function(FollowEntry follower) approve,
    Future<void> Function(String username)? unfollowed,
  }) async {
    var after = 0;
    var waiting = 0;
    // Notes from people you blocked are dropped: the server cannot tell who sent a note, so
    // your phone checks (your own block list, about your own account).
    final b = await _net.send('GET', '/v1/blocks', token: me.token);
    if (b.status != 200) return waiting;
    final blocked = {
      for (final p in (b.body['people'] as List? ?? const []).cast<Map<String, dynamic>>())
        if (p['username'] is String) p['username'] as String,
    };
    while (true) {
      final r = await _net.send('GET', '/v1/inbox?after=$after', token: me.token);
      if (r.status != 200) return waiting;
      final notes = (r.body['notes'] as List? ?? const [])
          .cast<Map<String, dynamic>>();
      if (notes.isEmpty) return waiting;
      var done = after;
      var stop = false;
      for (final n in notes) {
        final id = (n['id'] as num).toInt();
        try {
          if (await _handle(me, n['note'] as String, imPublic, approve, unfollowed, blocked)) {
            waiting++;
          }
        } on AccountException catch (e) {
          // No connection: keep this note and the ones after it for next time.
          AppLog.add('inbox note', e);
          stop = true;
          break;
        } on Object catch (e) {
          // A note that will never check (junk, a sender with no keys): dropped.
          AppLog.add('inbox note', e);
        }
        done = id;
      }
      if (done > after) {
        await _net.send(
          'POST',
          '/v1/inbox/clear',
          body: {'up_to': done},
          token: me.token,
        );
      }
      if (stop) return waiting;
      after = done;
    }
  }

  /// One note. True when it leaves a request waiting for you.
  Future<bool> _handle(
    AccountSession me,
    String sealed,
    bool imPublic,
    Future<void> Function(FollowEntry) approve,
    Future<void> Function(String)? unfollowed,
    Set<String> blocked,
  ) async {
    final n = await _backend.accountStep('account_note_open', {
      'account_id': me.accountId,
      'note': sealed,
      'now_ms': _now(),
    });
    final from = n['from_username'] as String;
    final fromAccount = n['from_account'] as String;
    if (blocked.contains(from)) return false;
    final keys = await keysOf(me, from);
    if (keys.accountId != fromAccount) return false;
    final ok = await _backend.accountStep('account_note_check', {
      ...n,
      'public': keys.public,
      'claim': keys.claim,
    });
    if (ok['ok'] != true) return false;
    final mailbox = n['mailbox'] as String;
    // A note's own date, but never later than now: a note dated ahead must not outweigh what
    // you decide afterwards.
    final sent = min((n['sent_ms'] as num).toInt(), _now());
    switch (n['kind']) {
      case 'follow_request':
        final had = await entryOf(FollowDirection.follower, fromAccount);
        if (had != null && had.changedMs >= sent) return false;
        if (had?.state == FollowState.accepted || imPublic) {
          await _set(FollowDirection.follower, fromAccount, from, mailbox, 'accepted', at: sent);
          await approve(FollowEntry(
            direction: FollowDirection.follower,
            accountId: fromAccount,
            username: from,
            mailbox: mailbox,
            state: FollowState.accepted,
            changedMs: sent,
          ));
          return false;
        }
        await _set(FollowDirection.follower, fromAccount, from, mailbox, 'requested', at: sent);
        return true;
      case 'unfollow':
        final had = await entryOf(FollowDirection.follower, fromAccount);
        if (had == null || had.changedMs >= sent || had.mailbox != mailbox) return false;
        await _set(FollowDirection.follower, fromAccount, from, mailbox, 'removed', at: sent);
        await unfollowed?.call(from);
        return false;
      case 'mailbox':
        // The move-over: someone you already follow (from the old list, no mailbox yet) gives
        // you your mailbox ID. From anyone else it is ignored, so nobody can make you follow them.
        final had = await entryOf(FollowDirection.following, fromAccount);
        if (had == null || had.mailbox.isNotEmpty || had.changedMs >= sent) return false;
        await _set(FollowDirection.following, fromAccount, from, mailbox, 'accepted', at: sent);
        return false;
    }
    return false;
  }

  /// Gives a follower who has no mailbox yet (one who followed before the move, or whose request
  /// came the old way) a new mailbox ID, sealed to them in their inbox; the key follows when
  /// [serve] runs. Returns the entry with its mailbox.
  Future<FollowEntry> giveMailbox(AccountSession me, FollowEntry follower) async {
    final m = (await _backend.accountStep('account_note_mailbox'))['mailbox'] as String;
    final keys = await keysOf(me, follower.username);
    if (keys.accountId != follower.accountId) {
      throw const FollowProblem('Their keys changed, so their key was not handed over.');
    }
    await _note(me, keys, 'mailbox', m);
    await _set(FollowDirection.follower, follower.accountId, follower.username, m,
        follower.state == FollowState.accepted ? 'accepted' : 'requested');
    return FollowEntry(
      direction: follower.direction,
      accountId: follower.accountId,
      username: follower.username,
      mailbox: m,
      state: follower.state,
      changedMs: _now(),
    );
  }

  /// Hands a mailbox ID to every approved follower still without one (a move-over that was cut
  /// short, or a limit reached). Someone who cannot be looked up is skipped; a passing failure
  /// stops it, to try again next time.
  Future<void> handOverMissing(AccountSession me) async {
    for (final e in await entries()) {
      if (e.direction != FollowDirection.follower ||
          e.state != FollowState.accepted ||
          e.mailbox.isNotEmpty) {
        continue;
      }
      try {
        await giveMailbox(me, e);
      } on FollowProblem catch (err) {
        AppLog.add('hand over mailbox', err);
        if (err.message.startsWith('Too many requests')) return;
      } on AccountException catch (err) {
        AppLog.add('hand over mailbox', err);
        return;
      }
    }
  }

  /// The move-over: the server's old lists are copied here (a follow made before keeps working
  /// through the old key path until its mailbox ID arrives), and every current follower is given
  /// a mailbox ID. [old] fetches one old list (followers, following, requests) as (username,
  /// account ID, since), or null when it could not be read. True when everything came over.
  Future<bool> moveOver(
    AccountSession me, {
    required Future<List<(String, String, int)>?> Function(String which) old,
  }) async {
    final following = await old('following');
    final requests = await old('requests');
    final followers = await old('followers');
    if (following == null || requests == null || followers == null) return false;
    final have = {for (final e in await _all()) '${e['direction']}:${e['account_id']}'};
    for (final (u, id, since) in following) {
      if (!have.contains('following:$id')) {
        await _set(FollowDirection.following, id, u, '', 'accepted', at: min(since, _now()));
      }
    }
    for (final (u, id, since) in requests) {
      if (!have.contains('follower:$id')) {
        await _set(FollowDirection.follower, id, u, '', 'requested', at: min(since, _now()));
      }
    }
    for (final (u, id, since) in followers) {
      if (!have.contains('follower:$id')) {
        await _set(FollowDirection.follower, id, u, '', 'accepted', at: min(since, _now()));
      }
    }
    // Mailboxes for them; one that cannot go now goes on a later refresh.
    await handOverMissing(me);
    return true;
  }

  // ---- your followers' keys (as the one being followed) ----

  /// Leaves the current follower key ([epoch]) in the mailbox of every approved follower that
  /// lacks it, empties the mailboxes of people this phone has removed, and publishes the feed
  /// token for [epoch]. [seal] seals the key to a list of people (the existing follower key
  /// sealing). A mailbox this phone does not know (another of your phones made it) is left alone.
  Future<void> serve(
    AccountSession me,
    int epoch, {
    required Future<Map<String, String>> Function(List<PublishedKeys> to) seal,
  }) async {
    final r = await _net.send('GET', '/v1/mailboxes', token: me.token);
    final have = <String, int>{
      for (final m in (r.body['mailboxes'] as List? ?? const [])
          .cast<Map<String, dynamic>>())
        m['mailbox'] as String: (m['epoch'] as num).toInt(),
    };
    final removed = {
      for (final e in await _all())
        if (e['direction'] == 'follower' && e['state'] == 'removed' && (e['mailbox'] as String? ?? '').isNotEmpty)
          e['mailbox'] as String,
    };
    for (final m in have.keys) {
      if (removed.contains(m)) {
        await _net.send('DELETE', '/v1/mailboxes/$m', token: me.token);
      }
    }
    final lacking = [
      for (final e in await entries())
        if (e.direction == FollowDirection.follower &&
            e.state == FollowState.accepted &&
            e.mailbox.isNotEmpty &&
            (have[e.mailbox] ?? 0) < epoch)
          e,
    ];
    if (lacking.isNotEmpty) {
      final keys = <PublishedKeys>[];
      for (final e in lacking) {
        try {
          final k = await keysOf(me, e.username);
          if (k.accountId == e.accountId) keys.add(k);
        } on FollowProblem catch (err) {
          AppLog.add('follower keys', err);
        }
      }
      final envelopes = await seal(keys);
      for (final e in lacking) {
        final env = envelopes[e.username];
        if (env == null) continue;
        final r = await _net.send(
          'PUT',
          '/v1/mailboxes/${e.mailbox}',
          body: {'epoch': epoch, 'envelope': env},
          token: me.token,
        );
        // Another of your phones removed them and closed their mailbox: so does this one.
        if (r.status == 410) {
          await _set(FollowDirection.follower, e.accountId, e.username, e.mailbox, 'removed');
        }
      }
    }
    final t = await _backend.accountStep('account_feed_token', {
      'scope': 'followers/${me.accountId}',
      'epoch': epoch,
      'owner_account': me.accountId,
    });
    await _net.send(
      'PUT',
      '/v1/feed-token',
      body: {'epoch': epoch, 'hash': t['hash'], 'signature': t['signature']},
      token: me.token,
    );
  }

  // ---- keys from the people you follow ----

  /// Collects follower keys from the mailboxes of people you follow (without sign-in), opens
  /// the ones not opened yet this run, and marks a request approved once its key has arrived.
  /// [only] limits it to one account. Returns the newest epoch opened per account.
  Future<Map<String, int>> collect(AccountSession me, {String? only}) async {
    final newest = <String, int>{};
    for (final e in await entries()) {
      if (e.direction != FollowDirection.following || e.mailbox.isEmpty) continue;
      if (only != null && e.accountId != only) continue;
      await _wait();
      final r = await _anon.send('GET', '/v1/mailboxes/${e.mailbox}');
      if (r.status != 200) continue;
      final envs = (r.body['envelopes'] as List? ?? const [])
          .cast<Map<String, dynamic>>();
      if (envs.isEmpty) continue;
      final PublishedKeys keys;
      try {
        keys = await keysOf(me, e.username);
      } on FollowProblem {
        continue;
      }
      if (keys.accountId != e.accountId) continue;
      // Their keys changed since this phone last saw them: nothing sealed by them is opened.
      var trusted = false;
      try {
        trusted = await trust?.call(keys) ?? false;
      } on Object catch (err) {
        AppLog.add('follower key check', err);
      }
      if (!trusted) continue;
      for (final env in envs) {
        final epoch = (env['epoch'] as num).toInt();
        final tag = '${e.accountId}#$epoch';
        if (_opened.contains(tag)) {
          if (epoch > (newest[e.accountId] ?? 0)) newest[e.accountId] = epoch;
          continue;
        }
        try {
          await _backend.accountStep('account_group_open', {
            'scope': 'followers/${e.accountId}',
            'epoch': epoch,
            'account_id': me.accountId,
            'sender_account_id': e.accountId,
            'sender_public': keys.public,
            'envelope': env['envelope'],
          });
          _opened.add(tag);
          if (epoch > (newest[e.accountId] ?? 0)) newest[e.accountId] = epoch;
        } on BackendError catch (err) {
          AppLog.add('follower key', err);
        }
      }
      final n = newest[e.accountId];
      if (n != null && n > (_newest[e.accountId] ?? 0)) _newest[e.accountId] = n;
      if (newest.containsKey(e.accountId) && e.state == FollowState.requested) {
        await _set(FollowDirection.following, e.accountId, e.username, e.mailbox, 'accepted');
      }
    }
    if (only == null) _collectedOnce = true;
    return newest;
  }

  /// Collects once a run, before the first Feed needs the keys.
  Future<void> ensureCollected(AccountSession me) async {
    if (_collectedOnce) return;
    try {
      await collect(me);
    } on Object catch (e) {
      AppLog.add('collect follower keys', e);
    }
  }

  /// Someone's posts, read **without sign-in** (so the read says nothing about who you are),
  /// with their feed token when this phone holds their newest key: their public posts, and
  /// their followers-only ones too with the token. Rows as the server sends them; `next` is
  /// where their older ones start, null when there are none (or they could not be read).
  Future<({List<Map<String, dynamic>> rows, int? next})> readPosts(
    String username,
    String accountId, {
    int? before,
    Duration? pause,
  }) async {
    final epoch = _newest[accountId];
    final token = epoch == null ? null : await tokenFor(accountId, epoch);
    await Future<void>.delayed(pause ?? _pause());
    final q = before == null ? '' : '?before=$before';
    final r = await _anon.send(
      'GET',
      '/v1/people/${Uri.encodeComponent(username)}/posts$q',
      headers: token == null ? null : {'x-feed-token': token},
    );
    if (r.status != 200) return (rows: const <Map<String, dynamic>>[], next: null);
    return (
      rows: (r.body['posts'] as List? ?? const []).cast<Map<String, dynamic>>(),
      next: (r.body['next'] as num?)?.toInt(),
    );
  }

  /// A short random start for one of many reads made together (the Feed), so they do not leave
  /// in one burst yet the page does not wait for each in turn.
  Duration staggered() => Duration(milliseconds: _rand.nextInt(1500));

  /// Whether this phone follows [accountId] (approved, or a public profile).
  Future<bool> follows(String accountId) async =>
      (await entryOf(FollowDirection.following, accountId))?.state == FollowState.accepted;

  /// The feed pass to send with a signed-in call about a followers-only post of someone you
  /// follow (a photo, a cheer, a comment): the token from the newest of their keys on this
  /// phone, at least [atLeast] (the post's own key, held when the post opened). Kept for the
  /// run; null if this phone holds none of their keys.
  Future<String?> passFor(String ownerAccount, {int atLeast = 0}) async {
    final newest = _newest[ownerAccount] ?? 0;
    final epoch = newest > atLeast ? newest : atLeast;
    if (epoch <= 0) return null;
    final tag = '$ownerAccount#$epoch';
    final known = _passes[tag];
    if (known != null) return known;
    final t = await tokenFor(ownerAccount, epoch);
    if (t != null) _passes[tag] = t;
    return t;
  }

  final _passes = <String, String>{};

  /// The feed token for someone you follow, from their newest key on this phone (null if none).
  Future<String?> tokenFor(String ownerAccount, int epoch) async {
    try {
      final t = await _backend.accountStep('account_feed_token', {
        'scope': 'followers/$ownerAccount',
        'epoch': epoch,
      });
      return t['token'] as String?;
    } on BackendError {
      return null;
    }
  }
}
