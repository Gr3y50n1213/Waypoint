import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/challenge_screens.dart';
import 'package:waypoint_app/club_screens.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_haptics.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/segment_screens.dart';
import 'package:waypoint_app/social_service.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';
import 'support/fake_social.dart';

Widget host(Widget child) => MaterialApp(
  theme: buildTheme(WaypointColors.light, Brightness.light),
  home: Scaffold(body: child),
);

void setSize(WidgetTester t) {
  t.view.physicalSize = const Size(412, 915);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
}

Club makeClub({
  String id = 'c1',
  String name = 'Dawn Runners',
  ClubStatus status = ClubStatus.active,
  ClubRole? role = ClubRole.owner,
  JoinPolicy policy = JoinPolicy.request,
  bool public = false,
  int members = 3,
}) => Club(
  id: id,
  name: name,
  description: 'Early runs, every pace welcome.',
  isPublic: public,
  policy: policy,
  members: members,
  role: role,
  status: status,
);

/// Clubs in memory; [fail] makes the next action throw with that message.
class FakeClubs extends ClubService {
  final calls = <String>[];
  String? fail;
  List<Club> mine = [];
  List<Club> found = [];
  List<ClubEvent> eventList = [];
  List<Challenge> challengeList = [];
  List<Standing> rows = [];
  List<SegmentEffort> efforts = [];

  /// Who the server says is going; answering Going adds you.
  final goingNames = <String>['jo'];
  List<ClubMember> active = [];
  List<ClubMember> asked = [];
  Club? viewed;

  void _maybeFail() {
    final f = fail;
    if (f != null) {
      fail = null;
      throw SocialException(f);
    }
  }

  @override
  bool get available => true;
  @override
  Future<List<Club>> myClubs() async => mine;
  @override
  Future<List<Club>> searchClubs(String query) async {
    calls.add('search $query');
    return found;
  }

  @override
  Future<Club> club(String id) async =>
      viewed ?? mine.firstWhere((c) => c.id == id);
  @override
  Future<Club> createClub({
    required String name,
    required String description,
    required bool isPublic,
    required JoinPolicy policy,
  }) async {
    _maybeFail();
    calls.add('create $name ${isPublic ? 'public' : 'private'} ${policy.name}');
    return makeClub(id: 'new', name: name, public: isPublic, policy: policy);
  }

  @override
  Future<void> editClub(
    Club club, {
    required String name,
    required String description,
    required JoinPolicy policy,
  }) async => calls.add('edit $name');
  @override
  Future<void> deleteClub(Club club) async => calls.add('delete');
  @override
  Future<Club> join(Club c) async {
    _maybeFail();
    calls.add('join ${c.id}');
    final after = c.withStatus(
      c.policy == JoinPolicy.open ? ClubStatus.active : ClubStatus.requested,
      role: ClubRole.member,
    );
    if (viewed?.id == c.id) viewed = after;
    return after;
  }

  @override
  Future<void> leave(Club club) async {
    _maybeFail();
    calls.add('leave');
  }

  @override
  Future<List<ClubMember>> members(
    Club club, {
    ClubStatus status = ClubStatus.active,
  }) async => switch (status) {
    ClubStatus.requested => asked,
    ClubStatus.active => active,
    _ => const [],
  };
  @override
  Future<void> memberAction(Club club, String username, String action) async {
    _maybeFail();
    calls.add('$action $username');
    if (action == 'approve') asked = [];
  }

  @override
  Future<List<FeedPost>> clubPosts(Club club, {int? before}) async => const [];
  @override
  Future<void> shareToClub(Club club, LogItem item) async =>
      calls.add('share ${item.id}');
  @override
  Future<List<BoardRow>> board(
    Club club,
    BoardPeriod period,
    BoardMeasure by,
  ) async => const [BoardRow('jo', 42000, 12000, 300)];
  @override
  Future<List<ClubEvent>> events(Club club) async => eventList;
  @override
  Future<List<ClubEvent>> upcoming() async => eventList;
  @override
  Future<ClubEvent> saveEvent(
    Club club, {
    String? id,
    required String title,
    required String place,
    required String details,
    required DateTime starts,
    required DateTime ends,
    (double, double)? pin,
  }) async {
    calls.add('event $title $place');
    return ClubEvent(
      id: 'e',
      clubId: club.id,
      owner: 'me',
      startsMs: starts.millisecondsSinceEpoch,
      endsMs: ends.millisecondsSinceEpoch,
      going: 0,
      mine: true,
      title: title,
      place: place,
    );
  }

