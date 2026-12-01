import 'dart:async';

import 'package:flutter/foundation.dart' show ChangeNotifier;

import 'account_service.dart';
import 'backend.dart';
import 'diagnostics.dart';

/// The collective's account ledger on this phone (docs/design-collective.md sections 4, 5 and
/// 11; plan-to-launch D5). It runs after a sign-in, once the identity keys are open:
///
/// - this phone gets its own device key, kept on this phone only, sealed under the master key;
/// - what the server says about the account is checked in the Rust core: the node key this
///   phone pinned the first time, each entry in the signed head, the head only growing, nothing
///   the phone saw before gone, and the account's own identity keys;
/// - an account with no entries gets its first one;
/// - a phone not in the ledger yet is added with the node's co-signature, and only right after
///   a password or passkey sign-in or another device's approval (the server refuses it
///   otherwise);
/// - after such a sign-in, a phone already in the ledger proves its key, so it may sign in
///   with it again after the password was changed elsewhere.
///
/// Signing out, the phone takes itself out of the ledger (not when it is the account's last
/// device) and forgets its key.
///
/// What it found shows under Linked devices: the devices in the record, and a warning when the
/// record does not check out ([doesNotCheckOut]). Problems also go to the app log.
class LedgerJoin extends ChangeNotifier {
  LedgerJoin(this._backend, this._net, this._server);
  final Backend _backend;
  final AccountTransport _net;

  /// The server's address, so the pinned node key belongs to it.
  final String _server;

  /// The last thing that went wrong (a core code such as `ledger_node_changed`), or null.
  String? lastProblem;

  /// When [lastProblem] was found.
  DateTime? problemAt;

  /// The record as last checked: its devices and when. Null before the first check.
  LedgerRecord? record;
  bool _busy = false;

  /// What the core says when the record itself is wrong, not merely out of reach: another node
  /// key, entries gone, a bad signature or proof, someone else's identity keys.
  static const mismatches = {
    'ledger_node_changed',
    'ledger_rollback',
    'ledger_identity_mismatch',
    'ledger_bad_entry',
    'ledger_bad_head',
    'ledger_bad_proof',
  };

  /// The server showed a record that does not match what this phone saw before.
  bool get doesNotCheckOut => mismatches.contains(lastProblem);

  void _problem(String what) {
    lastProblem = what;
    problemAt = DateTime.now();
    notifyListeners();
  }

  String _deviceKey(String id) => 'ledger.device.$id';
  String _headKey(String id) => 'ledger.head.$id';
  String _sizeKey(String id) => 'ledger.size.$id';
  String _knownKey(String id) => 'ledger.known.$id';
  String get _nodeKey => 'ledger.node.$_server';

  /// After a sign-in, with the identity keys open. [fresh]: the session was made in the last
  /// few minutes with the password, a passkey or another device's approval.
  Future<void> run(AccountSession s, {required bool fresh}) async {
    if (_busy) return;
    _busy = true;
    try {
      await _join(s, fresh);
      lastProblem = null;
      problemAt = null;
      notifyListeners();
    } on BackendError catch (e) {
      _problem(e.detail);
      AppLog.add('ledger', e);
    } on AccountException catch (e) {
      _problem('offline');
      AppLog.add('ledger', e);
    } on LedgerRefused catch (e) {
      _problem(e.what);
      AppLog.add('ledger', e);
    } finally {
      _busy = false;
    }
  }

  /// Takes another of the account's devices out of the record (Linked devices, Remove).
  /// [device] is its fingerprint from [record]. Throws [AccountException] with
  /// [AccountProblem.freshLogin] when the password (or a passkey) is needed first; the server
  /// asks for one of the last few minutes.
  Future<void> removeDevice(AccountSession s, String device) async {
    final id = s.accountId;
    try {
      final prefs = await _backend.prefsGet();
      final sealed = prefs[_deviceKey(id)] ?? '';
      if (sealed.isEmpty) throw LedgerRefused('no device key');
      await _backend.accountStep('account_device_open', {'account_id': id, 'sealed': sealed});
      await _pinNode(prefs);
      await _check(s, prefs);
      final out = await _backend.accountStep('account_ledger_remove_device', {
        'account_id': id,
        'device': device,
      });
      final r = await _net.send(
        'POST',
        '/v1/ledger/entries',
        body: {'entry': out['entry']},
        token: s.token,
      );
      if (r.status == 403) {
        throw AccountException(
          AccountProblem.freshLogin,
          'Enter your password again to remove a device.',
        );
      }
      if (r.status != 200) throw LedgerRefused('POST /v1/ledger/entries ${r.status}');
      await _check(s, await _backend.prefsGet());
    } on BackendError catch (e) {
      if (mismatches.contains(e.detail)) _problem(e.detail);
      AppLog.add('ledger remove', e);
      rethrow;
    }
  }

