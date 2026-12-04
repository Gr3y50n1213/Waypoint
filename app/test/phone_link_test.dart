import 'dart:io';

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/privacy_policy_page.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_controls.dart';
import 'package:waypoint_app/design/wp_navigation.dart';
import 'package:waypoint_app/format.dart';
import 'package:waypoint_app/main.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/phone_link.dart';
import 'package:waypoint_app/social_screens.dart' show AlertsPage;
import 'package:waypoint_app/progress.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/weeks.dart';
import 'package:waypoint_app/training_load_view.dart';
import 'package:waypoint_app/widget_snapshot.dart';
import 'package:waypoint_app/your_week.dart';
import 'package:waypoint_app/post_media.dart';
import 'package:waypoint_app/you_pages.dart';

import 'package:waypoint_app/account_service.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';

/// Stage 4: the home-screen widgets, news notification settings, and opening the app from a
/// widget or a notification.
class FakePhone implements PhoneLink {
  FakePhone({this.active = false, this.launch});
  @override
  final bool active;
  String? launch;
  final saved = <Map<String, Object?>>[];
  final newsCalls = <(bool, Uri?)>[];
  var forgot = 0;
  void Function(String target)? handler;

  @override
  Future<void> saveWidgets(Map<String, Object?> snapshot) async =>
      saved.add(snapshot);
  final liveLabels = <String?>[];
  @override
  Future<void> liveLabel(String? text) async => liveLabels.add(text);
  final routeLefts = <String?>[];
  @override
  Future<void> routeLeft(String? text) async => routeLefts.add(text);
  final routeCues = <bool>[];
  @override
  Future<void> routeCue({required bool off}) async => routeCues.add(off);
  final routeTurns = <(String, bool)>[];
  @override
  Future<void> routeTurn(String text, {required bool now}) async =>
      routeTurns.add((text, now));
  final rests = <(int?, String?)>[];
  @override
  Future<void> workoutRest(int? endsMs, String? next) async =>
      rests.add((endsMs, next));
  final workoutLines = <String?>[];
  @override
  Future<void> workoutLine(String? text) async => workoutLines.add(text);
  @override
  Future<String?> voiceInfo() async => 'English (US), high quality';
  final samples = <(String, int)>[];
  @override
  Future<void> voiceSample(String text, int rate) async =>
      samples.add((text, rate));
  @override
  Future<void> news({required bool on, Uri? server, bool forget = false}) async {
    newsCalls.add((on, server));
    if (forget) forgot++;
  }
  @override
  Future<String?> takeLaunch() async {
    final t = launch;
    launch = null;
    return t;
  }

  String? push;
  @override
  Future<String?> pushApp() async => push;

  @override
  set onLaunch(void Function(String target)? f) => handler = f;

  @override
  Stream<void> get wakes => const Stream.empty();
  final chatsOpen = <String?>[];
  @override
  Future<void> chatOpen(String? id) async => chatsOpen.add(id);
}

/// Only the folder opened media is kept in.
class _CacheOnly extends NoMedia {
  _CacheOnly(this.dir);
  final String dir;
  @override
  Future<({String out, String cache})> dirs() async => (out: '', cache: dir);
}

// Thursday 5 November 2026 is "today"; the week started on Monday the 2nd.
final now = DateTime(2026, 11, 4, 18); // Wednesday
int at(int day, int hour) =>
    DateTime(2026, 11, day, hour).millisecondsSinceEpoch;

List<LogItem> week() => [
  LogItem('run', sampleSummary(name: 'Ridge run', startMs: at(4, 8))),
  LogItem(
    'ride',
    sampleSummary(name: 'Long ride', sport: 'ride', startMs: at(2, 9)),
  ),
];

/// A tall phone, so a page fits and the tabs are at the bottom.
void phone(WidgetTester t) {
  t.view.physicalSize = const Size(412, 1800);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
}

