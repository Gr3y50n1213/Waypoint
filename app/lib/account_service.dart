import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';

import 'backend.dart';
import 'diagnostics.dart';
import 'ledger_join.dart';

// The app's side of the account protocol (docs/api/account-protocol.md). The secret work
// (passwords, keys, the recovery key) happens in the Rust core through [Backend.accountStep];
// this file only carries the messages to the server and keeps the signed-in state. Dart never
// sees a key. It does see the typed password (it comes from the text box) and, once, the text of
// a new recovery key (the person has to read it).

/// What went wrong, in terms a screen can show. [message] is the plain-words version.
enum AccountProblem {
  badUsername,
  emptyPassword,
  wrongLogin,
  nameTaken,
  registrationClosed,

  /// This server joins by invitation and the code was missing, wrong, used or expired.
  inviteNeeded,
  tooMany,
  offline,
  recoveryKeyTypo,
  recoveryRefused,
  signInAgain,
  unlockFailed,
  server,

  /// Adding a device or deleting the account needs a login from the last few minutes.
  freshLogin,
  notAPairingCode,
  pairingDenied,
  pairingExpired,
  pairingFailed,

  /// The person closed the passkey sheet: nothing to say.
  passkeyCancelled,

  /// No passkey for this server on this phone, or the server does not know it.
  passkeyMissing,

  /// The password manager made or used a passkey that cannot unlock data (no PRF).
  passkeyCannotUnlock,
}

class AccountException implements Exception {
  AccountException(this.problem, this.message, {this.retryAfterS});
  final AccountProblem problem;
  final String message;

  /// For [AccountProblem.tooMany]: seconds until another try is allowed.
  final int? retryAfterS;

  @override
  String toString() => message;
}

String _clock(int seconds) {
  final m = seconds ~/ 60;
  final s = seconds % 60;
  return '$m:${s.toString().padLeft(2, '0')}';
}

AccountException _tooMany(int? seconds) {
  final s = seconds ?? 30;
  return AccountException(
    AccountProblem.tooMany,
    'Too many attempts. Try again in ${_clock(s)}.',
    retryAfterS: s,
  );
}

final _offline = AccountException(
  AccountProblem.offline,
  'Cannot reach the server. Check your connection and try again.',
);

/// The one rule for account names, the same as the core's `normalize_username`: lower case,
/// 3 to 32 characters of a-z, 0-9, dot, underscore and hyphen. Null when the name is not allowed.
String? normalizeUsername(String typed) {
  final u = typed.trim().toLowerCase();
  return RegExp(r'^[a-z0-9._-]{3,32}$').hasMatch(u) ? u : null;
}

const usernameRule =
    'Use 3 to 32 letters, numbers, dots, dashes or underscores.';

/// Shortest password the app accepts. The server never sees the password, so this is the only
/// place the rule can be enforced.
const minPasswordLength = 8;

/// How strong a password looks, 0 (empty) to 4. Length is what matters most for a password the
/// server can never reset, so it is the whole measure.
int passwordStrength(String p) {
  if (p.isEmpty) return 0;
  if (p.length < minPasswordLength) return 1;
  if (p.length < 12) return 2;
  if (p.length < 16) return 3;
  return 4;
}

/// What the person reads when a change is on the server but not yet copied to enough nodes.
const stillCopying =
    'The server has your change and is still copying it. Check in a moment before you do it again.';

/// What the server answered.
class ServerReply {
  const ServerReply(this.status, this.body, {this.retryAfterS});
  final int status;
  final Map<String, dynamic> body;
  final int? retryAfterS;

  /// The server made the change but not yet enough of its nodes hold it (plan-d3.md): not a
  /// failure, and not safe to repeat blindly, since it is already there.
  bool get kept => status == 503 && body['kept'] == true;
}

abstract class AccountTransport {
  Future<ServerReply> send(
    String method,
    String path, {
    Map<String, Object?>? body,
    String? token,
    Map<String, String>? headers,
  });
}

/// The server address the app was built with (`--dart-define=WAYPOINT_SERVER=https://...`). Empty
/// when there is none, which hides the account screens. Plain `http` is accepted only for a
/// server on this phone (a test server reached through `adb reverse`).
Uri? serverAddress(String configured) {
  final u = Uri.tryParse(configured.trim());
  if (u == null || !u.hasScheme || u.host.isEmpty) return null;
  final local = u.host == '127.0.0.1' || u.host == 'localhost';
  if (u.scheme == 'https' || (u.scheme == 'http' && local)) return u;
  return null;
}

/// Talks to the server over HTTP with no packages: only `dart:io`.
class HttpTransport implements AccountTransport {
  HttpTransport(
    this.base, {
    this.timeout = const Duration(seconds: 30),
    HttpClient? client,
    this.closeEach = false,
  }) : _client = client ?? HttpClient();
  final Uri base;
  final Duration timeout;
  final HttpClient _client;

  /// Opens a fresh connection for every request and closes it after: for the calls made
  /// without sign-in (plan-d4-follows.md), so one kept-open connection cannot tie them to each
  /// other or to signed-in calls. Use its own instance (its own [HttpClient]).
  final bool closeEach;

  /// Replies are small; anything larger is not from our server.
  static const _maxReply = 1 << 20;

  /// Except backup items: the server keeps items of up to 16 MiB, sent as base64 inside JSON
  /// (full review 2026-11-17: a cap of 1 MiB stopped every restore at the first large item).
  static const _maxBackupReply = 24 << 20;

  static bool _backup(String path) => path.startsWith('/v1/blobs');

  /// And answers that carry posts or many lines: one post may be 1 MiB before base64, and the
  /// server ends a page of posts at about 4 MiB (audit 2026-12-01).
  static const _maxPageReply = 12 << 20;

  static bool _page(String path) {
    final p = path.split('?').first;
    if (p == '/v1/feed' || p == '/v1/segments' || p == '/v1/routes') return true;
    if (p.startsWith('/v1/posts/')) return true;
    return (p.startsWith('/v1/people/') || p.startsWith('/v1/clubs/')) &&
        p.endsWith('/posts');
  }

  @override
  Future<ServerReply> send(
    String method,
    String path, {
    Map<String, Object?>? body,
    String? token,
    Map<String, String>? headers,
  }) async {
    try {
      // A large backup item takes longer to send or bring down on a slow connection.
      final limit = _backup(path)
          ? timeout * 4
          : _page(path)
          ? timeout * 2
          : timeout;
      return await _send(method, path, body, token, headers).timeout(limit);
    } on TimeoutException {
      throw _offline;
    } on SocketException {
      throw _offline;
    } on HttpException {
      throw _offline;
    } on HandshakeException {
      throw AccountException(
        AccountProblem.offline,
        'The connection to the server is not secure, so Waypoint stopped.',
      );
    }
  }

