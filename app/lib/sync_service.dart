import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'account_service.dart';
import 'backend.dart';
import 'diagnostics.dart';
import 'format.dart';

// Encrypted backup and sync between a person's own phones (docs/api/account-protocol.md, "Blob
// sync"). The Rust core packs, opens and decides; this file carries the messages and keeps the
// state the Account page shows. What a phone does with a clash: the later sync wins, an edit
// here beats a deletion elsewhere, and a deletion here beats an edit elsewhere.

/// The backup item id of the places list (core PLACES_ID).
const placesItemId = '51515151515151515151515151515151';

class SyncReport {
  int uploaded = 0;
  int downloaded = 0;
  int removedElsewhere = 0;
  int removedHere = 0;

  /// Items that could not be sent or opened (too large for the storage limit, or unreadable).
  int skipped = 0;

  /// The places list (ADR 0032) did not come down, or did not go up, in this run: it is not up
  /// to date, so nothing may be shared on the strength of this run (review M2).
  bool placesHeld = false;
  bool placesUnsent = false;

  /// The places copy came down but could not be opened or merged (damaged, refused, past the
  /// caps): it stays held, and only the person can replace it (`replacePlaces`).
  bool placesUnopenable = false;

  /// Whether this run tried to bring the places copy down at all: a run that did not (it gave up
  /// early on the link) says nothing about whether it opens (review of 210441f, 3).
  bool placesTried = false;

  /// One item skipped; [up] when it was being sent.
  void skip(Object? id, {bool up = false}) {
    skipped++;
    if (id != placesItemId) return;
    if (up) {
      placesUnsent = true;
    } else {
      placesHeld = true;
    }
  }

  @override
  String toString() =>
      'up $uploaded, down $downloaded, deleted there $removedElsewhere, deleted here $removedHere, skipped $skipped';
}

abstract class SyncService extends ChangeNotifier {
  /// False when the build has no server.
  bool get available;
  bool get running;
  DateTime? get lastSynced;

  /// Plain words about what stopped the last attempt, or null.
  String? get problem;

  /// Items the last run could not send or open.
  int get skipped;

  /// Whether the last run brought the places list down and sent it up (review M2).
  bool get placesCurrent => true;

  /// Whether the last run found the places copy in the backup that this phone cannot open.
  /// Nothing is shared until it is replaced or comes down (fail closed).
  bool get placesBroken => false;

  /// Replaces the places copy in the backup with this phone's list, after the person chose it on
  /// the Privacy zones page, then syncs. True when the list is up to date afterwards.
  Future<bool> replacePlaces() async => false;

  /// Whether this phone may replace that copy: it holds a places list and has synced one with
  /// the backup before. A phone that never had the account's list would share without the zones
  /// the other phones hold (review of 210441f, 1).
  bool get placesReplaceable => false;

  /// Called after a run that added, replaced or deleted items on this phone, so lists and
  /// totals can refresh.
  void Function()? onDataChanged;
  Future<void> restore();

  /// Syncs now. Safe to call at any time: a run in progress picks up the new request afterwards,
  /// and the returned future completes only when a run that began after this call has ended.
  Future<void> syncNow();

  /// Something on this phone changed: sync soon.
  void changed();

  /// The app came back to the front.
  void resumed() {}

  /// [accountId] has just signed in on this phone: what is here from before is noted as the
  /// account's that was here, now, before anything new is made or a sync can run (offline, it
  /// could be much later), so new items are this account's (independent review 2026-11-25, C2).
  /// Local only; no network.
  Future<void> noteAccount(String accountId) async {}
}

class NoSyncService extends SyncService {
  @override
  bool get available => false;
  @override
  bool get running => false;
  @override
  DateTime? get lastSynced => null;
  @override
  String? get problem => null;
  @override
  int get skipped => 0;
  @override
  Future<void> restore() async {}
  @override
  Future<void> syncNow() async {}
  @override
  void changed() {}
}

