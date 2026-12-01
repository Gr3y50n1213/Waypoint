import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/medals.dart';
import 'package:waypoint_app/medals_screens.dart';
import 'package:waypoint_app/profile_service.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';
import 'support/fake_profile.dart';

Map<String, dynamic> answer(List<String> earned, List<String> ahead) => {
  'earned': [
    for (final k in earned) {'key': k, 'earned_ms': 1793620800000, 'activity_id': 'a1'},
  ],
  'ahead': ahead,
};

void main() {
  shownOnProfile();
  test('every medal has a plain name, a mark and what it takes', () {
    const cases = {
      'first:run:10000': ('10K', 'First 10 km'),
      'first:run:marathon': ('42.2', 'Marathon'),
      'first:strength': ('1st', 'First strength workout'),
      'lifetime:ride:km:500': ('500', '500 km riding'),
      'lifetime:all:h:50': ('50 h', '50 hours active'),
      'weeks:12': ('12 wk', '12 weeks active'),
      'records:1': ('PR', 'First personal record'),
      'records:10': ('10 PR', '10 personal records'),
    };
    for (final e in cases.entries) {
      final m = Medal(key: e.key);
      expect((m.mark, m.name), e.value, reason: e.key);
      expect(m.takes, isNotEmpty);
    }
    expect(const Medal(key: 'weeks:4').group, 'Weeks active');
    expect(const Medal(key: 'records:5').group, 'Records');
  });

  test('the first time, medals already earned are noted quietly; after that a new one is shown once', () async {
    final b = FakeBackend()..medalsAnswer = answer(['first:run:5000'], ['first:run:10000']);
    final m = MedalsService(b, goalOf: () => 3);
    await m.checkNew();
    expect(m.fresh.value, isEmpty, reason: 'no flood of old medals');
    b.medalsAnswer = answer(['first:run:5000', 'first:run:10000'], ['first:run:half']);
    await m.checkNew();
    expect(m.fresh.value.map((x) => x.key), ['first:run:10000']);
    await m.checkNew();
    expect(m.fresh.value.map((x) => x.key), ['first:run:10000'], reason: 'unchanged: nothing new to show again');
  });

  test('the clock changes go with the medals call, each on the minute it happened', () async {
    // Full review 2026-11-17: each activity's week is on the clock of its own time.
    int off(int ms) => DateTime.fromMillisecondsSinceEpoch(ms).timeZoneOffset.inMilliseconds;
    final from = DateTime(2020);
    final c = clockChanges(from, DateTime(2024));
    expect(c.first, [from.millisecondsSinceEpoch, off(from.millisecondsSinceEpoch)]);
    for (var i = 1; i < c.length; i++) {
      expect(c[i][0], greaterThan(c[i - 1][0]));
      expect(c[i][1], isNot(c[i - 1][1]), reason: 'only real changes');
      expect(off(c[i][0]), c[i][1]);
      expect(off(c[i][0] - 60000), c[i - 1][1], reason: 'to the minute');
    }
    final b = FakeBackend()..medalsAnswer = answer(const [], const []);
    await MedalsService(b, goalOf: () => 0).load();
    expect(b.medalsOffsets, isNotEmpty);
    expect(b.medalsOffsets.first[0], DateTime(2000).millisecondsSinceEpoch);
  });

  test('challenges completed, noted on this phone, earn their own ladder', () async {
    final b = FakeBackend();
    b.prefs['medals.challenges'] = '{"c1": 300, "c2": 100, "c3": 200, "c4": 500, "c5": 400}';
    final m = MedalsService(b, goalOf: () => 3);
    await m.load();
    final c = m.earned.where((x) => x.key.startsWith('challenges:')).toList();
    expect(c.map((x) => x.key), ['challenges:1', 'challenges:5']);
    expect(c.first.earnedMs, 100, reason: 'the first one finished');
    expect(c.last.earnedMs, 500, reason: 'when the fifth was finished');
    expect(m.ahead.map((x) => x.key), contains('challenges:10'));
    expect(c.first.name, 'First challenge completed');
    expect(c.first.group, 'Challenges');
  });

  testWidgets('the medals page lists earned ones by group and what is still ahead', (t) async {
    t.view.physicalSize = const Size(412, 915);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final b = FakeBackend()..medalsAnswer = answer(['first:run:5000', 'weeks:4'], ['first:run:10000']);
    final d = AppDeps(backend: b);
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: MedalsPage(deps: d),
    ));
    await t.pumpAndSettle();
    expect(find.text('FIRST TIMES'), findsOneWidget);
    expect(find.text('WEEKS ACTIVE'), findsOneWidget);
    expect(find.text('STILL AHEAD'), findsOneWidget);
    expect(find.text('First 10 km'), findsOneWidget);
    await t.tap(find.text('First 5 km'));
    await t.pumpAndSettle();
    expect(find.textContaining('Earned on'), findsOneWidget);
    expect(find.textContaining('never taken away'), findsOneWidget);
  });
}

void shownOnProfile() {
  test('a profile shows only known, plainly shaped medals', () {
    final m = medalsFrom([
      {'key': 'first:run:10000', 'earned_ms': 1},
      {'key': '<script>', 'earned_ms': 1},
      {'key': 'unknown:thing', 'earned_ms': 1},
      {'key': 'weeks:4'},
      'nonsense',
    ]);
    expect(m!.map((x) => x.key), ['first:run:10000']);
    expect(medalsFrom('not a list'), isNull);
    final v = PersonView.fromJson({
      'username': 'olive',
      'public': true,
      'medals': [
        {'key': 'weeks:12', 'earned_ms': 5},
      ],
    });
    expect(v.medals!.single.name, '12 weeks active');
    expect(v.withRelation(Relation.following, followsYou: false).medals, hasLength(1));
  });

  testWidgets('an earned medal can be shown on your profile; it is off until turned on', (t) async {
    t.view.physicalSize = const Size(412, 915);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final b = FakeBackend()..medalsAnswer = answer(['first:run:5000', 'weeks:4'], const []);
    final p = FakeProfile();
    final d = AppDeps(backend: b, profile: p);
    await d.medals.load();
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: MedalPage(medal: d.medals.earned.first, deps: d),
    ));
    await t.pumpAndSettle();
    expect(find.text('Show on your profile'), findsOneWidget);
    expect(t.widget<Switch>(find.byType(Switch)).value, isFalse);
    await t.tap(find.text('Show on your profile'));
    await t.pumpAndSettle();
    expect(p.shownMedals!.map((m) => m.key), ['first:run:5000'], reason: 'only the one turned on');
  });

  testWidgets('a medal still ahead has no switch', (t) async {
    final d = AppDeps(backend: FakeBackend(), profile: FakeProfile());
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: MedalPage(medal: const Medal(key: 'first:run:half'), deps: d),
    ));
    await t.pumpAndSettle();
    expect(find.text('Show on your profile'), findsNothing);
    expect(find.text('Run 21.1 km in one go.'), findsOneWidget);
  });
}
