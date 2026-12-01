import 'dart:async';

import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/ledger_join.dart';
import 'package:waypoint_app/backend.dart';

import 'fake_backend.dart';

/// A recovery key in the real text format, for tests.
const sampleKey =
    '7Q4MZ-K2D9R-HX3TB-0WFNA-5JC8V-Y6E1P-RM2KQ-G9TZX-4BHN7-D0SVW-3F8E2';

/// A server that answers like the real one for a new account. Tests change [handler] to make a
/// step fail.
class FakeTransport implements AccountTransport {
  final calls = <String>[];
  final bodies = <Map<String, Object?>?>[];
  final sentHeaders = <Map<String, String>?>[];
  Object? failWith;
  bool keyBundleExists = false;

  /// When set, GET /v1/me/key-bundle answers with this status (a busy or broken server).
  int? keyBundleStatus;
  bool recoverySet = false;
  bool passkeysOnServer = true;
  int? Function(String call)? statusFor;
  int? retryAfter;

  /// Zero bits of sign-up work this server asks (0: none, like a server from before it).
  int powBits = 0;

  /// Answers for the next polls of a new device's pairing, oldest first. Empty means "pending".
  final pairResults = <ServerReply>[];

  /// How many of the next pairing starts, and of the next polls, do not get through (weak Wi-Fi).
  int pairStartDrops = 0;
  int pairPollDrops = 0;

  /// When a new code runs out (ms since the epoch). 1 is long past, for tests that do not wait.
  int pairExpiresMs = 1;

  static final _dropped = AccountException(
    AccountProblem.offline,
    'Cannot reach the server. Check your connection and try again.',
  );

