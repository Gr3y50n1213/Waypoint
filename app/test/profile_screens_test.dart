import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/account_screens.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_profile.dart';
import 'package:waypoint_app/design/wp_qr.dart';
import 'package:waypoint_app/device_screens.dart';
import 'package:waypoint_app/feed_screen.dart';
import 'package:waypoint_app/format.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/profile_screens.dart';
import 'package:waypoint_app/profile_service.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/you_screen.dart';

import 'package:waypoint_app/photo_crop_page.dart';

import 'support/test_png.dart';
import 'support/fake_account.dart';
import 'support/fake_backend.dart';
import 'support/fake_profile.dart';

const session = AccountSession(
  token: 't',
  accountId: 'acc',
  username: 'maria',
  recoverySet: true,
);

String scanned = 'waypoint-profile:1:sam.o@srv.test';

Widget fakeScanner(BuildContext context, ValueChanged<String> onCode) => Center(
  child: ElevatedButton(
    onPressed: () => onCode(scanned),
    child: const Text('Fake scan'),
  ),
);

PersonView publicPerson({Relation relation = Relation.none}) => PersonView(
  username: 'sam.o',
  displayName: 'Sam Okoro',
  isPublic: true,
  relation: relation,
  followsYou: true,
  bio: 'Trail runs, mostly before work.',
  followers: 48,
  following: 60,
);

const privatePerson = PersonView(
  username: 'samira',
  displayName: 'Samira',
  isPublic: false,
  relation: Relation.none,
  followsYou: false,
);

PersonEntry entry(String user, String name, {bool isPublic = true}) =>
    PersonEntry(
      username: user,
      displayName: name,
      isPublic: isPublic,
      sinceMs: 1,
    );