void main() {
  group('widget numbers', () {
    test('training load: a word, the three numbers, six weeks, and the support green', () {
      final s = widgetSnapshot(
        items: week(),
        goals: const [],
        imperial: false,
        recentSports: const [0, 1, 2],
        now: DateTime(2026, 11, 8, 12),
      );
      final l = s['load']! as Map<String, Object?>;
      expect(l['word'], 'Still settling');
      expect(l['learning'], isTrue);
      expect(l['fitness'], isA<int>());
      expect((l['fit']! as List).length, 42);
      expect((l['tired']! as List).length, 42);
      final light = (s['palette']! as Map)['light'] as Map;
      expect(light['pos'], isA<int>());
    });

    test('the week ends at the next week'
        's start by the calendar, clock change or not', () {
      final before = Weeks.firstDay;
      addTearDown(() => Weeks.firstDay = before);
      Weeks.firstDay = DateTime.sunday;
      // Saturday 7 November 2026, 23:30: the week began Sunday 1 November, the day the clocks
      // went back in much of North America, so it is 169 hours long there.
      final now = DateTime(2026, 11, 7, 23, 30);
      final w =
          widgetSnapshot(
                items: const [],
                goals: const [],
                imperial: false,
                recentSports: const [0],
                now: now,
              )['week']!
              as Map<String, Object?>;
      expect(w['start_ms'], DateTime(2026, 11, 1).millisecondsSinceEpoch);
      expect(w['end_ms'], DateTime(2026, 11, 8).millisecondsSinceEpoch);
      expect(now.millisecondsSinceEpoch, lessThan(w['end_ms']! as int));
      expect((w['letters']! as List).first, 'S');
    });

    test('this week, the goal, the last activity, streak and sports', () {
      final s = widgetSnapshot(
        items: week(),
        streakTarget: 1,
        goals: const [
          Goal(
            id: 'g',
            kind: GoalKind.distance,
            period: GoalPeriod.week,
            target: 30000,
            sports: ['run', 'ride'],
          ),
        ],
        imperial: false,
        recentSports: const [2, 0, 1, 3, 4, 5, 6],
        now: now,
      );
      final w = s['week'] as Map;
      expect(w['big'], '20.4');
      expect(w['unit'], 'km');
      expect(w['count'], 2);
      expect(w['line'], '1:48 · 2 activities');
      expect(w['days'], [true, false, true, false, false, false, false]);
      expect(w['today'], 2);
      expect(w['start_ms'], DateTime(2026, 11, 2).millisecondsSinceEpoch);

      final g = s['goal'] as Map;
      expect(g['title'], 'Weekly goal');
      expect('${g['done']} of ${g['target']} ${g['unit']}', '20.4 of 30.0 km');
      expect(g['fraction'], closeTo(0.68, 0.001));
      expect(g['status'], isNotEmpty);

      final l = s['last'] as Map;
      expect(l['name'], 'Ridge run');
      expect(l['sport'], 'Run');
      expect(l['when'], 'Today');
      expect(l['distance'], '10.20 km');
      expect(l['detail'], contains('/km'));

      expect((s['streak'] as Map)['weeks'], 1);
      // The three most used sports, in sport order so the buttons never move.
      expect(
        [for (final x in s['sports'] as List) (x as Map)['label']],
        ['Run', 'Ride', 'Walk'],
      );
    });

    test('miles, no goal, nothing yet, and never a place', () {
      final empty = widgetSnapshot(
        items: const [],
        goals: const [],
        imperial: true,
        recentSports: const [0, 1, 2, 3, 4, 5, 6],
        now: now,
      );
      expect(empty['goal'], isNull);
      expect(empty['last'], isNull);
      expect((empty['week'] as Map)['line'], 'Nothing yet this week.');
      expect((empty['week'] as Map)['unit'], 'mi');

      // The sample activities carry a track near 47.0, 8.0: none of it reaches a widget.
      final full = jsonEncode(
        widgetSnapshot(
          items: week(),
          goals: const [],
          imperial: true,
          recentSports: const [0, 1, 2, 3, 4, 5, 6],
          now: now,
        ),
      );
      expect(full, isNot(contains('47.0')));
      expect(full, isNot(contains('track')));
      expect(full, contains('mi'));
    });

    test('the app hands the widgets the same numbers as its Log', () async {
      final b = FakeBackend();
      b.items['run'] = sampleSummary(
        name: 'Today run',
        startMs: DateTime.now().millisecondsSinceEpoch,
      );
      final phone = FakePhone(active: true);
      final deps = AppDeps(backend: b, phone: phone);
      await deps.refreshWidgets();
      expect(phone.saved, hasLength(1));
      expect((phone.saved.single['last'] as Map)['name'], 'Today run');
      expect((phone.saved.single['week'] as Map)['count'], 1);
    });
  });

  test('news checks run while signed in and stop on sign-out', () async {
    final cache = Directory.systemTemp.createTempSync('waypoint-cache-');
    addTearDown(() => cache.deleteSync(recursive: true));
    // A photo from someone's post, opened on this phone.
    final opened = File('${cache.path}/${'a' * 32}')..writeAsBytesSync([1, 2, 3]);
    final account = FakeAccount(
      session: const AccountSession(
        token: 't',
        accountId: 'a',
        username: 'maria',
      ),
    );
    final phone = FakePhone(active: true);
    final server = Uri.parse('https://waypoint.example');
    final deps = AppDeps(
      backend: FakeBackend(),
      account: account,
      phone: phone,
      serverBase: server,
      mediaNative: _CacheOnly(cache.path),
    );
    await deps.init();
    await Future<void>.delayed(const Duration(milliseconds: 1300));
    expect(phone.newsCalls, [(true, server)]);
    expect(phone.saved, isNotEmpty, reason: 'widgets are filled at start');
    expect(phone.forgot, 0);
    expect(opened.existsSync(), isTrue);
    await account.endExpiredSession();
    expect(phone.newsCalls.last, (false, server));
    // Signed out: what this account was shown is not left for whoever has the phone next.
    expect(phone.forgot, 1);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(opened.existsSync(), isFalse);
  });

  test('a phone that starts signed out has nothing to forget', () async {
    final phone = FakePhone(active: true);
    final deps = AppDeps(
      backend: FakeBackend(),
      account: FakeAccount(),
      phone: phone,
      serverBase: Uri.parse('https://waypoint.example'),
    );
    await deps.init();
    expect(phone.forgot, 0);
  });

  group('notification settings', () {
    test('every kind is on until turned off, and the choice is kept', () {
      final s = Settings();
      final saved = <String, String>{};
      s.restore({'notify.cheers': '0'});
      s.persist = (k, v) => saved[k] = v;
      expect(s.notifyOn('cheers'), isFalse);
      for (final (k, _) in Settings.notifyKinds.skip(1)) {
        expect(s.notifyOn(k), isTrue, reason: k);
      }
      s.setNotify('messages', false);
      expect(saved, {'notify.messages': '0'});
      s.setNotify('cheers', true);
      expect(saved['notify.cheers'], '1');
    });

    testWidgets('the Notifications page turns a kind off', (t) async {
      final b = FakeBackend();
      final deps = AppDeps(backend: b);
      deps.settings.persist = (k, v) => b.prefs[k] = v;
      phone(t);
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: NotificationsPage(deps: deps),
        ),
      );
      for (final (_, label) in Settings.notifyKinds) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.textContaining('Message words'), findsOneWidget);
      await t.pumpAndSettle();
      expect(find.text('About every 15 minutes'), findsOneWidget);
      await t.tap(find.text('Comments'));
      await t.pumpAndSettle();
      expect(b.prefs['notify.comments'], '0');
      expect(deps.settings.notifyOn('comments'), isFalse);
    });
  });

  testWidgets('with a push app, news comes right away', (t) async {
    phone(t);
    final deps = AppDeps(
      backend: FakeBackend(),
      phone: FakePhone()..push = 'ntfy',
    );
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.dark, Brightness.dark),
        home: NotificationsPage(deps: deps),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('Right away, through ntfy'), findsOneWidget);
  });

  group('opened from a widget', () {
    Future<(AppDeps, FakePhone)> open(WidgetTester t, String? launch) async {
      phone(t);
      final fake = FakePhone(launch: launch);
      final deps = AppDeps(backend: FakeBackend(), phone: fake);
      await t.pumpWidget(WaypointApp(deps: deps));
      await t.pumpAndSettle();
      return (deps, fake);
    }

    int tab(WidgetTester t) =>
        t.widget<WpNavigationBar>(find.byType(WpNavigationBar)).selected;

    testWidgets('Training load opens its page over Progress', (t) async {
      await open(t, 'load');
      // Under the page, the Log tab on Progress.
      expect(
        t
            .widget<WpNavigationBar>(
              find.byType(WpNavigationBar, skipOffstage: false),
            )
            .selected,
        3,
      );
      expect(find.byType(TrainingLoadPage), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('the This week widget opens Your week over Progress', (
      t,
    ) async {
      await open(t, 'week');
      expect(
        t
            .widget<WpNavigationBar>(
              find.byType(WpNavigationBar, skipOffstage: false),
            )
            .selected,
        3,
      );
      expect(find.byType(YourWeekPage), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets(
      'Health Connect asking what Waypoint does with the data opens the privacy policy there',
      (t) async {
        await open(t, 'health');
        expect(find.byType(PrivacyPolicyPage), findsOneWidget);
        expect(
          t.widget<PrivacyPolicyPage>(find.byType(PrivacyPolicyPage)).section,
          'Health Connect',
        );
        expect(t.takeException(), isNull);
      },
    );

    testWidgets('Goal opens the Log on Progress', (t) async {
      await open(t, 'progress');
      expect(tab(t), 3);
      expect(
        t.widget<WpSegmented<int>>(find.byType(WpSegmented<int>)).selected,
        1,
      );
    });

    testWidgets('Quick start opens Record ready for that sport', (t) async {
      final (deps, phone) = await open(t, null);
      expect(tab(t), 2);
      phone.handler!('log');
      await t.pumpAndSettle();
      expect(tab(t), 3);
      phone.handler!('record:1');
      await t.pumpAndSettle();
      expect(tab(t), 2);
      expect(deps.settings.recentSports.first, 1);
    });

    testWidgets('a widget tap closes a page open on top first', (t) async {
      final (_, fake) = await open(t, null);
      await t.tap(find.text('Log').last);
      await t.pumpAndSettle();
      final nav = t.state<NavigatorState>(find.byType(Navigator).first);
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('A page on top')),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('A page on top'), findsOneWidget);
      fake.handler!('record:0');
      await t.pumpAndSettle();
      expect(find.text('A page on top'), findsNothing);
      expect(tab(t), 2);
    });

    testWidgets(
      'a news notification tapped with the app closed waits for the sign-in',
      (t) async {
        phone(t);
        final account = _SlowAccount();
        final deps = AppDeps(
          backend: FakeBackend(),
          phone: FakePhone(launch: 'alerts'),
          account: account,
        );
        await t.pumpWidget(WaypointApp(deps: deps));
        await t.pump();
        expect(tab(t), 2, reason: 'the saved sign-in is still being read');
        account.done.complete();
        await t.pumpAndSettle();
        expect(
          t
              .widget<WpNavigationBar>(
                find.byType(WpNavigationBar, skipOffstage: false),
              )
              .selected,
          0,
          reason: 'Alerts opens over the Feed',
        );
        expect(find.byType(AlertsPage), findsOneWidget);
      },
    );

    testWidgets('a news notification while signed out stays put', (t) async {
      await open(t, 'alerts');
      expect(tab(t), 2);
    });
  });
}

/// Reads the saved sign-in slowly, as a phone does just after a cold start.
class _SlowAccount extends FakeAccount {
  final done = Completer<void>();
  @override
  Future<void> restore() async {
    await done.future;
    await logIn('maria', 'pw');
  }
}
