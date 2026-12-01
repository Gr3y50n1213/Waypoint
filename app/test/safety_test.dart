import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/account_screens.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_controls.dart';
import 'package:waypoint_app/design/wp_haptics.dart';
import 'package:waypoint_app/feed_screen.dart';
import 'package:waypoint_app/hidden_post_page.dart';
import 'package:waypoint_app/post_media.dart';
import 'package:waypoint_app/safety_sheets.dart';
import 'package:waypoint_app/sensitive_gate.dart';
import 'package:waypoint_app/social_service.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/you_pages.dart' show MessageStopsPage;

import 'support/fake_account.dart';
import 'support/fake_backend.dart';
import 'support/fake_profile.dart';
import 'support/fake_social.dart';
import 'social_service_test.dart' show make;

const session = AccountSession(
  token: 'tok',
  accountId: 'acc1',
  username: 'maria',
);

/// Answers sign-up like a server that joins by invitation.
class InviteServer extends FakeTransport {
  final seen = <Map<String, Object?>?>[];
  @override
  Future<ServerReply> send(
    String method,
    String path, {
    Map<String, Object?>? body,
    String? token,
    Map<String, String>? headers,
  }) async {
    if (path == '/v1/manifest') {
      return const ServerReply(200, {'registration': 'invite'});
    }
    if (path == '/v1/auth/register/start') {
      seen.add(body);
      if (body?['invite'] == null) {
        return const ServerReply(403, {
          'error': 'an invite code is needed to join this server',
        });
      }
    }
    return super.send(method, path, body: body, token: token, headers: headers);
  }
}

FeedPost post({String owner = 'jo', String id = 'p1', int agoMs = 0, bool sensitive = false}) =>
    FeedPost(
      sensitive: sensitive,
      id: id,
      owner: owner,
      ownerAccountId: 'acc-$owner',
      audience: Audience.followers,
      epoch: 1,
      createdMs: DateTime.now().millisecondsSinceEpoch - agoMs,
      cheers: 0,
      cheered: false,
      comments: 0,
      mine: false,
      lock: PostLock.open,
      kind: 'note',
      note: const SharedNote(text: 'Buy cheap followers here'),
    );

