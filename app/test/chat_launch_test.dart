import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/compose_page.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/main.dart';
import 'package:waypoint_app/messages_screens.dart';
import 'package:waypoint_app/phone_link.dart';
import 'package:waypoint_app/social_service.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';
import 'support/fake_social.dart';

/// A message notification tapped: the app opens that conversation, over the Messages list.
class _LaunchPhone extends NoPhoneLink {
  _LaunchPhone(this.launch);
  String? launch;
  void Function(String target)? handler;

  @override
  Future<String?> takeLaunch() async {
    final t = launch;
    launch = null;
    return t;
  }

  @override
  set onLaunch(void Function(String target)? f) => handler = f;
}

const id = '0123456789abcdef0123456789abcdef';
const chat = Chat(
  id: id,
  members: ['maria', 'jo'],
  lastSeq: 3,
  lastMs: 0,
  unread: 1,
);

Future<(AppDeps, _LaunchPhone)> open(
  WidgetTester t,
  String? launch, {
  List<Chat> chats = const [chat],
}) async {
  t.view.physicalSize = const Size(412, 915);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final phone = _LaunchPhone(launch);
  final deps = AppDeps(
    backend: FakeBackend(),
    phone: phone,
    account: FakeAccount(
      session: const AccountSession(
        token: 'tok',
        accountId: 'acc1',
        username: 'maria',
      ),
    ),
    social: FakeSocial()..chatList = [...chats],
  );
  await t.pumpWidget(WaypointApp(deps: deps));
  await t.pumpAndSettle();
  return (deps, phone);
}

void main() {
  testWidgets('tapped with the app closed: opens that conversation', (t) async {
    await open(t, 'chat:$id');
    expect(find.byType(ChatPage), findsOneWidget);
    expect(t.widget<ChatPage>(find.byType(ChatPage)).chat.id, id);
    // Back goes to the list of conversations.
    await t.tap(find.byTooltip('Back to Messages'));
    await t.pumpAndSettle();
    expect(find.byType(ChatPage), findsNothing);
    expect(find.byType(MessagesPage), findsOneWidget);
  });

  testWidgets('tapped while the app is open, over another page', (t) async {
    final (_, phone) = await open(t, null);
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('A page on top')),
      ),
    );
    await t.pumpAndSettle();
    phone.handler!('chat:$id');
    await t.pumpAndSettle();
    expect(find.text('A page on top'), findsNothing);
    expect(find.byType(ChatPage), findsOneWidget);
  });

  testWidgets('a tap never throws away a page that refuses to close', (t) async {
    final (_, phone) = await open(t, null);
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => const PopScope(
          canPop: false,
          child: Scaffold(body: Text('Not kept yet')),
        ),
      ),
    );
    await t.pumpAndSettle();
    phone.handler!('chat:$id');
    await t.pumpAndSettle();
    // The conversation opens on top of it.
    expect(find.byType(ChatPage), findsOneWidget);
    expect(find.text('Not kept yet', skipOffstage: false), findsOneWidget);
    // A tab asked for leaves it where it is.
    nav.popUntil((r) => r.isFirst);
    await t.pumpAndSettle();
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => const PopScope(
          canPop: false,
          child: Scaffold(body: Text('Still not kept')),
        ),
      ),
    );
    await t.pumpAndSettle();
    phone.handler!('log');
    await t.pumpAndSettle();
    expect(find.text('Still not kept'), findsOneWidget);
  });

  testWidgets('a post being written asks before a tap leaves it', (t) async {
    final (deps, phone) = await open(t, null);
    final nav = t.state<NavigatorState>(find.byType(Navigator).first);
    nav.push(
      MaterialPageRoute<void>(builder: (_) => NewPostPage(deps: deps)),
    );
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'First frost');
    await t.pump();
    phone.handler!('log');
    await t.pumpAndSettle();
    expect(find.text('Discard this post?'), findsOneWidget);
    await t.tap(find.text('Keep editing'));
    await t.pumpAndSettle();
    expect(find.byType(NewPostPage), findsOneWidget);
    expect(find.text('First frost'), findsOneWidget);
  });

  testWidgets('a conversation that is gone leaves the list showing', (t) async {
    await open(t, 'chat:$id', chats: const []);
    expect(find.byType(ChatPage), findsNothing);
    expect(find.byType(MessagesPage), findsOneWidget);
  });
}