class ServerSyncService extends SyncService {
  ServerSyncService(
    this._backend,
    this._net,
    this._account, {
    this.wait = const Duration(seconds: 4),
    this.retryFirst = const Duration(seconds: 30),
    DateTime Function()? now,
    this.ensureKeys,
  }) : _now = now ?? DateTime.now;

  final Backend _backend;
  final AccountTransport _net;
  final AccountService _account;

  /// Opens the identity keys if they are not open yet: every version and deletion sent is
  /// signed with them (plan-d2.md, D2.1).
  final Future<void> Function()? ensureKeys;

  /// The member's choice about backing up health data (Settings.healthBackup), set by AppDeps.
  /// Without it (tests of the rest of the backup) everything goes up as before.
  Settings? settings;

  /// Health data goes up only after a yes (docs/health-data.md).
  bool get _healthOn => settings == null || settings!.healthBackup == true;

  /// Called once a run has pulled everything (PrivacyStore.markPulled), set by AppDeps.
  Future<void> Function()? onPlacesPulled;

  /// What the server answers a health item once the member said no on any of their phones
  /// (server/src/blobs.rs).
  static const healthOff = 'health backup is off';

  /// How long to wait after a change before syncing, so a burst of edits is one sync.
  final Duration wait;

  /// After a run that could not finish (no connection, the server busy or failing), the next
  /// try comes by itself: first after this, then twice as long each time, at most [retryMost].
  /// A change, a sign-in or the app coming back starts one sooner.
  final Duration retryFirst;
  static const retryMost = Duration(minutes: 15);
  Duration? _retryDelay;
  final DateTime Function() _now;

  static const _lastKey = 'sync.last';

  bool _running = false;
  bool _again = false;
  Timer? _timer;
  DateTime? _last;
  String? _problem;
  int _skipped = 0;

  @override
  bool get available => true;
  @override
  bool get running => _running;
  @override
  DateTime? get lastSynced => _last;
  @override
  String? get problem => _problem;
  @override
  int get skipped => _skipped;
  @override
  bool get placesCurrent => _placesCurrent;
  bool _placesCurrent = false;
  @override
  bool get placesBroken => _placesBroken && _account.session?.accountId == _placesFor;
  bool _placesBroken = false;
  @override
  bool get placesReplaceable => _placesReplaceable && _account.session?.accountId == _placesFor;
  /// The account the two flags above were found for: another account signed in here sees
  /// neither until its own run (review of b661d54, 3).
  String? _placesFor;
  bool _placesReplaceable = false;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Future<void> restore() async {
    try {
      final ms = int.tryParse((await _backend.prefsGet())[_lastKey] ?? '');
      if (ms != null) _last = DateTime.fromMillisecondsSinceEpoch(ms);
    } on BackendError catch (e) {
      AppLog.add('sync restore', e);
    }
    notifyListeners();
  }

  @override
  void changed() {
    if (_account.session == null || !_account.canSync) return;
    _timer?.cancel();
    _timer = Timer(wait, () => unawaited(syncNow()));
  }

  /// Completes when the run asked for while another was going has finished.
  Completer<void>? _pending;