  Future<ServerReply> _send(
    String method,
    String path,
    Map<String, Object?>? body,
    String? token,
    Map<String, String>? headers,
  ) async {
    final req = await _client.openUrl(method, base.resolve(path));
    if (closeEach) req.persistentConnection = false;
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    headers?.forEach(req.headers.set);
    if (token != null) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    if (body != null) {
      final bytes = utf8.encode(jsonEncode(body));
      req.headers.contentType = ContentType.json;
      req.contentLength = bytes.length;
      req.add(bytes);
    }
    final resp = await req.close();
    final out = BytesBuilder(copy: false);
    final max = _backup(path)
        ? _maxBackupReply
        : _page(path)
        ? _maxPageReply
        : _maxReply;
    await for (final chunk in resp) {
      out.add(chunk);
      if (out.length > max) {
        throw const HttpException('reply too large');
      }
    }
    Map<String, dynamic> json = {};
    try {
      final v = jsonDecode(utf8.decode(out.takeBytes(), allowMalformed: true));
      if (v is Map<String, dynamic>) json = v;
    } on FormatException {
      // Plain-text or empty answers (204, 429) carry nothing to read; the status says it all.
    }
    return ServerReply(
      resp.statusCode,
      json,
      retryAfterS: int.tryParse(resp.headers.value('retry-after') ?? ''),
    );
  }
}

/// Where a signed-in person stands. Saved encrypted on the phone ([Backend.accountSave]).
class AccountSession {
  const AccountSession({
    required this.token,
    required this.accountId,
    required this.username,
    this.recoverySet = false,
    this.confirmationSkipped = false,
  });
  final String token;
  final String accountId;
  final String username;

  /// A recovery key is stored on the server for this account.
  final bool recoverySet;

  /// The person chose to skip typing groups of the key back.
  final bool confirmationSkipped;

  AccountSession copyWith({String? token, bool? recoverySet, bool? confirmationSkipped}) =>
      AccountSession(
        token: token ?? this.token,
        accountId: accountId,
        username: username,
        recoverySet: recoverySet ?? this.recoverySet,
        confirmationSkipped: confirmationSkipped ?? this.confirmationSkipped,
      );

  String toJson() => jsonEncode({
    'token': token,
    'account_id': accountId,
    'username': username,
    'recovery_set': recoverySet,
    'skipped': confirmationSkipped,
  });

  static AccountSession? tryParse(String? s) {
    if (s == null) return null;
    try {
      final m = jsonDecode(s) as Map<String, dynamic>;
      return AccountSession(
        token: m['token'] as String,
        accountId: m['account_id'] as String,
        username: m['username'] as String,
        recoverySet: m['recovery_set'] == true,
        confirmationSkipped: m['skipped'] == true,
      );
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }
}

/// One signed-in device, as the server lists it.
class DeviceInfo {
  const DeviceInfo({
    required this.id,
    required this.name,
    required this.createdMs,
    required this.lastSeenMs,
    required this.current,
    this.device,
  });
  final String id;
  final String name;
  final int createdMs;
  final int lastSeenMs;

  /// This phone.
  final bool current;

  /// The device key this session belongs to (its fingerprint, base64), when the server knows
  /// it, so it can be found in the account record (ledger_join.dart).
  final String? device;
}

/// What the account holds on its server against each allowance (`GET /v1/storage`).
class StorageUse {
  const StorageUse({required this.backups, required this.media, required this.written});

  /// Locked activities, routes and the rest of the backup.
  final Allowance backups;

  /// Locked photos and videos.
  final Allowance media;

  /// Posts, comments, messages, events and shared routes.
  final Allowance written;

  static StorageUse? fromJson(Map<String, dynamic> j) {
    Allowance? one(Object? v) {
      if (v is! Map) return null;
      final used = v['used'], limit = v['limit'];
      if (used is! num || limit is! num || limit <= 0) return null;
      return Allowance(used.toInt(), limit.toInt());
    }

    final b = one(j['backups']), m = one(j['media']), w = one(j['written']);
    if (b == null || m == null || w == null) return null;
    return StorageUse(backups: b, media: m, written: w);
  }
}

/// Bytes used of a limit.
class Allowance {
  const Allowance(this.used, this.limit);
  final int used;
  final int limit;

  /// From 0 to 1.
  double get share => limit <= 0 ? 0 : (used / limit).clamp(0.0, 1.0);
}

/// A new device waiting to be approved: what it shows as a QR code, and what it keeps secret.
class PairingHandle {
  PairingHandle({
    required this.qrText,
    required this.pairId,
    required this.pollToken,
    required this.flow,
    required this.expiresMs,
  });
  final String qrText;
  final String pairId;
  final String pollToken;
  final int flow;
  final int expiresMs;

  /// Set to stop waiting (the person left the screen).
  bool cancelled = false;
}

/// What a signed-in device sees after scanning a new device's code, before approving it.
class PairingRequest {
  const PairingRequest({
    required this.pairId,
    required this.commitment,
    required this.deviceName,
    required this.bundle,
    this.secret,
  });
  final String pairId;
  final String commitment;
  final String deviceName;
  final String bundle;

  /// The new device's secret, read from its code by this phone's camera and never sent to the
  /// server; null in a code from an older app.
  final String? secret;
}

/// A recovery key waiting to be shown. [stored] is false for a key the server has not been given
/// yet (it is stored when the person finishes the screen).
/// A passkey added to the account (docs/adr/0012-passkeys.md).
class PasskeyInfo {
  const PasskeyInfo({
    required this.id,
    required this.name,
    required this.createdMs,
    required this.lastUsedMs,
  });
  final String id;
  final String name;
  final int createdMs;

  /// 0 when it has not been used to sign in yet.
  final int lastUsedMs;

  factory PasskeyInfo.fromJson(Map<String, dynamic> j) => PasskeyInfo(
    id: '${j['id']}',
    name: '${j['name'] ?? 'Passkey'}',
    createdMs: (j['created_ms'] as num?)?.toInt() ?? 0,
    lastUsedMs: (j['last_used_ms'] as num?)?.toInt() ?? 0,
  );
}

/// Splits the phone's passkey answer into what goes to the server and the passkey's PRF
/// secret, which must never be sent anywhere: the secret unlocks the account's data.
({Map<String, dynamic> credential, String? prf}) splitPasskeyAnswer(
  String json,
) {
  final m = jsonDecode(json) as Map<String, dynamic>;
  final ext = m.remove('clientExtensionResults');
  String? prf;
  if (ext is Map) {
    final p = ext['prf'];
    final r = p is Map ? p['results'] : null;
    final first = r is Map ? r['first'] : null;
    if (first is String && first.isNotEmpty) prf = first;
  }
  return (credential: m, prf: prf);
}

class RecoveryOffer {
  const RecoveryOffer({
    required this.text,
    required this.stored,
    this.bundle,
    this.check,
  });
  final String text;
  final bool stored;
  final String? bundle;
  final String? check;
}

abstract class AccountService extends ChangeNotifier {
  /// False when the app has no server to talk to; the account screens are then hidden.
  bool get available;
  AccountSession? get session;