Future<({AppDeps d, FakeSocial s, FakeProfile p})> show(
  WidgetTester t,
  Widget Function(AppDeps) page, {
  FakeSocial? social,
  FakeAccount? account,
}) async {
  t.view.physicalSize = const Size(412, 915);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  final s = social ?? FakeSocial();
  final p = FakeProfile();
  final d = AppDeps(
    backend: FakeBackend(),
    account: account ?? FakeAccount(session: session),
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
  return (d: d, s: s, p: p);
}

void main() {
  setUp(() => WpHaptics.played.clear());

  group('reporting', () {
    test('a report names the item and why, and never sends what the item says', () async {
      final w = make();
      await w.s.report('comment', 'c1', 'Harassment or hate');
      final b = w.t.bodies['POST /v1/reports']!;
      expect(b['kind'], 'comment');
      expect(b['id'], 'c1');
      expect(b['reason'], 'Harassment or hate');
      expect(b.containsKey('revealed'), isFalse);
      await w.s.report('profile', 'jo', 'Spam or scam');
      expect(w.t.bodies['POST /v1/reports']!.containsKey('revealed'), isFalse);
    });

    testWidgets(
      'the sheet needs a reason (and words for Something else), and offers to block',
      (t) async {
        final w = await show(
          t,
          (d) => Builder(
            builder: (c) => Center(
              child: TextButton(
                onPressed: () => showReport(
                  c,
                  d,
                  kind: ReportKind.post,
                  id: 'p1',
                  owner: 'jo',
                  seen: 'Buy cheap followers here',
                ),
                child: const Text('open'),
              ),
            ),
          ),
        );
        await t.tap(find.text('open'));
        await t.pumpAndSettle();
        expect(find.text('Report this post'), findsOneWidget);
        expect(
          find.textContaining('will not be told who reported it'),
          findsOneWidget,
        );
        // Nobody reads reports (ADR 0029): nothing to type, nothing locked is sent.
        expect(find.textContaining('nobody reads them'), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        expect(find.text('Show it with the report'), findsNothing);
        Finder send() => find.ancestor(
          of: find.text('Send report'),
          matching: find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == 'WpButton',
          ),
        );
        bool enabled() => (t.widget(send()) as dynamic).onPressed != null;
        expect(enabled(), isFalse, reason: 'no reason chosen yet');
        await t.tap(find.text('Spam or scam'));
        await t.pump();
        expect(enabled(), isTrue);
        await t.ensureVisible(find.text('Send report'));
        await t.pumpAndSettle();
        await t.tap(find.text('Send report'));
        await t.pumpAndSettle();
        expect(w.s.log, contains('report post p1 Spam or scam [spam]'));
        expect(
          find.text('Reported. Thank you.'),
          findsOneWidget,
        );
        expect(find.text('Block @jo'), findsOneWidget);
        expect(WpHaptics.played, contains(WpHaptic.success));
      },
    );

    testWidgets(
      'a reported message: never sent with it, and messaging stops both ways',
      (t) async {
        final w = await show(
          t,
          (d) => Builder(
            builder: (c) => Center(
              child: TextButton(
                onPressed: () => showReport(
                  c,
                  d,
                  kind: ReportKind.message,
                  id: 'm1',
                  owner: 'jo',
                  seen: 'secret',
                ),
                child: const Text('open'),
              ),
            ),
          ),
        );
        await t.tap(find.text('open'));
        await t.pumpAndSettle();
        await t.tap(find.text('Harassment or hate'));
        await t.pump();
        expect(find.textContaining('neither of you can message the other'), findsOneWidget);
        await t.ensureVisible(find.text('Send report'));
        await t.pumpAndSettle();
        await t.tap(find.text('Send report'));
        await t.pumpAndSettle();
        expect(w.s.log, contains('report message m1 Harassment or hate [harassment]'));
        expect(find.textContaining('Neither of you can message the other now'), findsOneWidget);
      },
    );
  });

  group('posts members marked sensitive', () {
    testWidgets('are blurred until tapped, or left out for someone who chose so', (t) async {
      final s = FakeSocial()..posts = [post(sensitive: true)];
      final w = await show(t, (d) => FeedScreen(deps: d), social: s);
      expect(find.text('Sensitive'), findsOneWidget);
      expect(find.text('Tap to show'), findsOneWidget);
      // Blurred, it cannot be opened or held by accident.
      await t.longPress(find.text('Buy cheap followers here'), warnIfMissed: false);
      await t.pumpAndSettle();
      expect(find.text('Report post'), findsNothing);
      await t.tap(find.text('Tap to show'));
      await t.pumpAndSettle();
      expect(find.text('Sensitive'), findsNothing);
      w.d.settings.hideSensitive = true;
      await t.pumpAndSettle();
      expect(find.text('Buy cheap followers here'), findsNothing);
    });
  });

  group('every page that shows posts (M2, L7)', () {
    final photo = PostMediaItem(
      id: 'a' * 32,
      key: 'k',
      kind: MediaKind.photo,
      width: 4,
      height: 3,
    );
    FeedPost withPhoto({bool sensitive = false, bool mine = false, String id = 'p2'}) => FeedPost(
      sensitive: sensitive,
      id: id,
      owner: 'jo',
      ownerAccountId: 'acc-jo',
      audience: Audience.followers,
      epoch: 1,
      createdMs: 0,
      cheers: 0,
      cheered: false,
      comments: 0,
      mine: mine,
      lock: PostLock.open,
      kind: 'note',
      note: SharedNote(text: 'Morning run', media: [photo]),
    );

    testWidgets('blur a marked post, and leave it out for someone who chose so', (t) async {
      final w = await show(t, (d) => PostGate(deps: d, post: withPhoto(sensitive: true), child: const SizedBox(width: 400, height: 300, child: Text('Morning run'))));
      expect(find.text('Tap to show'), findsOneWidget);
      w.d.settings.hideSensitive = true;
      await t.pumpAndSettle();
      expect(find.text('Morning run'), findsNothing);
      expect(find.text('Tap to show'), findsNothing);
    });

    testWidgets('leave out a post whose photo this phone found explicit, with "never show"', (t) async {
      final w = await show(t, (d) => PostGate(deps: d, post: withPhoto(), child: const SizedBox(width: 400, height: 300, child: Text('Morning run'))));
      expect(find.text('Morning run'), findsOneWidget, reason: 'not marked: shown');
      w.d.settings.hideSensitive = true;
      await t.pumpAndSettle();
      expect(find.text('Morning run'), findsOneWidget, reason: 'nothing found yet');
      (w.d.backend as FakeBackend).explicitPaths.add('/x.jpg');
      await w.d.contentChecks.explicit(photo.id, '/x.jpg');
      await t.pumpAndSettle();
      expect(find.text('Morning run'), findsNothing);
    });

    testWidgets('"Tap to show" stays with the post that was shown when the list changes', (t) async {
      // Full review 2026-11-17: list rows have no keys, so the choice must not pass to the
      // post that lands in its place after a refresh.
      var posts = [withPhoto(sensitive: true, id: 'a')];
      late StateSetter set;
      await show(
        t,
        (d) => StatefulBuilder(
          builder: (context, setState) {
            set = setState;
            return Column(
              children: [
                for (final p in posts)
                  PostGate(deps: d, post: p, child: SizedBox(width: 400, height: 260, child: Text('post ${p.id}'))),
              ],
            );
          },
        ),
      );
      await t.tap(find.text('Tap to show'));
      await t.pumpAndSettle();
      expect(find.text('Tap to show'), findsNothing);
      set(() => posts = [withPhoto(sensitive: true, id: 'new'), ...posts]);
      await t.pumpAndSettle();
      expect(find.text('Tap to show'), findsOneWidget, reason: 'the new post is blurred, the shown one stays shown');
      expect(
        find.ancestor(of: find.text('Tap to show'), matching: find.byWidgetPredicate((w) => w is SensitiveGate && w.key == const ValueKey('new'))),
        findsOneWidget,
      );
    });

    testWidgets('your own posts always show', (t) async {
      final w = await show(t, (d) => PostGate(deps: d, post: withPhoto(sensitive: true, mine: true), child: const SizedBox(width: 400, height: 300, child: Text('Morning run'))));
      w.d.settings.hideSensitive = true;
      await t.pumpAndSettle();
      expect(find.text('Morning run'), findsOneWidget);
      expect(find.text('Tap to show'), findsNothing);
    });
  });

  group('a hidden post', () {
    ModStanding standing({int? appealUntil}) => ModStanding(
      status: 'good',
      strikes: [
        Strike(
          kind: 'post',
          id: 'p1',
          givenMs: DateTime(2026, 11, 14).millisecondsSinceEpoch,
          endsMs: DateTime(2027, 2, 12).millisecondsSinceEpoch,
          appealUntilMs: appealUntil,
          rule: 'sexual',
          decided: 'reports',
        ),
      ],
    );

    testWidgets('says what it means and takes a second look', (t) async {
      final s = FakeSocial()
        ..standingNow = standing(appealUntil: DateTime(2026, 12, 14).millisecondsSinceEpoch)
        ..appealAnswer = 'waiting';
      await show(t, (d) => HiddenPostPage(deps: d, target: 'post:p1'), social: s);
      expect(find.text('Your post was hidden'), findsOneWidget);
      // A statement of reasons (DSA article 17): the rule, and how it was decided by nobody.
      expect(find.textContaining('Sexual content (from the community rules)'), findsOneWidget);
      expect(find.textContaining('Nobody looked at your post to decide'), findsOneWidget);
      expect(find.text('This is your first warning. Nothing else changes.'), findsOneWidget);
      expect(find.textContaining('12 Feb'), findsOneWidget);
      await t.scrollUntilVisible(find.textContaining('You can ask until 14 Dec'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.textContaining('You can ask until 14 Dec'), findsOneWidget);
      await t.scrollUntilVisible(find.text('Ask for a second look'), 200, scrollable: find.byType(Scrollable).first);
      await t.tap(find.text('Ask for a second look'));
      await t.pumpAndSettle();
      expect(s.log, contains('appeal post p1'));
      expect(find.textContaining('once the report has been settled'), findsOneWidget);
      expect(find.textContaining('owner'), findsNothing, reason: 'nobody looks (ADR 0029)');
      expect(find.text('Ask for a second look'), findsNothing, reason: 'once');
    });

    testWidgets('one already appealed offers no second look', (t) async {
      final s = FakeSocial()..standingNow = standing();
      await show(t, (d) => HiddenPostPage(deps: d, target: 'post:p1'), social: s);
      expect(find.text('Ask for a second look'), findsNothing);
      await t.scrollUntilVisible(find.textContaining('appealed already'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.textContaining('appealed already'), findsOneWidget);
      await t.scrollUntilVisible(find.text('Delete the post'), 200, scrollable: find.byType(Scrollable).first);
      // Pressed as a person would (it sits below the test's short screen).
      t.widget<WpButton>(find.ancestor(of: find.text('Delete the post'), matching: find.byType(WpButton))).onPressed!();
      await t.pumpAndSettle();
      expect(s.log, contains('delete p1'));
      expect(find.text('Your post is deleted'), findsOneWidget);
    });
  });

  group('other things of yours acted on', () {
    testWidgets('a cleared profile: what was taken off, the rule, no delete button', (t) async {
      final s = FakeSocial()
        ..standingNow = ModStanding(
          status: 'good',
          strikes: const [],
          hidden: [
            HiddenItem(
              kind: 'profile',
              id: 'maria',
              rule: 'harassment',
              decided: 'reports',
              hiddenMs: DateTime(2026, 11, 14).millisecondsSinceEpoch,
              strike: false,
              appealUntilMs: DateTime(2026, 12, 14).millisecondsSinceEpoch,
            ),
          ],
        );
      await show(t, (d) => HiddenPostPage(deps: d, target: 'profile:maria'), social: s);
      expect(find.text('Your profile photos and bio were cleared'), findsOneWidget);
      expect(find.textContaining('Harassment or hate'), findsOneWidget);
      expect(find.textContaining('This gives no warning'), findsOneWidget);
      expect(find.textContaining('Delete the'), findsNothing);
      await t.scrollUntilVisible(find.text('Ask for a second look'), 200, scrollable: find.byType(Scrollable).first);
      await t.tap(find.text('Ask for a second look'));
      await t.pumpAndSettle();
      expect(s.log, contains('appeal profile maria'));
    });

    test('every new notice says what happened and names nobody', () {
      Alert a(String kind, String target, {String? rule}) => Alert(
        id: 1,
        kind: kind,
        actor: null,
        target: target,
        createdMs: 0,
        read: false,
        rule: rule,
        decided: 'reports',
      );
      expect(a('moderation', 'route:r1', rule: 'spam').sentence(), 'Your route was hidden after members reported it: Spam or scam');
      expect(a('moderation_profile', 'profile:maria', rule: 'sexual').sentence(), contains('profile photos and bio were cleared'));
      expect(a('hold_lapsed', 'post:p1', rule: 'child').sentence(), 'Your post was hidden after a report. You can delete it or ask for a second look.');
      expect(a('hold_lapsed', 'profile:maria', rule: 'child').sentence(), startsWith('Your profile photos and bio were cleared after a report.'));
      expect(a('report_upheld', 'post:p1', rule: 'harassment').sentence(), contains('"Harassment or hate"'));
      expect(a('report_no_action', 'post:p1').sentence(), startsWith('Your report: no action this time'));
      for (final k in ['moderation_club', 'moderation_event', 'moderation_messages', 'hold_lapsed']) {
        expect(a(k, 'x:1').aboutYourItem, isTrue, reason: k);
      }
      expect(a('report_upheld', 'post:p1').aboutYourItem, isFalse);
      // Blurred for looking like a hidden photo: told why; nothing to appeal (a blur only).
      final m = a('photo_match', 'post:p1');
      expect(m.sentence(), startsWith('A photo in your post looks like one hidden after members reported it'));
      expect(m.sentence(), contains('change the photo or delete the post'));
      expect(m.aboutYourItem, isFalse);
    });

    testWidgets('messages you stopped: listed and undone', (t) async {
      final s = FakeSocial()..stops = ['jo'];
      await show(t, (d) => MessageStopsPage(deps: d), social: s);
      expect(find.text('@jo'), findsOneWidget);
      await t.tap(find.text('@jo'));
      await t.pumpAndSettle();
      expect(s.log, contains('lift jo'));
      expect(find.text('@jo'), findsNothing);
      expect(find.textContaining('can message each other again'), findsOneWidget);
    });
  });

  group('blocking', () {
    testWidgets('from a post in the Feed: asked first, then their posts go', (
      t,
    ) async {
      final s = FakeSocial()
        ..posts = [
          post(),
          // An hour older, so @jo's post is always listed first.
          post(owner: 'sam', id: 'p2', agoMs: 3600 * 1000),
        ];
      final w = await show(t, (d) => FeedScreen(deps: d), social: s);
      expect(find.text('Buy cheap followers here'), findsNWidgets(2));
      await t.longPress(find.text('Buy cheap followers here').first);
      await t.pumpAndSettle();
      expect(find.text('Report post'), findsOneWidget);
      await t.tap(find.text('Block @jo'));
      await t.pumpAndSettle();
      expect(find.text('Block @jo?'), findsOneWidget);
      await t.tap(find.text('Block'));
      await t.pumpAndSettle();
      expect(w.p.log, contains('block:jo'));
      expect(
        find.text('Buy cheap followers here'),
        findsOneWidget,
        reason: 'only @sam is left',
      );
    });
  });

  group('invite codes', () {
    test('a server that joins by invitation says so, and the code goes with sign-up', () async {
      final t = InviteServer();
      final a = ServerAccountService(accountBackend(), t);
      expect(await a.registration(), 'invite');
      await expectLater(
        a.createAccount('maria', 'long password'),
        throwsA(
          isA<AccountException>().having(
            (e) => e.problem,
            'problem',
            AccountProblem.inviteNeeded,
          ),
        ),
      );
      await a.createAccount(
        'maria',
        'long password',
        invite: ' abcd-efgh-jkmn ',
      );
      expect(t.seen.last?['invite'], 'ABCD-EFGH-JKMN');
    });

    testWidgets('Create account asks for the code when the server needs one', (
      t,
    ) async {
      final acc = FakeAccount()..joins = 'invite';
      await show(t, (d) => SignInPage(deps: d), account: acc);
      await t.tap(find.text('Create account').first);
      await t.pumpAndSettle();
      expect(find.text('Invite code'), findsOneWidget);
      expect(find.textContaining('joins by invitation'), findsOneWidget);
    });
  });
}