  @override
  Future<void> syncNow() async {
    _timer?.cancel();
    final s = _account.session;
    if (s == null || !_account.canSync) return;
    if (_running) {
      // A run is going, but it may have started before the latest change: run once more after
      // it, and answer only when that run is done (so "backed up" is never said too early).
      _again = true;
      return (_pending ??= Completer<void>()).future;
    }
    _running = true;
    _problem = null;
    notifyListeners();
    try {
      _placesCurrent = false;
      final r = await _run(s);
      _skipped = r.skipped;
      _placesCurrent = !r.placesHeld && !r.placesUnsent;
      // Known only when this run tried the copy; a held list that comes down clears it.
      if (_placesFor != s.accountId) _placesBroken = _placesReplaceable = false;
      _placesFor = s.accountId;
      if (r.placesTried) _placesBroken = r.placesUnopenable;
      if (_placesCurrent) _placesBroken = false;
      if (_placesBroken) _placesReplaceable = await _canReplacePlaces(s);
      _last = _now();
      _retryDelay = null;
      AppLog.add('sync', r);
      if (r.downloaded > 0 || r.removedHere > 0) onDataChanged?.call();
      try {
        await _backend.prefsSet(_lastKey, '${_last!.millisecondsSinceEpoch}');
      } on BackendError catch (e) {
        AppLog.add('sync save time', e);
      }
    } on AccountException catch (e) {
      _problem = e.message;
      // An expired sign-in needs the person; anything else is tried again by itself.
      if (e.problem != AccountProblem.signInAgain) _tryAgainLater(e.retryAfterS);
    } on BackendError catch (e) {
      AppLog.add('sync step', e);
      _problem = 'Backup stopped because of a problem on this phone.';
    } finally {
      _running = false;
      notifyListeners();
      if (_again) {
        _again = false;
        final waiting = _pending;
        _pending = null;
        unawaited(syncNow().whenComplete(() => waiting?.complete()));
      }
    }
  }

  void _tryAgainLater(int? retryAfterS) {
    final d = _retryDelay == null ? retryFirst : _retryDelay! * 2;
    _retryDelay = d > retryMost ? retryMost : d;
    final asked = Duration(seconds: retryAfterS ?? 0);
    _timer?.cancel();
    _timer = Timer(
      asked > _retryDelay! ? asked : _retryDelay!,
      () => unawaited(syncNow()),
    );
  }

  /// Back in the app after a run that did not finish: try again now rather than wait.
  @override
  void resumed() {
    if (_problem != null && !_running && _account.canSync) unawaited(syncNow());
  }

  // ---- the run ----

  Future<ServerReply> _call(
    AccountSession s,
    String method,
    String path, {
    Map<String, Object?>? body,
  }) async {
    var r = await _net.send(method, path, body: body, token: s.token);
    // Renewed quietly with the device key: asked once more with the new sign-in.
    if (r.status == 401 && await _account.endExpiredSession(failedToken: s.token)) {
      final t = _account.session?.token;
      if (t != null) r = await _net.send(method, path, body: body, token: t);
    }
    if (r.status == 401) {
      await _account.endExpiredSession(failedToken: _account.session?.token);
      throw AccountException(
        AccountProblem.signInAgain,
        'Your sign-in expired. Sign in again to back up.',
      );
    }
    if (r.status == 429) {
      throw AccountException(
        AccountProblem.tooMany,
        'The server asked to wait. Backup will try again later.',
        retryAfterS: r.retryAfterS,
      );
    }
    if (r.kept) {
      // The next run finds the change there and goes on from it.
      throw AccountException(
        AccountProblem.server,
        'The server is still copying the last change. Backup goes on by itself.',
        retryAfterS: r.retryAfterS,
      );
    }
    return r;
  }

  AccountException _unexpected(int status) {
    AppLog.add('sync server', 'unexpected answer $status');
    return AccountException(
      AccountProblem.server,
      'The server gave an unexpected answer ($status).',
    );
  }

  /// Tells the server the member's latest choice about health data, then forgets on this phone
  /// what was sent of it, so a yes sends it all again as new. Tried at the start of every run
  /// until the server has it. A server without the switch keeps nothing to take back.
  Future<void> _sendHealthChoice(AccountSession s) async {
    final st = settings;
    final on = st?.healthBackup;
    if (st == null || on == null || st.healthBackupSent) return;
    final r = await _call(s, 'PUT', '/v1/backup/health', body: {'on': on});
    if (r.status == 404) {
      st.healthBackupSent = true;
      return;
    }
    if (r.status != 200) throw _unexpected(r.status);
    await _backend.syncStep('sync_forget_health', {'account_id': s.accountId});
    st.healthBackupSent = true;
  }

  /// Another phone of this member said no: this one stops too and forgets what it sent.
  Future<void> _healthRefused(AccountSession s) async {
    final st = settings;
    if (st != null && st.healthBackup != false) {
      st.healthBackup = false;
      st.healthBackupSent = true;
    }
    await _backend.syncStep('sync_forget_health', {'account_id': s.accountId});
  }

