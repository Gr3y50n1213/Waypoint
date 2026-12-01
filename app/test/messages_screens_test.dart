import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_icons.dart';
import 'package:waypoint_app/messages_screens.dart';
import 'package:waypoint_app/phone_link.dart';
import 'package:waypoint_app/profile_service.dart';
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

Future<({FakeSocial s, FakeProfile p})> show(
  WidgetTester t,
  Widget Function(AppDeps) page, {
  FakeSocial? social,
  FakeProfile? profile,
  PhoneLink? phone,
  FakeAccount? account,
}) async {
  t.view.physicalSize = const Size(412, 915);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  final s = social ?? FakeSocial();
  final p = profile ?? FakeProfile();
  final d = AppDeps(
    backend: FakeBackend(),
    account: account ?? FakeAccount(session: session),
    profile: p,
    social: s,
    phone: phone,
  );
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: page(d),
    ),
  );
  await t.pumpAndSettle();
  return (s: s, p: p);
}

const direct = Chat(
  id: 'c1',
  members: ['maria', 'jo'],
  lastSeq: 3,
  lastMs: 0,
  unread: 2,
);
const group = Chat(
  id: 'c2',
  members: ['maria', 'jo', 'lee', 'kim', 'sam'],
  lastSeq: 9,
  lastMs: 0,
  unread: 0,
);

/// Push wake-ups on demand, and which chat the phone was told is open.
class WakePhone extends NoPhoneLink {
  final wake = StreamController<void>.broadcast();
  final open = <String?>[];
  @override
  Stream<void> get wakes => wake.stream;
  @override
  Future<void> chatOpen(String? id) async => open.add(id);
}

ChatMessage msg(int seq, String who, String? text, DateTime at) => ChatMessage(
  seq: seq,
  id: 'm$seq',
  sender: who,
  createdMs: at.millisecondsSinceEpoch,
  text: text,
  mine: who == 'maria',
);