  @override
  Future<ServerReply> send(
    String method,
    String path, {
    Map<String, Object?>? body,
    String? token,
    Map<String, String>? headers,
  }) async {
    sentHeaders.add(headers);
    final call = '$method $path';
    calls.add(call);
    bodies.add(body);
    final f = failWith;
    if (f != null) throw f;
    final forced = statusFor?.call(call);
    if (forced != null) {
      return ServerReply(forced, const {}, retryAfterS: retryAfter);
    }
    if (call == 'GET /v1/auth/pow' && powBits > 0) {
      return ServerReply(200, {'challenge': 'CHALLENGE', 'bits': powBits});
    }
    // Devices and pairing.
    if (call == 'POST /v1/pair/start') {
      if (pairStartDrops > 0) {
        pairStartDrops--;
        throw _dropped;
      }
      return ServerReply(200, {
        'pair_id': 'ffeeddccbbaa99887766554433221100',
        'poll_token': 'poll',
        'expires_ms': pairExpiresMs,
      });
    }
    if (call.startsWith('GET /v1/pair/') && call.endsWith('/result')) {
      if (pairPollDrops > 0) {
        pairPollDrops--;
        throw _dropped;
      }
      return pairResults.isEmpty
          ? const ServerReply(200, {'status': 'pending'})
          : pairResults.removeAt(0);
    }
    if (call.startsWith('GET /v1/pair/')) {
      return const ServerReply(200, {
        'device_name': 'Tab S11+',
        'bundle': 'AAAA',
        'expires_ms': 1,
      });
    }
    if (call.startsWith('POST /v1/pair/')) return const ServerReply(204, {});
    if (call == 'GET /v1/devices') {
      return const ServerReply(200, {
        'devices': [
          {
            'id': 'aaaa',
            'name': 'Galaxy A13',
            'created_ms': 1,
            'last_seen_ms': 2,
            'current': true,
          },
          {
            'id': 'bbbb',
            'name': 'Tab S11+',
            'created_ms': 3,
            'last_seen_ms': 4,
            'current': false,
          },
        ],
      });
    }
    if (call == 'POST /v1/passkeys/options') {
      return const ServerReply(200, {
        'challenge': 'regchallenge',
        'rp': {'id': 'waypoint.test', 'name': 'Waypoint'},
        'extensions': {
          'prf': {
            'eval': {'first': 'prfinput'},
          },
        },
      });
    }
    if (call == 'POST /v1/passkeys') {
      return const ServerReply(200, {
        'id': 'cred1',
        'name': 'Test phone',
        'created_ms': 5,
        'last_used_ms': 0,
      });
    }
    if (call == 'GET /v1/passkeys') {
      return const ServerReply(200, {
        'passkeys': [
          {'id': 'cred1', 'name': 'Pixel', 'created_ms': 5, 'last_used_ms': 9},
        ],
      });
    }
    if (call.startsWith('DELETE /v1/passkeys/')) {
      return const ServerReply(204, {});
    }
    if (call == 'POST /v1/passkeys/login/start') {
      return const ServerReply(200, {
        'challenge': 'loginchallenge',
        'rpId': 'waypoint.test',
      });
    }
    if (call == 'POST /v1/passkeys/login/finish') {
      return const ServerReply(200, {
        'session_token': 'pktok',
        'account_id': 'acc',
        'username': 'maria',
        'expires_ms': 1,
        'credential_id': 'cred1',
        'bundle': 'pkbundle',
      });
    }
    if (call == 'GET /v1/manifest') {
      return ServerReply(200, {
        'registration': 'open',
        'passkeys': passkeysOnServer,
      });
    }
    if (call.startsWith('DELETE /v1/devices/') || call == 'DELETE /v1/me') {
      return const ServerReply(204, {});
    }
    switch (call) {
      case 'POST /v1/auth/register/start':
        return const ServerReply(200, {'message': 'r1'});
      case 'POST /v1/auth/register/finish':
        return const ServerReply(201, {'account_id': 'acc'});
      case 'POST /v1/auth/login/start':
        return const ServerReply(200, {'login_id': 'L', 'message': 'l1'});
      case 'POST /v1/auth/login/finish':
        return const ServerReply(200, {
          'session_token': 'tok',
          'account_id': 'acc',
          'expires_ms': 1,
        });
      case 'GET /v1/me/key-bundle' when keyBundleStatus != null:
        return ServerReply(keyBundleStatus!, const {});
      case 'GET /v1/me/key-bundle':
        return keyBundleExists
            ? const ServerReply(200, {'bundle': 'stored'})
            : const ServerReply(404, {});
      case 'PUT /v1/me/key-bundle':
      case 'PUT /v1/me/recovery':
      case 'POST /v1/auth/logout':
      case 'POST /v1/auth/recover/finish':
      case 'POST /v1/me/password/finish':
        return const ServerReply(204, {});
      case 'GET /v1/me':
        return ServerReply(200, {
          'account_id': 'acc',
          'username': 'maria.runs',
          'recovery_set': recoverySet,
        });
      case 'POST /v1/auth/recover/start':
        return const ServerReply(200, {
          'recovery_id': 'R',
          'account_id': 'acc',
          'message': 'rr',
          'bundle': 'oldrb',
        });
      case 'POST /v1/me/password/start':
        return const ServerReply(200, {'message': 'pp'});
    }
    return const ServerReply(404, {});
  }
}

/// Core answers for the account steps, shaped like the real ones.
Map<String, dynamic> fakeCore(String method, Map<String, Object?> args) {
  switch (method) {
    case 'account_register_begin':
      return {'flow': 1, 'message': 'c1'};
    case 'account_register_finish':
      return {'message': 'c2', 'key_bundle': 'kb'};
    case 'account_pow_solve':
      if (args['challenge'] != 'CHALLENGE') throw BackendError('pow_wrong_challenge');
      return {'nonce': 4242};
    case 'account_login_begin':
      return {'flow': 2, 'message': 'c3'};
    case 'account_login_finish':
      return {'message': 'c4'};
    case 'account_unlock':
      return {'bundle': args['bundle'] == null ? 'newbundle' : null};
    case 'account_recovery_new':
      return {'text': sampleKey, 'bundle': 'rb', 'check': 'rc'};
    case 'account_recover_begin':
      return {'flow': 3, 'auth': 'au', 'message': 'c5'};
    case 'account_recover_finish':
      return {
        'message': 'c6',
        'key_bundle': 'kb2',
        'recovery_bundle': 'rb2',
        'recovery_check': 'rc2',
        'recovery_text':
            'NEW00-00000-00000-00000-00000-00000-00000-00000-00000-00000-00000',
      };
    case 'account_recovery_matches':
      return {'same': true};
    case 'account_forget':
      return {};
    case 'account_pair_begin':
      return {'flow': 4, 'bundle': 'bundle', 'commitment': 'cc' * 32};
    case 'account_pair_qr':
      if (args['flow'] != 4) throw BackendError('flow_expired');
      return {
        'text': 'waypoint-pair:2:${args['pair_id']}:${'cc' * 32}:${'5e' * 16}',
      };
    case 'account_pair_parse':
      return {
        'pair_id': 'ffeeddccbbaa99887766554433221100',
        'commitment': 'cc' * 32,
        'secret': '5e' * 16,
      };
    case 'account_pair_approve':
      return {'eph_pub': 'e', 'pq_ct': 'p', 'sealed': 's'};
    case 'account_pair_finish':
      return {};
    case 'account_passkey_wrap':
      return {'bundle': 'pkbundle'};
    case 'account_passkey_unlock':
      if (args['prf'] != 'prfsecret') throw BackendError('passkey_wrong_key');
      return {};
  }
  throw BackendError('unknown $method');
}