  /// True when the master key is open on this phone, so encrypted sync can run. After a restart
  /// the Keystore gives it back; if it cannot, the person logs in again.
  bool get canSync;

  /// The server gives maps, map tiles and path data to any copy of the app, so they are asked
  /// for with no account, signed in or not (docs/adr/0013-open-maps.md). False until the server
  /// has said so, and for older servers.
  bool get mapsOpen => false;

  /// The server's manifest was read and says maps need an account (an older server). Only then
  /// do map requests carry the account's token; while it is not known, none do (full review
  /// 2026-11-17: map squares near home tied to the account).
  bool get mapsNeedAccount => false;

  /// The session was made in the last few minutes with the password, a passkey, or another
  /// device's approval (QR code), so the server will co-sign adding this phone to the ledger
  /// (ledger_join.dart).
  bool get freshSignIn => false;

  /// The account record on this phone (Linked devices); null without a server.
  LedgerJoin? get ledger => null;

  /// The account is suspended by its warnings: the server allows only an appeal-only session
  /// (docs/api/suspended-session.md), and the app shows only that (suspended_page.dart).
  bool get suspended => false;

  /// What the account holds on the server against its allowances, for Backup health. Null when
  /// it cannot be read now (signed out, offline, an older server).
  Future<StorageUse?> storage() async => null;

  /// Everything the server holds about this account, in one file (GET /v1/me/export): sealed
  /// items come out sealed. Null when signed out or it cannot be read now.
  Future<Map<String, dynamic>?> serverExport() async => null;

  /// Learns what the server offers (its manifest, read once per app run). Safe to call often.
  Future<void> learnServer() async {}

  /// Opens the master key again by logging in with the password.
  Future<void> reopenKey(String password);

  /// The server refused the saved sign-in ([failedToken], the one it refused). The phone's
  /// device key gets a new one quietly, as at app start; only when that fails is the sign-in
  /// forgotten here (full review 2026-11-17). Returns whether there is a good sign-in again, so
  /// the caller may try once more.
  Future<bool> endExpiredSession({String? failedToken});

  /// Loads the saved sign-in at start.
  Future<void> restore();

  /// [invite] is the code for a server that joins by invitation.
  Future<RecoveryOffer> createAccount(
    String username,
    String password, {
    String? invite,
  });

  /// How this server takes new accounts: "open", "invite" or "closed". "open" when unknown.
  Future<String> registration() async => 'open';
  Future<void> logIn(String username, String password);
  Future<RecoveryOffer> recover(
    String username,
    String recoveryText,
    String newPassword,
  );

  /// Stores a new recovery key (if the server does not have it yet) and records whether the
  /// person confirmed it.
  Future<void> keepRecoveryKey(RecoveryOffer offer, {required bool confirmed});
  Future<void> changePassword(String current, String next);

  /// Makes and stores a replacement recovery key. Needs the password: the master key is only in
  /// memory after a login.
  Future<RecoveryOffer> newRecoveryKey(String password);
  Future<bool> recoveryMatches(String text, String typed);
  Future<void> signOut();

  // ---- devices ----

  Future<List<DeviceInfo>> devices();

  /// Signs another device out. Already gone counts as done.
  Future<void> revokeDevice(String id);

  /// On the NEW device: makes fresh keys, asks the server for a pairing and returns the QR text
  /// to show.
  Future<PairingHandle> startPairing();

  /// On the NEW device: waits for the other device to approve. True when this phone has joined,
  /// false when the person left the screen first. Throws when it was refused or ran out of time.
  Future<bool> completePairing(PairingHandle handle);

  /// On the SIGNED-IN device: reads a scanned code and fetches the new device's name.
  Future<PairingRequest> inspectPairing(String qrText);

  /// Approves the new device. Throws [AccountProblem.freshLogin] when the password must be
  /// entered again first (see [reopenKey]).
  Future<void> approvePairing(PairingRequest request);
  Future<void> denyPairing(PairingRequest request);

  // ---- leaving ----

  /// Deletes the account and everything the server holds for it. Needs the password. Activities
  /// stay on this phone.
  Future<void> deleteAccount(String password);

  // ---- passkeys (docs/adr/0012-passkeys.md) ----

  /// Whether this phone and this server can use passkeys.
  Future<bool> passkeysSupported();
  Future<List<PasskeyInfo>> passkeys();

  /// Makes a passkey for the signed-in account that also unlocks its data. Needs the key open
  /// ([canSync]); throws [AccountProblem.signInAgain] otherwise.
  Future<PasskeyInfo> addPasskey();
  Future<void> removePasskey(String id);

  /// Signs in with a passkey on this phone: no username or password, and the data unlocks.
  Future<void> logInWithPasskey();
}

/// Used when there is no server: nothing is available and nothing is shown.
class NoAccountService extends AccountService {
  @override
  bool get available => false;
  @override
  AccountSession? get session => null;
  @override
  bool get canSync => false;
  @override
  Future<void> reopenKey(String p) => throw _no();
  @override
  Future<bool> endExpiredSession({String? failedToken}) async => false;
  AccountException _no() => AccountException(
    AccountProblem.server,
    'No server is set up for this app yet.',
  );
  @override
  Future<void> restore() async {}
  @override
  Future<RecoveryOffer> createAccount(String u, String p, {String? invite}) =>
      throw _no();
  @override
  Future<void> logIn(String u, String p) => throw _no();
  @override
  Future<RecoveryOffer> recover(String u, String k, String p) => throw _no();
  @override
  Future<void> keepRecoveryKey(RecoveryOffer o, {required bool confirmed}) =>
      throw _no();
  @override
  Future<void> changePassword(String c, String n) => throw _no();
  @override
  Future<RecoveryOffer> newRecoveryKey(String p) => throw _no();
  @override
  Future<bool> recoveryMatches(String t, String y) => throw _no();
  @override
  Future<void> signOut() async {}
  @override
  Future<List<DeviceInfo>> devices() => throw _no();
  @override
  Future<void> revokeDevice(String id) => throw _no();
  @override
  Future<PairingHandle> startPairing() => throw _no();
  @override
  Future<bool> completePairing(PairingHandle h) => throw _no();
  @override
  Future<PairingRequest> inspectPairing(String q) => throw _no();
  @override
  Future<void> approvePairing(PairingRequest r) => throw _no();
  @override
  Future<void> denyPairing(PairingRequest r) => throw _no();
  @override
  Future<void> deleteAccount(String p) => throw _no();
  @override
  Future<bool> passkeysSupported() async => false;
  @override
  Future<List<PasskeyInfo>> passkeys() async => const [];
  @override
  Future<PasskeyInfo> addPasskey() => throw _no();
  @override
  Future<void> removePasskey(String id) => throw _no();
  @override
  Future<void> logInWithPasskey() => throw _no();
}

class ServerAccountService extends AccountService {
  ServerAccountService(
    this._backend,
    this._net, {
    this.pairPoll = const Duration(seconds: 2),
    this.ledger,
  });
  final Backend _backend;
  final AccountTransport _net;

