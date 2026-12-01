import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/account_screens.dart' show agoText;
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/format.dart';
import 'package:waypoint_app/sync_service.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';
import 'support/fake_sync.dart';

const idA = '00112233445566778899aabbccddeeff';
const idB = 'ffeeddccbbaa99887766554433221100';

ServerReply ok(Map<String, dynamic> body) => ServerReply(200, body);

/// A phone's core, scripted: what is waiting to go up, and what each remote change decides.
class ScriptedCore {
  List<Map<String, Object?>> uploads = [];
  List<Map<String, Object?>> deletes = [];
  String Function(Map<String, Object?> item) decide = (_) => 'skip';
  int cursor = 0;
  final calls = <String>[];
  final args = <String, Map<String, Object?>>{};
  Map<String, Object?>? lastApply;
  BackendError? applyError;

  /// What signing fails with (`no_identity` while the identity keys are not open).
  BackendError? signError;

  Map<String, dynamic> handle(String method, Map<String, Object?> args) {
    calls.add(method);
    this.args[method] = args;
    switch (method) {
      case 'sync_begin':
        return {'cursor': cursor};
      case 'sync_set_cursor':
        cursor = args['cursor'] as int;
        return {};
      case 'sync_pending':
        final u = uploads, d = deletes;
        uploads = [];
        deletes = [];
        return {'uploads': u, 'deletes': d};
      case 'sync_pack':
        final e = signError;
        if (e != null) throw e;
        return {
          'wrapped_key': 'wk',
          'data': 'dd',
          'hash': 'h${args['id']}',
          'counter': 4,
        };
      case 'sync_tombstone':
        final e = signError;
        if (e != null) throw e;
        return {'tombstone': 'T${args['id']}', 'counter': 7};
      case 'sync_uploaded':
      case 'sync_deleted':
      case 'sync_forget_health':
      case 'sync_health_cycle':
      case 'sync_clash':
      case 'sync_places_take_over':
        return {};
      case 'sync_places_can_take_over':
        return {'ok': true};
      case 'sync_decide':
        return {'action': decide(args)};
      case 'sync_apply':
        final e = applyError;
        if (e != null) throw e;
        lastApply = args;
        return {};
    }
    throw BackendError('unexpected $method');
  }
}

({
  ServerSyncService sync,
  FakeBackend backend,
  ScriptedCore core,
  FakeAccount account,
})
make(
  ScriptedServer server, {
  FakeAccount? account,
  DateTime Function()? now,
  Duration retryFirst = const Duration(minutes: 10),
}) {
  final core = ScriptedCore();
  final backend = FakeBackend()..syncHandler = core.handle;
  final acc =
      account ??
      FakeAccount(
        session: const AccountSession(
          token: 'tok',
          accountId: 'acc',
          username: 'maria',
        ),
      );
  final sync = ServerSyncService(
    backend,
    server,
    acc,
    wait: const Duration(milliseconds: 20),
    retryFirst: retryFirst,
    now: now,
  );
  return (sync: sync, backend: backend, core: core, account: acc);
}

ScriptedServer emptyServer() => ScriptedServer((m, p, b) {
  if (m == 'GET' && p.startsWith('/v1/blobs?since=')) {
    return ok({'items': [], 'next': 0, 'more': false});
  }
  return const ServerReply(404, {});
});