FakeBackend accountBackend() => FakeBackend()..accountHandler = fakeCore;

/// An [AccountService] for screen tests: no network, no core. Records what the screens asked.
class FakeAccount extends AccountService {
  FakeAccount({this.available = true, AccountSession? session}) {
    _session = session;
  }

  @override
  final bool available;
  AccountSession? _session;
  @override
  AccountSession? get session => _session;

  /// What the server says about a suspension (suspended_page.dart).
  bool suspendedNow = false;
  @override
  bool get suspended => suspendedNow;

  final log = <String>[];

  /// Set to make the next call throw this.
  AccountException? failNext;

  /// The server gives maps to anyone (ADR 0013).
  bool openMaps = false;

  /// Whether the server's manifest has been read (when not, map requests carry no token).
  bool manifestKnown = true;

  @override
  bool get mapsOpen => openMaps;

  @override
  bool get mapsNeedAccount => manifestKnown && !openMaps;
  Future<void> Function()? hold;

  Future<void> _step(String what) async {
    log.add(what);
    await hold?.call();
    final f = failNext;
    if (f != null) {
      failNext = null;
      throw f;
    }
  }

  void _signedIn(String user) {
    _session = AccountSession(token: 't', accountId: 'acc', username: user);
    notifyListeners();
  }

  bool keyOpen = true;
  @override
  bool get canSync => _session != null && keyOpen;

  /// Whether the sign-in counts as just made with the password (passkeys, recovery key).
  bool fresh = true;
  @override
  bool get freshSignIn => fresh;

  @override
  Future<void> reopenKey(String password) async {
    await _step('reopen:$password');
    keyOpen = true;
    notifyListeners();
  }

  /// The token a quiet renewal with the device key gives; null: renewal fails.
  String? renewWith;

  @override
  Future<bool> endExpiredSession({String? failedToken}) async {
    final s = _session;
    final t = renewWith;
    if (s != null && t != null) {
      renewWith = null;
      _session = AccountSession(token: t, accountId: s.accountId, username: s.username);
      notifyListeners();
      return true;
    }
    _session = null;
    notifyListeners();
    return false;
  }

  @override
  Future<void> restore() async {}

  /// What [registration] answers.
  String joins = 'open';

  @override
  Future<String> registration() async => joins;

  @override
  Future<RecoveryOffer> createAccount(
    String username,
    String password, {
    String? invite,
  }) async {
    await _step(
      'create:$username:$password${invite == null ? '' : ':$invite'}',
    );
    _signedIn(username);
    return const RecoveryOffer(text: sampleKey, stored: false);
  }

  @override
  Future<void> logIn(String username, String password) async {
    await _step('login:$username:$password');
    _signedIn(username);
  }

  // ---- passkeys ----

  bool passkeyPhone = true;
  final passkeyList = <PasskeyInfo>[];

  @override
  Future<bool> passkeysSupported() async => passkeyPhone;

  @override
  Future<List<PasskeyInfo>> passkeys() async {
    await _step('passkeys');
    return List.of(passkeyList);
  }

