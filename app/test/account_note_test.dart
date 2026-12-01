import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/deps.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';
import 'support/fake_sync.dart';
import 'sync_service_test.dart' show make;

/// Independent review 2026-11-25 (C2): whose the phone's items are is noted the moment an
/// account signs in, not at its first sync, which can come much later when offline.
void main() {
  test('signing in notes the account at once, once', () async {
    final a = FakeAccount();
    final s = FakeSync();
    final d = AppDeps(backend: FakeBackend(), account: a, sync: s);
    await d.init();
    await a.logIn('maria', 'a long password');
    expect(s.noted, ['acc']);
    a.notifyListeners();
    expect(s.noted, ['acc'], reason: 'not again for the same account');
  });

  test('noting the account is one local step, with no network', () async {
    final server = ScriptedServer(
      (m, p, b) => throw StateError('no network: $m $p'),
    );
    final t = make(server);
    await t.sync.noteAccount('acc1');
    expect(t.core.calls, ['sync_begin']);
    expect(t.core.args['sync_begin']?['account_id'], 'acc1');
    expect(server.calls, isEmpty);
  });
}