void main() {
  // Health data goes up only after a yes (docs/health-data.md).
  group('health data', () {
    ScriptedServer server(List<String> log, {int choice = 200, int put = 200}) =>
        ScriptedServer((m, p, b) {
          if (p == '/v1/backup/health') {
            log.add('$m $p ${b?['on']}');
            return ServerReply(choice, {'on': b?['on']});
          }
          if (m == 'PUT') {
            return put == 403
                ? const ServerReply(403, {'error': ServerSyncService.healthOff})
                : ok({'seq': 3});
          }
          return ok({'items': [], 'next': 0, 'more': false});
        });

    test('not asked yet: nothing of it is offered, and the server is not told anything', () async {
      final log = <String>[];
      final t = make(server(log))..sync.settings = Settings();
      await t.sync.syncNow();
      expect(t.core.args['sync_pending'], {'health': false});
      expect(log, isEmpty);
    });

    test('a yes is told to the server first, then everything goes up again as new', () async {
      final log = <String>[];
      final st = Settings()..healthBackup = true;
      expect(st.healthBackupSent, isFalse);
      final t = make(server(log))..sync.settings = st;
      await t.sync.syncNow();
      expect(log, ['PUT /v1/backup/health true']);
      expect(t.core.calls.indexOf('sync_forget_health'), lessThan(t.core.calls.indexOf('sync_pending')));
      expect(t.core.args['sync_pending'], {'health': true});
      expect(st.healthBackupSent, isTrue);
      // Told once.
      await t.sync.syncNow();
      expect(log, hasLength(1));
    });

    test('a no is told to the server, and nothing of it goes up', () async {
      final log = <String>[];
      final st = Settings()..healthBackup = false;
      final t = make(server(log))..sync.settings = st;
      await t.sync.syncNow();
      expect(log, ['PUT /v1/backup/health false']);
      expect(t.core.calls, contains('sync_forget_health'));
      expect(t.core.args['sync_pending'], {'health': false});
    });

    test('a choice the server did not get is sent again next time', () async {
      final log = <String>[];
      final st = Settings()..healthBackup = false;
      final t = make(server(log, choice: 500))..sync.settings = st;
      await t.sync.syncNow();
      expect(t.sync.problem, isNotNull);
      expect(st.healthBackupSent, isFalse);
      expect(t.core.calls, isNot(contains('sync_forget_health')));
    });

    test('said no on another phone: this one stops too and forgets what it sent', () async {
      final log = <String>[];
      final st = Settings()
        ..healthBackup = true
        ..healthBackupSent = true;
      final t = make(server(log, put: 403))..sync.settings = st;
      t.core.uploads = [
        {'kind': 'activity', 'id': idA, 'base_seq': 2},
      ];
      await t.sync.syncNow();
      expect(t.sync.problem, isNull);
      expect(st.healthBackup, isFalse);
      expect(st.healthBackupSent, isTrue);
      expect(t.core.calls, contains('sync_forget_health'));
    });
  });

  group('a sync run', () {
    test('the places list is marked pulled after the first pull, before anything is sent (ADR 0032)', () async {
      final s = emptyServer();
      final t = make(s);
      final order = <String>[];
      t.sync.onPlacesPulled = () async => order.add('pulled after ${t.core.calls.last}');
      await t.sync.syncNow();
      expect(order, [
        'pulled after sync_set_cursor',
        'pulled after sync_set_cursor',
      ], reason: 'after the first pull, and again after the last (review L11)');
      expect(t.sync.placesCurrent, isTrue);
      expect(t.core.calls.indexOf('sync_pending'), greaterThan(t.core.calls.indexOf('sync_set_cursor')));
    });

    test('with nothing to do asks the server what changed, twice, and sends nothing', () async {
      final s = emptyServer();
      final t = make(s);
      await t.sync.syncNow();
      expect(s.calls, ['GET /v1/blobs?since=0', 'GET /v1/blobs?since=0']);
      expect(
        t.core.calls,
        containsAllInOrder(['sync_begin', 'sync_set_cursor', 'sync_pending']),
      );
      expect(t.sync.problem, isNull);
      expect(t.sync.lastSynced, isNotNull);
      expect(t.sync.running, isFalse);
    });

    test('uploads what is waiting with the version it replaces and records the answer', () async {
      final server = ScriptedServer((m, p, b) {
        if (m == 'PUT') return ok({'seq': 7});
        return ok({'items': [], 'next': 0, 'more': false});
      });
      final t = make(server);
      t.core.uploads = [
        {'kind': 'activity', 'id': idA, 'base_seq': 0},
        {'kind': 'route', 'id': idB, 'base_seq': 3},
      ];
      var sent = <Map<String, Object?>?>[];
      final inner = server.reply;
      final spy = ScriptedServer((m, p, b) {
        if (m == 'PUT') sent.add(b);
        return inner(m, p, b);
      });
      final t2 = make(spy)..core.uploads = t.core.uploads;
      await t2.sync.syncNow();
      expect(sent.map((b) => b!['base_seq']), [0, 3]);
      expect(sent.first, {
        'kind': 'activity',
        'wrapped_key': 'wk',
        'data': 'dd',
        'base_seq': 0,
      });
      expect(t2.core.calls.where((c) => c == 'sync_uploaded').length, 2);
      expect(t2.sync.skipped, 0);
    });

    test('downloads what the core says to download and applies it', () async {
      final server = ScriptedServer((m, p, b) {
        if (p.startsWith('/v1/blobs?since=')) {
          return ok({
            'items': [
              {
                'id': idA,
                'kind': 'activity',
                'seq': 4,
                'size': 10,
                'deleted': false,
              },
              {
                'id': idB,
                'kind': 'route',
                'seq': 5,
                'size': 10,
                'deleted': false,
              },
            ],
            'next': 5,
            'more': false,
          });
        }
        return ok({
          'kind': 'activity',
          'seq': 4,
          'wrapped_key': 'wk',
          'data': 'dd',
        });
      });
      final t = make(server);
      t.core.decide = (i) => i['id'] == idA ? 'download' : 'skip';
      await t.sync.syncNow();
      expect(
        server.calls.where((c) => c == 'GET /v1/blobs/$idA').length,
        greaterThanOrEqualTo(1),
      );
      expect(server.calls, isNot(contains('GET /v1/blobs/$idB')));
      expect(t.core.lastApply!['id'], idA);
      expect(t.core.cursor, 5);
    });

    test(
      'tells the app when it changed what is on this phone, and only then',
      () async {
        var told = 0;
        final server = ScriptedServer((m, p, b) {
          if (p.startsWith('/v1/blobs?since=')) {
            return ok({
              'items': [
                {
                  'id': idA,
                  'kind': 'activity',
                  'seq': 4,
                  'size': 10,
                  'deleted': false,
                },
              ],
              'next': 4,
              'more': false,
            });
          }
          return ok({
            'kind': 'activity',
            'seq': 4,
            'wrapped_key': 'wk',
            'data': 'dd',
          });
        });
        final t = make(server);
        t.sync.onDataChanged = () => told++;
        t.core.decide = (_) => 'download';
        await t.sync.syncNow();
        expect(told, 1);

        final quiet = make(emptyServer());
        quiet.sync.onDataChanged = () => told++;
        await quiet.sync.syncNow();
        expect(told, 1, reason: 'nothing changed here, so nothing to refresh');

        final deleted = make(emptyServer());
        deleted.sync.onDataChanged = () => told++;
        deleted.core.decide = (_) => 'delete_local';
        final server2 = ScriptedServer(
          (m, p, b) => ok({
            'items': [
              {
                'id': idA,
                'kind': 'activity',
                'seq': 5,
                'size': 0,
                'deleted': true,
              },
            ],
            'next': 5,
            'more': false,
          }),
        );
        final d = make(server2);
        d.sync.onDataChanged = () => told++;
        d.core.decide = (_) => 'delete_local';
        await d.sync.syncNow();
        expect(
          told,
          2,
          reason: 'a deletion made here by a sync also refreshes',
        );
      },
    );

    test('keeps asking while the server says there is more', () async {
      var page = 0;
      final server = ScriptedServer((m, p, b) {
        page++;
        return ok({'items': [], 'next': page, 'more': page < 3});
      });
      final t = make(server);
      await t.sync.syncNow();
      expect(server.calls.take(3), [
        'GET /v1/blobs?since=0',
        'GET /v1/blobs?since=1',
        'GET /v1/blobs?since=2',
      ]);
    });

    test('sends deletions and records them even when the server never had the item', () async {
      final server = ScriptedServer((m, p, b) {
        if (m == 'DELETE') {
          return p.endsWith(idA) ? ok({'seq': 9}) : const ServerReply(404, {});
        }
        return ok({'items': [], 'next': 0, 'more': false});
      });
      final t = make(server);
      t.core.deletes = [
        {'kind': 'activity', 'id': idA},
        {'kind': 'activity', 'id': idB},
      ];
      await t.sync.syncNow();
      expect(t.core.calls.where((c) => c == 'sync_deleted').length, 2);
      expect(t.sync.problem, isNull);
    });

    test(
      'a clash is settled by one more round that sends this phone\'s version',
      () async {
        var puts = 0;
        final server = ScriptedServer((m, p, b) {
          if (m == 'PUT') {
            return ++puts == 1 ? const ServerReply(409, {}) : ok({'seq': 12});
          }
          return ok({'items': [], 'next': 0, 'more': false});
        });
        final t = make(server);
        var pending = 0;
        final real = t.backend.syncHandler!;
        t.backend.syncHandler = (m, a) {
          if (m == 'sync_pending') {
            pending++;
            // Both rounds find the item waiting, as the core would after noting the clash.
            return {
              'uploads': pending <= 2
                  ? [
                      {'kind': 'activity', 'id': idA, 'base_seq': pending},
                    ]
                  : [],
              'deletes': [],
            };
          }
          return real(m, a);
        };
        await t.sync.syncNow();
        expect(puts, 2);
        expect(t.sync.problem, isNull);
      },
    );

    test(
      'an item over the storage limit is skipped and the rest still go',
      () async {
        final server = ScriptedServer((m, p, b) {
          if (m == 'PUT') {
            return p.endsWith(idA)
                ? const ServerReply(413, {})
                : ok({'seq': 2});
          }
          return ok({'items': [], 'next': 0, 'more': false});
        });
        final t = make(server);
        t.core.uploads = [
          {'kind': 'activity', 'id': idA, 'base_seq': 0},
          {'kind': 'activity', 'id': idB, 'base_seq': 0},
        ];
        await t.sync.syncNow();
        expect(t.sync.skipped, 1);
        expect(t.core.calls.where((c) => c == 'sync_uploaded').length, 1);
        expect(t.sync.problem, isNull);
      },
    );

    test(
      'an item set aside is decided again when it comes: an edit made here meanwhile wins',
      () async {
        // Independent review 2026-11-25 (A3): the retry applied it without the conflict check.
        var bad = true;
        final server = ScriptedServer((m, p, b) {
          if (p.startsWith('/v1/blobs?since=')) {
            return ok({
              'items': [
                if (int.parse(p.split('=').last) < 1)
                  {
                    'id': idB,
                    'kind': 'activity',
                    'seq': 6,
                    'size': 1,
                    'deleted': false,
                  },
              ],
              'next': 1,
              'more': false,
            });
          }
          if (p == '/v1/blobs/$idB' && bad) {
            throw AccountException(
              AccountProblem.offline,
              'Could not reach the server.',
            );
          }
          return ok({
            'kind': 'activity',
            'seq': 6,
            'counter': 3,
            'wrapped_key': 'wk',
            'data': 'dd',
          });
        });
        final t = make(server);
        final applied = <String>[];
        t.core.decide = (_) => 'download';
        final inner = t.backend.syncHandler!;
        t.backend.syncHandler = (m, a) {
          if (m == 'sync_apply') applied.add(a['id'] as String);
          return inner(m, a);
        };
        await t.sync.syncNow();
        expect(applied, isEmpty, reason: 'set aside');
        // Meanwhile it is renamed on this phone: the core now says to keep it.
        t.core.decide = (i) => i['id'] == idB ? 'keep_local' : 'download';
        bad = false;
        await t.sync.syncNow();
        expect(applied, isEmpty, reason: 'the edit here is not overwritten');
        expect(t.core.args['sync_decide']?['seq'], 6, reason: 'decided on what came down');
        expect(t.core.args['sync_decide']?['counter'], 3);
        expect(t.sync.problem, isNull);
      },
    );

    test(
      'a places list that does not come down or go up is not counted as up to date (review M2)',
      () async {
        var down = false, up = false;
        final server = ScriptedServer((m, p, b) {
          if (p.startsWith('/v1/blobs?since=')) {
            final since = int.parse(p.split('=').last);
            return ok({
              'items': [
                if (since < 1)
                  {
                    'id': placesItemId,
                    'kind': 'places',
                    'seq': 1,
                    'size': 1,
                    'deleted': false,
                  },
              ],
              'next': 1,
              'more': false,
            });
          }
          if (p == '/v1/blobs/$placesItemId' && m == 'GET' && !down) {
            throw AccountException(AccountProblem.offline, 'Could not reach the server.');
          }
          if (m == 'PUT') return up ? ok({'seq': 2}) : const ServerReply(413, {});
          return ok({'kind': 'places', 'seq': 1, 'wrapped_key': 'wk', 'data': 'dd'});
        });
        final t = make(server);
        t.core.decide = (_) => 'download';
        var pulled = 0;
        t.sync.onPlacesPulled = () async => pulled++;
        await t.sync.syncNow();
        expect(t.sync.problem, isNull);
        expect(pulled, 0, reason: 'set aside: not pulled');
        expect(t.sync.placesCurrent, isFalse);

        // It comes down, but its upload is refused: still not up to date.
        down = true;
        t.core.uploads = [
          {'kind': 'places', 'id': placesItemId, 'base_seq': 1},
        ];
        await t.sync.syncNow();
        expect(pulled, greaterThan(0));
        expect(t.sync.placesCurrent, isFalse);

        up = true;
        await t.sync.syncNow();
        expect(t.sync.placesCurrent, isTrue);
      },
    );

    test(
      'a places list that will not open stays held on later runs, and one always refused as changed elsewhere is not sent (second review, high 1)',
      () async {
        final server = ScriptedServer((m, p, b) {
          if (p.startsWith('/v1/blobs?since=')) {
            final since = int.parse(p.split('=').last);
            return ok({
              'items': [
                if (since < 1)
                  {'id': placesItemId, 'kind': 'places', 'seq': 1, 'size': 1, 'deleted': false},
              ],
              'next': 1,
              'more': false,
            });
          }
          if (m == 'PUT') return const ServerReply(409, {});
          return ok({'kind': 'places', 'seq': 1, 'wrapped_key': 'wk', 'data': 'dd'});
        });
        final t = make(server);
        t.core.decide = (_) => 'download';
        final inner = t.backend.syncHandler!;
        var opens = false;
        t.backend.syncHandler = (m, a) {
          if (m == 'sync_apply' && a['id'] == placesItemId && !opens) {
            throw BackendError('Something went wrong.', detail: 'blob_unreadable');
          }
          return inner(m, a);
        };
        await t.sync.syncNow();
        expect(t.sync.placesCurrent, isFalse);
        await t.sync.syncNow();
        expect(t.sync.placesCurrent, isFalse, reason: 'still held: the cursor moved past it');
        // It opens now, but every upload of the list is refused as changed elsewhere.
        opens = true;
        t.core.uploads = [
          {'kind': 'places', 'id': placesItemId, 'base_seq': 0},
        ];
        await t.sync.syncNow();
        expect(t.sync.placesCurrent, isFalse, reason: 'never sent');
      },
    );

    test(
      'one item that will not come down is set aside, the rest come down, and it comes later',
      () async {
        const idC = '0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f';
        var bad = true;
        final server = ScriptedServer((m, p, b) {
          if (p.startsWith('/v1/blobs?since=')) {
            final since = int.parse(p.split('=').last);
            return ok({
              'items': [
                if (since < 3)
                  for (final (i, id) in [idA, idB, idC].indexed)
                    {
                      'id': id,
                      'kind': 'activity',
                      'seq': i + 1,
                      'size': 1,
                      'deleted': false,
                    },
              ],
              'next': 3,
              'more': false,
            });
          }
          if (p == '/v1/blobs/$idB' && bad) {
            // Too large for this phone's link, say: the transport gives up on it.
            throw AccountException(
              AccountProblem.offline,
              'Could not reach the server.',
            );
          }
          return ok({
            'kind': 'activity',
            'seq': 1,
            'wrapped_key': 'wk',
            'data': 'dd',
          });
        });
        final t = make(server);
        final applied = <String>[];
        t.core.decide = (_) => 'download';
        final inner = t.backend.syncHandler!;
        t.backend.syncHandler = (m, a) {
          if (m == 'sync_apply') applied.add(a['id'] as String);
          return inner(m, a);
        };
        await t.sync.syncNow();
        expect(t.sync.problem, isNull);
        expect(applied.toSet(), {idA, idC});
        expect(t.sync.skipped, greaterThanOrEqualTo(1));
        expect(t.core.cursor, 3, reason: 'the restore moved past it');

        // The next run tries it again first, and it comes down.
        bad = false;
        await t.sync.syncNow();
        expect(applied, contains(idB));
        expect(t.sync.skipped, 0);
        expect(t.sync.problem, isNull);
        // Nothing is left set aside.
        applied.clear();
        await t.sync.syncNow();
        expect(applied, isEmpty);
      },
    );

    test('items failing one after another stop the run (the server or the link)', () async {
      final server = ScriptedServer((m, p, b) {
        if (p.startsWith('/v1/blobs?since=')) {
          return ok({
            'items': [
              for (var i = 0; i < 5; i++)
                {
                  'id': '$i'.padLeft(32, '0'),
                  'kind': 'activity',
                  'seq': i + 1,
                  'size': 1,
                  'deleted': false,
                },
            ],
            'next': 5,
            'more': false,
          });
        }
        throw AccountException(
          AccountProblem.offline,
          'Could not reach the server.',
        );
      });
      final t = make(server);
      t.core.decide = (_) => 'download';
      await t.sync.syncNow();
      expect(t.sync.problem, isNotNull);
      expect(t.core.cursor, 0, reason: 'nothing was passed over');
      expect(
        server.calls.where((c) => c.startsWith('GET /v1/blobs/')).length,
        3,
      );
    });

    test('a blob that cannot be opened is skipped, not fatal', () async {
      final server = ScriptedServer((m, p, b) {
        if (p.startsWith('/v1/blobs?since=')) {
          return ok({
            'items': [
              {
                'id': idA,
                'kind': 'activity',
                'seq': 1,
                'size': 1,
                'deleted': false,
              },
            ],
            'next': 1,
            'more': false,
          });
        }
        return ok({
          'kind': 'activity',
          'seq': 1,
          'wrapped_key': 'wk',
          'data': 'dd',
        });
      });
      final t = make(server);
      t.core.decide = (_) => 'download';
      t.core.applyError = coreError('blob_unreadable');
      await t.sync.syncNow();
      expect(t.sync.skipped, greaterThanOrEqualTo(1));
      expect(t.sync.problem, isNull);
    });

    test(
      'an item deleted between the listing and the download is passed over',
      () async {
        final server = ScriptedServer((m, p, b) {
          if (p.startsWith('/v1/blobs?since=')) {
            return ok({
              'items': [
                {
                  'id': idA,
                  'kind': 'activity',
                  'seq': 1,
                  'size': 1,
                  'deleted': false,
                },
              ],
              'next': 1,
              'more': false,
            });
          }
          return const ServerReply(410, {});
        });
        final t = make(server);
        t.core.decide = (_) => 'download';
        await t.sync.syncNow();
        expect(t.core.lastApply, isNull);
        expect(t.sync.problem, isNull);
      },
    );
  });

  group('signed headers', () {
    ScriptedServer listing(Map<String, Object?> item) => ScriptedServer((m, p, b) {
      if (p.startsWith('/v1/blobs?since=')) {
        return ok({
          'items': [item],
          'next': 1,
          'more': false,
        });
      }
      return ok({'kind': 'activity', 'seq': 1, 'wrapped_key': 'wk', 'data': 'dd'});
    });

    test('the keys are opened first, and every version sent carries its counter', () async {
      final server = ScriptedServer((m, p, b) {
        if (m == 'PUT') return ok({'seq': 3});
        return ok({'items': [], 'next': 0, 'more': false});
      });
      final t = make(server);
      var opened = 0;
      final sync = ServerSyncService(
        t.backend,
        server,
        t.account,
        ensureKeys: () async => opened++,
      );
      t.core.uploads = [
        {'kind': 'activity', 'id': idA, 'base_seq': 0},
      ];
      await sync.syncNow();
      expect(opened, 1);
      expect(t.core.args['sync_pack']!['account_id'], 'acc');
      expect(t.core.args['sync_uploaded']!['counter'], 4);
    });

    test('a deletion goes out signed, and a clash over it waits for the next pull', () async {
      final bodies = <Map<String, Object?>?>[];
      var deletes = 0;
      final server = ScriptedServer((m, p, b) {
        if (m == 'DELETE') {
          bodies.add(b);
          return ++deletes == 1 ? const ServerReply(409, {}) : ok({'seq': 9});
        }
        return ok({'items': [], 'next': 0, 'more': false});
      });
      final t = make(server);
      t.core.deletes = [
        {'kind': 'activity', 'id': idA},
      ];
      await t.sync.syncNow();
      expect(bodies.first, {'kind': 'activity', 'tombstone': 'T$idA'});
      expect(t.core.calls, isNot(contains('sync_deleted')));
      expect(t.sync.problem, isNull);
    });

    test('without the identity keys nothing is sent, and the run still ends cleanly', () async {
      final server = ScriptedServer((m, p, b) => ok({'items': [], 'next': 0, 'more': false}));
      final t = make(server);
      t.core.signError = coreError('no_identity');
      t.core.uploads = [
        {'kind': 'activity', 'id': idA, 'base_seq': 0},
      ];
      t.core.deletes = [
        {'kind': 'activity', 'id': idB},
      ];
      await t.sync.syncNow();
      expect(server.calls.where((c) => c.startsWith('PUT') || c.startsWith('DELETE')), isEmpty);
      expect(t.sync.skipped, 2);
      expect(t.sync.problem, isNull);
    });

    test('a change that fails its signature check is never applied', () async {
      final item = {
        'id': idA,
        'kind': 'activity',
        'seq': 1,
        'size': 1,
        'deleted': true,
        'counter': 0,
      };
      final t = make(listing(item));
      t.core.decide = (_) => 'refused';
      await t.sync.syncNow();
      expect(t.core.args['sync_decide']!['account_id'], 'acc');
      expect(t.core.args['sync_decide']!['counter'], 0);
      expect(t.core.lastApply, isNull);
      expect(t.sync.skipped, greaterThanOrEqualTo(1));
      expect(t.sync.problem, isNull);
    });

    test('a downloaded version older than one seen is skipped, not fatal', () async {
      final t = make(listing({
        'id': idA,
        'kind': 'activity',
        'seq': 1,
        'size': 1,
        'deleted': false,
        'counter': 2,
      }));
      t.core.decide = (_) => 'download';
      t.core.applyError = BackendError('blob_refused');
      await t.sync.syncNow();
      expect(t.core.args['sync_apply']!['account_id'], 'acc');
      expect(t.sync.skipped, greaterThanOrEqualTo(1));
      expect(t.sync.problem, isNull);
    });
  });

  group('when it goes wrong', () {
    test('an expired sign-in ends the session and says so', () async {
      final t = make(ScriptedServer((m, p, b) => const ServerReply(401, {})));
      await t.sync.syncNow();
      expect(t.account.session, isNull);
      expect(t.sync.problem, contains('expired'));
    });

    test(
      'no connection is a plain message and the next try can work',
      () async {
        final server = emptyServer()
          ..failWith = AccountException(
            AccountProblem.offline,
            'Cannot reach the server. Check your connection and try again.',
          );
        final t = make(server);
        await t.sync.syncNow();
        expect(t.sync.problem, contains('Cannot reach the server'));
        expect(t.sync.lastSynced, isNull);
        server.failWith = null;
        await t.sync.syncNow();
        expect(t.sync.problem, isNull);
        expect(t.sync.lastSynced, isNotNull);
      },
    );

    test('a run that could not finish is tried again by itself', () async {
      final server = emptyServer()
        ..failWith = AccountException(
          AccountProblem.offline,
          'Cannot reach the server. Check your connection and try again.',
        );
      final t = make(server, retryFirst: const Duration(milliseconds: 40));
      await t.sync.syncNow();
      expect(t.sync.problem, contains('Cannot reach the server'));
      // Still offline at the first retry: it fails again and waits twice as long.
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(server.calls.length, 2);
      server.failWith = null;
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(server.calls.length, 2, reason: 'the second wait is 80 ms');
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(t.sync.problem, isNull);
      expect(t.sync.lastSynced, isNotNull);
      // Done: nothing more is tried until something changes.
      final after = server.calls.length;
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(server.calls.length, after);
      t.sync.dispose();
    });

    test(
      'coming back to the app retries at once; an expired sign-in waits for the person',
      () async {
        final server = emptyServer()
          ..failWith = AccountException(
            AccountProblem.offline,
            'Cannot reach the server.',
          );
        final t = make(server);
        await t.sync.syncNow();
        server.failWith = null;
        t.sync.resumed();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(t.sync.problem, isNull);
        expect(t.sync.lastSynced, isNotNull);
        t.sync.dispose();

        final gone = ScriptedServer((m, p, b) => const ServerReply(401, {}));
        final expired = make(gone, retryFirst: const Duration(milliseconds: 10));
        await expired.sync.syncNow();
        final calls = gone.calls.length;
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(gone.calls.length, calls, reason: 'no retry without a sign-in');
        expect(expired.sync.problem, contains('expired'));
        expired.sync.dispose();
      },
    );

    test('an unexpected answer is reported, not ignored', () async {
      final t = make(ScriptedServer((m, p, b) => const ServerReply(500, {})));
      await t.sync.syncNow();
      expect(t.sync.problem, contains('500'));
    });

    test('a problem on the phone stops the run with a plain message', () async {
      final t = make(emptyServer());
      t.backend.syncHandler = (m, a) =>
          throw BackendError('database is locked');
      await t.sync.syncNow();
      expect(t.sync.problem, contains('problem on this phone'));
    });

    test('the server asking to wait stops the run without a crash', () async {
      final t = make(
        ScriptedServer(
          (m, p, b) => const ServerReply(429, {}, retryAfterS: 30),
        ),
      );
      await t.sync.syncNow();
      expect(t.sync.problem, contains('wait'));
    });
  });

  group('when it runs', () {
    test('not at all without a signed-in account or an open key', () async {
      final s = emptyServer();
      final signedOut = make(s, account: FakeAccount());
      await signedOut.sync.syncNow();
      final locked = make(
        s,
        account: FakeAccount(
          session: const AccountSession(
            token: 't',
            accountId: 'a',
            username: 'm',
          ),
        )..keyOpen = false,
      );
      await locked.sync.syncNow();
      expect(s.calls, isEmpty);
    });

    test('a request during a run is carried out afterwards, once', () async {
      var listings = 0;
      final server = ScriptedServer((m, p, b) {
        listings++;
        return ok({'items': [], 'next': 0, 'more': false});
      });
      final t = make(server);
      final first = t.sync.syncNow();
      // Both arrive while the first is still running.
      final second = t.sync.syncNow();
      final third = t.sync.syncNow();
      await Future.wait([first, second, third]);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // Two runs of two listings each, not three runs.
      expect(listings, 4);
    });

    test(
      'a request during a run is answered only after the run that follows',
      () async {
        // Delete data on this phone asks for a last backup and trusts it once it returns: it must
        // not return when the run already going ends, as that run began before the request.
        var listings = 0;
        final server = ScriptedServer((m, p, b) {
          listings++;
          return ok({'items': [], 'next': 0, 'more': false});
        });
        final t = make(server);
        final first = t.sync.syncNow();
        final second = t.sync.syncNow();
        await first;
        await second;
        expect(
          listings,
          4,
          reason: 'the second answer came after the second run',
        );
      },
    );

    test('a burst of changes becomes one sync after a short wait', () async {
      final s = emptyServer();
      final t = make(s);
      t.sync.changed();
      t.sync.changed();
      t.sync.changed();
      expect(s.calls, isEmpty);
      // Wait for the run however busy the machine is, then make sure no second one follows.
      for (var i = 0; i < 100 && s.calls.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(s.calls.length, 2, reason: 'one run: a pull before and after');
    });

    test('changes while signed out do nothing', () async {
      final s = emptyServer();
      final t = make(s, account: FakeAccount());
      t.sync.changed();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(s.calls, isEmpty);
    });

    test('remembers when it last worked across a restart', () async {
      final now = DateTime(2026, 11, 3, 9, 30);
      final t = make(emptyServer(), now: () => now);
      await t.sync.syncNow();
      expect(t.backend.prefs['sync.last'], '${now.millisecondsSinceEpoch}');
      final again = ServerSyncService(t.backend, emptyServer(), t.account);
      await again.restore();
      expect(again.lastSynced, now);
    });

    test('listeners hear when a run starts and ends', () async {
      final t = make(emptyServer());
      final states = <bool>[];
      t.sync.addListener(() => states.add(t.sync.running));
      await t.sync.syncNow();
      expect(states.first, isTrue);
      expect(states.last, isFalse);
    });
  });

  group('the time shown', () {
    final now = DateTime(2026, 11, 3, 12);
    test('in plain words', () {
      expect(
        agoText(now.subtract(const Duration(seconds: 10)), now),
        'Just now',
      );
      expect(
        agoText(now.subtract(const Duration(minutes: 1)), now),
        '1 min ago',
      );
      expect(
        agoText(now.subtract(const Duration(minutes: 59)), now),
        '59 min ago',
      );
      expect(agoText(now.subtract(const Duration(hours: 3)), now), '3 h ago');
      expect(
        agoText(now.subtract(const Duration(hours: 30)), now),
        'Yesterday',
      );
      expect(agoText(now.subtract(const Duration(days: 4)), now), '4 days ago');
    });
  });

  test('FakeSync from the test support is a real SyncService', () {
    expect(FakeSync(), isA<SyncService>());
  });

  // Review of 306d78d: health backup turned off and on, and clashes after it.
  group('after health backup was off', () {
    test(
      'the switch to this account comes before the health choice is sent',
      () async {
        final server = ScriptedServer((m, p, b) {
          if (p == '/v1/backup/health') return ok({'on': b?['on']});
          return ok({'items': [], 'next': 0, 'more': false});
        });
        final t = make(server)
          ..sync.settings = (Settings()..healthBackup = true);
        await t.sync.syncNow();
        expect(
          t.core.calls.indexOf('sync_begin'),
          lessThan(t.core.calls.indexOf('sync_forget_health')),
        );
        expect(t.core.args['sync_forget_health'], {'account_id': 'acc'});
      },
    );

    test('a changed count of no answers is applied before anything listed is decided', () async {
      final server = ScriptedServer(
        (m, p, b) => ok({
          'items': [
            {
              'id': idA,
              'kind': 'activity',
              'seq': 4,
              'size': 1,
              'deleted': false,
            },
          ],
          'next': 4,
          'more': false,
          'health_cycle': 2,
        }),
      );
      final t = make(server);
      await t.sync.syncNow();
      expect(t.core.args['sync_health_cycle'], {
        'account_id': 'acc',
        'cycle': 2,
      });
      expect(
        t.core.calls.indexOf('sync_health_cycle'),
        lessThan(t.core.calls.indexOf('sync_decide')),
      );
    });

    test('an upload that clashes fetches the server version and lets the core decide now', () async {
      final server = ScriptedServer((m, p, b) {
        if (m == 'PUT') return const ServerReply(409, {'error': 'changed on another device', 'counter': 9});
        if (p == '/v1/blobs/$idA') {
          return ok({
            'kind': 'activity',
            'seq': 31,
            'counter': 6,
            'wrapped_key': 'wk',
            'data': 'dd',
          });
        }
        return ok({'items': [], 'next': 0, 'more': false});
      });
      final t = make(server);
      t.core.uploads = [
        {'kind': 'activity', 'id': idA, 'base_seq': 0},
      ];
      await t.sync.syncNow();
      expect(server.calls, contains('GET /v1/blobs/$idA'));
      expect(t.core.args['sync_decide']!['seq'], 31);
      expect(t.core.args['sync_decide']!['counter'], 6);
      expect(t.core.args['sync_clash'], {'kind': 'activity', 'id': idA, 'counter': 9});
      expect(
        t.core.calls.indexOf('sync_clash'),
        lessThan(t.core.calls.indexOf('sync_decide')),
      );
      expect(t.sync.problem, isNull);
    });
  });

  // The way out when the places copy cannot be opened (ADR 0032 follow-up).
  group('a places copy that cannot be opened', () {
    ScriptedServer server(List<String> puts) => ScriptedServer((m, p, b) {
      if (p.startsWith('/v1/blobs?since=')) {
        return ok({
          'items': [
            {'id': placesItemId, 'kind': 'places', 'seq': 7, 'size': 1, 'deleted': false},
          ],
          'next': 7,
          'more': false,
        });
      }
      if (m == 'PUT') {
        puts.add(p);
        return ok({'seq': 8});
      }
      return ok({'kind': 'places', 'seq': 7, 'counter': 5, 'wrapped_key': 'wk', 'data': 'dd'});
    });

    test('is flagged, and replacing it sends this phone\'s list over that version', () async {
      final puts = <String>[];
      final t = make(server(puts));
      t.core.decide = (_) => 'download';
      var opens = false;
      final inner = t.backend.syncHandler!;
      t.backend.syncHandler = (m, a) {
        if (m == 'sync_apply' && a['id'] == placesItemId && !opens) {
          throw BackendError('Something went wrong.', detail: 'blob_unreadable');
        }
        if (m == 'sync_places_take_over') {
          // As the core does: that version is now the one this phone's list goes over, so it is
          // skipped when listed, and the list waits to go up.
          t.core.decide = (_) => 'skip';
          t.core.uploads = [
            {'kind': 'places', 'id': placesItemId, 'base_seq': 7},
          ];
          opens = true;
        }
        return inner(m, a);
      };
      await t.sync.syncNow();
      expect(t.sync.placesBroken, isTrue);
      expect(t.sync.placesCurrent, isFalse);
      expect(t.sync.placesReplaceable, isTrue);
      expect(await t.sync.replacePlaces(), isTrue);
      expect(t.core.args['sync_places_take_over'], {
        'account_id': 'acc',
        'seq': 7,
        'counter': 5,
      });
      expect(puts, contains('/v1/blobs/$placesItemId'));
      expect(t.sync.placesBroken, isFalse);
      expect(t.sync.placesCurrent, isTrue);
    });

    test('a download that fails on the link is not taken for a copy that cannot be opened', () async {
      final server = ScriptedServer((m, p, b) {
        if (p.startsWith('/v1/blobs?since=')) {
          return ok({
            'items': [
              {'id': placesItemId, 'kind': 'places', 'seq': 7, 'size': 1, 'deleted': false},
            ],
            'next': 7,
            'more': false,
          });
        }
        return const ServerReply(503, {});
      });
      final t = make(server);
      t.core.decide = (_) => 'download';
      await t.sync.syncNow();
      expect(t.sync.placesBroken, isFalse);
    });
  });

  test('a change the server has but is still copying is said so, and tried again by itself', () async {
    // plan-d3.md: kept on the primary, not yet on enough nodes. Not sent again blindly in the
    // same run; the next run finds it there.
    const kept = {'error': 'kept here, still being copied', 'kept': true, 'retry_after_s': 5};
    var puts = 0;
    final server = ScriptedServer((m, p, b) {
      if (m == 'PUT') {
        puts++;
        return const ServerReply(503, kept, retryAfterS: 5);
      }
      return ok({'items': [], 'next': 0, 'more': false});
    });
    final t = make(server);
    t.core.uploads = [
      {'kind': 'activity', 'id': idA, 'base_seq': 0},
    ];
    await t.sync.syncNow();
    expect(puts, 1);
    expect(t.sync.problem, contains('still copying'));
    expect(t.core.calls, isNot(contains('sync_uploaded')), reason: 'not counted as safe');
    expect(const ServerReply(503, kept).kept, isTrue);
    expect(const ServerReply(503, {}).kept, isFalse, reason: 'a server that is down is not this');
    expect(const ServerReply(200, kept).kept, isFalse);
  });
}