  @override
  Future<PasskeyInfo> addPasskey() async {
    await _step('addPasskey');
    final p = PasskeyInfo(
      id: 'pk${passkeyList.length + 1}',
      name: 'Test phone',
      createdMs: DateTime(2026, 11, 7).millisecondsSinceEpoch,
      lastUsedMs: 0,
    );
    passkeyList.add(p);
    return p;
  }

  @override
  Future<void> removePasskey(String id) async {
    await _step('removePasskey:$id');
    passkeyList.removeWhere((p) => p.id == id);
  }

  @override
  Future<void> logInWithPasskey() async {
    await _step('loginPasskey');
    _signedIn('maria');
  }

  @override
  Future<RecoveryOffer> recover(
    String username,
    String recoveryText,
    String newPassword,
  ) async {
    await _step('recover:$username:$recoveryText:$newPassword');
    _signedIn(username);
    return const RecoveryOffer(text: sampleKey, stored: true);
  }

  @override
  Future<void> keepRecoveryKey(
    RecoveryOffer offer, {
    required bool confirmed,
  }) async {
    await _step('keep:$confirmed');
    _session = _session?.copyWith(
      recoverySet: true,
      confirmationSkipped: !confirmed,
    );
    notifyListeners();
  }

  @override
  Future<void> changePassword(String current, String next) =>
      _step('change:$current:$next');

  @override
  Future<RecoveryOffer> newRecoveryKey(String password) async {
    await _step('newkey:$password');
    return const RecoveryOffer(text: sampleKey, stored: false);
  }

  @override
  Future<bool> recoveryMatches(String text, String typed) async => true;

  // ---- devices ----
  /// The account record Linked devices shows (none by default).
  LedgerJoin? ledgerJoin;
  @override
  LedgerJoin? get ledger => ledgerJoin;

  /// What Backup health shows as storage (none by default).
  StorageUse? storageUse;
  @override
  Future<StorageUse?> storage() async => storageUse;

  List<DeviceInfo> deviceList = [
    DeviceInfo(
      id: 'a' * 32,
      name: 'Galaxy A13',
      createdMs: 1,
      lastSeenMs: 2,
      current: true,
    ),
  ];
  PairingHandle? lastHandle;
  bool joinResult = true;
  Completer<bool>? joinGate;
  PairingRequest request = const PairingRequest(
    pairId: 'ffeeddccbbaa99887766554433221100',
    commitment: '00',
    deviceName: 'Tab S11+',
    bundle: 'AAAA',
  );

  @override
  Future<List<DeviceInfo>> devices() async {
    await _step('devices');
    return deviceList;
  }

  @override
  Future<void> revokeDevice(String id) async {
    await _step('revoke:$id');
    deviceList = [
      for (final d in deviceList)
        if (d.id != id) d,
    ];
    notifyListeners();
  }

  @override
  Future<PairingHandle> startPairing() async {
    await _step('startPairing');
    return lastHandle = PairingHandle(
      qrText: 'waypoint-pair:1:ffeeddccbbaa99887766554433221100:${'00' * 32}',
      pairId: 'ffeeddccbbaa99887766554433221100',
      pollToken: 'poll',
      flow: 1,
      expiresMs: 0,
    );
  }

  @override
  Future<bool> completePairing(PairingHandle handle) async {
    await _step('completePairing');
    final gate = joinGate;
    if (gate != null) return gate.future;
    if (joinResult) {
      _signedIn('new.device');
      keyOpen = true;
    }
    return joinResult;
  }

  @override
  Future<PairingRequest> inspectPairing(String qrText) async {
    await _step('inspect:$qrText');
    return request;
  }

  @override
  Future<void> approvePairing(PairingRequest r) =>
      _step('approve:${r.deviceName}');

  @override
  Future<void> denyPairing(PairingRequest r) => _step('deny:${r.deviceName}');

  @override
  Future<void> deleteAccount(String password) async {
    await _step('delete:$password');
    _session = null;
    notifyListeners();
  }

  @override
  Future<void> signOut() async {
    await _step('signout');
    _session = null;
    notifyListeners();
  }
}