  /// The ledger on this phone: signing out takes this phone out of it.
  @override
  final LedgerJoin? ledger;

  @override
  Future<StorageUse?> storage() async {
    final s = _session;
    if (s == null) return null;
    try {
      final r = await _net.send('GET', '/v1/storage', token: s.token);
      if (r.status != 200) return null;
      return StorageUse.fromJson(r.body);
    } on AccountException {
      return null;
    }
  }

  @override
  Future<Map<String, dynamic>?> serverExport() async {
    final s = _session;
    if (s == null) return null;
    try {
      final r = await _net.send('GET', '/v1/me/export', token: s.token);
      if (r.status != 200) return null;
      return r.body;
    } on AccountException {
      return null;
    }
  }

  bool _suspended = false;

  @override
  bool get suspended => _suspended;

  /// Notes whether the server says the account is suspended (every GET /v1/me carries it).
  void _noteSuspended(Map<String, dynamic> me) {
    final v = me['suspended'] == true;
    if (v == _suspended) return;
    _suspended = v;
    notifyListeners();
  }

  /// When this phone last signed in with the password, a passkey or a QR approval.
  DateTime? _strongAt;

  @override
  bool get freshSignIn {
    final at = _strongAt;
    // The server allows five minutes; a little less here, for the steps in between.
    return at != null && DateTime.now().difference(at) < const Duration(minutes: 4);
  }

  /// How often a new device asks whether it has been approved.
  final Duration pairPoll;
  AccountSession? _session;
  bool _keyOpen = false;

  @override
  bool get available => true;
  @override
  AccountSession? get session => _session;
  @override
  bool get canSync => _session != null && _keyOpen;

  @override
  Future<void> reopenKey(String password) async {
    final s = _session;
    if (s == null) {
      throw AccountException(
        AccountProblem.signInAgain,
        'Sign in again to continue.',
      );
    }
    await _signIn(s.username, password);
  }

  @override
  Future<bool> endExpiredSession({String? failedToken}) {
    final s = _session;
    if (s == null) return Future.value(false);
    // Renewed already, by another call that was refused at the same time: only for the same
    // account. A token of another sign-in (another account on this phone, or one before signing
    // out and in) never makes its call be sent again under this one (review A7).
    if (failedToken != null && s.token != failedToken) {
      return Future.value(_renewedFrom[failedToken] == s.accountId);
    }
    return _renewing ??= _renew(s).whenComplete(() => _renewing = null);
  }

  Future<bool>? _renewing;

  /// Tokens renewed here, and whose they were.
  final _renewedFrom = <String, String>{};

  Future<bool> _renew(AccountSession s) async {
    final ({String token, int expiresMs})? again;
    try {
      again = _keyOpen ? await ledger?.signInWithDevice(s.accountId, deviceName: await _deviceName()) : null;
    } on RenewLater catch (e) {
      // Not a refusal: stay signed in; this call fails and a later one renews.
      AppLog.add('renew later', e);
      return false;
    }
    // Signed out, or another sign-in, while this waited: nothing is changed (review A7).
    final now = _session;
    if (now == null || now.accountId != s.accountId || now.token != s.token) return false;
    if (again != null) {
      _renewedFrom[s.token] = s.accountId;
      await _remember(s.copyWith(token: again.token));
      return true;
    }
    await _remember(null);
    return false;
  }

  // ---- plumbing ----

  Future<Map<String, dynamic>> _core(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    try {
      return await _backend.accountStep(method, args);
    } on BackendError catch (e) {
      throw _fromCode(e.detail);
    }
  }

  AccountException _fromCode(String code) {
    switch (code) {
      case 'bad_username':
        return AccountException(AccountProblem.badUsername, usernameRule);
      case 'empty_password':
        return AccountException(
          AccountProblem.emptyPassword,
          'Enter a password.',
        );
      case 'login_failed':
        return AccountException(
          AccountProblem.wrongLogin,
          'Incorrect username or password.',
        );
      case 'bad_recovery_text':
        return AccountException(
          AccountProblem.recoveryKeyTypo,
          'This key contains a typo. Check each group against your saved copy.',
        );
      case 'wrong_recovery_key':
        return AccountException(
          AccountProblem.recoveryRefused,
          'That username and recovery key do not match an account.',
        );
      case 'unlock_failed':
        return AccountException(
          AccountProblem.unlockFailed,
          'Your account could not be unlocked on this phone.',
        );
      case 'bad_pairing':
        return AccountException(
          AccountProblem.notAPairingCode,
          'That is not a Waypoint pairing code.',
        );
      case 'commitment_mismatch':
        return AccountException(
          AccountProblem.pairingFailed,
          'This code does not match the new device. Stop, and start again on both.',
        );
      case 'pairing_unreadable':
        return AccountException(
          AccountProblem.pairingFailed,
          'The approval could not be read. Start again on both devices.',
        );
      case 'passkey_wrong_key':
        return AccountException(
          AccountProblem.unlockFailed,
          'This passkey could not unlock your data. Sign in with your password.',
        );
      case 'passkey_no_secret':
        return _cannotUnlock;
      case 'flow_expired':
      case 'no_master_key':
        return AccountException(
          AccountProblem.signInAgain,
          'Sign in again to continue.',
        );
    }
    AppLog.add('account step', code);
    return AccountException(
      AccountProblem.server,
      'Something went wrong on this phone ($code).',
    );
  }

  /// Sends a request and returns the body of an answer in [ok]. Anything else becomes the
  /// problem that fits [what].
  Future<Map<String, dynamic>> _ask(
    String method,
    String path, {
    Map<String, Object?>? body,
    String? token,
    Set<int> ok = const {200},
    required String what,
  }) async {
    final r = await _net.send(method, path, body: body, token: token);
    if (ok.contains(r.status)) return r.body;
    throw _fromStatus(r, what);
  }