  /// Before signing out, while the identity keys are still open. Gives up after [wait]: the
  /// phone signs out either way, and forgets its key.
  Future<void> leave(
    AccountSession s, {
    Duration wait = const Duration(seconds: 8),
  }) async {
    final id = s.accountId;
    try {
      await _leave(s).timeout(wait);
    } on TimeoutException catch (e) {
      AppLog.add('ledger leave', e);
    } on BackendError catch (e) {
      AppLog.add('ledger leave', e);
    } on AccountException catch (e) {
      AppLog.add('ledger leave', e);
    } on LedgerRefused catch (e) {
      AppLog.add('ledger leave', e);
    }
    await forget(id);
  }

  /// The account's traces on this phone go: its device key and what was checked. (After the
  /// account was deleted, the node closed its chain itself.)
  Future<void> forget(String accountId) async {
    final id = accountId;
    for (final k in [_deviceKey(id), _headKey(id), _sizeKey(id), _knownKey(id)]) {
      try {
        await _backend.prefsSet(k, '');
      } on BackendError catch (e) {
        AppLog.add('ledger forget', e);
      }
    }
    record = null;
    lastProblem = null;
    problemAt = null;
    notifyListeners();
  }

  /// A new session from this phone's device key, for a sign-in that ran out (the 30 days are
  /// up). Returns null when that is not possible: no device key, no node pinned yet, or the
  /// node refuses, which it does for a device that was signed out or taken out of the record,
  /// and after a password change. Throws [RenewLater] when it could not be tried now. The
  /// session it gives never counts as a fresh sign-in.
  Future<({String token, int expiresMs})?> signInWithDevice(
    String accountId, {
    String? deviceName,
  }) async {
    try {
      final prefs = await _backend.prefsGet();
      final sealed = prefs[_deviceKey(accountId)] ?? '';
      // Only the node this phone already pinned: never one met for the first time here.
      if (sealed.isEmpty || (prefs[_nodeKey] ?? '').isEmpty) return null;
      final dev = await _backend.accountStep('account_device_open', {
        'account_id': accountId,
        'sealed': sealed,
      });
      await _pinNode(prefs);
      final o = await _ok(
        'POST',
        '/v1/auth/device/start',
        body: {'account_id': accountId, 'device': dev['device']},
      );
      final sig = await _backend.accountStep('account_device_sign', {
        'account_id': accountId,
        'challenge': o['challenge'],
      });
      final r = await _ok(
        'POST',
        '/v1/auth/device/finish',
        body: {
          'login_id': o['login_id'],
          'signature': sig['signature'],
          'device_name': ?deviceName,
        },
      );
      final token = r['session_token'];
      final expires = r['expires_ms'];
      if (r['account_id'] != accountId || token is! String || expires is! num) return null;
      return (token: token, expiresMs: expires.toInt());
    } on BackendError catch (e) {
      if (mismatches.contains(e.detail)) _problem(e.detail);
      AppLog.add('device sign-in', e);
    } on AccountException catch (e) {
      AppLog.add('device sign-in', e);
      // No connection, or the node busy or failing: not a refusal (review LOW 2026-11-25).
      if (e.problem == AccountProblem.offline ||
          e.problem == AccountProblem.tooMany ||
          e.problem == AccountProblem.server) {
        throw RenewLater(e.message);
      }
    } on LedgerRefused catch (e) {
      AppLog.add('device sign-in', e);
      final st = e.status;
      if (st != null && (st == 429 || st >= 500)) throw RenewLater(e.what);
    }
    return null;
  }