void main() {
  testWidgets(
    'the list: unread in bold with a count, groups named, the lock line',
    (t) async {
      final s = FakeSocial()..chatList = [direct, group];
      await show(t, (d) => MessagesPage(deps: d), social: s);
      expect(find.text('jo'), findsOneWidget);
      expect(find.text('2 new messages'), findsOneWidget);
      expect(find.text('jo, lee and 2 others'), findsOneWidget);
      expect(find.textContaining('Not even the server'), findsOneWidget);
    },
  );

  testWidgets('each row previews the newest message, yours marked', (t) async {
    final at = DateTime(2026, 11, 6, 9);
    final s = FakeSocial()..chatList = [direct, group];
    s.messagesOf['c1'] = [
      msg(2, 'maria', 'earlier', at),
      msg(3, 'jo', 'Glad you liked it. Next time?', at),
    ];
    s.messagesOf['c2'] = [msg(9, 'maria', 'Count me in.', at)];
    await show(t, (d) => MessagesPage(deps: d), social: s);
    expect(find.text('Glad you liked it. Next time?'), findsOneWidget);
    expect(find.text('You: Count me in.'), findsOneWidget);
    // Only the newest message of each is opened.
    expect(s.log, contains('messages c1 2'));
    expect(s.log, contains('messages c2 8'));
  });

  testWidgets('a muted chat shows a crossed bell, not a count', (t) async {
    final s = FakeSocial()
      ..chatList = [
        const Chat(
          id: 'c3',
          members: ['maria', 'lena'],
          lastSeq: 4,
          lastMs: 0,
          unread: 4,
          muted: true,
        ),
      ];
    await show(t, (d) => MessagesPage(deps: d), social: s);
    expect(find.byIcon(WpIcons.alertsOff), findsOneWidget);
    expect(find.text('4'), findsNothing);
  });

  testWidgets('no chats yet offers to start one', (t) async {
    await show(t, (d) => MessagesPage(deps: d));
    expect(find.textContaining('No messages yet'), findsOneWidget);
    expect(find.text('New message'), findsWidgets);
  });

  testWidgets('starting a chat with people you follow or who follow you', (
    t,
  ) async {
    final p = FakeProfile()
      ..followingList = [
        const PersonEntry(
          username: 'jo',
          displayName: 'Jo Park',
          isPublic: true,
          sinceMs: 1,
        ),
      ]
      ..followersList = [
        const PersonEntry(
          username: 'lee',
          displayName: 'Lee',
          isPublic: false,
          sinceMs: 1,
        ),
        const PersonEntry(
          username: 'jo',
          displayName: 'Jo Park',
          isPublic: true,
          sinceMs: 1,
        ),
      ];
    final r = await show(t, (d) => MessagesPage(deps: d), profile: p);
    await t.tap(find.byTooltip('New message'));
    await t.pumpAndSettle();
    // Jo appears once though both lists have them.
    expect(find.text('Jo Park'), findsOneWidget);
    await t.tap(find.text('Jo Park'));
    await t.tap(find.text('Lee'));
    await t.pumpAndSettle();
    await t.tap(find.text('Start group (2)'));
    await t.pumpAndSettle();
    expect(r.s.log, contains('start jo,lee'));
    // The new chat opens.
    expect(find.textContaining('end-to-end encrypted'), findsOneWidget);
  });

  testWidgets(
    'a chat: day markers, a tail on the last of a run, Sent, and sending',
    (t) async {
      final now = DateTime(2026, 11, 4, 9, 30);
      final s = FakeSocial()
        ..messagesOf['c1'] = [
          msg(1, 'jo', 'Nice ridge loop yesterday', DateTime(2026, 11, 3, 18)),
          msg(2, 'jo', 'That climb!', DateTime(2026, 11, 4, 6, 50)),
          msg(3, 'jo', null, DateTime(2026, 11, 4, 6, 51)),
        ];
      await show(
        t,
        (d) => ChatPage(deps: d, chat: direct, now: () => now),
        social: s,
      );
      expect(find.text('Yesterday'), findsOneWidget);
      expect(find.text('Today'), findsOneWidget);
      expect(
        find.text('This message could not be opened or checked.'),
        findsOneWidget,
      );
      expect(s.log, contains('chatRead c1 3'));
      expect(find.text('Sent'), findsNothing);

      await t.enterText(find.byType(EditableText), 'Run tomorrow?');
      await t.tap(find.byTooltip('Send'));
      await t.pumpAndSettle();
      expect(s.log, contains('send c1 Run tomorrow?'));
      expect(find.text('Run tomorrow?'), findsOneWidget);
      expect(find.text('Sent'), findsOneWidget);
      // Yours sit on the right.
      expect(
        t.getCenter(find.text('Run tomorrow?')).dx,
        greaterThan(t.getCenter(find.text('That climb!')).dx),
      );
    },
  );

  testWidgets('a refused send keeps the words and says why', (t) async {
    final s = FakeSocial();
    await show(
      t,
      (d) => ChatPage(deps: d, chat: direct),
      social: s,
    );
    s.failNext = const SocialException(
      'The key for this conversation is not on this phone yet.',
    );
    await t.enterText(find.byType(EditableText), 'Hello');
    await t.tap(find.byTooltip('Send'));
    await t.pumpAndSettle();
    expect(
      find.text('The key for this conversation is not on this phone yet.'),
      findsOneWidget,
    );
    expect(find.text('Hello'), findsOneWidget);
  });

  test('chat times read naturally', () {
    final now = DateTime(2026, 11, 4, 12);
    expect(
      chatTime(DateTime(2026, 11, 4, 9, 5).millisecondsSinceEpoch, now: now),
      '9:05',
    );
    expect(
      chatTime(DateTime(2026, 11, 2, 9).millisecondsSinceEpoch, now: now),
      'Mon',
    );
    expect(
      chatTime(DateTime(2026, 10, 1, 9).millisecondsSinceEpoch, now: now),
      '1 Oct',
    );
    expect(chatTime(0, now: now), '');
  });

  testWidgets(
    'on a tablet the chat is a readable column and Start chat spans it',
    (t) async {
      final p = FakeProfile()
        ..followingList = [
          const PersonEntry(
            username: 'jo',
            displayName: 'Jo Park',
            isPublic: true,
            sinceMs: 1,
          ),
        ];
      await show(t, (d) => NewChatPage(deps: d), profile: p);
      t.view.physicalSize = const Size(1280, 800);
      addTearDown(t.view.reset);
      await t.pumpAndSettle();
      final button = t.getSize(
        find
            .ancestor(
              of: find.text('Start chat'),
              matching: find.byType(FilledButton),
            )
            .first,
      );
      final column = t.getSize(find.byType(ListView).first);
      expect(column.width, lessThanOrEqualTo(720));
      expect(button.width, closeTo(column.width - 32, 2));

      final s = FakeSocial()..chatList = [direct];
      await show(t, (d) => MessagesPage(deps: d), social: s);
      t.view.physicalSize = const Size(1280, 800);
      await t.pumpAndSettle();
      expect(
        t.getSize(find.byType(ListView).first).width,
        lessThanOrEqualTo(720),
      );
    },
  );

  testWidgets(
    'a message sent while the chat is open appears when the push arrives',
    (t) async {
      final at = DateTime(2026, 11, 6, 9);
      final s = FakeSocial()..chatList = [direct];
      s.messagesOf['c1'] = [msg(1, 'jo', 'Morning run?', at)];
      final phone = WakePhone();
      await show(
        t,
        (d) => ChatPage(deps: d, chat: direct),
        social: s,
        phone: phone,
      );
      expect(find.text('Morning run?'), findsOneWidget);
      expect(phone.open, [
        'c1',
      ], reason: 'the phone skips notifying about the chat on screen');

      s.messagesOf['c1'] = [
        ...s.messagesOf['c1']!,
        msg(2, 'jo', 'Leaving at seven.', at),
      ];
      s.log.clear();
      phone.wake.add(null);
      await t.pumpAndSettle();
      expect(find.text('Leaving at seven.'), findsOneWidget);
      expect(find.text('Morning run?'), findsOneWidget);
      expect(
        s.log,
        contains('messages c1 1'),
        reason: 'only what is newer than the last shown',
      );

      await t.pumpWidget(const SizedBox());
      expect(
        phone.open.last,
        isNull,
        reason: 'closing the chat lets its notifications show again',
      );
    },
  );

  testWidgets('without push, an open chat still checks now and then', (
    t,
  ) async {
    final at = DateTime(2026, 11, 6, 9);
    final s = FakeSocial()..chatList = [direct];
    s.messagesOf['c1'] = [msg(1, 'jo', 'Morning run?', at)];
    await show(
      t,
      (d) => ChatPage(deps: d, chat: direct),
      social: s,
    );
    s.messagesOf['c1'] = [
      ...s.messagesOf['c1']!,
      msg(2, 'jo', 'Still on?', at),
    ];
    await t.pump(ChatPage.checkEvery);
    await t.pumpAndSettle();
    expect(find.text('Still on?'), findsOneWidget);
    // Shown once, not twice, when the next check finds nothing new.
    await t.pump(ChatPage.checkEvery);
    await t.pumpAndSettle();
    expect(find.text('Still on?'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'messages locked on this device say so and open with the password',
    (t) async {
      final s = FakeSocial()..chatList = [direct];
      final account = FakeAccount(session: session)..keyOpen = false;
      await show(
        t,
        (d) => ChatPage(deps: d, chat: direct),
        social: s,
        account: account,
      );
      expect(find.textContaining('cannot open your messages'), findsOneWidget);
      await t.tap(find.text('Unlock this device'));
      await t.pumpAndSettle();
      expect(find.text('Unlock this device'), findsWidgets);
      await t.enterText(find.byType(TextField).last, 'hunter22');
      await t.pump();
      await t.tap(find.widgetWithText(FilledButton, 'Unlock'));
      await t.pumpAndSettle();
      expect(account.canSync, isTrue);
      expect(find.textContaining('cannot open your messages'), findsNothing);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets('swiping a chat away deletes it once Undo runs out', (t) async {
    final s = FakeSocial()..chatList = [direct, group];
    await show(t, (d) => MessagesPage(deps: d), social: s);
    await t.drag(find.text('jo'), const Offset(-330, 0));
    await t.pumpAndSettle();
    expect(find.text('jo'), findsNothing, reason: 'gone from the list at once');
    expect(find.text('Chat deleted'), findsOneWidget);
    expect(
      s.log,
      isNot(contains('delete c1')),
      reason: 'not yet: Undo is still there',
    );
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(s.log, contains('delete c1'));
    expect(find.text('jo'), findsNothing);
    expect(find.text('jo, lee and 2 others'), findsOneWidget);
  });

  testWidgets('Undo brings a swiped chat back and deletes nothing', (t) async {
    final s = FakeSocial()..chatList = [direct];
    await show(t, (d) => MessagesPage(deps: d), social: s);
    await t.drag(find.text('jo'), const Offset(-330, 0));
    await t.pumpAndSettle();
    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect(find.text('jo'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
    expect(s.log, isNot(contains('delete c1')));
  });

  testWidgets('a long press offers Delete chat, after a clear question', (
    t,
  ) async {
    final s = FakeSocial()..chatList = [direct];
    await show(t, (d) => MessagesPage(deps: d), social: s);
    await t.longPress(find.text('jo'));
    await t.pumpAndSettle();
    await t.tap(find.text('Delete chat'));
    await t.pumpAndSettle();
    expect(find.text('Delete this chat?'), findsOneWidget);
    expect(find.textContaining('@jo keeps their copy'), findsOneWidget);
    await t.tap(find.text('Delete'));
    await t.pumpAndSettle();
    expect(find.text('jo'), findsNothing);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(s.log, contains('delete c1'));
  });

  testWidgets('a deleted chat stays out of the list until someone writes', (
    t,
  ) async {
    final s = FakeSocial()
      ..chatList = [
        const Chat(
          id: 'c1',
          members: ['maria', 'jo'],
          lastSeq: 4,
          lastMs: 0,
          unread: 0,
          clearedSeq: 4,
        ),
        const Chat(
          id: 'c2',
          members: ['maria', 'lee'],
          lastSeq: 5,
          lastMs: 0,
          unread: 1,
          clearedSeq: 4,
        ),
      ];
    await show(t, (d) => MessagesPage(deps: d), social: s);
    expect(find.text('jo'), findsNothing);
    expect(find.text('lee'), findsOneWidget);
  });

  testWidgets(
    'the list says plainly when this device is locked, not only inside a chat',
    (t) async {
      final s = FakeSocial()..chatList = [direct];
      final account = FakeAccount(session: session)..keyOpen = false;
      await show(
        t,
        (d) => MessagesPage(deps: d),
        social: s,
        account: account,
      );
      expect(find.textContaining('cannot open your messages'), findsOneWidget);
      expect(find.text('Unlock this device'), findsOneWidget);
      account.keyOpen = true;
      account.notifyListeners();
      await t.pump();
      expect(find.textContaining('cannot open your messages'), findsNothing);
    },
  );
}