  AccountException _fromStatus(ServerReply r, String what) {
    if (r.status == 429) return _tooMany(r.retryAfterS);
    if (r.kept) {
      return AccountException(AccountProblem.server, stillCopying, retryAfterS: r.retryAfterS);
    }
    switch ((what, r.status)) {
      case ('register', 409):
        return AccountException(
          AccountProblem.nameTaken,
          'That username is taken. Choose another.',
        );
      case ('register', 403) when '${r.body['error']}'.contains('invite'):
        return AccountException(
          AccountProblem.inviteNeeded,
          'This server joins by invitation. Enter the invite code you were given; each code works once.',
        );
      case ('register', 403):
        return AccountException(
          AccountProblem.registrationClosed,
          'This server is not accepting new accounts.',
        );
      case ('register', 400):
        return AccountException(AccountProblem.badUsername, usernameRule);
      case ('recover', 401):
        return AccountException(
          AccountProblem.recoveryRefused,
          'That username and recovery key do not match an account.',
        );
      case ('pair', 403):
        return AccountException(
          AccountProblem.freshLogin,
          'Enter your password again to add a device.',
        );
      case ('pair', 404):
        return AccountException(
          AccountProblem.pairingExpired,
          'This code has expired or was already used. Start again on the new device.',
        );
      case ('passkey', 401):
        return AccountException(
          AccountProblem.passkeyMissing,
          'That passkey was not accepted. Sign in with your password.',
        );
      case ('passkey', 403):
        return AccountException(
          AccountProblem.signInAgain,
          'This account cannot sign in right now.',
        );
      case ('passkey', 404):
        return AccountException(
          AccountProblem.passkeyMissing,
          'This server does not take passkeys.',
        );
      case ('passkey', 409):
        return AccountException(
          AccountProblem.server,
          '${r.body['error'] ?? 'That passkey is already added.'}',
        );
      case ('session', 401):
      case ('session', 403):
        return AccountException(
          AccountProblem.signInAgain,
          'Your sign-in expired. Sign in again.',
        );
    }
    AppLog.add('account server', '${r.status} during $what');
    return AccountException(
      AccountProblem.server,
      'The server gave an unexpected answer (${r.status}).',
    );
  }

  Future<void> _remember(AccountSession? s) async {
    _session = s;
    if (s == null) _suspended = false;
    try {
      if (s == null) {
        await _backend.accountClear();
      } else {
        await _backend.accountSave(s.toJson());
      }
    } on BackendError catch (e) {
      // The sign-in still works until the app closes; say so rather than hide it.
      AppLog.add('account save', e);
    }
    notifyListeners();
  }

  // ---- steps ----

  @override
  Future<void> restore() async {
    try {
      _session = AccountSession.tryParse(await _backend.accountLoad());
    } on BackendError catch (e) {
      AppLog.add('account load', e);
      _session = null;
    }
    try {
      _keyOpen = _session != null && await _backend.accountRestoreKey();
    } on BackendError catch (e) {
      AppLog.add('account key restore', e);
      _keyOpen = false;
    }
    notifyListeners();
    final s = _session;
    if (s == null) return;
    // Refresh what the server knows. A refusal means the sign-in ended (another device changed
    // the password, or it expired); a missing network leaves the saved state as it is.
    try {
      final r = await _net.send('GET', '/v1/me', token: s.token);
      if (r.status == 200) {
        _noteSuspended(r.body);
        await _remember(
          s.copyWith(recoverySet: r.body['recovery_set'] == true),
        );
      } else if (r.status == 401) {
        // The sign-in ran out or was ended. The device key gets a new one, unless this phone
        // was signed out or taken out of the record, or the password changed since.
        try {
          final again = _keyOpen ? await ledger?.signInWithDevice(s.accountId, deviceName: await _deviceName()) : null;
          await _remember(again == null ? null : s.copyWith(token: again.token));
        } on RenewLater catch (e) {
          AppLog.add('renew later', e);
        }
      }
    } on AccountException catch (e) {
      AppLog.add('account refresh', e);
    }
  }

  @override
  Future<String> registration() async {
    try {
      final r = await _net.send('GET', '/v1/manifest');
      final v = r.body['registration'];
      return v is String ? v : 'open';
    } on AccountException {
      return 'open';
    }
  }

  @override
  Future<RecoveryOffer> createAccount(
    String username,
    String password, {
    String? invite,
  }) async {
    final name = _name(username);
    final code = invite?.trim().toUpperCase();
    final a = await _core('account_register_begin', {'password': password});
    final r = await _ask(
      'POST',
      '/v1/auth/register/start',
      body: {
        'username': name,
        'message': a['message'],
        if (code != null && code.isNotEmpty) 'invite': code,
      },
      what: 'register',
    );
    final b = await _core('account_register_finish', {
      'flow': a['flow'],
      'username': name,
      'message': r['message'],
    });
    final work = await _signUpWork();
    await _ask(
      'POST',
      '/v1/auth/register/finish',
      body: {
        'username': name,
        'message': b['message'],
        if (code != null && code.isNotEmpty) 'invite': code,
        'pow': ?work,
      },
      ok: const {201},
      what: 'register',
    );
    await _signIn(name, password);
    return _freshKey();
  }

  /// The small proof of work a server asks before it makes an account (about a second on a
  /// slow phone; see core/src/pow.rs). None from a server that asks for none, or one from
  /// before it was asked.
  Future<Map<String, Object?>?> _signUpWork() async {
    final r = await _net.send('GET', '/v1/auth/pow');
    if (r.status == 404) return null;
    if (r.status != 200) throw _fromStatus(r, 'register');
    final bits = (r.body['bits'] as num?)?.toInt() ?? 0;
    final challenge = r.body['challenge'];
    if (bits <= 0 || challenge is! String) return null;
    final solved = await _core('account_pow_solve', {'challenge': challenge, 'bits': bits});
    return {'challenge': challenge, 'nonce': solved['nonce']};
  }

  String _name(String typed) {
    final n = normalizeUsername(typed);
    if (n == null) {
      throw AccountException(AccountProblem.badUsername, usernameRule);
    }
    return n;
  }

  @override
  Future<void> logIn(String username, String password) =>
      _signIn(_name(username), password);