  @override
  Future<bool> replacePlaces() async {
    final s = _account.session;
    if (s == null || !_account.canSync) return false;
    // A run already going finishes first, so it cannot set the copy aside again meanwhile.
    if (_running) await syncNow();
    try {
      // Only the version's number and counter are read: this phone's list goes over it.
      final r = await _call(s, 'GET', '/v1/blobs/$placesItemId');
      if (r.status != 200 && r.status != 404 && r.status != 410) throw _unexpected(r.status);
      await _backend.syncStep('sync_begin', {'account_id': s.accountId});
      await _backend.syncStep('sync_places_take_over', {
        'account_id': s.accountId,
        'seq': r.status == 200 ? (r.body['seq'] as num?)?.toInt() ?? 0 : 0,
        'counter': r.status == 200 ? r.body['counter'] : null,
      });
      final later = await _laterOf(s.accountId);
      if (later.remove(placesItemId)) await _saveLater(s.accountId, later);
    } on AccountException catch (e) {
      _problem = e.message;
      notifyListeners();
      return false;
    } on BackendError catch (e) {
      AppLog.add('places replace', e);
      return false;
    }
    // The flag goes only once a run has sent this phone's list (review of 210441f, 3).
    await syncNow();
    return placesCurrent && !placesBroken && problem == null;
  }

  /// Asks the core whether this phone may replace the copy; a failure to ask counts as no.
  Future<bool> _canReplacePlaces(AccountSession s) async {
    try {
      final r = await _backend.syncStep('sync_places_can_take_over', {'account_id': s.accountId});
      return r['ok'] == true;
    } on BackendError catch (e) {
      AppLog.add('places replace', e);
      return false;
    }
  }

  @override
  Future<void> noteAccount(String accountId) async {
    try {
      await _backend.syncStep('sync_begin', {'account_id': accountId});
    } on BackendError catch (e) {
      AppLog.add('sync', e);
    }
  }

  Future<SyncReport> _run(AccountSession s) async {
    final report = SyncReport();
    await ensureKeys?.call();
    final begin = await _backend.syncStep('sync_begin', {
      'account_id': s.accountId,
    });
    // The switch to this account first, so the health step below forgets this account's
    // records and no other's (review of 306d78d, 1).
    await _sendHealthChoice(s);
    var cursor = (begin['cursor'] as num).toInt();
    final later = await _laterOf(s.accountId);
    final before = {...later};
    _failedInARow = 0;
    // The places list has come down and been merged: the core settles areas made before, and
    // pins from now on (ADR 0032). Not while it is skipped or set aside (review M2).
    Future<void> placesPulled() async {
      if (report.placesHeld || later.contains(placesItemId)) {
        report.placesHeld = true;
        return;
      }
      await onPlacesPulled?.call();
    }

    try {
      await _retryLater(s, later, report);
      for (var round = 0; round < 2; round++) {
        cursor = await _pull(s, cursor, report, later);
        // The push below sends the merged list.
        if (round == 0) await placesPulled();
        final conflicts = await _push(s, report);
        if (conflicts == 0) break;
        // Another phone changed something first. The next pull records the clash, then the
        // second round sends this phone's version over it.
      }
      await _pull(s, cursor, report, later);
      // What the last pull brought settles too (review L11).
      await placesPulled();
      // A places list that did not come down is set aside, so it stays held, and nothing is
      // shared, until it does (second review, high 1); the cursor has moved past it.
      if (report.placesHeld && later.length < _maxLater) later.add(placesItemId);
    } finally {
      if (later.length != before.length || !later.containsAll(before)) {
        await _saveLater(s.accountId, later);
      }
    }
    return report;
  }

  // ---- items set aside (full review 2026-11-17) ----

