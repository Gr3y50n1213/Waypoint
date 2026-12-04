import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/public_routes.dart';
import 'package:waypoint_app/social_service.dart';

import 'social_service_test.dart'
    show FakeCrypto, SocialTransport, make, ride, sealedFor;
import 'support/fake_backend.dart';
import 'support/fake_profile.dart';

const clubId =
    'abcdefabcdefabcdefabcdefabcdefabcdefabcdefabcdefabcdefabcdefabcd';

/// How the fake transport writes a club's paths (each 32 hex characters becomes `<id>`).
const c = '<id><id>';

Map<String, Object?> clubRow({
  bool public = false,
  String? role = 'owner',
  String status = 'active',
  String policy = 'request',
}) => {
  'id': clubId,
  'name': 'Dawn Runners',
  'description': 'Early runs',
  'public': public,
  'join_policy': policy,
  'members': 1,
  'role': ?role,
  'status': status,
};

({
  ServerClubService clubs,
  SocialTransport t,
  FakeBackend b,
  FakeCrypto c,
  FakeProfile p,
})
world() {
  final w = make();
  final clubs = ServerClubService(w.s);
  w.b.accountHandler = (method, a) => switch (method) {
    'account_club_new' => {
      'club_id': clubId,
      'public': 'club-public',
      'sealed': 'club-sealed',
    },
    _ => w.c.call(method, a),
  };
  w.t.replies['GET /v1/me/identity'] = const ServerReply(200, {
    'public': 'me',
    'claim': 'claim',
  });
  return (clubs: clubs, t: w.t, b: w.b, c: w.c, p: w.p);
}

/// A straight track north from 47.0, 8.0, a point every ~22 m, with the activity's samples
/// saying 170 m and 55 s between points.
ActivitySummary straightRun({int n = 60, int startMs = 1767254400000}) {
  final s = sampleSummary(startMs: startMs);
  return ActivitySummary(
    name: s.name,
    sport: 'run',
    startMs: startMs,
    pointCount: n,
    distanceM: (n - 1) * 170.0,
    elapsedS: (n - 1) * 55.0,
    movingS: (n - 1) * 55.0,
    elevationGainM: 85,
    elevationLossM: 80,
    avgHr: null,
    maxHr: null,
    avgPower: null,
    distanceSource: 'gps',
    splitsKm: const [],
    records: const [],
    quality: const [],
    track: [for (var i = 0; i < n; i++) (47.0 + i * 0.0002, 8.0)],
    charts: Charts(
      elapsedS: [for (var i = 0; i < n; i++) i * 55.0],
      distanceM: [for (var i = 0; i < n; i++) i * 170.0],
    ),
  );
}