  /// The whole login: prove the password, open (or create) the key bundle, keep the session.
  Future<void> _signIn(String name, String password) async {
    final a = await _core('account_login_begin', {'password': password});
    final r = await _ask(
      'POST',
      '/v1/auth/login/start',
      body: {'username': name, 'message': a['message']},
      what: 'login',
    );
    final b = await _core('account_login_finish', {
      'flow': a['flow'],
      'username': name,
      'message': r['message'],
    });
    final done = await _ask(
      'POST',
      '/v1/auth/login/finish',
      body: {
        'login_id': r['login_id'],
        'message': b['message'],
        'device_name': await _deviceName(),
      },
      what: 'login',
    );
    final token = done['session_token'] as String;
    final id = done['account_id'] as String;
    final stored = await _net.send('GET', '/v1/me/key-bundle', token: token);
    // Only a 404 means the account has no key yet. Any other answer (a busy server, a gateway
    // error) must never be taken for that: the core would make a new master key and lock the
    // account out of everything sealed under the real one (full review 2026-11-17).
    if (stored.status != 200 && stored.status != 404) {
      throw _fromStatus(stored, 'session');
    }
    final bundle = stored.status == 200 ? stored.body['bundle'] : null;
    final u = await _core('account_unlock', {
      'flow': a['flow'],
      'account_id': id,
      'bundle': bundle,
    });
    if (u['bundle'] != null) {
      await _ask(
        'PUT',
        '/v1/me/key-bundle',
        body: {'bundle': u['bundle']},
        token: token,
        ok: const {204},
        what: 'session',
      );
    }
    final me = await _ask('GET', '/v1/me', token: token, what: 'session');
    _noteSuspended(me);
    _keyOpen = true;
    _strongAt = DateTime.now();
    final before = _session;
    await _remember(
      AccountSession(
        token: token,
        accountId: id,
        username: name,
        recoverySet: me['recovery_set'] == true,
        confirmationSkipped:
            before != null &&
            before.accountId == id &&
            before.confirmationSkipped,
      ),
    );
  }

  /// What the device list calls this phone ("Galaxy A13").
  Future<String> _deviceName() async {
    try {
      return await _backend.deviceName();
    } on BackendError catch (e) {
      AppLog.add('device name', e);
      return '';
    }
  }

  Future<RecoveryOffer> _freshKey() async {
    final s = _session!;
    final k = await _core('account_recovery_new', {'account_id': s.accountId});
    return RecoveryOffer(
      text: k['text'] as String,
      bundle: k['bundle'] as String,
      check: k['check'] as String,
      stored: false,
    );
  }

  @override
  Future<RecoveryOffer> recover(
    String username,
    String recoveryText,
    String newPassword,
  ) async {
    final name = _name(username);
    final a = await _core('account_recover_begin', {
      'password': newPassword,
      'recovery_text': recoveryText,
    });
    final r = await _ask(
      'POST',
      '/v1/auth/recover/start',
      body: {'username': name, 'auth': a['auth'], 'message': a['message']},
      what: 'recover',
    );
    final f = await _core('account_recover_finish', {
      'flow': a['flow'],
      'username': name,
      'account_id': r['account_id'],
      'message': r['message'],
      'bundle': r['bundle'],
    });
    await _ask(
      'POST',
      '/v1/auth/recover/finish',
      body: {
        'recovery_id': r['recovery_id'],
        'message': f['message'],
        'key_bundle': f['key_bundle'],
        'recovery_bundle': f['recovery_bundle'],
        'recovery_check': f['recovery_check'],
      },
      ok: const {204},
      what: 'recover',
    );
    // Recovery signs every device out, so log in again with the new password.
    await _signIn(name, newPassword);
    return RecoveryOffer(text: f['recovery_text'] as String, stored: true);
  }

  @override
  Future<void> keepRecoveryKey(
    RecoveryOffer offer, {
    required bool confirmed,
  }) async {
    final s = _session;
    if (s == null) {
      throw AccountException(
        AccountProblem.signInAgain,
        'Sign in again to continue.',
      );
    }
    if (!offer.stored) {
      await _ask(
        'PUT',
        '/v1/me/recovery',
        body: {'bundle': offer.bundle, 'check': offer.check},
        token: s.token,
        ok: const {204},
        what: 'session',
      );
    }
    await _remember(
      s.copyWith(recoverySet: true, confirmationSkipped: !confirmed),
    );
  }

  @override
  Future<void> changePassword(String current, String next) async {
    final s = _session;
    if (s == null) {
      throw AccountException(
        AccountProblem.signInAgain,
        'Sign in again to continue.',
      );
    }
    // A fresh login proves the current password and is what the server requires for a change.
    await _signIn(s.username, current);
    final fresh = _session!;
    final a = await _core('account_register_begin', {'password': next});
    final r = await _ask(
      'POST',
      '/v1/me/password/start',
      body: {'message': a['message']},
      token: fresh.token,
      what: 'session',
    );
    final f = await _core('account_register_finish', {
      'flow': a['flow'],
      'username': fresh.username,
      'account_id': fresh.accountId,
      'message': r['message'],
    });
    await _ask(
      'POST',
      '/v1/me/password/finish',
      body: {'message': f['message'], 'key_bundle': f['key_bundle']},
      token: fresh.token,
      ok: const {204},
      what: 'session',
    );
  }

  @override
  Future<RecoveryOffer> newRecoveryKey(String password) async {
    final s = _session;
    if (s == null) {
      throw AccountException(
        AccountProblem.signInAgain,
        'Sign in again to continue.',
      );
    }
    await _signIn(s.username, password);
    return _freshKey();
  }

  AccountSession _signedIn() {
    final s = _session;
    if (s == null) {
      throw AccountException(
        AccountProblem.signInAgain,
        'Sign in again to continue.',
      );
    }
    return s;
  }

  @override
  Future<List<DeviceInfo>> devices() async {
    final s = _signedIn();
    final r = await _ask('GET', '/v1/devices', token: s.token, what: 'session');
    return [
      for (final d in (r['devices'] as List).cast<Map<String, dynamic>>())
        DeviceInfo(
          id: d['id'] as String,
          name: d['name'] as String,
          createdMs: (d['created_ms'] as num).toInt(),
          lastSeenMs: (d['last_seen_ms'] as num).toInt(),
          current: d['current'] == true,
          device: d['device'] as String?,
        ),
    ];
  }

  @override
  Future<void> revokeDevice(String id) async {
    final s = _signedIn();
    final r = await _net.send('DELETE', '/v1/devices/$id', token: s.token);
    if (r.status == 401) {
      throw _fromStatus(r, 'session');
    }
    if (r.status != 204 && r.status != 404) throw _fromStatus(r, 'devices');
  }

  @override
  Future<PairingHandle> startPairing() async {
    final name = await _deviceName();
    final b = await _core('account_pair_begin');
    // Tried twice: one dropped request on weak Wi-Fi should not stop the code from showing. An
    // unused pairing on the server just runs out.
    final r = await _againIfDropped(
      () => _ask(
        'POST',
        '/v1/pair/start',
        body: {'device_name': name, 'bundle': b['bundle']},
        what: 'pair',
      ),
      tries: 2,
    );
    // The core writes the code from the keys and secret it keeps under this flow.
    final qr = await _core('account_pair_qr', {
      'pair_id': r['pair_id'],
      'flow': b['flow'],
    });
    return PairingHandle(
      qrText: qr['text'] as String,
      pairId: r['pair_id'] as String,
      pollToken: r['poll_token'] as String,
      flow: (b['flow'] as num).toInt(),
      expiresMs: (r['expires_ms'] as num).toInt(),
    );
  }

