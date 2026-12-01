import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/live_resume.dart';
import 'package:waypoint_app/live_share_screens.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/profile_service.dart';
import 'package:waypoint_app/record_screen.dart';
import 'package:waypoint_app/social_service.dart';
import 'package:waypoint_app/theme.dart';

import 'social_service_test.dart' show make;
import 'support/fake_backend.dart';

PersonEntry person(String u) => PersonEntry(
  username: u,
  displayName: u.toUpperCase(),
  isPublic: false,
  sinceMs: 0,
);

/// A live share service that records what it is asked, for the recording screen tests.
class _Live extends LiveShareService {
  final started = <List<String>>[];
  final sent = <LiveUpdate>[];
  final ended = <String>[];
  List<PersonEntry> people = [person('jordan'), person('samir')];
  List<LiveWatch> watchingNow = const [];
  List<(int, LiveUpdate)>? next = const [];

  @override
  bool get available => true;
  @override
  Future<List<PersonEntry>> candidates() async => people;
  @override
  Future<LiveSession> start(List<String> usernames) async {
    started.add(usernames);
    return LiveSession('live-1', usernames);
  }

  @override
  Future<void> send(LiveSession s, LiveUpdate u) async {
    await sendGate?.future;
    s.seq++;
    seqs.add(s.seq);
    sent.add(u);
  }

  /// Ending fails (offline) while this is true.
  bool endFails = false;

  /// While set, a send waits for it (to land after Stop).
  Completer<void>? sendGate;

  @override
  Future<void> end(LiveSession s) async {
    if (endFails) throw const SocialException('No connection.');
    ended.add(s.id);
  }

  /// Whether the phone still holds the share's key (false: Android ended the app's process).
  bool keyHeld = true;
  final seqs = <int>[];
  @override
  Future<bool> holdsKey(LiveSession s) async => keyHeld;
  @override
  Future<List<LiveWatch>> watching() async => watchingNow;
  @override
  Future<List<(int, LiveUpdate)>?> updates(
    LiveWatch w, {
    int after = 0,
  }) async => next;
}

Widget host(Widget child) => MaterialApp(
  theme: buildTheme(WaypointColors.light, Brightness.light),
  home: Scaffold(body: child),
);

