import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/ledger_join.dart';

import 'support/fake_backend.dart';

/// Answers by "METHOD path"; anything not set is a 404.
class _Net implements AccountTransport {
  final replies = <String, ServerReply>{};
  final calls = <String>[];
  final bodies = <String, Map<String, Object?>?>{};

  @override
  Future<ServerReply> send(
    String method,
    String path, {
    Map<String, Object?>? body,
    String? token,
    Map<String, String>? headers,
  }) async {
    final call = '$method $path';
    calls.add(call);
    bodies[call] = body;
    return replies[call] ?? const ServerReply(404, {});
  }
}

const _session = AccountSession(token: 'T', accountId: 'acc1', username: 'maria');

/// The Rust core's ledger steps, answered by the test: [entries] and [thisDevice] are what
/// the check finds; [nodeChanged] makes the pinned node key differ.
class _Core {
  int entries = 0;
  bool thisDevice = false;
  bool nodeChanged = false;
  bool full = false;
  bool lastDevice = false;
  String? otherFails;
  List<String> others = [];
  final removed = <String>[];

  Map<String, dynamic> call(String method, Map<String, Object?> args) {
    switch (method) {
      case 'account_device_new':
        return {'sealed': 'SEALED', 'device': 'DEV'};
      case 'account_device_open':
        expect(args['sealed'], 'SEALED');
        return {'device': 'DEV'};
      case 'account_ledger_node':
        if (nodeChanged && (args['pinned'] as String).isNotEmpty) {
          throw BackendError('ledger_node_changed');
        }
        return {'fingerprint': 'NODEFP'};
      case 'account_ledger_check':
        return {
          'entries': entries,
          'pending': 0,
          'deleted': false,
          'this_device': thisDevice,
          'devices': thisDevice ? 1 : 0,
          'full': full,
          'head': 'HEAD$entries',
          'size': entries,
          'device_list': [
            if (thisDevice) {'device': 'MINEFP', 'code': 'AAAA', 'since_day': 20405, 'this': true},
            for (final o in others) {'device': o, 'code': 'BBBB', 'since_day': 20400, 'this': false},
          ],
        };
      case 'account_ledger_remove_device':
        removed.add(args['device'] as String);
        return {'entry': 'REMOVE'};
      case 'account_ledger_create':
        expect(args['proof'], 'PROOF');
        expect(args['name_key'], 'NAMEKEY');
        return {'entry': 'FIRST'};
      case 'account_ledger_add_device':
        return {'entry': 'BARE'};
      case 'account_ledger_add_device_finish':
        expect(args['signature'], 'NODESIG');
        return {'entry': 'WHOLE'};
      case 'account_device_sign':
        return {'signature': 'DEVSIG', 'device': 'DEV'};
      case 'account_ledger_leave':
        return {'entry': lastDevice ? null : 'LEAVE'};
      case 'account_ledger_check_other':
        final f = otherFails;
        if (f != null) throw BackendError(f);
        expect(args['public'], 'THEIRKEY');
        expect(args['proof'], 'IVOPROOF');
        return {'status': 'mismatch', 'pending': 0};
    }
    throw BackendError('unknown $method');
  }
}