  /// Runs [f] again, up to [tries] times in all, when its request does not get through.
  Future<T> _againIfDropped<T>(Future<T> Function() f, {int tries = 3}) async {
    for (var i = 1; ; i++) {
      try {
        return await f();
      } on AccountException catch (e) {
        if (e.problem != AccountProblem.offline || i >= tries) rethrow;
        AppLog.add('account retry', e);
        await Future<void>.delayed(pairPoll);
      }
    }
  }

  @override
  Future<bool> completePairing(PairingHandle h) async {
    // A poll that does not get through (a phone on weak Wi-Fi) is tried again until the code
    // runs out, instead of ending the pairing at the first dropped request.
    var dropped = false;
    while (true) {
      if (h.cancelled) return false;
      final ServerReply r;
      try {
        r = await _net.send(
          'GET',
          '/v1/pair/${h.pairId}/result',
          headers: {'x-pair-token': h.pollToken},
        );
      } on AccountException catch (e) {
        final over = DateTime.now().millisecondsSinceEpoch >= h.expiresMs;
        if (e.problem != AccountProblem.offline || over) rethrow;
        dropped = true;
        AppLog.add('pair poll', e);
        await Future<void>.delayed(pairPoll);
        continue;
      }
      if (r.status == 404 && dropped) {
        // The server hands out an approval once; if that reply was lost, the code is used up.
        throw AccountException(
          AccountProblem.pairingExpired,
          'This device lost its connection while the code was waiting, so the code no longer works. Show a new code.',
        );
      }
      if (r.status == 404) throw _fromStatus(r, 'pair');
      if (r.status != 200) throw _fromStatus(r, 'devices');
      switch (r.body['status']) {
        case 'denied':
          throw AccountException(
            AccountProblem.pairingDenied,
            'The other device did not approve this one.',
          );
        case 'approved':
          await _core('account_pair_finish', {
            'flow': h.flow,
            'account_id': r.body['account_id'],
            'pair_id': h.pairId,
            'eph_pub': r.body['eph_pub'],
            'pq_ct': r.body['pq_ct'],
            'sealed': r.body['sealed'],
          });
          final token = r.body['session_token'] as String;
          final me = await _againIfDropped(
            () => _ask('GET', '/v1/me', token: token, what: 'session'),
          );
          _noteSuspended(me);
          _keyOpen = true;
          _strongAt = DateTime.now();
          await _remember(
            AccountSession(
              token: token,
              accountId: r.body['account_id'] as String,
              username: r.body['username'] as String,
              recoverySet: me['recovery_set'] == true,
            ),
          );
          return true;
      }
      await Future<void>.delayed(pairPoll);
    }
  }

  @override
  Future<PairingRequest> inspectPairing(String qrText) async {
    final s = _signedIn();
    final parsed = await _core('account_pair_parse', {'text': qrText});
    final r = await _ask(
      'GET',
      '/v1/pair/${parsed['pair_id']}',
      token: s.token,
      what: 'pair',
    );
    return PairingRequest(
      pairId: parsed['pair_id'] as String,
      commitment: parsed['commitment'] as String,
      deviceName: r['device_name'] as String,
      bundle: r['bundle'] as String,
      secret: parsed['secret'] as String?,
    );
  }

  @override
  Future<void> approvePairing(PairingRequest request) async {
    final s = _signedIn();
    if (!_keyOpen) {
      throw AccountException(
        AccountProblem.signInAgain,
        'Enter your password to continue.',
      );
    }
    final a = await _core('account_pair_approve', {
      'account_id': s.accountId,
      'pair_id': request.pairId,
      'commitment': request.commitment,
      'secret': ?request.secret,
      'bundle': request.bundle,
    });
    await _ask(
      'POST',
      '/v1/pair/${request.pairId}/approve',
      body: {
        'eph_pub': a['eph_pub'],
        'pq_ct': a['pq_ct'],
        'sealed': a['sealed'],
      },
      token: s.token,
      ok: const {204},
      what: 'pair',
    );
  }

  @override
  Future<void> denyPairing(PairingRequest request) async {
    final s = _signedIn();
    await _ask(
      'POST',
      '/v1/pair/${request.pairId}/deny',
      token: s.token,
      ok: const {204},
      what: 'pair',
    );
  }

  @override
  Future<void> deleteAccount(String password) async {
    final s = _signedIn();
    // A login now proves the password, and the server only deletes after a recent one.
    await _signIn(s.username, password);
    final fresh = _session!;
    await _ask(
      'DELETE',
      '/v1/me',
      token: fresh.token,
      ok: const {204},
      what: 'session',
    );
    _keyOpen = false;
    _strongAt = null;
    await ledger?.forget(fresh.accountId);
    try {
      await _backend.accountStep('account_forget');
    } on BackendError catch (e) {
      AppLog.add('account forget', e);
    }
    await _remember(null);
  }

  @override
  Future<bool> recoveryMatches(String text, String typed) async {
    final r = await _core('account_recovery_matches', {
      'text': text,
      'typed': typed,
    });
    return r['same'] == true;
  }

  // ---- passkeys ----

  static final _cannotUnlock = AccountException(
    AccountProblem.passkeyCannotUnlock,
    'This password manager cannot unlock your data with a passkey, so it was not added. Use Google Password Manager, and delete the passkey it just made from the other password manager.',
  );

  Future<Map<String, dynamic>>? _features;

  /// The server's manifest, fetched once per app run (null when it could not be read).
  Future<Map<String, dynamic>> _manifest() => _features ??= () async {
    try {
      final r = await _net.send('GET', '/v1/manifest');
      if (r.status == 200) return r.body;
    } on AccountException catch (e) {
      AppLog.add('manifest', e);
    }
    _features = null;
    return const <String, dynamic>{};
  }();

  @override
  Future<bool> passkeysSupported() async {
    if (!await _backend.passkeySupported()) return false;
    return (await _manifest())['passkeys'] == true;
  }

  bool _mapsOpen = false;
  bool _mapsNeedAccount = false;

  @override
  bool get mapsOpen => _mapsOpen;

  @override
  bool get mapsNeedAccount => _mapsNeedAccount;

  @override
  Future<void> learnServer() async {
    final m = await _manifest();
    // An empty answer: the manifest could not be read, so nothing is known yet.
    final open = m['maps_open'] == true;
    final needAccount = m.isNotEmpty && !open;
    if (open != _mapsOpen || needAccount != _mapsNeedAccount) {
      _mapsOpen = open;
      _mapsNeedAccount = needAccount;
      notifyListeners();
    }
  }