  /// Backup items that could not be brought down on their own (too large for this phone's
  /// link, or the server failed on that one item). Set aside so one bad item neither stops the
  /// restore for good nor is lost: the cursor moves past it, and it is tried again at the start
  /// of every run until it comes down or is gone. Counted as skipped meanwhile.
  static String _laterKey(String accountId) => 'sync.later.$accountId';
  static final _itemId = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
  static const _maxLater = 500;

  /// Items failing one after another: the server or the link, not one item, so the run stops.
  static const _failuresInARow = 3;
  int _failedInARow = 0;

  Future<Set<String>> _laterOf(String accountId) async {
    try {
      final raw = (await _backend.prefsGet())[_laterKey(accountId)];
      if (raw == null || raw.isEmpty) return {};
      final v = jsonDecode(raw);
      if (v is! List) return {};
      return {
        for (final id in v.whereType<String>().take(_maxLater))
          if (_itemId.hasMatch(id)) id,
      };
    } on BackendError catch (e) {
      AppLog.add('sync items set aside', e);
    } on FormatException catch (e) {
      AppLog.add('sync items set aside', e);
    }
    return {};
  }

  Future<void> _saveLater(String accountId, Set<String> later) async {
    try {
      await _backend.prefsSet(
        _laterKey(accountId),
        jsonEncode(later.take(_maxLater).toList()),
      );
    } on BackendError catch (e) {
      AppLog.add('sync items set aside', e);
    }
  }

  /// Whether a failure to bring one item down is that item's own: anything about the sign-in or
  /// the server asking to wait is not, and neither is a run of failures.
  bool _itemFailed(AccountException e) {
    if (e.problem == AccountProblem.signInAgain ||
        e.problem == AccountProblem.tooMany) {
      return false;
    }
    _failedInARow++;
    return _failedInARow < _failuresInARow;
  }

  /// Brings down [item], or sets it aside when that one item fails.
  Future<void> _downloadOrLater(
    AccountSession s,
    Map<String, dynamic> item,
    SyncReport report,
    Set<String> later,
  ) async {
    final id = item['id'];
    try {
      await _download(s, item, report);
      _failedInARow = 0;
      later.remove(id);
    } on AccountException catch (e) {
      if (id is! String || !_itemId.hasMatch(id) || !_itemFailed(e)) rethrow;
      AppLog.add('sync', 'an item could not be brought down, set aside: $id (${e.message})');
      if (later.length < _maxLater) later.add(id);
      report.skip(id);
    }
  }

  /// Tries the items set aside before. One still failing stays set aside; a run of failures
  /// leaves the rest for next time without stopping the run.
  Future<void> _retryLater(
    AccountSession s,
    Set<String> later,
    SyncReport report,
  ) async {
    final ids = [...later];
    for (var i = 0; i < ids.length; i++) {
      try {
        await _download(s, {'id': ids[i]}, report, decide: true);
        _failedInARow = 0;
        later.remove(ids[i]);
      } on AccountException catch (e) {
        if (e.problem == AccountProblem.signInAgain ||
            e.problem == AccountProblem.tooMany) {
          rethrow;
        }
        report.skip(ids[i]);
        if (++_failedInARow >= _failuresInARow) {
          // The server or the link, not these items: the rest wait for the next run.
          ids.skip(i + 1).forEach(report.skip);
          _failedInARow = 0;
          return;
        }
      }
    }
  }

