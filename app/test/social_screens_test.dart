import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_haptics.dart';
import 'package:waypoint_app/design/wp_health.dart';
import 'package:waypoint_app/detail.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/profile_service.dart';
import 'package:waypoint_app/feed_screen.dart';
import 'package:waypoint_app/social_screens.dart';
import 'package:waypoint_app/social_service.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';
import 'support/fake_profile.dart';
import 'support/fake_social.dart';

const session = AccountSession(
  token: 'tok',
  accountId: 'acc1',
  username: 'maria',
);

Future<({FakeSocial s, FakeBackend b, FakeProfile p, AppDeps d})> show(
  WidgetTester t,
  Widget Function(AppDeps) page, {
  FakeSocial? social,
  FakeBackend? backend,
}) async {
  t.view.physicalSize = const Size(412, 915);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  final s = social ?? FakeSocial();
  final b = backend ?? FakeBackend();
  final p = FakeProfile();
  final d = AppDeps(
    backend: b,
    account: FakeAccount(session: session),
    profile: p,
    social: s,
  );
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: Scaffold(body: page(d)),
    ),
  );
  await t.pumpAndSettle();
  return (s: s, b: b, p: p, d: d);
}

void main() {
  setUp(() => WpHaptics.played.clear());

  group('the Feed with people you follow', () {
    testWidgets('shows their post with its numbers, cheers and comments', (
      t,
    ) async {
      final s = FakeSocial()..posts = [friendPost()];
      await show(t, (d) => FeedScreen(deps: d), social: s);
      expect(find.text('Bridge loop'), findsOneWidget);
      expect(find.text('jo'), findsOneWidget);
      expect(find.text('Followers'), findsOneWidget);
      expect(find.textContaining('42.10', findRichText: true), findsOneWidget);
      expect(find.bySemanticsLabel('Cheer, 2 cheers'), findsOneWidget);
      expect(find.bySemanticsLabel('1 comment. Open'), findsOneWidget);
      expect(
        find.textContaining('Activities people share with you'),
        findsNothing,
      );
    });

    testWidgets('a cheer fills in, counts up, pops and plays a confirm', (
      t,
    ) async {
      final s = FakeSocial()..posts = [friendPost()];
      await show(t, (d) => FeedScreen(deps: d), social: s);
      await t.tap(find.bySemanticsLabel('Cheer, 2 cheers'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      // Mid-pop: the clap is bigger than its rest size.
      final pop = t
          .widgetList<Transform>(
            find.descendant(
              of: find.byType(CheerButton),
              matching: find.byType(Transform),
            ),
          )
          .map((w) => w.transform.storage[0])
          .reduce((a, b) => a > b ? a : b);
      expect(pop, greaterThan(1.02));
      await t.pumpAndSettle();
      expect(
        find.bySemanticsLabel('Cheered, 3 cheers. Take back'),
        findsOneWidget,
      );
      expect(s.log, contains('cheer p1 true'));
      expect(WpHaptics.played, contains(WpHaptic.confirm));
    });

    testWidgets('a refused cheer goes back and says why', (t) async {
      final s = FakeSocial()..posts = [friendPost()];
      await show(t, (d) => FeedScreen(deps: d), social: s);
      s.failNext = const SocialException('You were signed out. Sign in again.');
      await t.tap(find.bySemanticsLabel('Cheer, 2 cheers'));
      await t.pumpAndSettle();
      expect(find.bySemanticsLabel('Cheer, 2 cheers'), findsOneWidget);
      expect(find.text('You were signed out. Sign in again.'), findsOneWidget);
    });

    testWidgets('a locked post says it is waiting for the key', (t) async {
      final s = FakeSocial()
        ..posts = [friendPost(lock: PostLock.waitingForKey)];
      await show(t, (d) => FeedScreen(deps: d), social: s);
      expect(find.textContaining('Waiting for the key'), findsOneWidget);
      expect(find.text('Locked activity'), findsOneWidget);
    });

    testWidgets('your shared activity shows who can see it and its cheers', (
      t,
    ) async {
      final b = FakeBackend()..items['a'] = sampleSummary();
      final s = FakeSocial()
        ..shared['a'] = ('pa', Audience.followers)
        ..posts = [
          FeedPost(
            id: 'pa',
            owner: 'maria',
            ownerAccountId: 'acc1',
            audience: Audience.followers,
            epoch: 1,
            createdMs: 0,
            cheers: 5,
            cheered: false,
            comments: 0,
            mine: true,
            lock: PostLock.open,
          ),
        ];
      await show(
        t,
        (d) => FeedScreen(deps: d),
        social: s,
        backend: b,
      );
      // Once, as your own activity, not twice.
      expect(find.text('Morning run'), findsOneWidget);
      expect(find.text('Followers'), findsOneWidget);
      expect(find.bySemanticsLabel('Cheer, 5 cheers'), findsOneWidget);
    });

    testWidgets('the bell shows a dot and says how many alerts are new', (
      t,
    ) async {
      final s = FakeSocial()..unread = 3;
      await show(t, (d) => FeedScreen(deps: d), social: s);
      expect(find.byTooltip('Notifications, 3 new'), findsOneWidget);
      expect(find.byKey(const ValueKey('alerts-dot')), findsOneWidget);
    });
  });

  group('older posts', () {
    testWidgets('Show older asks from where the server says, however short the page', (
      t,
    ) async {
      final s = FakeSocial()
        ..posts = [friendPost()]
        ..olderFrom = 500
        ..olderPosts = [friendPost(id: 'p0')];
      await show(t, (d) => FeedScreen(deps: d), social: s);
      final older = find.text('Show older');
      await t.scrollUntilVisible(older, 300, scrollable: find.byType(Scrollable).first);
      await t.tap(older);
      await t.pumpAndSettle();
      expect(s.log, contains('feed before 500'));
      expect(find.text('Show older'), findsNothing);
    });
  });

  group('offline', () {
    testWidgets(
      'the Feed says it is offline, keeps your own activities, and Try now loads',
      (t) async {
        final bk = FakeBackend()..items['a'] = sampleSummary();
        final s = FakeSocial()
          ..feedFails = const SocialException('No connection.', offline: true);
        await show(
          t,
          (d) => FeedScreen(deps: d),
          social: s,
          backend: bk,
        );
        expect(find.textContaining('You are offline'), findsOneWidget);
        expect(
          find.text('Morning run'),
          findsOneWidget,
          reason: 'saved on the phone',
        );
        expect(find.textContaining('Could not load posts'), findsNothing);
        s
          ..feedFails = null
          ..posts = [friendPost()];
        await t.tap(find.text('Try now'));
        await t.pumpAndSettle();
        expect(find.textContaining('You are offline'), findsNothing);
        // Every card has its Cheer, Comment and Share row now, so the post may be further down.
        await t.scrollUntilVisible(
          find.text('Bridge loop'),
          200,
          scrollable: find
              .byWidgetPredicate(
                (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
              )
              .first,
        );
        expect(find.text('Bridge loop'), findsOneWidget);
      },
    );

    testWidgets(
      'a refusal that is not about the connection keeps the red notice',
      (t) async {
        final s = FakeSocial()
          ..feedFails = const SocialException(
            'The server could not do that (500). Try again later.',
          );
        await show(t, (d) => FeedScreen(deps: d), social: s);
        expect(find.textContaining('Could not load posts'), findsOneWidget);
        expect(find.textContaining('You are offline'), findsNothing);
      },
    );
  });

  group('the Cheers sheet', () {
    PersonView person(String u) => PersonView(
      username: u,
      displayName: u,
      isPublic: true,
      relation: Relation.none,
      followsYou: false,
    );

    testWidgets('lists who cheered, with Follow for people you do not follow', (
      t,
    ) async {
      final s = FakeSocial()
        ..posts = [friendPost(cheers: 3)]
        ..cheerersOf = {
          'p1': ['maria', 'dev', 'lena'],
        };
      final r = await show(t, (d) => FeedScreen(deps: d), social: s);
      r.p.followingList = [
        PersonEntry(
          username: 'dev',
          displayName: 'Dev',
          isPublic: true,
          sinceMs: 1,
        ),
      ];
      r.p.people = {'lena': person('lena')};
      await t.tap(find.bySemanticsLabel('Who cheered. Open'));
      await t.pumpAndSettle();
      expect(find.text('Cheers'), findsOneWidget);
      expect(find.text("3 people cheered jo's ride."), findsOneWidget);
      expect(find.text('lena'), findsOneWidget);
      final inSheet = find.byType(BottomSheet);
      Finder sheet(String s) =>
          find.descendant(of: inSheet, matching: find.text(s));
      expect(sheet('Following'), findsOneWidget, reason: 'dev');
      // You are never offered to follow yourself.
      expect(sheet('Follow'), findsOneWidget, reason: 'lena only');
      expect(s.log, contains('cheerers p1'));
      await t.tap(sheet('Follow'));
      await t.pumpAndSettle();
      expect(r.p.log, contains('follow:lena'));
      expect(sheet('Following'), findsNWidgets(2));
    });

    testWidgets('the heart alone still cheers; the number opens the list', (
      t,
    ) async {
      final s = FakeSocial()..posts = [friendPost()];
      await show(t, (d) => FeedScreen(deps: d), social: s);
      await t.tap(find.bySemanticsLabel('Cheer, 2 cheers'));
      await t.pumpAndSettle();
      expect(s.log, contains('cheer p1 true'));
      expect(s.log.where((l) => l.startsWith('cheerers')), isEmpty);
    });

    testWidgets('says so when nobody has cheered, and shows a refusal', (
      t,
    ) async {
      final s = FakeSocial()..posts = [friendPost(cheers: 1)];
      await show(t, (d) => FeedScreen(deps: d), social: s);
      s.failNext = const SocialException('You were signed out. Sign in again.');
      await t.tap(find.bySemanticsLabel('Who cheered. Open'));
      await t.pumpAndSettle();
      expect(find.text('You were signed out. Sign in again.'), findsOneWidget);
    });
  });

  group('a post', () {
    testWidgets('shows tiles, comments with replies, and sends a reply', (
      t,
    ) async {
      final s = FakeSocial()
        ..commentList = const [
          PostComment(
            id: 'c1',
            author: 'jo',
            createdMs: 0,
            text: 'That climb time is wild.',
            mine: false,
          ),
          PostComment(
            id: 'c2',
            author: 'lee',
            createdMs: 0,
            text: 'Agreed.',
            replyTo: 'c1',
            mine: false,
          ),
          PostComment(
            id: 'c3',
            author: 'kim',
            createdMs: 0,
            text: null,
            mine: false,
          ),
        ];
      await show(
        t,
        (d) => PostPage(deps: d, post: friendPost()),
        social: s,
      );
      expect(find.text('Heart rate'), findsOneWidget);
      final list = find.byType(Scrollable).first;
      await t.scrollUntilVisible(
        find.text('This comment could not be opened or checked.'),
        200,
        scrollable: list,
      );
      expect(find.text('3 comments'), findsOneWidget);
      expect(find.text('That climb time is wild.'), findsOneWidget);
      expect(
        find.text('This comment could not be opened or checked.'),
        findsOneWidget,
      );
      // The reply is indented under the comment it answers.
      final parent = t.getTopLeft(find.text('That climb time is wild.')).dx;
      final reply = t.getTopLeft(find.text('Agreed.')).dx;
      expect(reply, greaterThan(parent));

      await t.tap(find.text('Reply').first);
      await t.pumpAndSettle();
      expect(find.text('Replying to jo'), findsOneWidget);
      await t.enterText(find.byType(EditableText), 'Same loop next week?');
      await t.tap(find.byTooltip('Send'));
      await t.pumpAndSettle();
      expect(s.log, contains('comment p1 Same loop next week? c1'));
      await t.scrollUntilVisible(
        find.text('Same loop next week?'),
        200,
        scrollable: list,
      );
      expect(find.text('Same loop next week?'), findsOneWidget);
      expect(find.text('4 comments'), findsOneWidget);
      expect(find.text('Replying to jo'), findsNothing);
    });
  });

  group('the activity screen for a shared activity', () {
    FeedPost shared({int cheers = 3, int comments = 2}) => FeedPost(
      id: 'pa',
      owner: 'maria',
      ownerAccountId: 'acc1',
      audience: Audience.followers,
      epoch: 1,
      createdMs: 0,
      cheers: cheers,
      cheered: false,
      comments: comments,
      mine: true,
      lock: PostLock.open,
    );

    testWidgets('has a bar with its cheers, comments and Share', (t) async {
      final b = FakeBackend()..items['a'] = sampleSummary();
      final s = FakeSocial()
        ..shared['a'] = ('pa', Audience.followers)
        ..posts = [shared()];
      await show(
        t,
        (d) => ActivityDetail(deps: d, id: 'a', onDeleted: () {}),
        social: s,
        backend: b,
      );
      await t.pumpAndSettle();
      expect(find.bySemanticsLabel('Cheer, 3 cheers'), findsOneWidget);
      expect(find.bySemanticsLabel('2 comments. Open'), findsOneWidget);
      expect(find.bySemanticsLabel('Share'), findsWidgets);
      await t.tap(find.bySemanticsLabel('Cheer, 3 cheers'));
      await t.pumpAndSettle();
      expect(s.log, contains('cheer pa true'));
    });

    testWidgets('has no bar when it is not shared', (t) async {
      final b = FakeBackend()..items['a'] = sampleSummary();
      await show(
        t,
        (d) => ActivityDetail(deps: d, id: 'a', onDeleted: () {}),
        backend: b,
      );
      await t.pumpAndSettle();
      expect(find.bySemanticsLabel(RegExp('Cheer')), findsNothing);
      expect(find.bySemanticsLabel(RegExp('comments?. Open')), findsNothing);
    });
  });

  group('who sees an activity', () {
    testWidgets(
      'changing it from the activity page, with a check before public',
      (t) async {
        final b = FakeBackend()..items['a'] = sampleSummary();
        final r = await show(
          t,
          (d) => DetailPage(deps: d, id: 'a'),
          backend: b,
        );
        await t.tap(
          find.bySemanticsLabel('Who can see this: Only you. Change'),
        );
        await t.pumpAndSettle();
        expect(find.text('Who can see this'), findsOneWidget);
        await t.tap(find.text('Anyone'));
        await t.pumpAndSettle();
        expect(find.text('Share this run publicly?'), findsNothing);
        expect(find.text('Share this publicly?'), findsOneWidget);
        await t.tap(find.text('Share publicly'));
        await t.pumpAndSettle();
        // The run has heart rate: asked once whether it shows in public (hidden by default).
        expect(find.text('Show your heart rate to everyone?'), findsOneWidget);
        await t.tap(find.text('Hide heart rate'));
        await t.pumpAndSettle();
        expect(r.d.settings.heartRatePublic, isFalse);
        expect(r.s.log, contains('share a anyone'));
        expect(find.text('Shared publicly.'), findsOneWidget);
        expect(
          find.bySemanticsLabel('Who can see this: Anyone. Change'),
          findsOneWidget,
        );
      },
    );

    testWidgets('backing out of the public check shares nothing', (t) async {
      final b = FakeBackend()..items['a'] = sampleSummary();
      final r = await show(
        t,
        (d) => DetailPage(deps: d, id: 'a'),
        backend: b,
      );
      await t.tap(find.bySemanticsLabel('Who can see this: Only you. Change'));
      await t.pumpAndSettle();
      await t.tap(find.text('Anyone'));
      await t.pumpAndSettle();
      await t.tap(find.text('Choose again'));
      await t.pumpAndSettle();
      expect(r.s.log.where((l) => l.startsWith('share')), isEmpty);
    });

    testWidgets('signed out, it is a plain label', (t) async {
      final b = FakeBackend()..items['a'] = sampleSummary();
      await show(
        t,
        (d) => DetailPage(deps: d, id: 'a'),
        backend: b,
        social: FakeSocial(available: false),
      );
      expect(find.text('Only you'), findsWidgets);
      expect(find.bySemanticsLabel(RegExp('Who can see this')), findsNothing);
    });
  });

  group('alerts', () {
    testWidgets(
      'new and earlier, named activities, and follow requests answered',
      (t) async {
        final b = FakeBackend()..items['a'] = sampleSummary();
        final s = FakeSocial()
          ..unread = 2
          ..shared['a'] = ('pa', Audience.followers)
          ..alertList = const [
            Alert(
              id: 3,
              kind: 'cheer',
              actor: 'jo',
              target: 'pa',
              createdMs: 0,
              read: false,
            ),
            Alert(
              id: 2,
              kind: 'follow_request',
              actor: 'lee',
              target: 'maria',
              createdMs: 0,
              read: false,
            ),
            Alert(
              id: 1,
              kind: 'follow',
              actor: 'kim',
              target: 'maria',
              createdMs: 0,
              read: true,
            ),
          ];
        final r = await show(
          t,
          (d) => AlertsPage(deps: d),
          social: s,
          backend: b,
        );
        expect(find.text('NEW'), findsOneWidget);
        expect(find.text('EARLIER'), findsOneWidget);
        expect(find.text('jo cheered Morning run'), findsOneWidget);
        expect(find.text('kim started following you'), findsOneWidget);
        expect(s.log, contains('read'));
        await t.tap(find.text('Approve'));
        await t.pumpAndSettle();
        expect(r.p.log, contains('approve:lee'));
        expect(find.text('Answered'), findsOneWidget);
      },
    );

    testWidgets('all caught up', (t) async {
      await show(t, (d) => AlertsPage(deps: d));
      expect(find.textContaining('You are all caught up'), findsOneWidget);
    });
  });

  group('the counts on the bell and the paper plane', () {
    const unreadChat = Chat(
      id: 'c1',
      members: ['maria', 'jo'],
      lastSeq: 2,
      lastMs: 0,
      unread: 2,
    );

    testWidgets('the paper plane shows unread messages after the Feed loads', (
      t,
    ) async {
      final s = FakeSocial()..chatList = [unreadChat];
      await show(t, (d) => FeedScreen(deps: d), social: s);
      expect(find.byTooltip('Messages, 2 unread'), findsOneWidget);
    });

    testWidgets('they still update when the posts cannot be loaded', (t) async {
      final s = FakeSocial()
        ..chatList = [unreadChat]
        ..unread = 4
        ..feedFails = StateError('a post that cannot be read');
      await show(t, (d) => FeedScreen(deps: d), social: s);
      expect(find.byTooltip('Messages, 2 unread'), findsOneWidget);
      expect(find.text('Something went wrong.'), findsNothing);
      expect(find.textContaining('Could not load posts'), findsOneWidget);
    });

    testWidgets('a failing alerts call does not hide the messages count', (
      t,
    ) async {
      final s = FakeSocial()..chatList = [unreadChat];
      s.failNext = const SocialException('alerts are down');
      await show(t, (d) => FeedScreen(deps: d), social: s);
      expect(find.byTooltip('Messages, 2 unread'), findsOneWidget);
    });
  });

  group('a route too short to share', () {
    test('is marked hidden and shares no points', () {
      // Shorter than the 200 m cut from each end.
      final a = SharedActivity.of(sampleSummary());
      expect(
        a.track.length,
        greaterThan(1),
        reason: 'the sample route is long enough',
      );
      final short = SharedActivity.of(
        ActivitySummary.fromJson({
          ..._summary(sampleSummary()),
          'track': [
            [48.6000, 2.0200],
            [48.6005, 2.0200],
            [48.6010, 2.0200],
          ],
        }),
      );
      expect(short.track, isEmpty);
      expect(short.routeHidden, isTrue);
      final back = SharedActivity.fromJson(
        jsonDecode(jsonEncode(short.toJson())) as Map<String, dynamic>,
      );
      expect(back.routeHidden, isTrue);
    });

    test('an activity with no route at all is not marked hidden', () {
      final none = SharedActivity.of(
        ActivitySummary.fromJson({..._summary(sampleSummary()), 'track': []}),
      );
      expect(none.routeHidden, isFalse);
    });

    testWidgets('the Feed card and the post page say why there is no route', (
      t,
    ) async {
      const hidden = SharedActivity(
        name: 'Night run',
        sport: 'run',
        startMs: 1767254400000,
        distanceM: 113,
        movingS: 37,
        elapsedS: 37,
        ascentM: 0,
        avgHr: null,
        maxHr: null,
        efforts: 0,
        track: [],
        routeHidden: true,
      );
      final post = FeedPost(
        id: 'p1',
        owner: 'jo',
        ownerAccountId: 'acc2',
        audience: Audience.followers,
        epoch: 1,
        createdMs: 1767254500000,
        cheers: 0,
        cheered: false,
        comments: 0,
        mine: false,
        lock: PostLock.open,
        activity: hidden,
      );
      final s = FakeSocial()..posts = [post];
      await show(t, (d) => FeedScreen(deps: d), social: s);
      expect(
        find.text('Route hidden: too short to share privately'),
        findsOneWidget,
      );
      await show(
        t,
        (d) => PostPage(deps: d, post: post),
        social: s,
      );
      expect(
        find.text('Route hidden: too short to share privately'),
        findsOneWidget,
      );
    });
  });

  group('on a tablet', () {
    Future<void> wide(WidgetTester t) async {
      t.view.physicalSize = const Size(1280, 800);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
    }

    testWidgets('the post page is a readable column, not full width', (
      t,
    ) async {
      await wide(t);
      final d = AppDeps(
        backend: FakeBackend(),
        account: FakeAccount(session: session),
        profile: FakeProfile(),
        social: FakeSocial(),
      );
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: PostPage(deps: d, post: friendPost()),
        ),
      );
      await t.pumpAndSettle();
      expect(
        t.getSize(find.byType(WpMetricGrid)).width,
        lessThanOrEqualTo(720),
      );
    });
  });
}

Map<String, Object?> _summary(ActivitySummary s) => {
  'name': s.name,
  'sport': s.sport,
  'start_ms': s.startMs,
  'point_count': s.pointCount,
  'distance_m': s.distanceM,
  'elapsed_s': s.elapsedS,
  'moving_s': s.movingS,
  'elevation_gain_m': s.elevationGainM,
  'elevation_loss_m': s.elevationLossM,
  'avg_hr': s.avgHr,
  'max_hr': s.maxHr,
  'avg_power': s.avgPower,
  'distance_source': s.distanceSource,
  'splits_km': const [],
  'records': const [],
  'quality': const [],
  'track': const [],
  'charts': {
    'elapsed_s': const [],
    'distance_m': const [],
    'elevation_m': const [],
    'hr_bpm': const [],
    'power_w': const [],
    'speed_ms': const [],
  },
};