  /// Someone's published keys against the ledger: "matches", "reset" (they match, but came from
  /// a reset by credential, which one node can sign alone), "absent" (no entries yet, an
  /// account from before the ledger), "deleted", "mismatch" (the ledger names other keys, or
  /// the name is not theirs), or "unknown" (it could not be checked now). The head must extend
  /// the newest one this phone checked for its own account.
  Future<String> checkOther(
    AccountSession s, {
    required String username,
    required String accountId,
    required String public,
  }) async {
    try {
      final head = await _pinNode(await _backend.prefsGet());
      final acc = await _ok('GET', '/v1/ledger/accounts/${Uri.encodeComponent(accountId)}');
      final name = await _ok(
        'GET',
        '/v1/names/${Uri.encodeComponent(username)}',
        token: s.token,
      );
      final prefs = await _backend.prefsGet();
      final args = <String, Object?>{
        'account_id': accountId,
        'username': username,
        'public': public,
        'name_key': head['name_key'],
        'proof': name['proof'],
        'head': acc['head'],
        'entries': acc['entries'],
      };
      final last = prefs[_headKey(s.accountId)] ?? '';
      final lastSize = int.tryParse(prefs[_sizeKey(s.accountId)] ?? '') ?? 0;
      final size = acc['size'];
      if (last.isNotEmpty && lastSize > 0) {
        args['last_head'] = last;
        if (size is int && size > lastSize) {
          final p = await _ok('GET', '/v1/ledger/consistency?old=$lastSize&new=$size');
          args['consistency'] = p['proof'];
        }
      }
      final r = await _backend.accountStep('account_ledger_check_other', args);
      return r['status'] as String? ?? 'unknown';
    } on BackendError catch (e) {
      AppLog.add('ledger keys', e);
      // A head, entry or proof that does not check out shows the server is wrong: that is a
      // mismatch, not something merely out of reach.
      if (mismatches.contains(e.detail)) return 'mismatch';
    } on AccountException catch (e) {
      AppLog.add('ledger keys', e);
    } on LedgerRefused catch (e) {
      AppLog.add('ledger keys', e);
    }
    return 'unknown';
  }

  Future<void> _join(AccountSession s, bool fresh) async {
    final id = s.accountId;
    final prefs = await _backend.prefsGet();
    final sealed = prefs[_deviceKey(id)] ?? '';
    final Map<String, dynamic> dev;
    if (sealed.isEmpty) {
      dev = await _backend.accountStep('account_device_new', {'account_id': id});
      await _backend.prefsSet(_deviceKey(id), dev['sealed'] as String);
    } else {
      dev = await _backend.accountStep('account_device_open', {
        'account_id': id,
        'sealed': sealed,
      });
    }
    final head = await _pinNode(prefs);
    final c = await _check(s, prefs);
    if (c['deleted'] == true) return;
    if (c['entries'] == 0) {
      final name = await _ok(
        'GET',
        '/v1/names/${Uri.encodeComponent(s.username)}',
        token: s.token,
      );
      final first = await _backend.accountStep('account_ledger_create', {
        'account_id': id,
        'username': s.username,
        'name_key': head['name_key'],
        'proof': name['proof'],
      });
      await _ok('POST', '/v1/ledger/entries', token: s.token, body: {'entry': first['entry']});
      await _check(s, await _backend.prefsGet());
      return;
    }
    if (c['this_device'] == true) {
      if (fresh) await _trust(s, dev['device'] as String);
      return;
    }
    // A phone not in the ledger yet joins only right after such a sign-in; otherwise it waits
    // for the next one. A full account (10 devices) waits until one is taken out.
    if (!fresh || c['full'] == true) return;
    final bare = await _backend.accountStep('account_ledger_add_device', {'account_id': id});
    final co = await _ok('POST', '/v1/ledger/cosign', token: s.token, body: {'entry': bare['entry']});
    final whole = await _backend.accountStep('account_ledger_add_device_finish', {
      'account_id': id,
      'node': co['node'],
      'signature': co['signature'],
    });
    await _ok('POST', '/v1/ledger/entries', token: s.token, body: {'entry': whole['entry']});
    await _check(s, await _backend.prefsGet());
  }

  Future<void> _leave(AccountSession s) async {
    final id = s.accountId;
    final prefs = await _backend.prefsGet();
    final sealed = prefs[_deviceKey(id)] ?? '';
    if (sealed.isEmpty) return;
    await _backend.accountStep('account_device_open', {'account_id': id, 'sealed': sealed});
    await _pinNode(prefs);
    final c = await _check(s, prefs);
    if (c['this_device'] != true) return;
    final out = await _backend.accountStep('account_ledger_leave', {'account_id': id});
    final entry = out['entry'];
    if (entry is! String) return;
    await _ok('POST', '/v1/ledger/entries', token: s.token, body: {'entry': entry});
  }

  /// The head, after the node key it came with is checked against the one pinned the first time
  /// (and pinned now, the first time).
  Future<Map<String, dynamic>> _pinNode(Map<String, String> prefs) async {
    final head = await _ok('GET', '/v1/ledger/head');
    final pinned = prefs[_nodeKey] ?? '';
    final node = await _backend.accountStep('account_ledger_node', {
      'node': head['node'],
      'pinned': pinned,
    });
    if (pinned.isEmpty) {
      await _backend.prefsSet(_nodeKey, node['fingerprint'] as String);
    }
    return head;
  }