void main() {
  group('club leaderboard', () {
    FeedPost post(String owner, double km, int startMs) => FeedPost(
      id: '$owner$startMs',
      owner: owner,
      ownerAccountId: owner,
      audience: Audience.followers,
      epoch: 1,
      createdMs: startMs,
      cheers: 0,
      cheered: false,
      comments: 0,
      mine: false,
      lock: PostLock.open,
      clubId: clubId,
      activity: SharedActivity(
        name: 'Run',
        sport: 'run',
        startMs: startMs,
        distanceM: km * 1000,
        movingS: km * 300,
        elapsedS: km * 300,
        ascentM: km,
        avgHr: null,
        maxHr: null,
        efforts: 0,
        track: const [],
      ),
    );

    test('adds up each person in the period, biggest first', () {
      final from = DateTime(2026, 11, 2);
      final inside = DateTime(2026, 11, 3).millisecondsSinceEpoch;
      final before = DateTime(2026, 10, 30).millisecondsSinceEpoch;
      final rows = clubBoard([
        post('jo', 10, inside),
        post('sam', 25, inside),
        post('jo', 20, inside),
        post('jo', 99, before),
      ], from);
      expect(rows.map((r) => r.owner), ['jo', 'sam']);
      expect(rows.first.distanceM, 30000);
      expect(rows.first.movingS, 9000);
    });

    test('can rank by time or climb instead', () {
      final t = DateTime(2026, 11, 3).millisecondsSinceEpoch;
      final rows = clubBoard(
        [post('a', 5, t), post('b', 4, t)],
        DateTime(2026),
        by: BoardMeasure.climb,
      );
      expect(rows.first.owner, 'a');
    });

    test('a week starts on Monday, a month on the 1st', () {
      final wed = DateTime(2026, 11, 4, 15);
      expect(BoardPeriod.week.start(wed), DateTime(2026, 11, 2));
      expect(BoardPeriod.month.start(wed), DateTime(2026, 11));
      expect(BoardPeriod.year.start(wed), DateTime(2026));
    });
  });

  group('challenge progress', () {
    Challenge ch(ChallengeKind kind, {String sport = ''}) => Challenge(
      id: 'c',
      title: 'November',
      kind: kind,
      sport: sport,
      target: 100000,
      startsMs: DateTime(2026, 11).millisecondsSinceEpoch,
      endsMs: DateTime(2026, 12).millisecondsSinceEpoch,
      entrants: 0,
      joined: true,
    );

    final inNov = DateTime(2026, 11, 3, 7).millisecondsSinceEpoch;
    final alsoNov3 = DateTime(2026, 11, 3, 18).millisecondsSinceEpoch;
    final inOct = DateTime(2026, 10, 30).millisecondsSinceEpoch;
    final acts = [
      sampleSummary(startMs: inNov, distanceM: 10000),
      sampleSummary(startMs: alsoNov3, distanceM: 5000),
      sampleSummary(startMs: inOct, distanceM: 50000),
      sampleSummary(startMs: inNov, distanceM: 30000, sport: 'ride'),
    ];

    test('counts only the dates and the sport', () {
      expect(challengeProgress(ch(ChallengeKind.distance), acts), 45000);
      expect(
        challengeProgress(ch(ChallengeKind.distance, sport: 'run'), acts),
        15000,
      );
      expect(
        challengeProgress(ch(ChallengeKind.time, sport: 'run'), acts),
        6500,
      );
      expect(
        challengeProgress(ch(ChallengeKind.climb, sport: 'run'), acts),
        170,
      );
    });

    test('active days count each day once', () {
      expect(challengeProgress(ch(ChallengeKind.count), acts), 1);
    });

    test('progress is a share of the target, never more than all', () {
      final c = ch(ChallengeKind.distance).copyWith(value: 150000);
      expect(c.progress, 1);
      expect(c.done, isTrue);
      expect(ch(ChallengeKind.distance).progress, 0);
    });
  });

  group('segment matching', () {
    final run = straightRun();

    test('finds the time between the closest points to its start and end', () {
      final seg = [run.track[10], run.track[20], run.track[30]];
      final ms = matchSegment(seg, run.track, run.charts.elapsedS);
      expect(ms, closeTo(20 * 55 * 1000, 2000));
    });

    test('a segment ridden the other way is not matched', () {
      final seg = [run.track[30], run.track[10]];
      expect(matchSegment(seg, run.track, run.charts.elapsedS), isNull);
    });

    test('a segment the track leaves part way is not matched', () {
      final seg = [run.track[10], (47.004, 8.01), run.track[30]];
      expect(matchSegment(seg, run.track, run.charts.elapsedS), isNull);
    });

    test('a GPS jump (a first fix far away) does not skew the time', () {
      final jumped = [(48.6, 2.1), ...run.track.skip(1)];
      final seg = [run.track[10], run.track[20], run.track[30]];
      expect(
        matchSegment(seg, jumped, run.charts.elapsedS),
        closeTo(20 * 55 * 1000, 2000),
      );
    });

    test('a thinned track with points far apart still matches', () {
      final sparse = [
        for (var i = 0; i < run.track.length; i += 3) run.track[i],
      ];
      final times = [
        for (var i = 0; i < run.track.length; i += 3) run.charts.elapsedS[i],
      ];
      final seg = [run.track[12], run.track[30]];
      expect(
        matchSegment(seg, sparse, times, near: 10),
        closeTo(18 * 55 * 1000, 2000),
      );
    });

    test('no samples, no time', () {
      expect(
        matchSegment([run.track[10], run.track[30]], run.track, const []),
        isNull,
      );
    });
  });

  group('clubs', () {
    test(
      'a new private club gets its own keys and a club key sealed to you',
      () async {
        final w = world();
        w.t.replies['POST /v1/clubs'] = ServerReply(200, clubRow());
        w.t.replies['GET /v1/clubs/$c/keys/status'] = const ServerReply(200, {
          'epoch': 0,
          'needs_rotation': false,
          'missing': [],
        });
        w.t.replies['GET /v1/clubs/$c/members?status=active'] =
            const ServerReply(200, {
              'members': [
                {'username': 'maria', 'display_name': '', 'role': 'owner'},
              ],
            });
        w.t.replies['POST /v1/clubs/$c/keys'] = const ServerReply(201, {});
        w.t.replies['PUT /v1/clubs/$c/info'] = const ServerReply(204, {});
        final club = await w.clubs.createClub(
          name: '  Dawn Runners ',
          description: 'Early runs',
          isPublic: false,
          policy: JoinPolicy.request,
        );
        expect(club.id, clubId);
        expect(club.isOwner, isTrue);
        expect(club.name, 'Dawn Runners', reason: 'known on the phone');
        final made = w.t.bodies['POST /v1/clubs']!;
        expect(made['public_key'], 'club-public');
        expect(
          made['name'],
          '',
          reason: 'a private club name never goes readable',
        );
        expect(made['description'], '');
        final info = w.t.bodies['PUT /v1/clubs/$c/info']!;
        expect(info['epoch'], 1);
        expect(info['sealed'], isA<String>());
        expect(made['join_policy'], 'request');
        expect(w.c.keys, contains('club/$clubId#1'));
        final keys = w.t.bodies['POST /v1/clubs/$c/keys']!;
        expect(keys['epoch'], 1);
        expect((keys['envelopes'] as List).single['username'], 'maria');
        expect(w.b.prefs['clubkey:srv.test:acc1:$clubId'], 'club-sealed');
      },
    );

    test('a public club needs no club key', () async {
      final w = world();
      w.t.replies['POST /v1/clubs'] = ServerReply(200, clubRow(public: true));
      await w.clubs.createClub(
        name: 'Riders',
        description: '',
        isPublic: true,
        policy: JoinPolicy.open,
      );
      expect(w.t.calls.where((k) => k.contains('/keys')), isEmpty);
    });

    test('a name is required and kept short', () async {
      final w = world();
      expect(
        () => w.clubs.createClub(
          name: '  ',
          description: '',
          isPublic: false,
          policy: JoinPolicy.open,
        ),
        throwsA(isA<SocialException>()),
      );
      expect(
        () => w.clubs.createClub(
          name: 'x' * 61,
          description: '',
          isPublic: false,
          policy: JoinPolicy.open,
        ),
        throwsA(isA<SocialException>()),
      );
    });

    test('joining an open club makes you a member; asking waits', () async {
      final w = world();
      final club = Club.fromJson(clubRow(role: null, status: 'none'));
      w.t.replies['POST /v1/clubs/$c/join'] = const ServerReply(200, {
        'status': 'active',
      });
      final joined = await w.clubs.join(club);
      expect(joined.isMember, isTrue);
      expect(joined.members, 2);
      w.t.replies['POST /v1/clubs/$c/join'] = const ServerReply(200, {
        'status': 'requested',
      });
      expect((await w.clubs.join(club)).status, ClubStatus.requested);
      w.t.replies['POST /v1/clubs/$c/join'] = const ServerReply(403, {});
      expect(() => w.clubs.join(club), throwsA(isA<SocialException>()));
    });

    test('the owner cannot leave while others are in the club', () async {
      final w = world();
      w.t.replies['POST /v1/clubs/$c/leave'] = const ServerReply(409, {});
      expect(
        () => w.clubs.leave(Club.fromJson(clubRow())),
        throwsA(
          isA<SocialException>().having(
            (e) => e.message,
            'message',
            contains('owner'),
          ),
        ),
      );
    });

    test('an admin hands the current key to members who lack it', () async {
      final w = world();
      w.c.keys.add('club/$clubId#3');
      w.t.replies['GET /v1/clubs/$c'] = ServerReply(200, clubRow());
      w.t.replies['GET /v1/clubs/$c/keys/status'] = const ServerReply(200, {
        'epoch': 3,
        'needs_rotation': false,
        'missing': ['jo'],
      });
      w.t.replies['GET /v1/people/jo/identity'] = const ServerReply(200, {
        'account_id': 'acc2',
        'public': 'jo-keys',
        'claim': 'jo-claim',
      });
      await w.clubs.club(clubId);
      final put = w.t.bodies['PUT /v1/clubs/$c/keys/3']!;
      expect((put['envelopes'] as List).single['username'], 'jo');
    });

    test(
      'after someone leaves, an admin starts a new key for those who stay',
      () async {
        final w = world();
        w.t.replies['GET /v1/clubs/$c'] = ServerReply(200, clubRow());
        w.t.replies['GET /v1/clubs/$c/keys/status'] = const ServerReply(200, {
          'epoch': 1,
          'needs_rotation': true,
          'missing': [],
        });
        w.t.replies['GET /v1/clubs/$c/members?status=active'] =
            const ServerReply(200, {
              'members': [
                {'username': 'maria', 'role': 'owner'},
              ],
            });
        w.t.replies['POST /v1/clubs/$c/keys'] = const ServerReply(201, {});
        await w.clubs.club(clubId);
        expect(w.t.bodies['POST /v1/clubs/$c/keys']!['epoch'], 2);
        expect(w.c.keys, contains('club/$clubId#2'));
      },
    );
  });

  group('club posts', () {
    test(
      'sharing to a private club locks it with the club key and signs it',
      () async {
        final w = world();
        w.c.keys.add('club/$clubId#1');
        w.t.replies['GET /v1/clubs/$c/keys'] = const ServerReply(200, {
          'keys': [
            {
              'epoch': 1,
              'envelope': 'env-1',
              'sealed_by': 'jo',
              'sealed_by_account_id': 'acc2',
            },
          ],
        });
        final member = Club.fromJson(clubRow(role: 'member'));
        await w.clubs.shareToClub(member, LogItem('a1', sampleSummary()));
        final put = w.t.bodies['PUT /v1/posts/<id>']!;
        expect(put['audience'], 'club:$clubId');
        expect(put['epoch'], 1);
        expect(
          utf8.decode(base64Decode(put['body'] as String)),
          startsWith('L:'),
        );
        expect(put['signature'], startsWith('sig:'));
      },
    );

    test('a member without the key yet is told why', () async {
      final w = world();
      w.t.replies['GET /v1/clubs/$c/keys'] = const ServerReply(200, {
        'keys': [],
      });
      expect(
        () => w.clubs.shareToClub(
          Club.fromJson(clubRow(role: 'member')),
          LogItem('a1', sampleSummary()),
        ),
        throwsA(
          isA<SocialException>().having(
            (e) => e.message,
            'message',
            contains('club key'),
          ),
        ),
      );
    });

    test(
      'club posts open with the club key, in the club and in the Feed',
      () async {
        final w = world();
        w.t.replies['GET /v1/clubs/$c/keys'] = const ServerReply(200, {
          'keys': [
            {
              'epoch': 1,
              'envelope': 'env-1',
              'sealed_by': 'jo',
              'sealed_by_account_id': 'acc2',
            },
          ],
        });
        final row = {
          'id': '0123456789abcdef0123456789abcdef',
          'owner': 'jo',
          'owner_account_id': 'acc2',
          'kind': 'activity',
          'audience': 'club:$clubId',
          'epoch': 1,
          'body': sealedFor('0123456789abcdef0123456789abcdef', ride),
          'signature': 'sig:0123456789abcdef0123456789abcdef',
          'created_ms': 1,
        };
        w.t.replies['GET /v1/clubs/$c/posts'] = ServerReply(200, {
          'posts': [row],
        });
        // Only an admin's key is used: the server lists who the admins are.
        w.t.replies['GET /v1/clubs/$c/members?status=active'] = const ServerReply(200, {
          'members': [
            {'username': 'jo', 'role': 'admin', 'status': 'active', 'since_ms': 1},
          ],
        });
        final posts = await w.clubs.clubPosts(Club.fromJson(clubRow()));
        expect(posts.single.lock, PostLock.open);
        expect(posts.single.activity!.name, 'Bridge loop');
        expect(posts.single.clubId, clubId);
        expect(posts.single.scope, 'club/$clubId');
        expect(w.c.opened, contains('club/$clubId#1'));
        // After a restart the identity keys may not be open yet: they are opened first.
        expect(w.p.identityOpened, greaterThan(0));
      },
    );

    test('a key sealed by a member who is not an admin is not used', () async {
      final w = world();
      w.t.replies['GET /v1/clubs/$c/keys'] = const ServerReply(200, {
        'keys': [
          {
            'epoch': 1,
            'envelope': 'env-1',
            'sealed_by': 'jo',
            'sealed_by_account_id': 'acc2',
          },
        ],
      });
      w.t.replies['GET /v1/clubs/$c/members?status=active'] = const ServerReply(200, {
        'members': [
          {'username': 'jo', 'role': 'member', 'status': 'active', 'since_ms': 1},
        ],
      });
      w.t.replies['GET /v1/clubs/$c/posts'] = ServerReply(200, {
        'posts': [
          {
            'id': '0123456789abcdef0123456789abcdef',
            'owner': 'jo',
            'owner_account_id': 'acc2',
            'audience': 'club:$clubId',
            'epoch': 1,
            'body': sealedFor('0123456789abcdef0123456789abcdef', ride),
            'signature': 'sig:0123456789abcdef0123456789abcdef',
          },
        ],
      });
      final posts = await w.clubs.clubPosts(Club.fromJson(clubRow()));
      expect(posts.single.lock, PostLock.waitingForKey);
      expect(w.c.opened, isEmpty);
    });

    test('a key sealed by someone whose keys changed is not opened', () async {
      final w = world();
      w.t.replies['GET /v1/clubs/$c/keys'] = const ServerReply(200, {
        'keys': [
          {
            'epoch': 1,
            'envelope': 'env-1',
            'sealed_by': 'stranger',
            'sealed_by_account_id': 'acc9',
          },
        ],
      });
      w.t.replies['GET /v1/clubs/$c/posts'] = ServerReply(200, {
        'posts': [
          {
            'id': '0123456789abcdef0123456789abcdef',
            'owner': 'jo',
            'owner_account_id': 'acc2',
            'audience': 'club:$clubId',
            'epoch': 1,
            'body': sealedFor('0123456789abcdef0123456789abcdef', ride),
            'signature': 'sig:0123456789abcdef0123456789abcdef',
          },
        ],
      });
      final posts = await w.clubs.clubPosts(Club.fromJson(clubRow()));
      expect(posts.single.lock, PostLock.waitingForKey);
      expect(posts.single.activity, isNull);
    });
  });

  group('events', () {
    test(
      'a private club event is locked; it opens again for members',
      () async {
        final w = world();
        w.c.keys.add('club/$clubId#1');
        w.t.replies['GET /v1/clubs/$c/keys/status'] = const ServerReply(200, {
          'epoch': 1,
          'needs_rotation': false,
          'missing': [],
        });
        final club = Club.fromJson(clubRow());
        final starts = DateTime(2026, 11, 8, 7);
        final e = await w.clubs.saveEvent(
          club,
          title: 'Saturday long run',
          place: 'Riverside bridge',
          details: '16 km easy',
          starts: starts,
          ends: starts.add(const Duration(hours: 2)),
        );
        final put = w.t.bodies['PUT /v1/events/<id>']!;
        expect(put['audience'], 'club:$clubId');
        expect(put['epoch'], 1);
        expect(put['starts_ms'], starts.millisecondsSinceEpoch);
        final sealed = utf8.decode(base64Decode(put['body'] as String));
        expect(sealed, startsWith('L:${e.id}:'));
        expect(sealed, contains('Saturday long run'));

        w.t.replies['GET /v1/clubs/$c/events'] = ServerReply(200, {
          'events': [
            {
              'id': e.id,
              'owner': 'maria',
              'club_id': clubId,
              'audience': 'club:$clubId',
              'epoch': 1,
              'body': put['body'],
              'starts_ms': put['starts_ms'],
              'ends_ms': put['ends_ms'],
              'going': 4,
              'my_rsvp': 'going',
            },
          ],
        });
        final back = (await w.clubs.events(club)).single;
        expect(back.title, 'Saturday long run');
        expect(back.place, 'Riverside bridge');
        expect(back.rsvp, Rsvp.going);
        expect(back.mine, isTrue);
      },
    );

    test(
      'only admins plan events, and an event ends after it starts',
      () async {
        final w = world();
        final t = DateTime(2026, 11, 8, 7);
        expect(
          () => w.clubs.saveEvent(
            Club.fromJson(clubRow(role: 'member')),
            title: 'Run',
            place: '',
            details: '',
            starts: t,
            ends: t.add(const Duration(hours: 1)),
          ),
          throwsA(isA<SocialException>()),
        );
        expect(
          () => w.clubs.saveEvent(
            Club.fromJson(clubRow()),
            title: 'Run',
            place: '',
            details: '',
            starts: t,
            ends: t,
          ),
          throwsA(isA<SocialException>()),
        );
      },
    );

    test('answering changes the going count once', () async {
      final w = world();
      const e = ClubEvent(
        id: 'e1',
        clubId: clubId,
        owner: 'jo',
        startsMs: 0,
        endsMs: 1,
        going: 3,
        mine: false,
        title: 'Run',
      );
      final going = await w.clubs.rsvp(e, Rsvp.going);
      expect(going.going, 4);
      expect(w.t.bodies['PUT /v1/events/e1/rsvp']!['status'], 'going');
      expect((await w.clubs.rsvp(going, Rsvp.going)).going, 4);
      expect((await w.clubs.rsvp(going, Rsvp.no)).going, 3);
    });
  });

  group('challenges', () {
    test('joining signs your total, counted on the phone', () async {
      final w = world();
      final nov = DateTime(2026, 11, 3).millisecondsSinceEpoch;
      w.b.items['a'] = sampleSummary(startMs: nov, distanceM: 12000);
      w.b.items['b'] = sampleSummary(startMs: nov, distanceM: 8000);
      final ch = Challenge(
        id: '33333333333333333333333333333333',
        title: 'November 100 km',
        kind: ChallengeKind.distance,
        sport: 'run',
        target: 100000,
        startsMs: DateTime(2026, 11).millisecondsSinceEpoch,
        endsMs: DateTime(2026, 12).millisecondsSinceEpoch,
        entrants: 5,
        joined: false,
      );
      w.b.accountHandler = (m, a) {
        if (m == 'account_sign') {
          expect(a['kind'], 'entry');
          expect(a['challenge_id'], ch.id);
          expect(a['value'], 20000);
          return {'signature': 'entry-sig'};
        }
        return w.c.call(m, a);
      };
      final joined = await w.clubs.joinChallenge(ch);
      expect(joined.joined, isTrue);
      expect(joined.value, 20000);
      expect(joined.entrants, 6);
      final put = w.t.bodies['PUT /v1/challenges/<id>/entry']!;
      expect(put['value'], 20000);
      expect(put['signature'], 'entry-sig');
      expect(w.b.prefs['entry:srv.test:acc1:${ch.id}'], '20000');
    });

    test('your total is sent again when your activities changed it', () async {
      final w = world();
      final nov = DateTime(2026, 11, 3).millisecondsSinceEpoch;
      w.b.items['a'] = sampleSummary(startMs: nov, distanceM: 12000);
      final row = {
        'id': '33333333333333333333333333333333',
        'title': 'November',
        'kind': 'distance',
        'sport': '',
        'target': 100000,
        'starts_ms': DateTime(2026, 11).millisecondsSinceEpoch,
        'ends_ms': DateTime(2099).millisecondsSinceEpoch,
        'entrants': 2,
        'joined': true,
      };
      w.t.replies['GET /v1/challenges'] = ServerReply(200, {
        'challenges': [row],
      });
      w.b.prefs['entry:srv.test:acc1:${row['id']}'] = '5000';
      final list = await w.clubs.challenges();
      expect(list.single.value, 12000);
      expect(w.t.bodies['PUT /v1/challenges/<id>/entry']!['value'], 12000);

      // Unchanged: nothing is sent.
      w.t.calls.clear();
      await w.clubs.challenges();
      expect(w.t.calls, isNot(contains('PUT /v1/challenges/<id>/entry')));
    });

    test('a private club challenge title goes only sealed', () async {
      final w = world();
      w.t.replies['GET /v1/clubs/$c'] = ServerReply(200, {
        ...clubRow(),
        'name': '',
        'description': '',
        'info_sealed': 'sealed-info',
        'info_epoch': 1,
      });
      w.t.replies['GET /v1/clubs/$c/keys/status'] = const ServerReply(200, {
        'epoch': 1,
        'needs_rotation': false,
        'missing': [],
      });
      w.c.keys.add('club/$clubId#1');
      w.t.replies['POST /v1/challenges'] = const ServerReply(201, {});
      await w.clubs.createChallenge(
        title: 'Climb month',
        kind: ChallengeKind.climb,
        sport: '',
        target: 3000,
        starts: DateTime(2026, 11),
        ends: DateTime(2026, 12),
        clubId: clubId,
      );
      final sent = w.t.bodies['POST /v1/challenges']!;
      expect(sent['title'], '', reason: 'nothing readable');
      expect(sent['title_sealed'], isA<String>());
      expect(sent['title_epoch'], 1);
    });

    test('a club challenge from a member is refused with a reason', () async {
      final w = world();
      w.t.replies['GET /v1/clubs/$c'] = ServerReply(
        200,
        clubRow(role: 'member'),
      );
      w.t.replies['POST /v1/challenges'] = const ServerReply(403, {});
      expect(
        () => w.clubs.createChallenge(
          title: 'Climb month',
          kind: ChallengeKind.climb,
          sport: '',
          target: 3000,
          starts: DateTime(2026, 11),
          ends: DateTime(2026, 12),
          clubId: clubId,
        ),
        throwsA(
          isA<SocialException>().having(
            (e) => e.message,
            'message',
            contains('admins'),
          ),
        ),
      );
    });
  });

  group('segments', () {
    test(
      'your time on a nearby segment is found, then published signed',
      () async {
        final w = world();
        final run = straightRun();
        w.b.items['r1'] = run;
        w.t.replies['GET /v1/segments?bbox=47.00000,8.00000,47.05000,8.05000'] =
            ServerReply(200, {
              'segments': [
                {
                  'id': '11111111111111111111111111111111',
                  'name': 'River climb',
                  'sport': 'run',
                  'distance_m': 445,
                  'points': [
                    [run.track[10].$1, run.track[10].$2],
                    [run.track[30].$1, run.track[30].$2],
                  ],
                },
                {
                  'id': '44444444444444444444444444444444',
                  'name': 'Bridge sprint',
                  'sport': 'ride',
                  'points': [
                    [run.track[10].$1, run.track[10].$2],
                    [run.track[30].$1, run.track[30].$2],
                  ],
                },
              ],
            });
        final found = await w.clubs.segmentsOn('r1');
        expect(
          found.single.segment.name,
          'River climb',
          reason: 'rides skipped',
        );
        expect(found.single.elapsedMs, closeTo(1100000, 2000));
        expect(found.single.published, isFalse);

        w.b.accountHandler = (m, a) {
          if (m == 'account_sign') {
            expect(a['kind'], 'effort');
            expect(a['segment_id'], '11111111111111111111111111111111');
            expect(a['elapsed_ms'], found.single.elapsedMs);
            expect(a['day'], '2026-01-01');
            return {'signature': 'effort-sig'};
          }
          return w.c.call(m, a);
        };
        final done = await w.clubs.publishEffort(found.single);
        expect(done.published, isTrue);
        final put = w.t.bodies['PUT /v1/segments/<id>/efforts/<id>']!;
        expect(put['signature'], 'effort-sig');
        expect(put.keys, isNot(contains('track')));

        // Remembered: found again as published, and withdrawn on request.
        final again = await w.clubs.segmentsOn('r1');
        expect(again.single.publishedId, done.publishedId);
        final back = await w.clubs.withdrawEffort(again.single);
        expect(back.published, isFalse);
        expect(w.t.calls, contains('DELETE /v1/segments/<id>/efforts/<id>'));
      },
    );

    test('a segment is 100 m to 100 km long', () async {
      final w = world();
      expect(
        () => w.clubs.createSegment(
          name: 'Tiny',
          sport: 'run',
          points: const [(47.0, 8.0), (47.0001, 8.0)],
        ),
        throwsA(isA<SocialException>()),
      );
      final run = straightRun();
      final s = await w.clubs.createSegment(
        name: 'River climb',
        sport: 'run',
        points: run.track,
      );
      expect(s.distanceM, greaterThan(1000));
      expect(
        (w.t.bodies['POST /v1/segments']!['points'] as List).length,
        run.track.length,
      );
    });

    test('a new segment goes with its owner signature over exactly what is sent', () async {
      final w = world();
      Map<String, Object?>? signed;
      w.b.accountHandler = (m, a) {
        if (m == 'account_sign') {
          signed = a;
          return {'signature': 'seg-sig'};
        }
        return w.c.call(m, a);
      };
      await w.clubs.createSegment(name: 'River climb', sport: 'run', points: straightRun().track);
      final sent = w.t.bodies['POST /v1/segments']!;
      expect(sent['signature'], 'seg-sig');
      expect(signed!['kind'], 'segment');
      for (final k in ['id', 'name', 'sport', 'points']) {
        expect(signed![k], sent[k], reason: k);
      }
    });

    test('a shared route goes with a version stamp, and past the version the server has when a clock is behind', () async {
      final w = world();
      // The server keeps saying a newer version exists (9e12 ms is far in the future).
      w.t.replies['PUT /v1/routes/<id>'] = const ServerReply(409, {});
      w.t.replies['GET /v1/versions/route/<id>'] = const ServerReply(200, {'version': 9000000000000, 'deleted': false});
      final line = [(47.0, 8.0), (47.01, 8.01), (47.02, 8.02)];
      await expectLater(
        w.clubs.publishRoute('22222222222222222222222222222222', 'Lake loop', 'run', line),
        throwsA(isA<SocialException>()),
      );
      // Two tries: the second asked which version the server has, and went past it.
      expect(w.t.calls.where((c) => c == 'PUT /v1/routes/<id>').length, 2);
      expect(w.t.calls, contains('GET /v1/versions/route/<id>'));
      final last = w.t.bodies['PUT /v1/routes/<id>']!;
      expect(last['version'], 9000000000001);
      expect(last['stamp'], 'stamp:22222222222222222222222222222222:9000000000001');
    });

    test('withdrawing a shared route sends a signed deletion', () async {
      final w = world();
      w.t.replies['DELETE /v1/routes/<id>'] = const ServerReply(204, {});
      await w.clubs.withdrawRoute('22222222222222222222222222222222');
      final sent = w.t.bodies['DELETE /v1/routes/<id>']!;
      expect(sent['signature'], startsWith('del:22222222222222222222222222222222:'));
      expect(sent['version'], greaterThan(0));
    });

    test('when it cannot be signed now, the segment still goes, unsigned', () async {
      final w = world();
      w.b.accountHandler = (m, a) {
        if (m == 'account_sign') throw BackendError('no_identity');
        return w.c.call(m, a);
      };
      await w.clubs.createSegment(name: 'River climb', sport: 'run', points: straightRun().track);
      expect(w.t.bodies['POST /v1/segments']!.containsKey('signature'), isFalse);
    });
  });

  test('signed out, clubs are not available', () {
    expect(NoClubService().available, isFalse);
  });

  group('public routes and segments by area', () {
    final box = (47.0, 8.0, 47.1, 8.1);

    test('the server is only ever told an area of about 5 km', () async {
      // Rounded outward to a 0.05 degree grid: the exact box of a view or of an activity would
      // say where someone is or where they start (security pass 2026-12-03).
      final w = world();
      const asked = 'bbox=47.00000,8.00000,47.10000,8.10000';
      w.t.replies['GET /v1/segments?$asked'] = const ServerReply(200, {});
      w.t.replies['GET /v1/routes?$asked'] = const ServerReply(200, {});
      const exact = (47.01234, 8.04567, 47.05678, 8.07891);
      await w.clubs.segmentsIn(exact);
      await w.clubs.publicRoutesIn(exact);
      w.b.items['r1'] = straightRun();
      const run = 'bbox=47.00000,8.00000,47.05000,8.05000';
      w.t.replies['GET /v1/segments?$run'] = const ServerReply(200, {});
      await w.clubs.segmentsOn('r1');
      expect(w.t.calls.where((c) => c.contains('bbox')), [
        'GET /v1/segments?$asked',
        'GET /v1/routes?$asked',
        'GET /v1/segments?$run',
      ]);
    });

    test('segments in a box are asked for by the box and read back', () async {
      final w = world();
      w.t.replies['GET /v1/segments?bbox=47.00000,8.00000,47.10000,8.10000'] =
          const ServerReply(200, {
            'segments': [
              {
                'id': '11111111111111111111111111111111',
                'name': 'River sprint',
                'sport': 'run',
                'distance_m': 220,
                'created_by': 'jo',
                'points': [
                  [47.0, 8.0],
                  [47.002, 8.0],
                ],
              },
            ],
          });
      final got = await w.clubs.segmentsIn(box);
      expect(got.single.name, 'River sprint');
      expect(got.single.createdBy, 'jo');
      expect(w.t.calls, [
        'GET /v1/segments?bbox=47.00000,8.00000,47.10000,8.10000',
      ]);
    });

    test('public routes in a box come without their lines', () async {
      final w = world();
      w.t.replies['GET /v1/routes?bbox=47.00000,8.00000,47.10000,8.10000'] =
          const ServerReply(200, {
            'routes': [
              {
                'id': '22222222222222222222222222222222',
                'owner': 'jo',
                'name': 'Lake loop',
                'sport': 'run',
                'distance_m': 6200.5,
              },
            ],
          });
      final got = await w.clubs.publicRoutesIn(box);
      expect(got.single.owner, 'jo');
      expect(got.single.distanceM, 6200.5);
    });

    test('one public route is decoded from its body', () async {
      final w = world();
      final line = [(47.0, 8.0), (47.001, 8.001), (47.002, 8.002)];
      w.t.replies['GET /v1/routes/<id>'] = ServerReply(200, {
        'id': '22222222222222222222222222222222',
        'owner': 'jo',
        'name': 'Lake loop',
        'sport': 'run',
        'distance_m': 300,
        'body': encodePublicBody(line),
      });
      final r = await w.clubs.publicRoute('22222222222222222222222222222222');
      expect(r.listing.name, 'Lake loop');
      expect(r.points, hasLength(3));
      expect(r.points.last.$1, closeTo(47.002, 1e-9));
    });

    test('a route in a form this version cannot read says so', () async {
      final w = world();
      w.t.replies['GET /v1/routes/<id>'] = const ServerReply(200, {
        'id': '22222222222222222222222222222222',
        'owner': 'jo',
        'name': 'Odd',
        'sport': 'run',
        'distance_m': 300,
        'body': 'bm90IGpzb24=',
      });
      expect(
        () => w.clubs.publicRoute('22222222222222222222222222222222'),
        throwsA(
          isA<SocialException>().having(
            (e) => e.message,
            'message',
            contains('cannot read'),
          ),
        ),
      );
    });

    test('publishing sends the name, sport, body and the same line', () async {
      final w = world();
      w.t.replies['PUT /v1/routes/<id>'] = const ServerReply(204, {});
      final line = [(47.0, 8.0), (47.01, 8.01), (47.02, 8.02)];
      await w.clubs.publishRoute(
        '22222222222222222222222222222222',
        'Lake loop',
        'run',
        line,
      );
      final sent = w.t.bodies['PUT /v1/routes/<id>']!;
      expect(sent['name'], 'Lake loop');
      expect(sent['sport'], 'run');
      expect(decodePublicBody(sent['body'] as String), hasLength(3));
      expect(sent['points'], [
        [47.0, 8.0],
        [47.01, 8.01],
        [47.02, 8.02],
      ]);
      // The owner signature and the version stamp cover only these; they say nothing more about
      // the activity.
      expect(sent.keys.toSet().difference({'signature', 'version', 'stamp'}), {
        'name',
        'sport',
        'body',
        'points',
      }, reason: 'nothing else about the activity is sent');
    });

    test('a rejected publish says why', () async {
      final w = world();
      w.t.replies['PUT /v1/routes/<id>'] = const ServerReply(400, {
        'error': 'a line needs between 2 and 5000 points',
      });
      expect(
        () => w.clubs.publishRoute(
          '22222222222222222222222222222222',
          'x',
          'run',
          const [(47.0, 8.0)],
        ),
        throwsA(isA<SocialException>()),
      );
    });

    test('stopping sharing works, and already gone counts as done', () async {
      final w = world();
      w.t.replies['DELETE /v1/routes/<id>'] = const ServerReply(204, {});
      await w.clubs.withdrawRoute('22222222222222222222222222222222');
      w.t.replies['DELETE /v1/routes/<id>'] = const ServerReply(404, {
        'error': 'no such route',
      });
      await w.clubs.withdrawRoute('22222222222222222222222222222222');
      w.t.replies['DELETE /v1/routes/<id>'] = const ServerReply(500, {});
      expect(
        () => w.clubs.withdrawRoute('22222222222222222222222222222222'),
        throwsA(isA<SocialException>()),
      );
    });
  });
}