  Future<int> _pull(
    AccountSession s,
    int from,
    SyncReport report,
    Set<String> later,
  ) async {
    var cursor = from;
    while (true) {
      final r = await _call(s, 'GET', '/v1/blobs?since=$cursor');
      if (r.status != 200) throw _unexpected(r.status);
      final items = (r.body['items'] as List).cast<Map<String, dynamic>>();
      // Another phone said no to health backup since this one last looked: what was sent is
      // forgotten before anything on this page is decided, so this phone's copies go up again
      // (review of 306d78d, 3). An older server does not say.
      final cycle = r.body['health_cycle'];
      if (cycle is int) {
        await _backend.syncStep('sync_health_cycle', {
          'account_id': s.accountId,
          'cycle': cycle,
        });
      }
      for (final item in items) {
        final decided = await _backend.syncStep('sync_decide', {
          'account_id': s.accountId,
          'kind': item['kind'],
          'id': item['id'],
          'seq': item['seq'],
          'deleted': item['deleted'],
          'counter': item['counter'] ?? 0,
          'tombstone': item['tombstone'],
        });
        switch (decided['action']) {
          case 'download':
            await _downloadOrLater(s, item, report, later);
          case 'delete_local':
            report.removedHere++;
          case 'refused':
            // Not signed by this account, or older than what this phone has seen: never applied.
            AppLog.add('sync', 'a change failed its signature check: ${item['id']}');
            report.skip(item['id']);
        }
      }
      cursor = (r.body['next'] as num).toInt();
      await _backend.syncStep('sync_set_cursor', {'cursor': cursor});
      if (r.body['more'] != true) return cursor;
    }
  }

  /// Brings down [item] and applies it. With [decide] (an item set aside earlier, which the
  /// listing passed long ago), the core first decides again on what came down, so an edit or a
  /// deletion made here meanwhile wins as it would have (independent review 2026-11-25, A3).
  Future<void> _download(
    AccountSession s,
    Map<String, dynamic> item,
    SyncReport report, {
    bool decide = false,
  }) async {
    final r = await _call(s, 'GET', '/v1/blobs/${item['id']}');
    if (r.status == 404 || r.status == 410) {
      return; // changed again since the listing
    }
    if (r.status != 200) throw _unexpected(r.status);
    if (item['id'] == placesItemId) report.placesTried = true;
    if (decide) {
      final d = await _backend.syncStep('sync_decide', {
        'account_id': s.accountId,
        'kind': r.body['kind'],
        'id': item['id'],
        'seq': r.body['seq'],
        'deleted': false,
        'counter': r.body['counter'] ?? 0,
        'tombstone': null,
      });
      if (d['action'] != 'download') {
        if (d['action'] == 'refused') {
          AppLog.add('sync', 'a change failed its signature check: ${item['id']}');
          report.skip(item['id']);
        }
        return;
      }
    }
    try {
      await _backend.syncStep('sync_apply', {
        'account_id': s.accountId,
        'kind': r.body['kind'],
        'id': item['id'],
        'seq': r.body['seq'],
        'wrapped_key': r.body['wrapped_key'],
        'data': r.body['data'],
      });
      report.downloaded++;
    } on BackendError catch (e) {
      if (e.detail == 'blob_refused') {
        AppLog.add('sync', 'an item failed its signature check: ${item['id']}');
      } else if (e.detail == 'blob_unreadable') {
        AppLog.add('sync', 'an item could not be opened: ${item['id']}');
      } else {
        rethrow;
      }
      report.skip(item['id']);
      // The places copy came down but cannot be opened or merged here: only the person can
      // decide to replace it (Privacy zones; ADR 0032 follow-up).
      if (item['id'] == placesItemId) report.placesUnopenable = true;
    }
  }

  /// A 400 about this one item (its signature or number), not about the account: anything else
  /// (keys not published yet) stops the backup, so it never looks done when nothing went.
  static bool _itemRefused(ServerReply r) {
    final e = r.body['error'];
    return e is String && (e.contains('signature') || e.contains('signed') || e.contains('counter'));
  }

  /// Fetches the server's version of [id] after a clash and lets the core decide on it, as for
  /// an item set aside: an untouched copy takes it, an edit here goes over it in the next round,
  /// and a deletion here goes past its counter. One that cannot be fetched now waits for the
  /// listing or the next clash; the run goes on. The counter the server says it holds is noted
  /// first, so the next try goes past it even when the item was emptied by a "no" and cannot be
  /// fetched (review of fa8cca6, 1).
  Future<void> _settleClash(
    AccountSession s,
    Map<String, dynamic> item,
    ServerReply clash,
    SyncReport report,
  ) async {
    final id = item['id'] as String;
    final counter = clash.body['counter'];
    if (counter is int) {
      await _backend.syncStep('sync_clash', {
        'kind': item['kind'],
        'id': id,
        'counter': counter,
      });
    }
    try {
      await _download(s, {'id': id}, report, decide: true);
    } on AccountException catch (e) {
      if (e.problem == AccountProblem.signInAgain || e.problem == AccountProblem.tooMany) {
        rethrow;
      }
      AppLog.add('sync', 'a clash could not be settled now: $id (${e.message})');
    }
  }