  /// Runs one Credential Manager step, turning its failures into account problems.
  Future<String> _phonePasskey(Future<String> Function() step) async {
    try {
      return await step();
    } on PasskeyFailure catch (e) {
      switch (e.code) {
        case 'cancelled':
          throw AccountException(AccountProblem.passkeyCancelled, '');
        case 'none':
          throw AccountException(
            AccountProblem.passkeyMissing,
            'There is no Waypoint passkey on this phone. Sign in with your password, then add one under You, Settings, Account, Passkeys.',
          );
        case 'unsupported':
          throw AccountException(
            AccountProblem.passkeyMissing,
            'Passkeys need Android 9 or later.',
          );
      }
      AppLog.add('passkey', e.code);
      // Android's "not allowed": the sheet was closed, or no passkey of this phone's Google
      // account is for Waypoint.
      if (e.code.contains('NOT_ALLOWED')) {
        throw AccountException(
          AccountProblem.passkeyMissing,
          'No passkey was used. Your passkey is kept in the Google account you made it in; if this phone uses another Google account, sign in with your password or the code instead.',
        );
      }
      throw AccountException(
        AccountProblem.server,
        'The passkey did not work on this phone (${e.code}).',
      );
    }
  }

  @override
  Future<List<PasskeyInfo>> passkeys() async {
    final s = _needSession();
    final r = await _ask(
      'GET',
      '/v1/passkeys',
      token: s.token,
      what: 'session',
    );
    return [
      for (final p in (r['passkeys'] as List? ?? const []))
        PasskeyInfo.fromJson((p as Map).cast<String, dynamic>()),
    ];
  }

  AccountSession _needSession() {
    final s = _session;
    if (s == null) {
      throw AccountException(
        AccountProblem.signInAgain,
        'Sign in again to continue.',
      );
    }
    return s;
  }

  static String _randomChallenge() {
    final r = Random.secure();
    return base64Url
        .encode([for (var i = 0; i < 32; i++) r.nextInt(256)])
        .replaceAll('=', '');
  }

  @override
  Future<PasskeyInfo> addPasskey() async {
    final s = _needSession();
    if (!_keyOpen) {
      throw AccountException(
        AccountProblem.signInAgain,
        'Enter your password first, so the passkey can unlock your data.',
      );
    }
    final options = await _ask(
      'POST',
      '/v1/passkeys/options',
      body: const {},
      token: s.token,
      what: 'session',
    );
    final made = splitPasskeyAnswer(
      await _phonePasskey(() => _backend.passkeyCreate(jsonEncode(options))),
    );
    final id = '${made.credential['rawId'] ?? made.credential['id'] ?? ''}';
    var prf = made.prf;
    if (prf == null) {
      // Some password managers give the secret only when a passkey is used: use it once, here
      // on the phone (the challenge is ours and never sent), to get the secret.
      final use = splitPasskeyAnswer(
        await _phonePasskey(
          () => _backend.passkeyGet(
            jsonEncode({
              'challenge': _randomChallenge(),
              'rpId': (options['rp'] as Map?)?['id'],
              'allowCredentials': [
                {'type': 'public-key', 'id': id},
              ],
              'userVerification': 'required',
              'timeout': 120000,
              'extensions': options['extensions'],
            }),
          ),
        ),
      );
      prf = use.prf;
    }
    if (prf == null || id.isEmpty) throw _cannotUnlock;
    final sealed = await _core('account_passkey_wrap', {
      'account_id': s.accountId,
      'credential_id': id,
      'prf': prf,
    });
    final r = await _ask(
      'POST',
      '/v1/passkeys',
      body: {
        'credential': made.credential,
        'bundle': sealed['bundle'],
        'name': await _deviceName(),
      },
      token: s.token,
      what: 'passkey',
    );
    return PasskeyInfo.fromJson(r);
  }

  @override
  Future<void> removePasskey(String id) async {
    final s = _needSession();
    await _ask(
      'DELETE',
      '/v1/passkeys/${Uri.encodeComponent(id)}',
      token: s.token,
      ok: const {204, 404},
      what: 'session',
    );
  }

  @override
  Future<void> logInWithPasskey() async {
    final options = await _ask(
      'POST',
      '/v1/passkeys/login/start',
      body: const {},
      what: 'passkey',
    );
    final used = splitPasskeyAnswer(
      await _phonePasskey(() => _backend.passkeyGet(jsonEncode(options))),
    );
    final prf = used.prf;
    if (prf == null) throw _cannotUnlock;
    final done = await _ask(
      'POST',
      '/v1/passkeys/login/finish',
      body: {'credential': used.credential, 'device_name': await _deviceName()},
      what: 'passkey',
    );
    final token = done['session_token'] as String;
    final id = done['account_id'] as String;
    try {
      await _core('account_passkey_unlock', {
        'account_id': id,
        'credential_id': done['credential_id'],
        'bundle': done['bundle'],
        'prf': prf,
      });
    } on AccountException {
      // Signed in but locked is no use: end the new session on the server too.
      try {
        await _net.send('POST', '/v1/auth/logout', token: token);
      } on AccountException catch (e) {
        AppLog.add('account logout', e);
      }
      rethrow;
    }
    final me = await _ask('GET', '/v1/me', token: token, what: 'session');
    _noteSuspended(me);
    _keyOpen = true;
    _strongAt = DateTime.now();
    final before = _session;
    if (before != null && before.token != token) {
      try {
        await _net.send('POST', '/v1/auth/logout', token: before.token);
      } on AccountException catch (e) {
        AppLog.add('account logout', e);
      }
    }
    await _remember(
      AccountSession(
        token: token,
        accountId: id,
        username: '${done['username'] ?? me['username']}',
        recoverySet: me['recovery_set'] == true,
        confirmationSkipped:
            before != null &&
            before.accountId == id &&
            before.confirmationSkipped,
      ),
    );
  }

  @override
  Future<void> signOut() async {
    final s = _session;
    // While the keys are still open: this phone takes itself out of the ledger.
    final l = ledger;
    if (s != null && l != null) await l.leave(s);
    _strongAt = null;
    try {
      await _backend.accountStep('account_forget');
    } on BackendError catch (e) {
      AppLog.add('account forget', e);
    }
    _keyOpen = false;
    await _remember(null);
    if (s != null) {
      // The server forgets the session too, when it can be reached; the phone is signed out
      // either way.
      try {
        await _net.send('POST', '/v1/auth/logout', token: s.token);
      } on AccountException catch (e) {
        AppLog.add('account logout', e);
      }
    }
  }
}