  @override
  Future<void> deleteEvent(ClubEvent event) async => calls.add('cancel');
  @override
  Future<ClubEvent> rsvp(ClubEvent event, Rsvp answer) async {
    _maybeFail();
    calls.add('rsvp ${answer.name}');
    goingNames.remove('maria');
    if (answer == Rsvp.going) goingNames.add('maria');
    return event.withRsvp(answer);
  }

  @override
  Future<EventPeople> people(ClubEvent event) async =>
      EventPeople([...goingNames], const ['sam']);
  @override
  Future<List<Challenge>> challenges() async => challengeList;
  @override
  Future<Challenge> createChallenge({
    required String title,
    required ChallengeKind kind,
    required String sport,
    required int target,
    required DateTime starts,
    required DateTime ends,
    String? clubId,
  }) async {
    calls.add('challenge $title ${kind.name} $target $sport');
    return ch(title: title, target: target, joined: true);
  }

  @override
  Future<Challenge> joinChallenge(Challenge c) async {
    _maybeFail();
    calls.add('join challenge');
    return c.copyWith(joined: true, value: 40000);
  }

  @override
  Future<void> leaveChallenge(Challenge c) async =>
      calls.add('leave challenge');
  @override
  Future<List<Standing>> standings(Challenge c) async => rows;
  @override
  Future<List<SegmentEffort>> segmentsOn(String activityId) async => efforts;
  @override
  Future<SegmentEffort> publishEffort(SegmentEffort e) async {
    calls.add('publish');
    return e.withPublished('p1');
  }

  @override
  Future<SegmentEffort> withdrawEffort(SegmentEffort e) async {
    calls.add('withdraw');
    return e.withPublished(null);
  }

  @override
  Future<List<SegmentRow>> leaderboard(Segment s, String period) async {
    calls.add('board $period');
    return const [
      SegmentRow(
        rank: 1,
        effortId: 'x',
        name: 'Tyra',
        elapsedMs: 298000,
        day: '2026-11-01',
        mine: false,
      ),
    ];
  }

  @override
  Future<Segment> createSegment({
    required String name,
    required String sport,
    required List<(double, double)> points,
  }) async => throw UnimplementedError();
}

Challenge ch({
  String title = 'November 100 km',
  int target = 100000,
  int? value,
  bool joined = false,
}) {
  final now = DateTime.now();
  return Challenge(
    id: 'ch1',
    title: title,
    kind: ChallengeKind.distance,
    sport: '',
    target: target,
    startsMs: now.subtract(const Duration(days: 3)).millisecondsSinceEpoch,
    endsMs: now.add(const Duration(days: 26)).millisecondsSinceEpoch,
    entrants: 87,
    joined: joined,
    value: value,
  );
}

AppDeps deps(FakeClubs clubs, {FakeBackend? backend}) => AppDeps(
  backend: backend ?? FakeBackend(),
  clubs: clubs,
  account: FakeAccount(
    session: const AccountSession(
      token: 't',
      accountId: 'a1',
      username: 'maria',
    ),
  ),
);

