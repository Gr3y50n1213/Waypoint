import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/sync_service.dart';

/// A [SyncService] for screen tests: it only records what was asked.
class FakeSync extends SyncService {
  FakeSync({this.available = true});

  /// Accounts noted at sign-in (SyncService.noteAccount).
  final noted = <String>[];
  @override
  Future<void> noteAccount(String accountId) async => noted.add(accountId);

  @override
  final bool available;
  @override
  bool running = false;
  @override
  DateTime? lastSynced;
  @override
  String? problem;
  @override
  int skipped = 0;

  /// The places copy in the backup cannot be opened (Privacy zones shows the way out).
  @override
  bool placesBroken = false;
  @override
  bool placesReplaceable = true;

  /// What [replacePlaces] answers, and how often it was asked.
  bool replaceWorks = true;
  int replaceCalls = 0;
  @override
  Future<bool> replacePlaces() async {
    replaceCalls++;
    if (replaceWorks) placesBroken = false;
    notifyListeners();
    return replaceWorks;
  }

  int syncCalls = 0;
  int changedCalls = 0;

  void set({bool? running, DateTime? last, String? problem, int? skipped}) {
    if (running != null) this.running = running;
    lastSynced = last ?? lastSynced;
    this.problem = problem;
    if (skipped != null) this.skipped = skipped;
    notifyListeners();
  }

  @override
  Future<void> restore() async {}

  @override
  Future<void> syncNow() async {
    syncCalls++;
    final h = hold;
    if (h != null) await h;
  }

  /// Set to keep a backup running until it completes.
  Future<void>? hold;

  @override
  void changed() => changedCalls++;
}

/// Answers the server calls a sync makes from a function, so a test can script the other side.
class ScriptedServer implements AccountTransport {
  ScriptedServer(this.reply);
  final ServerReply Function(
    String method,
    String path,
    Map<String, Object?>? body,
  )
  reply;
  final calls = <String>[];
  Object? failWith;

  @override
  Future<ServerReply> send(
    String method,
    String path, {
    Map<String, Object?>? body,
    String? token,
    Map<String, String>? headers,
  }) async {
    calls.add('$method $path');
    final f = failWith;
    if (f != null) throw f;
    return reply(method, path, body);
  }
}