void main() {
  group('what an update holds', () {
    test('position to about a metre, and none at all when hidden', () {
      const u = LiveUpdate(
        timeMs: 1000,
        distanceM: 1234.567,
        movingS: 400,
        paused: false,
        lat: 47.123456789,
        lon: 8.987654321,
      );
      expect(u.toJson(), {
        'v': 1,
        't': 1000,
        'd': 1234.6,
        'm': 400,
        'p': false,
        'lat': 47.12346,
        'lon': 8.98765,
      });
      const h = LiveUpdate(
        timeMs: 1000,
        distanceM: 50,
        movingS: 20,
        paused: false,
        lat: 47.1,
        lon: 8.9,
        hidden: true,
      );
      expect(h.toJson().containsKey('lat'), isFalse);
      expect(h.toJson()['h'], true);
      expect(
        LiveUpdate.fromJson(jsonDecode(jsonEncode(u.toJson())))!.lat,
        47.12346,
      );
      expect(
        LiveUpdate.fromJson({'v': 2}),
        isNull,
        reason: 'a newer form is skipped',
      );
    });

    test('a sport remembers live share and who, also while it is off', () {
      const o = SportOptions(liveOn: true, liveTo: ['jordan', 'samir']);
      expect(o.encode(), 'a1;c0;s0;l1jordan,samir');
      expect(SportOptions.decode(o.encode()), o);
      final off = SportOptions.decode(o.copyWith(liveOn: false).encode());
      expect(off.liveOn, isFalse);
      expect(off.liveTo, ['jordan', 'samir']);
      expect(
        SportOptions.decode('a1;c0;s0;l1').liveOn,
        isFalse,
        reason: 'nobody chosen',
      );
    });
  });

  group('the server calls', () {
    test(
      'starting seals a fresh key to each person and posts the envelopes',
      () async {
        final w = make();
        w.t.replies['GET /v1/me/identity'] = const ServerReply(200, {
          'public': 'me',
          'claim': 'claim',
        });
        w.t.replies['GET /v1/people/jo/identity'] = const ServerReply(200, {
          'account_id': 'acc2',
          'public': 'jo-keys',
          'claim': 'jo-claim',
        });
        w.t.replies['POST /v1/live'] = const ServerReply(200, {
          'viewers': ['jo'],
          'refused': [],
        });
        final live = ServerLiveShare(w.s);
        final s = await live.start(['jo']);
        expect(s.viewers, ['jo']);
        expect(
          w.c.keys,
          contains('live/${s.id}#1'),
          reason: 'a key for this recording',
        );
        final posted = w.t.bodies['POST /v1/live']!;
        expect(posted['id'], s.id);
        expect((posted['viewers'] as List).single, {
          'username': 'jo',
          'envelope': 'env-1',
        });

        w.t.replies['PUT /v1/live/<id>/updates/1'] = const ServerReply(204, {});
        await live.send(
          s,
          const LiveUpdate(
            timeMs: 5,
            distanceM: 300,
            movingS: 60,
            paused: false,
            lat: 47,
            lon: 8,
          ),
        );
        final put = w.t.bodies['PUT /v1/live/<id>/updates/1']!;
        final sealed = utf8.decode(base64Decode(put['body'] as String));
        expect(
          sealed,
          startsWith('L:${s.id}/1:'),
          reason: 'locked, numbered, never plain',
        );

        w.t.replies['DELETE /v1/live/<id>'] = const ServerReply(404, {});
        await live.end(s);
        expect(w.t.calls, contains('DELETE /v1/live/<id>'));
        expect(
          w.c.keys.where((k) => k.startsWith('${s.scope}#')),
          isEmpty,
          reason: 'its key leaves the phone memory (review A6)',
        );
      },
    );

    test('refused by the server when nobody follows back', () async {
      final w = make();
      w.t.replies['GET /v1/me/identity'] = const ServerReply(200, {
        'public': 'me',
        'claim': 'c',
      });
      w.t.replies['GET /v1/people/jo/identity'] = const ServerReply(200, {
        'account_id': 'acc2',
        'public': 'jo-keys',
        'claim': 'jo-claim',
      });
      w.t.replies['POST /v1/live'] = const ServerReply(403, {'error': 'no'});
      expect(
        () => ServerLiveShare(w.s).start(['jo']),
        throwsA(
          isA<SocialException>().having(
            (e) => e.message,
            'message',
            contains('follow you and whom you follow'),
          ),
        ),
      );
    });

    test(
      'only people who follow you and whom you follow can be picked',
      () async {
        final w = make();
        w.p.followersList = [person('jo'), person('fanny')];
        w.p.followingList = [person('jo'), person('celebrity')];
        final c = await ServerLiveShare(w.s).candidates();
        expect(c.map((p) => p.username), ['jo']);
      },
    );
  });

  group('while recording', () {
    Future<(AppDeps, _Live, FakeBackend)> open(
      WidgetTester t, {
      bool on = true,
      LiveStatus? running,
      String? kept,
      bool keyHeld = true,
    }) async {
      t.view.physicalSize = const Size(412, 915);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      final b = FakeBackend()..live = running;
      if (kept != null) b.prefs[LiveResume.prefKey] = kept;
      final live = _Live()..keyHeld = keyHeld;
      final d = AppDeps(backend: b, live: live);
      await d.init();
      d.settings.setOptions(
        0,
        d.settings
            .optionsFor(0)
            .copyWith(liveOn: on, liveTo: ['jordan', 'samir']),
      );
      await t.pumpWidget(
        host(
          RecordScreen(deps: d, pollEvery: const Duration(milliseconds: 50)),
        ),
      );
      await t.pumpAndSettle();
      return (d, live, b);
    }

    Finder start() =>
        find.bySemanticsLabel(RegExp(r'^(Start|Allow location and start) '));

    testWidgets(
      'it starts with the recording, says so, and stops with one tap',
      (t) async {
        final (_, live, b) = await open(t);
        expect(
          find.textContaining('Live share on'),
          findsOneWidget,
          reason: 'said before Start',
        );
        await t.tap(start());
        await t.pump(const Duration(seconds: 1));
        expect(live.started, [
          ['jordan', 'samir'],
        ]);
        // The line unfolds in the dock as Start becomes Pause (ADR 0024, about 0.6 s).
        await t.pump(const Duration(milliseconds: 700));
        expect(find.text('Live: jordan, samir'), findsOneWidget);
        // The first update goes at once; in the first 200 m the position is held back.
        expect(live.sent, isNotEmpty);
        expect(live.sent.first.hidden, isTrue);
        await t.tap(find.text('Stop sharing'));
        await t.pump(const Duration(milliseconds: 200));
        expect(live.ended, ['live-1']);
        expect(find.text('Live: jordan, samir'), findsNothing);
        b.live = null;
        await t.pump(const Duration(seconds: 1));
      },
    );

    testWidgets('it never starts when it is off', (t) async {
      final (_, live, b) = await open(t, on: false);
      await t.tap(start());
      await t.pump(const Duration(seconds: 1));
      expect(live.started, isEmpty);
      expect(find.textContaining('Live:'), findsNothing);
      b.live = null;
      await t.pump(const Duration(seconds: 1));
    });

    testWidgets('it ends when the recording ends', (t) async {
      final (_, live, b) = await open(t);
      await t.tap(start());
      await t.pump(const Duration(seconds: 1));
      expect(live.started, hasLength(1));
      // Stopped from the notification: the next check sees no recording.
      b.live = null;
      await t.pump(const Duration(seconds: 1));
      expect(live.ended, ['live-1']);
    });

    // Full review 2026-11-17: Android may close the screen while the recording goes on.
    const running = LiveStatus(
      state: RunState.moving,
      distanceM: 3000,
      elapsedMs: 900000,
      movingMs: 880000,
      points: 900,
      laps: 0,
      lastLat: 48.6059,
      lastLon: 2.0167,
    );
    String keptShare({int startedAgoMs = 900000}) => jsonEncode({
      'id': 'live-7',
      'viewers': ['jordan'],
      'seq': 12,
      'started': DateTime.now().millisecondsSinceEpoch - startedAgoMs,
    });

    testWidgets('the share is kept while it runs and forgotten when it ends', (
      t,
    ) async {
      final (_, live, b) = await open(t);
      await t.tap(start());
      await t.pump(const Duration(seconds: 1));
      final kept = jsonDecode(b.prefs[LiveResume.prefKey]!) as Map;
      expect(kept['id'], 'live-1');
      expect(kept['viewers'], ['jordan', 'samir']);
      expect(kept['seq'], live.seqs.last, reason: 'kept after each update');
      expect(
        NativeBackend.sealedPref(LiveResume.prefKey),
        isTrue,
        reason: 'sealed',
      );
      b.live = null;
      await t.pump(const Duration(seconds: 1));
      expect(live.ended, ['live-1']);
      expect(b.prefs[LiveResume.prefKey], isEmpty);
    });

    testWidgets(
      'back during the same recording, the kept share carries on past its last number',
      (t) async {
        final (_, live, b) = await open(t, running: running, kept: keptShare());
        await t.pump(const Duration(milliseconds: 200));
        expect(live.ended, isEmpty);
        expect(live.started, isEmpty, reason: 'no second share');
        expect(live.seqs, isNotEmpty, reason: 'an update goes at once');
        expect(live.seqs.first, 14, reason: 'one number skipped after 12');
        expect(find.text('Live: jordan'), findsOneWidget);
        b.live = null;
        await t.pump(const Duration(seconds: 1));
        expect(live.ended, ['live-7']);
      },
    );

    for (final (why, keyHeld, ago) in [
      ('without its key (Android ended the app)', false, 900000),
      ('from another recording', true, 5 * 3600000),
    ]) {
      testWidgets('$why, the kept share is ended', (t) async {
        final (_, live, b) = await open(
          t,
          running: running,
          kept: keptShare(startedAgoMs: ago),
          keyHeld: keyHeld,
        );
        await t.pump(const Duration(milliseconds: 200));
        expect(live.ended, ['live-7']);
        expect(live.seqs, isEmpty, reason: 'nothing sent under it');
        expect(b.prefs[LiveResume.prefKey], isEmpty);
        expect(
          find.text(
            'Live share ended: Waypoint was closed during the recording.',
          ),
          findsOneWidget,
        );
        expect(find.textContaining('Live: '), findsNothing);
        b.live = null;
        await t.pump(const Duration(seconds: 1));
      });
    }

    test("another account's kept share is never carried on or ended", () async {
      // Independent review 2026-11-25, A1: a phone two people share.
      final b = FakeBackend();
      final live = _Live();
      var who = 'acc-a';
      final kept = LiveResume(b, live, () => who);
      await kept.save(LiveSession('live-9', ['jordan']), 1000);
      who = 'acc-b';
      final (s, ended) = await kept.pickUp(1000);
      expect((s, ended), (null, false));
      expect(live.ended, isEmpty, reason: "B cannot end A's share");
      expect(
        b.prefs[LiveResume.prefKey],
        contains('live-9'),
        reason: 'kept for A',
      );
      who = 'acc-a';
      final (again, _) = await kept.pickUp(1000);
      expect(again?.id, 'live-9');
    });

    test('a share that could not be ended is retired: never carried on, only ended (review A6)', () async {
      final b = FakeBackend();
      final live = _Live()..endFails = true;
      final kept = LiveResume(b, live);
      await kept.save(LiveSession('live-old', ['jordan']), 1000);
      await kept.retire();
      expect(b.prefs[LiveResume.prefKey], contains('"retired":true'));
      // A new recording that began within two minutes of the old one: still not carried on.
      final (s, ended) = await kept.pickUp(1000 + 30000);
      expect(s, isNull);
      expect(ended, isTrue);
      expect(live.seqs, isEmpty);
      live.endFails = false;
      await kept.pickUp(1000 + 60000);
      expect(live.ended, ['live-old']);
      expect(b.prefs[LiveResume.prefKey], isEmpty);
    });

    testWidgets(
      'starting a recording ends a share kept from the one before (review A6)',
      (t) async {
        final (_, live, b) = await open(
          t,
          kept: keptShare(startedAgoMs: 40000),
        );
        await t.pump(const Duration(milliseconds: 200));
        live.ended.clear();
        b.prefs[LiveResume.prefKey] = keptShare(startedAgoMs: 40000);
        await t.tap(start());
        await t.pump(const Duration(seconds: 1));
        expect(
          live.ended,
          contains('live-7'),
          reason: 'the old share is ended first',
        );
        expect(
          live.started,
          hasLength(1),
          reason: 'then this recording gets its own',
        );
        final now = jsonDecode(b.prefs[LiveResume.prefKey]!) as Map;
        expect(now['id'], 'live-1');
        b.live = null;
        await t.pump(const Duration(seconds: 1));
      },
    );

    testWidgets(
      'an update that lands after Stop does not bring the share back (review A6)',
      (t) async {
        final (_, live, b) = await open(t);
        await t.tap(start());
        await t.pump(const Duration(seconds: 1));
        final gate = live.sendGate = Completer<void>();
        b.live = const LiveStatus(
          state: RunState.moving,
          distanceM: 900,
          elapsedMs: 300000,
          movingMs: 290000,
          points: 300,
          laps: 0,
          lastLat: 48.6059,
          lastLon: 2.0167,
        );
        await t.pump(const Duration(seconds: 31));
        await t.tap(find.text('Stop sharing'));
        await t.pump(const Duration(milliseconds: 200));
        expect(b.prefs[LiveResume.prefKey], isEmpty);
        gate.complete();
        await t.pump(const Duration(milliseconds: 200));
        expect(b.prefs[LiveResume.prefKey], isEmpty, reason: 'not kept again');
        b.live = null;
        await t.pump(const Duration(seconds: 1));
      },
    );

    testWidgets('with no recording running, a kept share is ended quietly', (
      t,
    ) async {
      final (_, live, b) = await open(t, kept: keptShare());
      await t.pump(const Duration(milliseconds: 200));
      expect(live.ended, ['live-7']);
      expect(b.prefs[LiveResume.prefKey], isEmpty);
      expect(find.textContaining('Live share ended'), findsNothing);
    });

    testWidgets('inside a privacy zone the position is held back', (t) async {
      final (d, live, b) = await open(t);
      await d.privacy.add(47.0, 8.0, 400);
      await t.tap(start());
      await t.pump(const Duration(seconds: 1));
      b.live = const LiveStatus(
        state: RunState.moving,
        distanceM: 900,
        elapsedMs: 300000,
        movingMs: 290000,
        points: 300,
        laps: 0,
        // Right at the pin: always inside the (moved) zone.
        lastLat: 47.0,
        lastLon: 8.0,
      );
      // Past the 30 seconds between updates.
      live.sent.clear();
      await t.pump(const Duration(seconds: 31));
      await t.pump(const Duration(milliseconds: 100));
      expect(live.sent, isNotEmpty);
      expect(live.sent.last.hidden, isTrue);
      b.live = null;
      await t.pump(const Duration(seconds: 1));
    });
  });

  group('watching', () {
    testWidgets(
      'a live card on the Feed opens the watch page; it says when it ends',
      (t) async {
        t.view.physicalSize = const Size(412, 1400);
        t.view.devicePixelRatio = 1.0;
        addTearDown(t.view.reset);
        final live = _Live()
          ..watchingNow = [
            LiveWatch(
              id: 'w1',
              owner: 'maria',
              ownerAccountId: 'acc9',
              envelope: 'env',
              startedMs: DateTime.now().millisecondsSinceEpoch - 600000,
              lastMs: DateTime.now().millisecondsSinceEpoch,
            ),
          ]
          ..next = [
            (
              1,
              LiveUpdate(
                timeMs: DateTime.now().millisecondsSinceEpoch,
                distanceM: 2500,
                movingS: 840,
                paused: false,
                hidden: true,
              ),
            ),
          ];
        final d = AppDeps(backend: FakeBackend(), live: live);
        await t.pumpWidget(
          host(SingleChildScrollView(child: LiveNowCards(deps: d))),
        );
        await t.pumpAndSettle();
        expect(find.text('maria is live'), findsOneWidget);
        await t.tap(find.text('maria is live'));
        await t.pumpAndSettle();
        expect(find.textContaining('In a private area'), findsOneWidget);
        expect(find.text('Moving time'), findsOneWidget);
        live.next = null;
        await t.pump(const Duration(seconds: 16));
        await t.pumpAndSettle();
        expect(find.text('maria finished'), findsOneWidget);
        expect(find.textContaining('has ended'), findsOneWidget);
      },
    );
  });
}