  /// This account's entries, checked against what the phone kept from last time, which is then
  /// replaced by what was just checked.
  Future<Map<String, dynamic>> _check(AccountSession s, Map<String, String> prefs) async {
    final id = s.accountId;
    final acc = await _ok('GET', '/v1/ledger/accounts/$id');
    final args = <String, Object?>{
      'account_id': id,
      'head': acc['head'],
      'entries': acc['entries'],
      'known': int.tryParse(prefs[_knownKey(id)] ?? '') ?? 0,
    };
    final last = prefs[_headKey(id)] ?? '';
    final lastSize = int.tryParse(prefs[_sizeKey(id)] ?? '') ?? 0;
    final size = acc['size'];
    if (last.isNotEmpty && lastSize > 0) {
      args['last_head'] = last;
      if (size is int && size > lastSize) {
        final p = await _ok('GET', '/v1/ledger/consistency?old=$lastSize&new=$size');
        args['consistency'] = p['proof'];
      }
    }
    final c = await _backend.accountStep('account_ledger_check', args);
    await _backend.prefsSet(_headKey(id), c['head'] as String);
    await _backend.prefsSet(_sizeKey(id), '${c['size']}');
    await _backend.prefsSet(_knownKey(id), '${c['entries']}');
    record = LedgerRecord.from(c, DateTime.now());
    if (doesNotCheckOut) {
      lastProblem = null;
      problemAt = null;
    }
    notifyListeners();
    return c;
  }

  /// After a password sign-in: this phone proves its key, so it may sign in with it again.
  Future<void> _trust(AccountSession s, String device) async {
    final id = s.accountId;
    final o = await _ok('POST', '/v1/auth/device/start', body: {'account_id': id, 'device': device});
    final sig = await _backend.accountStep('account_device_sign', {
      'account_id': id,
      'challenge': o['challenge'],
    });
    final r = await _net.send(
      'POST',
      '/v1/auth/device/trust',
      body: {'login_id': o['login_id'], 'signature': sig['signature']},
      token: s.token,
    );
    if (r.status != 204) throw LedgerRefused('device/trust ${r.status}');
  }

  Future<Map<String, dynamic>> _ok(
    String method,
    String path, {
    String? token,
    Map<String, Object?>? body,
  }) async {
    final r = await _net.send(method, path, body: body, token: token);
    if (r.status != 200) {
      throw LedgerRefused('$method $path ${r.status}', status: r.status);
    }
    return r.body;
  }
}

/// The account record as this phone last checked it.
class LedgerRecord {
  const LedgerRecord({required this.checkedAt, required this.devices});
  final DateTime checkedAt;
  final List<LedgerDevice> devices;

  factory LedgerRecord.from(Map<String, dynamic> c, DateTime at) {
    final list = c['device_list'];
    return LedgerRecord(
      checkedAt: at,
      devices: [
        if (list is List)
          for (final d in list.whereType<Map>())
            if (d['device'] is String)
              LedgerDevice(
                device: d['device'] as String,
                code: d['code'] as String? ?? '',
                sinceDay: (d['since_day'] as num?)?.toInt(),
                isThis: d['this'] == true,
              ),
      ],
    );
  }

  LedgerDevice? byKey(String? device) {
    if (device == null) return null;
    for (final d in devices) {
      if (d.device == device) return d;
    }
    return null;
  }
}

/// One device in the record.
class LedgerDevice {
  const LedgerDevice({
    required this.device,
    required this.code,
    required this.sinceDay,
    required this.isThis,
  });

  /// Its key's fingerprint (base64), as the server's device list names it.
  final String device;

  /// The last characters of the fingerprint, to tell devices apart ("7Q2K").
  final String code;

  /// The day it joined (days since 1970, UTC), when known.
  final int? sinceDay;
  final bool isThis;

  DateTime? get since => sinceDay == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(sinceDay! * 86400000, isUtc: true);
}

/// The server refused a ledger step (status and path, never a reply's text).
class LedgerRefused implements Exception {
  LedgerRefused(this.what, {this.status});
  final String what;

  /// The node's answer, when the refusal was one.
  final int? status;
  @override
  String toString() => what;
}

/// A device sign-in that could not be tried now (no connection, the node busy or failing): the
/// phone stays signed in and tries again later, unlike a refusal.
class RenewLater implements Exception {
  RenewLater(this.why);
  final String why;
  @override
  String toString() => why;
}