  /// Sends what changed here. Returns how many items another phone changed first.
  Future<int> _push(AccountSession s, SyncReport report) async {
    final pending = await _backend.syncStep('sync_pending', {'health': _healthOn});
    var conflicts = 0;
    for (final u in (pending['uploads'] as List).cast<Map<String, dynamic>>()) {
      final Map<String, dynamic> packed;
      try {
        packed = await _backend.syncStep('sync_pack', {
          'account_id': s.accountId,
          'kind': u['kind'],
          'id': u['id'],
        });
      } on BackendError catch (e) {
        // Without the identity keys nothing can be signed: it goes next time.
        if (e.detail != 'no_identity') rethrow;
        report.skip(u['id'], up: true);
        continue;
      }
      final r = await _call(
        s,
        'PUT',
        '/v1/blobs/${u['id']}',
        body: {
          'kind': u['kind'],
          'wrapped_key': packed['wrapped_key'],
          'data': packed['data'],
          'base_seq': u['base_seq'],
        },
      );
      switch (r.status) {
        case 200:
          await _backend.syncStep('sync_uploaded', {
            'kind': u['kind'],
            'id': u['id'],
            'seq': r.body['seq'],
            'hash': packed['hash'],
            'counter': packed['counter'],
          });
          report.uploaded++;
          if (u['id'] == placesItemId) report.placesUnsent = false;
        case 409:
          conflicts++;
          // Not sent until a later round sends it over the other phone's version (second
          // review, high 1): a list that never merged that version must not count as sent.
          if (u['id'] == placesItemId) report.placesUnsent = true;
          // The server's version is fetched and decided on now: the listing may never show it
          // again, as when this phone forgot what it sent (review of 306d78d, 4).
          await _settleClash(s, u, r, report);
        case 413:
          report.skip(u['id'], up: true);
        case 403 when r.body['error'] == healthOff:
          // Said no on another phone: nothing more of it goes up from here either.
          await _healthRefused(s);
          report.skip(u['id'], up: true);
        case 400 when _itemRefused(r):
          // The server will not take this one item (a signature or number it refuses): the
          // rest of the backup goes on, and the item is tried again next time.
          AppLog.add('sync', 'the server refused an item: ${u['id']}');
          report.skip(u['id'], up: true);
        default:
          throw _unexpected(r.status);
      }
    }
    for (final d in (pending['deletes'] as List).cast<Map<String, dynamic>>()) {
      final Map<String, dynamic> tomb;
      try {
        tomb = await _backend.syncStep('sync_tombstone', {
          'account_id': s.accountId,
          'kind': d['kind'],
          'id': d['id'],
        });
      } on BackendError catch (e) {
        if (e.detail != 'no_identity') rethrow;
        report.skipped++;
        continue;
      }
      final r = await _call(
        s,
        'DELETE',
        '/v1/blobs/${d['id']}',
        body: {'kind': d['kind'], 'tombstone': tomb['tombstone']},
      );
      if (r.status == 409) {
        // Changed on another phone first, or a counter behind the server's: settled now.
        conflicts++;
        await _settleClash(s, d, r, report);
        continue;
      }
      if (r.status == 400 && _itemRefused(r)) {
        AppLog.add('sync', 'the server refused a deletion: ${d['id']}');
        report.skipped++;
        continue;
      }
      if (r.status != 200 && r.status != 404) throw _unexpected(r.status);
      await _backend.syncStep('sync_deleted', {
        'kind': d['kind'],
        'id': d['id'],
        'counter': tomb['counter'],
      });
      report.removedElsewhere++;
    }
    return conflicts;
  }
}