void main() {
  late FakeBackend b;
  late _Net net;
  late _Core core;
  late LedgerJoin ledger;

  setUp(() {
    b = FakeBackend();
    net = _Net();
    core = _Core();
    b.accountHandler = core.call;
    ledger = LedgerJoin(b, net, 'example.org');
    net.replies['GET /v1/ledger/head'] = const ServerReply(200, {
      'head': 'H',
      'name_key': 'NAMEKEY',
      'node': 'NODE',
    });
    net.replies['GET /v1/ledger/accounts/acc1'] = const ServerReply(200, {
      'size': 0,
      'head': 'H',
      'entries': [],
    });
    net.replies['GET /v1/names/maria'] = const ServerReply(200, {
      'label': 'L',
      'proof': 'PROOF',
    });
    net.replies['POST /v1/ledger/entries'] = const ServerReply(200, {'index': 0});
  });

  test('the first time, the phone makes its key, pins the node and writes the first entry', () async {
    await ledger.run(_session, fresh: false);
    expect(ledger.lastProblem, isNull);
    expect(b.prefs['ledger.device.acc1'], 'SEALED');
    expect(b.prefs['ledger.node.example.org'], 'NODEFP');
    expect(net.bodies['POST /v1/ledger/entries'], {'entry': 'FIRST'});
    expect(b.accountSteps, contains('account_ledger_create'));
    // What was checked is kept for next time.
    expect(b.prefs['ledger.known.acc1'], '0');
    expect(b.prefs.containsKey('ledger.head.acc1'), isTrue);
  });

  test('a phone not in the ledger waits for a password sign-in, then joins with the co-signature', () async {
    core.entries = 2;
    await ledger.run(_session, fresh: false);
    expect(net.calls, isNot(contains('POST /v1/ledger/cosign')));
    expect(net.calls, isNot(contains('POST /v1/ledger/entries')));

    net.replies['POST /v1/ledger/cosign'] = const ServerReply(200, {
      'node': 'NODEFP',
      'signature': 'NODESIG',
    });
    await ledger.run(_session, fresh: true);
    expect(ledger.lastProblem, isNull);
    expect(net.bodies['POST /v1/ledger/cosign'], {'entry': 'BARE'});
    expect(net.bodies['POST /v1/ledger/entries'], {'entry': 'WHOLE'});
    // The key made the first time is opened, not made again.
    expect(b.accountSteps.where((m) => m == 'account_device_new').length, 1);
  });

  test('a full account is not asked to co-sign', () async {
    core.entries = 10;
    core.full = true;
    await ledger.run(_session, fresh: true);
    expect(net.calls, isNot(contains('POST /v1/ledger/cosign')));
  });

  test('after a password sign-in, a phone in the ledger proves its key again', () async {
    core.entries = 1;
    core.thisDevice = true;
    net.replies['POST /v1/auth/device/start'] = const ServerReply(200, {
      'login_id': 'LID',
      'challenge': 'CH',
    });
    net.replies['POST /v1/auth/device/trust'] = const ServerReply(204, {});
    await ledger.run(_session, fresh: true);
    expect(ledger.lastProblem, isNull);
    expect(net.bodies['POST /v1/auth/device/trust'], {'login_id': 'LID', 'signature': 'DEVSIG'});
    expect(net.calls, isNot(contains('POST /v1/ledger/entries')));
  });

  test('a node showing another key stops everything and is noted', () async {
    await ledger.run(_session, fresh: false);
    core.nodeChanged = true;
    net.calls.clear();
    await ledger.run(_session, fresh: true);
    expect(ledger.lastProblem, 'ledger_node_changed');
    expect(net.calls, ['GET /v1/ledger/head']);
    expect(ledger.doesNotCheckOut, isTrue, reason: 'Linked devices warns');
  });

  test('the check keeps the record for Linked devices, and out of reach is not wrong', () async {
    core.entries = 2;
    core.thisDevice = true;
    core.others = ['OTHERFP'];
    await ledger.run(_session, fresh: false);
    final r = ledger.record!;
    expect(r.devices.map((d) => (d.device, d.isThis)), [('MINEFP', true), ('OTHERFP', false)]);
    expect(r.byKey('OTHERFP')!.since, DateTime.utc(2025, 11, 8));
    expect(ledger.doesNotCheckOut, isFalse);
    net.replies.remove('GET /v1/ledger/head');
    await ledger.run(_session, fresh: false);
    expect(ledger.lastProblem, isNotNull);
    expect(ledger.doesNotCheckOut, isFalse, reason: 'a server out of reach is not a bad record');
  });

  test('removing another device sends the signed entry; the server may want the password first', () async {
    core.entries = 2;
    core.thisDevice = true;
    core.others = ['OTHERFP'];
    await ledger.run(_session, fresh: false);
    net.replies['POST /v1/ledger/entries'] = const ServerReply(403, {});
    await expectLater(
      ledger.removeDevice(_session, 'OTHERFP'),
      throwsA(isA<AccountException>().having((e) => e.problem, 'problem', AccountProblem.freshLogin)),
    );
    net.replies['POST /v1/ledger/entries'] = const ServerReply(200, {'index': 3});
    await ledger.removeDevice(_session, 'OTHERFP');
    expect(core.removed, ['OTHERFP', 'OTHERFP']);
    expect(net.bodies['POST /v1/ledger/entries'], {'entry': 'REMOVE'});
  });

  test('signing out takes this phone out and forgets its key', () async {
    await ledger.run(_session, fresh: false);
    core.entries = 2;
    core.thisDevice = true;
    net.calls.clear();
    await ledger.leave(_session);
    expect(net.bodies['POST /v1/ledger/entries'], {'entry': 'LEAVE'});
    expect(b.prefs['ledger.device.acc1'], '');
    expect(b.prefs['ledger.head.acc1'], '');
  });

  test('the last device stays in the ledger, but its key is forgotten', () async {
    await ledger.run(_session, fresh: false);
    core.entries = 1;
    core.thisDevice = true;
    core.lastDevice = true;
    net.calls.clear();
    await ledger.leave(_session);
    expect(net.calls, isNot(contains('POST /v1/ledger/entries')));
    expect(b.prefs['ledger.device.acc1'], '');
  });

  test('keys of another person are checked against their entries and their name', () async {
    net.replies['GET /v1/ledger/accounts/acc2'] = const ServerReply(200, {
      'size': 3,
      'head': 'H',
      'entries': [],
    });
    net.replies['GET /v1/names/ivo'] = const ServerReply(200, {'proof': 'IVOPROOF'});
    final status = await ledger.checkOther(
      _session,
      username: 'ivo',
      accountId: 'acc2',
      public: 'THEIRKEY',
    );
    expect(status, 'mismatch');
    // A record that does not check out proves the server wrong: a mismatch, not unknown.
    core.otherFails = 'ledger_bad_head';
    expect(
      await ledger.checkOther(_session, username: 'ivo', accountId: 'acc2', public: 'THEIRKEY'),
      'mismatch',
    );
    core.otherFails = null;
    // Offline, it is simply not known.
    net.replies.clear();
    expect(
      await ledger.checkOther(_session, username: 'ivo', accountId: 'acc2', public: 'THEIRKEY'),
      'unknown',
    );
  });

  test('signing out with no server still forgets the key', () async {
    await ledger.run(_session, fresh: false);
    net.replies.clear();
    await ledger.leave(_session);
    expect(b.prefs['ledger.device.acc1'], '');
  });
}