void main() {
  setUp(WpHaptics.played.clear);

  group('Clubs view', () {
    testWidgets('lists your clubs, invitations and requests', (t) async {
      setSize(t);
      final c = FakeClubs()
        ..mine = [
          makeClub(),
          makeClub(
            id: 'c2',
            name: 'Trail Tuesdays',
            status: ClubStatus.requested,
            role: null,
          ),
          makeClub(
            id: 'c3',
            name: 'Riverside Riders',
            status: ClubStatus.invited,
            role: null,
          ),
        ];
      await t.pumpWidget(host(ClubsView(deps: deps(c))));
      await t.pumpAndSettle();
      expect(find.text('INVITATIONS'), findsOneWidget);
      expect(find.text('Riverside Riders'), findsOneWidget);
      expect(find.text('Asked'), findsOneWidget);
      expect(find.text('Owner'), findsOneWidget);
      await t.tap(find.text('Accept'));
      await t.pumpAndSettle();
      expect(c.calls, contains('join c3'));
      expect(WpHaptics.played, contains(WpHaptic.confirm));
    });

    testWidgets(
      'on a tablet: your clubs on the left, finding one on the right',
      (t) async {
        t.view.physicalSize = const Size(1000, 900);
        t.view.devicePixelRatio = 1.0;
        addTearDown(t.view.reset);
        final c = FakeClubs()..mine = [makeClub()];
        await t.pumpWidget(host(ClubsView(deps: deps(c))));
        await t.pumpAndSettle();
        final yours = t.getTopLeft(find.text('YOUR CLUBS'));
        final find2 = t.getTopLeft(find.text('FIND A CLUB'));
        expect(find2.dx, greaterThan(yours.dx + 300), reason: 'side by side');
        expect(find2.dy, closeTo(yours.dy, 40));
        expect(t.takeException(), isNull);
      },
    );

    testWidgets('with no clubs: say what a club is and offer to start one', (
      t,
    ) async {
      setSize(t);
      await t.pumpWidget(host(ClubsView(deps: deps(FakeClubs()))));
      await t.pumpAndSettle();
      expect(find.textContaining('No clubs yet'), findsOneWidget);
      await t.tap(find.text('Start a club'));
      await t.pumpAndSettle();
      expect(find.text('Start club'), findsOneWidget);
    });

    testWidgets('searching finds public clubs to join or ask', (t) async {
      setSize(t);
      final c = FakeClubs()
        ..found = [
          makeClub(
            id: 'o',
            name: 'Open Riders',
            status: ClubStatus.none,
            role: null,
            policy: JoinPolicy.open,
            public: true,
          ),
          makeClub(
            id: 'i',
            name: 'Invite Club',
            status: ClubStatus.none,
            role: null,
            policy: JoinPolicy.invite,
            public: true,
          ),
        ];
      await t.pumpWidget(host(ClubsView(deps: deps(c))));
      await t.pumpAndSettle();
      await t.enterText(find.byType(EditableText), 'ri');
      await t.pump(const Duration(milliseconds: 500));
      await t.pumpAndSettle();
      expect(c.calls, contains('search ri'));
      expect(find.text('Invite only'), findsOneWidget);
      await t.tap(find.text('Join'));
      await t.pumpAndSettle();
      expect(c.calls, contains('join o'));
      expect(find.text('Joined'), findsOneWidget);
    });

    testWidgets('a refused join plays the reject haptic and says why', (
      t,
    ) async {
      setSize(t);
      final c = FakeClubs()
        ..fail = 'The server could not do that.'
        ..mine = [makeClub(id: 'c3', status: ClubStatus.invited, role: null)];
      await t.pumpWidget(host(ClubsView(deps: deps(c))));
      await t.pumpAndSettle();
      await t.tap(find.text('Accept'));
      await t.pumpAndSettle();
      expect(WpHaptics.played, contains(WpHaptic.reject));
      expect(find.text('The server could not do that.'), findsOneWidget);
    });
  });

  group('A club', () {
    testWidgets('a member sees Share, the tabs and the leaderboard', (t) async {
      setSize(t);
      final c = FakeClubs()..viewed = makeClub(role: ClubRole.member);
      await t.pumpWidget(
        host(
          ClubPage(
            deps: deps(c),
            club: makeClub(role: ClubRole.member),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Share'), findsOneWidget);
      expect(find.text('Invite'), findsNothing, reason: 'admins invite');
      await t.tap(find.text('Board'));
      await t.pumpAndSettle();
      expect(find.text('jo'), findsOneWidget);
      expect(find.text('42.0 km'), findsOneWidget);
    });

    testWidgets('an admin invites by username', (t) async {
      setSize(t);
      final c = FakeClubs()..viewed = makeClub();
      await t.pumpWidget(host(ClubPage(deps: deps(c), club: makeClub())));
      await t.pumpAndSettle();
      await t.tap(find.text('Invite'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(EditableText), 'jo');
      await t.pump();
      await t.tap(find.text('Send invitation'));
      await t.pumpAndSettle();
      expect(c.calls, contains('invite jo'));
      expect(find.text('Invited @jo.'), findsOneWidget);
    });

    testWidgets('an admin lets people in from the Members tab', (t) async {
      setSize(t);
      final c = FakeClubs()
        ..viewed = makeClub()
        ..active = [
          const ClubMember(
            username: 'maria',
            displayName: 'Maria',
            role: ClubRole.owner,
            sinceMs: 0,
          ),
        ]
        ..asked = [
          const ClubMember(
            username: 'sam',
            displayName: 'Sam',
            role: ClubRole.member,
            sinceMs: 0,
          ),
        ];
      await t.pumpWidget(host(ClubPage(deps: deps(c), club: makeClub())));
      await t.pumpAndSettle();
      await t.tap(find.text('Members'));
      await t.pumpAndSettle();
      expect(find.text('ASKING TO JOIN'), findsOneWidget);
      expect(find.text('Maria (you)'), findsOneWidget);
      await t.tap(find.text('Let in'));
      await t.pumpAndSettle();
      expect(c.calls, contains('approve sam'));
      expect(find.text('ASKING TO JOIN'), findsNothing);
    });

    testWidgets('someone outside a private club is told how to get in', (
      t,
    ) async {
      setSize(t);
      final outside = makeClub(status: ClubStatus.none, role: null);
      final c = FakeClubs()..viewed = outside;
      await t.pumpWidget(host(ClubPage(deps: deps(c), club: outside)));
      await t.pumpAndSettle();
      expect(find.text('Ask to join'), findsOneWidget);
      expect(find.text('Posts'), findsNothing);
      await t.tap(find.text('Ask to join'));
      await t.pumpAndSettle();
      expect(c.calls, contains('join c1'));
      expect(find.text('Waiting for an admin'), findsOneWidget);
    });

    testWidgets('leaving asks first', (t) async {
      setSize(t);
      final c = FakeClubs()
        ..viewed = makeClub(role: ClubRole.member, public: true);
      await t.pumpWidget(
        host(
          ClubPage(
            deps: deps(c),
            club: makeClub(role: ClubRole.member, public: true),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('More actions'));
      await t.pumpAndSettle();
      await t.tap(find.text('Leave club'));
      await t.pumpAndSettle();
      expect(c.calls, isNot(contains('leave')));
      await t.tap(find.text('Leave'));
      await t.pumpAndSettle();
      expect(c.calls, contains('leave'));
    });
  });

  group('Starting a club', () {
    testWidgets('needs a name; private and ask-to-join by default', (t) async {
      setSize(t);
      final c = FakeClubs();
      await t.pumpWidget(host(ClubFormPage(deps: deps(c))));
      await t.pumpAndSettle();
      final start = find.text('Start club');
      await t.tap(start);
      await t.pumpAndSettle();
      expect(c.calls, isEmpty, reason: 'disabled without a name');
      await t.enterText(find.byType(EditableText).first, 'Dawn Runners');
      await t.pumpAndSettle();
      await t.tap(find.text('Open'));
      await t.pumpAndSettle();
      await t.tap(find.text('Start club'));
      await t.pumpAndSettle();
      expect(c.calls, contains('create Dawn Runners private open'));
      expect(WpHaptics.played, contains(WpHaptic.success));
    });
  });

  group('An event', () {
    final starts = DateTime.now().add(const Duration(days: 2));
    ClubEvent ev({Rsvp? rsvp, int going = 3}) => ClubEvent(
      id: 'e1',
      clubId: 'c1',
      owner: 'jo',
      startsMs: starts.millisecondsSinceEpoch,
      endsMs: starts.add(const Duration(hours: 2)).millisecondsSinceEpoch,
      going: going,
      mine: false,
      rsvp: rsvp,
      title: 'Saturday long run',
      place: 'Riverside bridge',
      details: '16 km easy',
    );

    testWidgets('answering Going counts you at once, with a success haptic', (
      t,
    ) async {
      setSize(t);
      final c = FakeClubs();
      await t.pumpWidget(host(EventPage(deps: deps(c), event: ev())));
      await t.pumpAndSettle();
      expect(find.text('Riverside bridge'), findsOneWidget);
      // The fake lists one person going: the fresh list wins over the count it opened with.
      expect(find.text('1 GOING'), findsOneWidget);
      await t.tap(find.text('Going').first);
      await t.pumpAndSettle();
      expect(c.calls, contains('rsvp going'));
      expect(find.text('2 GOING'), findsOneWidget);
      expect(WpHaptics.played, contains(WpHaptic.success));
    });

    testWidgets('a refused answer is put back', (t) async {
      setSize(t);
      final c = FakeClubs()..fail = 'No connection.';
      await t.pumpWidget(host(EventPage(deps: deps(c), event: ev())));
      await t.pumpAndSettle();
      await t.tap(find.text('Maybe').first);
      await t.pumpAndSettle();
      expect(find.text('1 GOING'), findsOneWidget);
      expect(find.text('No connection.'), findsOneWidget);
      expect(WpHaptics.played, contains(WpHaptic.reject));
    });

    testWidgets('a locked event says why its details are hidden', (t) async {
      setSize(t);
      final locked = ClubEvent(
        id: 'e2',
        clubId: 'c1',
        owner: 'jo',
        startsMs: starts.millisecondsSinceEpoch,
        endsMs: starts.millisecondsSinceEpoch + 1,
        going: 0,
        mine: false,
      );
      await t.pumpWidget(
        host(EventPage(deps: deps(FakeClubs()), event: locked)),
      );
      await t.pumpAndSettle();
      expect(find.text('Locked event'), findsOneWidget);
      expect(find.textContaining('club key has not reached'), findsOneWidget);
    });

    testWidgets('planning an event needs a title', (t) async {
      setSize(t);
      final c = FakeClubs();
      await t.pumpWidget(host(EventFormPage(deps: deps(c), club: makeClub())));
      await t.pumpAndSettle();
      await t.tap(find.text('Create event'));
      await t.pumpAndSettle();
      expect(c.calls, isEmpty);
      await t.enterText(find.byType(EditableText).first, 'Long run');
      await t.enterText(find.byType(EditableText).at(1), 'Bridge');
      await t.pumpAndSettle();
      await t.tap(find.text('Create event'));
      await t.pumpAndSettle();
      expect(c.calls, contains('event Long run Bridge'));
    });
  });

  group('Challenges', () {
    testWidgets('your challenges show progress; others can be joined', (
      t,
    ) async {
      setSize(t);
      final c = FakeClubs()
        ..challengeList = [
          ch(value: 62300, joined: true),
          Challenge(
            id: 'ch2',
            title: '30 active days',
            kind: ChallengeKind.count,
            sport: '',
            target: 30,
            startsMs: DateTime.now()
                .add(const Duration(days: 5))
                .millisecondsSinceEpoch,
            endsMs: DateTime.now()
                .add(const Duration(days: 40))
                .millisecondsSinceEpoch,
            entrants: 12,
            joined: false,
          ),
        ];
      await t.pumpWidget(host(ChallengesView(deps: deps(c))));
      await t.pumpAndSettle();
      expect(find.text('62%'), findsOneWidget);
      expect(find.text('62.3 km of 100 km'), findsOneWidget);
      expect(find.textContaining('Starts in 5 days'), findsOneWidget);
      await t.tap(find.text('Join'));
      await t.pumpAndSettle();
      expect(c.calls, contains('join challenge'));
    });

    testWidgets('a finished challenge is celebrated once', (t) async {
      setSize(t);
      final c = FakeClubs()
        ..rows = const [
          Standing(rank: 1, name: 'Jo', value: 120000, done: true, mine: false),
          Standing(rank: 9, name: 'Me', value: 100000, done: true, mine: true),
        ];
      await t.pumpWidget(
        host(
          ChallengePage(
            deps: deps(c),
            challenge: ch(value: 100000, joined: true),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Challenge complete'), findsOneWidget);
      expect(find.text('Finisher'), findsOneWidget);
      expect(find.text('You'), findsOneWidget);
      expect(
        WpHaptics.played.where((h) => h == WpHaptic.success),
        hasLength(1),
      );
    });

    testWidgets('a challenge in progress shows what a day it takes', (t) async {
      setSize(t);
      await t.pumpWidget(
        host(
          ChallengePage(
            deps: deps(FakeClubs()),
            challenge: ch(value: 48000, joined: true),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('48'), findsOneWidget);
      expect(find.text('2.0 km'), findsOneWidget, reason: '52 km in 26 days');
      expect(find.text('a day to finish'), findsOneWidget);
    });

    testWidgets('starting a challenge turns the target into metres', (t) async {
      setSize(t);
      final c = FakeClubs();
      await t.pumpWidget(host(ChallengeFormPage(deps: deps(c))));
      await t.pumpAndSettle();
      await t.enterText(find.byType(EditableText).first, 'November 100 km');
      await t.enterText(find.byType(EditableText).at(1), '100');
      await t.pumpAndSettle();
      await t.tap(find.text('Run'));
      await t.pumpAndSettle();
      await t.scrollUntilVisible(
        find.text('Start and join'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Start and join'));
      await t.pumpAndSettle();
      expect(
        c.calls,
        contains('challenge November 100 km distance 100000 run'),
      );
    });
  });

  group('Segments', () {
    const seg = Segment(
      id: 's1',
      name: 'River climb',
      sport: 'run',
      points: [(47.0, 8.0), (47.01, 8.0)],
      distanceM: 1200,
    );

    testWidgets('matched segments can be published and withdrawn', (t) async {
      setSize(t);
      final c = FakeClubs()
        ..efforts = const [
          SegmentEffort(
            segment: seg,
            activityId: 'a1',
            elapsedMs: 401000,
            day: '2026-11-04',
          ),
        ];
      await t.pumpWidget(
        host(
          SingleChildScrollView(
            child: SegmentsSection(deps: deps(c), activityId: 'a1'),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('River climb'), findsOneWidget);
      expect(find.textContaining('6:41'), findsOneWidget);
      await t.tap(find.text('Publish'));
      await t.pumpAndSettle();
      expect(c.calls, contains('publish'));
      expect(find.textContaining('on the leaderboard'), findsOneWidget);
      expect(WpHaptics.played, contains(WpHaptic.success));
      await t.tap(find.text('Withdraw'));
      await t.pumpAndSettle();
      expect(c.calls, contains('withdraw'));
    });

    testWidgets('nothing is shown when no segment matched', (t) async {
      setSize(t);
      await t.pumpWidget(
        host(SegmentsSection(deps: deps(FakeClubs()), activityId: 'a1')),
      );
      await t.pumpAndSettle();
      expect(find.text('Segments'), findsNothing);
    });

    testWidgets('the leaderboard follows the chosen period', (t) async {
      setSize(t);
      final c = FakeClubs();
      await t.pumpWidget(host(SegmentPage(deps: deps(c), segment: seg)));
      await t.pumpAndSettle();
      expect(find.text('Tyra'), findsOneWidget);
      expect(find.text('04:58'), findsOneWidget);
      await t.tap(find.text('This month'));
      await t.pumpAndSettle();
      expect(c.calls, contains('board month'));
    });
  });

  group('Long presses', () {
    testWidgets('holding a club offers open, share and leave', (t) async {
      setSize(t);
      final c = FakeClubs()..mine = [makeClub(role: ClubRole.member)];
      await t.pumpWidget(host(ClubsView(deps: deps(c))));
      await t.pumpAndSettle();
      await t.longPress(find.text('Dawn Runners'));
      await t.pumpAndSettle();
      expect(WpHaptics.played, contains(WpHaptic.longPress));
      expect(find.text('Share an activity'), findsOneWidget);
      await t.tap(find.text('Leave club'));
      await t.pumpAndSettle();
      await t.tap(find.text('Leave'));
      await t.pumpAndSettle();
      expect(c.calls, contains('leave'));
    });

    testWidgets('holding an event answers it without opening it', (t) async {
      setSize(t);
      final starts = DateTime.now().add(const Duration(days: 2));
      final c = FakeClubs()
        ..mine = [makeClub()]
        ..eventList = [
          ClubEvent(
            id: 'e1',
            clubId: 'c1',
            owner: 'jo',
            startsMs: starts.millisecondsSinceEpoch,
            endsMs: starts.millisecondsSinceEpoch + 3600000,
            going: 2,
            mine: false,
            title: 'Saturday long run',
          ),
        ];
      await t.pumpWidget(host(ClubsView(deps: deps(c))));
      await t.pumpAndSettle();
      await t.longPress(find.text('Saturday long run'));
      await t.pumpAndSettle();
      await t.tap(find.text('Maybe'));
      await t.pumpAndSettle();
      expect(c.calls, contains('rsvp maybe'));
      expect(find.text('Are you going?'), findsNothing, reason: 'not opened');
    });

    testWidgets('holding a challenge offers to leave it', (t) async {
      setSize(t);
      final c = FakeClubs()..challengeList = [ch(value: 10000, joined: true)];
      await t.pumpWidget(host(ChallengesView(deps: deps(c))));
      await t.pumpAndSettle();
      await t.longPress(find.text('November 100 km'));
      await t.pumpAndSettle();
      await t.tap(find.text('Leave challenge'));
      await t.pumpAndSettle();
      await t.tap(find.text('Leave'));
      await t.pumpAndSettle();
      expect(c.calls, contains('leave challenge'));
    });
  });

  // Segments, the times on them and challenges are public words of other people: each can be
  // reported where it is shown (the community rules, and what Google Play asks of an app).
  group('reporting what others made public', () {
    const theirs = Segment(
      id: 's1',
      name: 'River sprint',
      sport: 'run',
      points: [(47.0, 8.0), (47.002, 8.0)],
      distanceM: 220,
      createdBy: 'jo',
    );
    const own = Segment(
      id: 's2',
      name: 'My hill',
      sport: 'run',
      points: [(47.0, 8.0), (47.002, 8.0)],
      distanceM: 220,
      createdBy: 'maria',
    );

    Future<FakeSocial> open(WidgetTester t, Widget Function(AppDeps) page) async {
      setSize(t);
      final social = FakeSocial();
      final d = AppDeps(
        backend: FakeBackend(),
        clubs: FakeClubs(),
        social: social,
        account: FakeAccount(
          session: const AccountSession(
            token: 't',
            accountId: 'a1',
            username: 'maria',
          ),
        ),
      );
      await t.pumpWidget(host(page(d)));
      await t.pumpAndSettle();
      return social;
    }

    Future<void> spam(WidgetTester t, String item) async {
      await t.tap(find.text(item));
      await t.pumpAndSettle();
      await t.tap(find.text('Spam or scam'));
      await t.pump();
      await t.ensureVisible(find.text('Send report'));
      await t.pumpAndSettle();
      await t.tap(find.text('Send report'));
      await t.pumpAndSettle();
    }

    testWidgets('a segment', (t) async {
      final s = await open(t, (d) => SegmentPage(deps: d, segment: theirs));
      await t.tap(find.byTooltip('More actions'));
      await t.pumpAndSettle();
      await spam(t, 'Report segment');
      expect(s.log, contains('report segment s1 Spam or scam [spam]'));
    });

    testWidgets('a time on a segment, also on your own segment', (t) async {
      final s = await open(t, (d) => SegmentPage(deps: d, segment: own));
      expect(find.byTooltip('More actions'), findsNothing);
      await t.tap(find.byTooltip('Actions for the time by Tyra'));
      await t.pumpAndSettle();
      await spam(t, 'Report this time');
      expect(s.log, contains('report effort x Spam or scam [spam]'));
    });

    testWidgets('a challenge', (t) async {
      final s = await open(t, (d) => ChallengePage(deps: d, challenge: ch()));
      await t.tap(find.byTooltip('More actions'));
      await t.pumpAndSettle();
      await spam(t, 'Report challenge');
      expect(s.log, contains('report challenge ch1 Spam or scam [spam]'));
    });
  });
}