Future<({FakeProfile p, FakeBackend b, AppDeps d})> show(
  WidgetTester t,
  Widget Function(AppDeps) page, {
  FakeProfile? profile,
  FakeBackend? backend,
  FakeAccount? account,
}) async {
  t.view.physicalSize = const Size(412, 915);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  final p = profile ?? FakeProfile();
  final b = backend ?? FakeBackend();
  final d = AppDeps(
    backend: b,
    account: account ?? FakeAccount(session: session),
    profile: p,
    scanner: fakeScanner,
  );
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: Builder(
        builder: (c) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => Navigator.of(c).push(
                MaterialPageRoute<void>(
                  builder: (_) => Material(child: page(d)),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
  return (p: p, b: b, d: d);
}

void main() {
  group('initials', () {
    test('come from the first letters of the first two words', () {
      expect(initialsOf('Maria Reyes'), 'MR');
      expect(initialsOf('maria.runs'), 'MR');
      expect(initialsOf('Sam'), 'SA');
      expect(initialsOf('x'), 'X');
      expect(initialsOf('  '), '?');
      expect(initialsOf('élise dupont'), 'ÉD');
    });
  });

  group('the numbers behind Stats', () {
    test('count each of the last seven days and the sports', () {
      final item = LogItem('a', sampleSummary(distanceM: 5000));
      final run2 = LogItem('b', sampleSummary(distanceM: 3000));
      final walk = LogItem('c', sampleSummary(sport: 'walk', distanceM: 2000));
      final start = DateTime.fromMillisecondsSinceEpoch(1767254400000);
      final now = start.add(const Duration(days: 2));
      final d = OwnStatsData.from([item, run2, walk], now);
      expect(d.days.length, 7);
      expect(d.days.last.metres, 0, reason: 'nothing today');
      expect(d.days[4].metres, 10000, reason: 'two days ago');
      expect(d.weekCount, 3);
      expect(d.weekDistanceM, 10000);
      expect(d.mostDone, 'run');
      expect(d.split.first.share, closeTo(2 / 3, 0.001));
      expect(d.split.last.sport, 'walk');
    });

    test('an old activity is outside the week but inside the year', () {
      final item = LogItem('a', sampleSummary());
      final start = DateTime.fromMillisecondsSinceEpoch(1767254400000);
      final d = OwnStatsData.from([item], start.add(const Duration(days: 30)));
      expect(d.weekCount, 0);
      expect(d.split.single.sport, 'run');
    });

    test('an empty log has no sport', () {
      final d = OwnStatsData.from([], DateTime(2026, 5, 5));
      expect(d.mostDone, isNull);
      expect(d.split, isEmpty);
      expect(d.days.every((x) => x.metres == 0), isTrue);
    });
  });

  group('your profile on the You tab', () {
    // The cover and the Activities, Stats and Photos tabs were replaced by the approved You layout
    // (picture, name, tonal counts, streak); the stats moved to Your stats under Social, and the
    // two placeholder tabs said things that are no longer true (sharing exists now).
    testWidgets('shows the name, who can see it and the counts', (t) async {
      final s = await show(t, (d) => YouScreen(deps: d));
      expect(find.text('Maria Reyes'), findsOneWidget);
      expect(find.text('@maria'), findsOneWidget);
      expect(find.text('Private'), findsOneWidget);
      expect(find.text('Not findable by name'), findsOneWidget);
      expect(find.text('Early runs and long walks.'), findsOneWidget);
      expect(find.text('12'), findsOneWidget);
      expect(find.text('Followers'), findsOneWidget);
      expect(find.text('Following'), findsOneWidget);
      expect(find.text('Activities'), findsOneWidget);
      expect(find.text('Requests'), findsNothing, reason: 'none waiting');
      expect(find.text('Edit profile'), findsOneWidget);
      expect(find.text('Share'), findsOneWidget);
      expect(s.p.log, contains('refresh'));
    });

    testWidgets('a public findable profile says so', (t) async {
      await show(
        t,
        (d) => YouScreen(deps: d),
        profile: FakeProfile(
          mine: FakeProfile.defaultMine(isPublic: true, findable: true),
        ),
      );
      expect(find.text('Public'), findsOneWidget);
      expect(find.text('Findable by name'), findsOneWidget);
    });

    testWidgets('Your stats shows the week, records and sports', (t) async {
      final b = FakeBackend()
        ..items['a'] = sampleSummary()
        ..records[0] = [
          const PersonalRecord(
            label: '5 km',
            value: 1450,
            kind: 'time',
            activityId: 'a',
            startMs: 1767254400000,
          ),
        ];
      await show(t, (d) => YouScreen(deps: d), backend: b);
      await t.scrollUntilVisible(
        find.text('Your stats'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await t.ensureVisible(find.text('Your stats'));
      await t.pumpAndSettle();
      await t.tap(find.text('Your stats'));
      await t.pumpAndSettle();
      // Section labels are drawn in capitals.
      expect(find.text('THIS WEEK'), findsOneWidget);
      expect(find.text('RECORDS, RUN'), findsOneWidget);
      expect(find.text('5 km'), findsOneWidget);
      await t.scrollUntilVisible(find.text('SPORTS THIS YEAR'), 200);
      expect(find.text('SPORTS THIS YEAR'), findsOneWidget);
    });

    testWidgets('Your stats with no activities says what it needs', (t) async {
      await show(t, (d) => YouScreen(deps: d));
      await t.scrollUntilVisible(
        find.text('Your stats'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await t.tap(find.text('Your stats'));
      await t.pumpAndSettle();
      expect(find.textContaining('No activities yet'), findsOneWidget);
    });

    testWidgets('Requests waiting opens the requests list', (t) async {
      final p = FakeProfile(mine: FakeProfile.defaultMine(requests: 2))
        ..requestList = [entry('yuri', 'Yuri', isPublic: false)];
      await show(t, (d) => YouScreen(deps: d), profile: p);
      await t.tap(find.text('Requests'));
      await t.pumpAndSettle();
      expect(find.text('Yuri'), findsOneWidget);
      expect(find.text('Approve'), findsOneWidget);
    });

    testWidgets('without an account the old simple header stays', (t) async {
      await show(
        t,
        (d) => YouScreen(deps: d),
        account: FakeAccount(available: true),
      );
      expect(find.text('Stored on this phone, no account yet'), findsOneWidget);
      expect(find.text('Edit profile'), findsNothing);
    });

    testWidgets('a server that is not there hides the profile', (t) async {
      await show(
        t,
        (d) => YouScreen(deps: d),
        profile: FakeProfile(available: false),
      );
      expect(find.text('Edit profile'), findsNothing);
    });
  });

  group('editing the profile', () {
    testWidgets('saves the text and the switches', (t) async {
      final s = await show(t, (d) => EditProfilePage(deps: d));
      await t.enterText(find.widgetWithText(TextField, 'Display name'), 'Mari');
      await t.enterText(find.widgetWithText(TextField, 'Bio'), 'Hello');
      await t.tap(find.text('Public'));
      await t.pump();
      expect(find.textContaining('Anyone can see your bio'), findsOneWidget);
      await t.scrollUntilVisible(
        find.byType(Switch),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await t.ensureVisible(find.byType(Switch));
      await t.pumpAndSettle();
      await t.tap(find.byType(Switch));
      await t.pump();
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(s.p.log, contains('save:Mari|Hello|true|true'));
      expect(find.text('Edit profile'), findsNothing, reason: 'closed');
    });

    testWidgets('private explains that pictures are locked for approved followers', (t) async {
      await show(t, (d) => EditProfilePage(deps: d));
      expect(
        find.textContaining('Approved followers also see your photo'),
        findsOneWidget,
      );
      expect(find.textContaining('locked on this phone for your approved followers'), findsOneWidget);
    });

    testWidgets('a failed save stays open and says why', (t) async {
      final s = await show(t, (d) => EditProfilePage(deps: d));
      s.p.failNext = ProfileException(
        ProfileProblem.offline,
        'Cannot reach the server.',
      );
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(find.text('Cannot reach the server.'), findsOneWidget);
      expect(find.text('Save'), findsOneWidget);
    });

    testWidgets('choosing and removing a picture, placed on the crop screen', (
      t,
    ) async {
      final s = await show(t, (d) => EditProfilePage(deps: d));
      s.p.picked = await testPng(t, 400, 200);
      expect(find.text('Remove'), findsNothing);
      await t.tap(find.text('Change photo'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      await letDecode(t);
      expect(find.byType(PhotoCropPage), findsOneWidget);
      expect(find.text('Profile picture'), findsOneWidget);
      await t.tap(find.text('Use photo'));
      await t.pumpAndSettle();
      expect(s.p.log, contains('choose:avatar'));
      // A wide picture in a circle: the middle half across, the whole height.
      expect(s.p.lastCrop!.w, closeTo(0.5, 0.001));
      expect(s.p.lastCrop!.x, closeTo(0.25, 0.001));
      expect(find.text('Remove'), findsOneWidget);
      await t.tap(find.text('Remove'));
      await t.pumpAndSettle();
      expect(s.p.log, contains('removePhoto:avatar'));
      expect(find.text('Remove'), findsNothing);
      await t.tap(find.text('Change cover'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      await letDecode(t);
      expect(find.text('Cover photo'), findsOneWidget);
      await t.tap(find.text('Use photo'));
      await t.pumpAndSettle();
      expect(s.p.log, contains('choose:cover'));
      expect(find.text('Remove cover'), findsOneWidget);
    });

    testWidgets('a refused picture shows the reason', (t) async {
      final s = await show(t, (d) => EditProfilePage(deps: d));
      s.p.failNext = ProfileException(
        ProfileProblem.other,
        'That file is not a picture Waypoint can read.',
      );
      await t.tap(find.text('Change photo'));
      await t.pumpAndSettle();
      expect(find.textContaining('not a picture'), findsOneWidget);
    });
  });

  group('sharing the profile', () {
    testWidgets('draws the code and explains who can do what', (t) async {
      await show(t, (d) => ShareProfilePage(deps: d));
      expect(find.byType(WpQrCode), findsOneWidget);
      final qr = t.widget<WpQrCode>(find.byType(WpQrCode));
      expect(qr.data, 'waypoint-profile:1:maria@srv.test');
      expect(find.text('Maria Reyes'), findsOneWidget);
      expect(find.textContaining('Your profile is private'), findsOneWidget);
      expect(find.text('Share card'), findsOneWidget);
    });

    testWidgets('a public profile says scanning follows at once', (t) async {
      await show(
        t,
        (d) => ShareProfilePage(deps: d),
        profile: FakeProfile(mine: FakeProfile.defaultMine(isPublic: true)),
      );
      expect(find.textContaining('Your profile is public'), findsOneWidget);
    });

    testWidgets('copying the code gives a confirmation', (t) async {
      final copied = <String>[];
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied.add((call.arguments as Map)['text'] as String);
          }
          return null;
        },
      );
      addTearDown(
        () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await show(t, (d) => ShareProfilePage(deps: d));
      await t.tap(find.text('Copy the code as text'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      expect(copied, ['waypoint-profile:1:maria@srv.test']);
      expect(find.text('Copied the code as text.'), findsOneWidget);
    });
  });

  group('follow back', () {
    testWidgets('a follower you do not follow gets Follow back; one you follow shows Following', (t) async {
      final p = FakeProfile()
        ..followersList = [entry('jordan', 'Jordan'), entry('samir', 'Samir')]
        ..followingList = [entry('samir', 'Samir')]
        ..people['jordan'] = publicPerson();
      await show(t, (d) => PeoplePage(deps: d, kind: PeopleKind.followers), profile: p);
      await t.pumpAndSettle();
      expect(find.text('Follow back'), findsOneWidget);
      expect(find.text('Following'), findsOneWidget);
      await t.tap(find.text('Follow back'));
      await t.pumpAndSettle();
      expect(p.log, contains('follow:jordan'));
    });
  });

  group('finding people', () {
    testWidgets('waits for three letters, then lists the matches', (t) async {
      final p = FakeProfile()
        ..found = [
          entry('carl', 'Carl'),
          entry('carla', 'Carla', isPublic: false),
        ]
        ..people['carl'] = publicPerson();
      await show(t, (d) => FindPeoplePage(deps: d), profile: p);
      expect(find.textContaining('at least 3 letters'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'ca');
      await t.pump(const Duration(seconds: 1));
      expect(p.log.where((l) => l.startsWith('search')), isEmpty);
      await t.enterText(find.byType(TextField), 'carl');
      await t.pump(const Duration(milliseconds: 600));
      await t.pumpAndSettle();
      expect(p.log, contains('search:carl'));
      expect(find.text('Carl'), findsOneWidget);
      expect(find.text('Carla'), findsOneWidget);
      expect(find.text('Public'), findsOneWidget);
      expect(find.text('Private'), findsOneWidget);
    });

    testWidgets('typing quickly searches once, for the final text', (t) async {
      final p = FakeProfile();
      await show(t, (d) => FindPeoplePage(deps: d), profile: p);
      for (final s in ['car', 'carl', 'carlo']) {
        await t.enterText(find.byType(TextField), s);
        await t.pump(const Duration(milliseconds: 100));
      }
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      expect(p.log.where((l) => l.startsWith('search')), ['search:carlo']);
    });

    testWidgets('no match says how else to find someone', (t) async {
      await show(t, (d) => FindPeoplePage(deps: d));
      await t.enterText(find.byType(TextField), 'nobody');
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      expect(find.textContaining('No one is findable'), findsOneWidget);
      expect(find.textContaining('Ask them for their code'), findsOneWidget);
    });

    testWidgets('too many searches shows the wait', (t) async {
      final p = FakeProfile()
        ..failNext = ProfileException(
          ProfileProblem.tooMany,
          'Too many tries. Try again in 12 seconds.',
        );
      await show(t, (d) => FindPeoplePage(deps: d), profile: p);
      await t.enterText(find.byType(TextField), 'abc');
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      expect(find.textContaining('12 seconds'), findsOneWidget);
    });

    testWidgets('a result opens that profile', (t) async {
      final p = FakeProfile()
        ..found = [entry('sam.o', 'Sam Okoro')]
        ..people['sam.o'] = publicPerson();
      await show(t, (d) => FindPeoplePage(deps: d), profile: p);
      await t.enterText(find.byType(TextField), 'sam');
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      await t.tap(find.text('Sam Okoro'));
      await t.pumpAndSettle();
      expect(p.log, contains('person:sam.o'));
      expect(find.text('Follow'), findsOneWidget);
    });

    testWidgets('Scan a code opens the camera screen', (t) async {
      await show(t, (d) => FindPeoplePage(deps: d));
      await t.tap(find.text('Scan a code'));
      await t.pumpAndSettle();
      expect(find.textContaining("friend's profile code"), findsOneWidget);
    });
  });

  group("someone else's profile", () {
    testWidgets('public: follow straight away, then unfollow', (t) async {
      final p = FakeProfile()..people['sam.o'] = publicPerson();
      await show(
        t,
        (d) => PersonPage(deps: d, username: 'sam.o'),
        profile: p,
      );
      expect(find.text('Sam Okoro'), findsOneWidget);
      expect(find.text('@sam.o'), findsOneWidget);
      expect(find.text('Public'), findsOneWidget);
      expect(find.text('Follows you'), findsOneWidget);
      expect(find.text('Trail runs, mostly before work.'), findsOneWidget);
      expect(find.text('48 followers'), findsOneWidget);
      await t.tap(find.text('Follow'));
      await t.pumpAndSettle();
      expect(p.log, contains('follow:sam.o'));
      expect(find.text('Following'), findsOneWidget);
      await t.tap(find.text('Following'));
      await t.pumpAndSettle();
      expect(find.text('Stop following Sam Okoro?'), findsOneWidget);
      await t.tap(find.text('Unfollow'));
      await t.pumpAndSettle();
      expect(p.log, contains('unfollow:sam.o'));
      expect(find.text('Follow'), findsOneWidget);
    });

    testWidgets('private: a locked card and a request', (t) async {
      final p = FakeProfile()..people['samira'] = privatePerson;
      await show(
        t,
        (d) => PersonPage(deps: d, username: 'samira'),
        profile: p,
      );
      expect(find.text('This profile is private.'), findsOneWidget);
      expect(find.textContaining('48 followers'), findsNothing);
      expect(find.text('Request to follow'), findsOneWidget);
      await t.tap(find.text('Request to follow'));
      await t.pumpAndSettle();
      expect(find.text('Requested'), findsOneWidget);
      await t.tap(find.text('Requested'));
      await t.pumpAndSettle();
      expect(find.text('Cancel your request?'), findsOneWidget);
      await t.tap(find.text('Keep it'));
      await t.pumpAndSettle();
      expect(p.log.where((l) => l.startsWith('unfollow')), isEmpty);
      await t.tap(find.text('Requested'));
      await t.pumpAndSettle();
      await t.tap(find.text('Cancel request'));
      await t.pumpAndSettle();
      expect(p.log, contains('unfollow:samira'));
    });

    testWidgets('blocking asks first, then leaves the page', (t) async {
      final p = FakeProfile()..people['sam.o'] = publicPerson();
      await show(
        t,
        (d) => PersonPage(deps: d, username: 'sam.o'),
        profile: p,
      );
      await t.tap(find.byTooltip('More actions'));
      await t.pumpAndSettle();
      await t.tap(find.text('Block'));
      await t.pumpAndSettle();
      expect(find.text('Block Sam Okoro?'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(p.log.where((l) => l.startsWith('block')), isEmpty);
      await t.tap(find.byTooltip('More actions'));
      await t.pumpAndSettle();
      await t.tap(find.text('Block'));
      await t.pumpAndSettle();
      await t.tap(find.text('Block'));
      await t.pumpAndSettle();
      expect(p.log, contains('block:sam.o'));
      expect(find.text('Sam Okoro'), findsNothing, reason: 'page closed');
    });

    testWidgets('a missing or blocked profile says it is not available', (
      t,
    ) async {
      await show(t, (d) => PersonPage(deps: d, username: 'ghost'));
      expect(find.textContaining('not available'), findsWidgets);
      expect(find.text('Follow'), findsNothing);
    });

    testWidgets('your own profile offers Edit instead of Follow', (t) async {
      final p = FakeProfile()
        ..people['maria'] = PersonView(
          username: 'maria',
          displayName: 'Maria Reyes',
          isPublic: true,
          relation: Relation.self,
          followsYou: false,
          bio: 'Hi',
          followers: 1,
          following: 1,
        );
      await show(
        t,
        (d) => PersonPage(deps: d, username: 'maria'),
        profile: p,
      );
      expect(find.text('Edit profile'), findsOneWidget);
      expect(find.byTooltip('More actions'), findsNothing);
    });
  });

  group('people lists', () {
    testWidgets('requests: approve and decline', (t) async {
      final p = FakeProfile()
        ..requestList = [
          entry('yuri', 'Yuri', isPublic: false),
          entry('zed', 'Zed'),
        ];
      await show(
        t,
        (d) => PeoplePage(deps: d, kind: PeopleKind.requests),
        profile: p,
      );
      expect(find.text('Requests'), findsOneWidget);
      await t.tap(find.text('Approve').first);
      await t.pumpAndSettle();
      expect(p.log, contains('approve:yuri'));
      await t.tap(find.text('Decline'));
      await t.pumpAndSettle();
      expect(p.log, contains('decline:zed'));
      expect(find.text('No requests waiting.'), findsOneWidget);
    });

    testWidgets('followers: remove asks first', (t) async {
      final p = FakeProfile()..followersList = [entry('abel', 'Abel')];
      await show(
        t,
        (d) => PeoplePage(deps: d, kind: PeopleKind.followers),
        profile: p,
      );
      await t.tap(find.byTooltip('More actions'));
      await t.pumpAndSettle();
      await t.tap(find.text('Remove follower'));
      await t.pumpAndSettle();
      expect(find.text('Remove Abel?'), findsOneWidget);
      await t.tap(find.text('Remove'));
      await t.pumpAndSettle();
      expect(p.log, contains('removeFollower:abel'));
      expect(find.textContaining('No followers yet'), findsOneWidget);
      expect(find.text('Blocked people'), findsOneWidget);
    });

    testWidgets('blocked: unblock', (t) async {
      final p = FakeProfile()..blockedList = [entry('pest', 'Pest')];
      await show(
        t,
        (d) => PeoplePage(deps: d, kind: PeopleKind.blocked),
        profile: p,
      );
      await t.tap(find.text('Unblock'));
      await t.pumpAndSettle();
      expect(p.log, contains('unblock:pest'));
      expect(find.text('You have not blocked anyone.'), findsOneWidget);
    });

    testWidgets('lists show the public photo of a person, initials otherwise', (
      t,
    ) async {
      final p = FakeProfile()
        ..followingList = [
          const PersonEntry(
            username: 'sol',
            displayName: 'sol',
            isPublic: true,
            sinceMs: 1,
            hasAvatar: true,
            photoRev: 3,
          ),
          const PersonEntry(
            username: 'nora',
            displayName: 'Nora',
            isPublic: false,
            sinceMs: 1,
          ),
        ]
        ..listPhotos['sol'] = Uint8List.fromList([1, 2, 3]);
      await show(
        t,
        (d) => PeoplePage(deps: d, kind: PeopleKind.following),
        profile: p,
      );
      final withPhoto = find.byWidgetPredicate(
        (w) => w is WpAvatar && w.photo != null,
      );
      expect(withPhoto, findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is WpAvatar && w.name == 'sol' && w.photo != null,
        ),
        findsOneWidget,
      );
    });

    testWidgets('following: empty state points to Find people', (t) async {
      await show(t, (d) => PeoplePage(deps: d, kind: PeopleKind.following));
      expect(
        find.textContaining('Find people on the Feed tab'),
        findsOneWidget,
      );
    });

    testWidgets('an error from the server is shown', (t) async {
      final p = FakeProfile()
        ..failNext = ProfileException(
          ProfileProblem.offline,
          'Cannot reach the server.',
        );
      await show(
        t,
        (d) => PeoplePage(deps: d, kind: PeopleKind.followers),
        profile: p,
      );
      expect(find.text('Cannot reach the server.'), findsOneWidget);
    });
  });

  group('scanning a profile code', () {
    testWidgets('a pasted code opens that profile', (t) async {
      final p = FakeProfile()..people['sam.o'] = publicPerson();
      await show(
        t,
        (d) => ScanPage(deps: d, mode: ScanMode.profile),
        profile: p,
      );
      await t.tap(find.text('Enter the code instead'));
      await t.pumpAndSettle();
      expect(find.textContaining('Share profile, then Copy'), findsOneWidget);
      await t.enterText(
        find.byType(TextField),
        'waypoint-profile:1:sam.o@srv.test',
      );
      await t.pump();
      await t.tap(find.text('Continue'));
      await t.pumpAndSettle();
      expect(p.log, contains('person:sam.o'));
      expect(find.text('Sam Okoro'), findsOneWidget);
    });

    testWidgets('the camera screen reads a code and opens the profile', (
      t,
    ) async {
      final p = FakeProfile()..people['sam.o'] = publicPerson();
      final s = await show(
        t,
        (d) => ScanPage(deps: d, mode: ScanMode.profile),
        profile: p,
        backend: FakeBackend(),
      );
      expect(s.b.cameraAllowed, isTrue);
      scanned = 'waypoint-profile:1:sam.o@srv.test';
      await t.tap(find.text('Fake scan'));
      await t.pumpAndSettle();
      expect(find.text('@sam.o'), findsOneWidget);
    });

    testWidgets('a pairing code or another server is refused plainly', (
      t,
    ) async {
      final p = FakeProfile();
      await show(
        t,
        (d) => ScanPage(deps: d, mode: ScanMode.profile),
        profile: p,
      );
      for (final bad in [
        'waypoint-pair:1:abc:def',
        'waypoint-profile:1:sam.o@other.org',
      ]) {
        scanned = bad;
        await t.tap(find.text('Fake scan'));
        await t.pumpAndSettle();
        expect(
          find.textContaining('not a Waypoint profile code for this server'),
          findsOneWidget,
          reason: bad,
        );
      }
      expect(p.log.where((l) => l.startsWith('person')), isEmpty);
    });
  });

  group('deleting the account', () {
    testWidgets('removes the pictures kept on this phone and the profile', (
      t,
    ) async {
      final p = FakeProfile()..kept['avatar'] = Uint8List.fromList([1]);
      final s = await show(t, (d) => AccountPage(deps: d), profile: p);
      await t.tap(find.text('Delete account'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'my password');
      await t.pump();
      await t.tap(find.widgetWithText(FilledButton, 'Delete account'));
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(milliseconds: 250));
      }
      expect(s.p.log, containsAllInOrder(['forget:acc', 'clear']));
      expect(s.p.kept, isEmpty);
    });

    testWidgets('a wrong password keeps them', (t) async {
      final p = FakeProfile()..kept['avatar'] = Uint8List.fromList([1]);
      final a = FakeAccount(session: session);
      final s = await show(
        t,
        (d) => AccountPage(deps: d),
        profile: p,
        account: a,
      );
      await t.tap(find.text('Delete account'));
      await t.pumpAndSettle();
      a.failNext = AccountException(
        AccountProblem.wrongLogin,
        'Incorrect username or password.',
      );
      await t.enterText(find.byType(TextField), 'wrong');
      await t.pump();
      await t.tap(find.widgetWithText(FilledButton, 'Delete account'));
      await t.pumpAndSettle();
      expect(s.p.log, isNot(contains('forget:acc')));
      expect(s.p.kept, isNotEmpty);
    });
  });

  group('identity keys on screen', () {
    const words = 'K3M9 PQ7X 2HBT VW4R 8NJD 6CYE 1FZG 5SA0';
    // As shown: two lines of four groups.
    const shown = 'K3M9 PQ7X 2HBT VW4R\n8NJD 6CYE 1FZG 5SA0';
    final fp = 'ab' * 32;

    PersonView withKeys(KeyCheck check) =>
        publicPerson().withKeys(check, words: words, fingerprint: fp);

    testWidgets('known keys show the safety code and Follow', (t) async {
      final p = FakeProfile()..people['sam.o'] = withKeys(KeyCheck.firstSeen);
      await show(
        t,
        (d) => PersonPage(deps: d, username: 'sam.o'),
        profile: p,
      );
      expect(find.text('Safety code'), findsOneWidget);
      expect(find.text(shown), findsOneWidget);
      expect(find.textContaining('compare it with the code'), findsOneWidget);
      expect(find.text('Follow'), findsOneWidget);
    });

    testWidgets('keys that match a scanned code say so', (t) async {
      final p = FakeProfile()..people['sam.o'] = withKeys(KeyCheck.matchesCode);
      await show(
        t,
        (d) => PersonPage(deps: d, username: 'sam.o'),
        profile: p,
      );
      expect(find.text('Matches the code you scanned.'), findsOneWidget);
    });

    testWidgets(
      'changed keys warn, hide Follow and offer to trust after checking',
      (t) async {
        final p = FakeProfile()..people['sam.o'] = withKeys(KeyCheck.changed);
        await show(
          t,
          (d) => PersonPage(deps: d, username: 'sam.o'),
          profile: p,
        );
        expect(find.textContaining('keys have changed'), findsOneWidget);
        expect(find.text('Follow'), findsNothing);
        expect(find.text(shown), findsOneWidget, reason: 'to compare');
        await t.scrollUntilVisible(
          find.text('The codes match; trust the new keys'),
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await t.tap(find.text('The codes match; trust the new keys'));
        await t.pumpAndSettle();
        expect(p.log, contains('trust:sam.o:$fp'));
      },
    );

    testWidgets(
      'keys that do not match a scanned code warn with no way around',
      (t) async {
        final p = FakeProfile()
          ..people['sam.o'] = withKeys(KeyCheck.codeMismatch);
        await show(
          t,
          (d) => PersonPage(deps: d, username: 'sam.o'),
          profile: p,
        );
        expect(
          find.textContaining('do not match the code you scanned'),
          findsOneWidget,
        );
        expect(find.text('Follow'), findsNothing);
        expect(find.text('The codes match; trust the new keys'), findsNothing);
      },
    );

    testWidgets('keys that cannot be checked warn', (t) async {
      final p = FakeProfile()
        ..people['sam.o'] = publicPerson().withKeys(KeyCheck.invalid);
      await show(
        t,
        (d) => PersonPage(deps: d, username: 'sam.o'),
        profile: p,
      );
      expect(find.textContaining('could not be checked'), findsOneWidget);
      expect(find.text('Follow'), findsNothing);
    });

    testWidgets(
      'someone already followed can still be unfollowed when keys change',
      (t) async {
        final p = FakeProfile()
          ..people['sam.o'] = publicPerson(relation: Relation.following)
              .withKeys(KeyCheck.changed, words: words, fingerprint: fp);
        await show(
          t,
          (d) => PersonPage(deps: d, username: 'sam.o'),
          profile: p,
        );
        expect(find.text('Following'), findsOneWidget);
      },
    );

    testWidgets('a version 2 code passes its fingerprint to the profile', (
      t,
    ) async {
      final p = FakeProfile()..people['sam.o'] = withKeys(KeyCheck.matchesCode);
      await show(
        t,
        (d) => ScanPage(deps: d, mode: ScanMode.profile),
        profile: p,
      );
      scanned = 'waypoint-profile:2:$fp:sam.o@srv.test';
      await t.tap(find.text('Fake scan'));
      await t.pumpAndSettle();
      expect(p.log, containsAllInOrder(['person:sam.o', 'expect:$fp']));
      expect(find.text('Matches the code you scanned.'), findsOneWidget);
    });

    testWidgets('your own safety code is on the Share screen', (t) async {
      final p = FakeProfile()..safetyWords = words;
      await show(t, (d) => ShareProfilePage(deps: d), profile: p);
      await t.scrollUntilVisible(
        find.text(shown),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text(shown), findsOneWidget);
    });
  });

  group('the Feed tab', () {
    testWidgets('offers Find people when signed in', (t) async {
      await show(t, (d) => FeedScreen(deps: d));
      expect(find.text('Find people'), findsOneWidget);
      await t.tap(find.text('Find people'));
      await t.pumpAndSettle();
      expect(find.text('Search by username'), findsOneWidget);
    });

    testWidgets('hides it without an account', (t) async {
      await show(
        t,
        (d) => FeedScreen(deps: d),
        account: FakeAccount(available: true),
      );
      expect(find.text('Find people'), findsNothing);
    });
  });

  group('the You tab', () {
    // A real one-pixel PNG, so the picture decodes.
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgYPj/HwADAgH/Ux1C3QAAAABJRU5ErkJggg==',
    );

    testWidgets(
      'a cover comes back as a slim band, the picture over its edge',
      (t) async {
        final p = FakeProfile()
          ..kept['avatar'] = png
          ..kept['cover'] = png;
        await show(
          t,
          (d) => ListView(children: [ProfileSection(deps: d)]),
          profile: p,
        );
        expect(find.byType(WpCover), findsOneWidget);
        final band = t.getRect(find.byType(WpCover));
        final face = t.getRect(find.byType(WpAvatar).first);
        expect(band.height, lessThanOrEqualTo(140), reason: 'slim');
        expect(
          face.top,
          lessThan(band.bottom),
          reason: 'the picture overlaps the cover',
        );
        expect(face.bottom, greaterThan(band.bottom));
        expect(t.takeException(), isNull);
      },
    );

    testWidgets('without a cover, no band', (t) async {
      final p = FakeProfile()..kept['avatar'] = png;
      await show(
        t,
        (d) => ListView(children: [ProfileSection(deps: d)]),
        profile: p,
      );
      expect(find.byType(WpCover), findsNothing);
    });
  });

  group('sports on your profile', () {
    test('only known sports, each once, at most six, in order', () {
      expect(cleanProfileSports(['ride', 'x', 'run', 'ride', ' walk ']), [
        'ride',
        'run',
        'walk',
      ]);
      expect(cleanProfileSports(sportKeys).length, maxProfileSports);
      expect(cleanProfileSports(['', '<b>']), isEmpty);
    });

    test('automatic is the three done most', () {
      LogItem of(String id, String sport) =>
          LogItem(id, sampleSummary(sport: sport));
      final items = [
        of('a', 'walk'),
        of('b', 'walk'),
        of('c', 'run'),
        of('d', 'swim'),
        of('e', 'swim'),
        of('f', 'swim'),
        of('g', 'yoga'),
        of('h', 'yoga'),
      ];
      expect(topSports(items), ['swim', 'walk', 'yoga']);
    });

    test('the choice is saved on the phone and read back', () {
      final saved = <String, String>{};
      final a = Settings()..persist = (k, v) => saved[k] = v;
      a.profileSports = ['yoga', 'run', 'nonsense'];
      expect(saved['profile.sports'], 'yoga,run');
      final b = Settings()..restore(saved);
      expect(b.profileSports, ['yoga', 'run']);
      a.profileSports = const [];
      expect(a.profileSports, isNull, reason: 'none ticked is automatic');
      expect(saved['profile.sports'], '');
    });

    testWidgets('the You header shows the chosen sports in order', (t) async {
      await show(t, (d) {
        d.settings.profileSports = ['yoga', 'swim'];
        return ProfileSection(deps: d, items: const []);
      });
      expect(find.text('Yoga and mobility'), findsOneWidget);
      expect(find.text('Swim'), findsOneWidget);
      expect(
        t.getTopLeft(find.text('Yoga and mobility')).dx,
        lessThan(t.getTopLeft(find.text('Swim')).dx),
      );
    });

    testWidgets('Edit profile: choose, tick in order, save', (t) async {
      final s = await show(t, (d) => EditProfilePage(deps: d));
      await t.scrollUntilVisible(
        find.text('Choose'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await t.tap(find.text('Choose'));
      await t.pumpAndSettle();
      // Grouped as in the sports sheet: Run (On foot) sits above Ride (Wheels).
      for (final (label, delta) in [('Ride', 200.0), ('Run', -200.0)]) {
        await t.scrollUntilVisible(
          find.text(label),
          delta,
          scrollable: find.byType(Scrollable).first,
        );
        await t.tap(find.text(label));
        await t.pump();
      }
      expect(find.text('Ride (1)'), findsOneWidget);
      expect(find.text('Run (2)'), findsOneWidget);
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(s.d.settings.profileSports, ['ride', 'run']);
    });

    testWidgets('a changed choice counts as a change not saved', (t) async {
      await show(t, (d) => EditProfilePage(deps: d));
      await t.scrollUntilVisible(
        find.text('Choose'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await t.tap(find.text('Choose'));
      await t.pumpAndSettle();
      await t.scrollUntilVisible(
        find.text('Walk'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await t.tap(find.text('Walk'));
      await t.pump();
      final nav = t.state<NavigatorState>(find.byType(Navigator).first);
      unawaited(nav.maybePop());
      await t.pumpAndSettle();
      expect(find.text('Discard your changes?'), findsOneWidget);
    });
  });
}
