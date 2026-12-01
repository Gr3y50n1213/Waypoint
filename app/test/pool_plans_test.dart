import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/manual_entry_page.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/record_live.dart';
import 'package:waypoint_app/session_plan.dart';
import 'package:waypoint_app/sport_def.dart';
import 'package:waypoint_app/strength_items.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

int code(String key) => sportByKey(key).code;

void main() {
  group('Pool swim', () {
    test('pace per 100 in the pool\'s own unit', () {
      expect(poolPace(1000, 1120, yards: false), '1:52 /100 m');
      expect(poolPace(914.4, 1030, yards: true), '1:43 /100 yd');
      expect(const PoolSwim(lengthM: 25 * 0.9144, laps: 40).inYards, isTrue);
      expect(const PoolSwim(lengthM: 25, laps: 40).inYards, isFalse);
      expect(const PoolSwim(lengthM: 25, laps: 40).distanceM, 1000);
    });

    testWidgets('lengths fill the distance, and the swim saves with its pool', (
      t,
    ) async {
      t.view.physicalSize = const Size(412, 2600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final b = FakeBackend();
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: ManualEntryPage(
            deps: AppDeps(backend: b),
            initialSport: code('swim'),
            pool: true,
            now: DateTime(2026, 11, 13, 9),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Pool'), findsOneWidget);
      await t.enterText(find.widgetWithText(TextField, 'Lengths'), '40');
      await t.pump();
      expect(find.widgetWithText(TextField, '1000'), findsOneWidget);
      // 25 yd: the same 40 lengths are 1000 yd.
      await t.tap(find.text('25 yd'));
      await t.pump();
      expect(find.widgetWithText(TextField, '1000'), findsOneWidget);
      expect(find.text('Distance in yd'), findsOneWidget);
      await t.tap(find.text('25 m'));
      await t.pump();
      // 30 minutes (the default) for 1000 m.
      expect(find.text('Pace 3:00 /100 m'), findsOneWidget);
      await t.tap(find.text('Breaststroke'));
      await t.pump();
      await t.ensureVisible(find.text('Save activity'));
      await t.tap(find.text('Save activity'));
      await t.pumpAndSettle();
      final saved = b.items.values.last;
      expect(saved.pool!.laps, 40);
      expect(saved.pool!.stroke, 'breaststroke');
      expect(saved.distanceM, 1000);
    });

    testWidgets('no lengths, no save', (t) async {
      t.view.physicalSize = const Size(412, 2600);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final b = FakeBackend();
      await t.pumpWidget(
        MaterialApp(
          theme: buildTheme(WaypointColors.light, Brightness.light),
          home: ManualEntryPage(
            deps: AppDeps(backend: b),
            initialSport: code('swim'),
            pool: true,
            now: DateTime(2026, 11, 13, 9),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Save activity'));
      await t.tap(find.text('Save activity'));
      await t.pump();
      expect(
        find.text('Enter how many lengths of the pool you swam.'),
        findsOneWidget,
      );
      expect(b.calls.where((c) => c.startsWith('addManual')), isEmpty);
    });
  });

  group('Session plans', () {
    test('blocks become the coach\'s steps, said as they start', () {
      const p = SessionPlan(
        id: 'x',
        name: 'Morning flow',
        blocks: [
          PlanBlock('Sun salutation', 300),
          PlanBlock('Hip openers', 480),
        ],
      );
      final steps = jsonDecode(p.stepsJson()) as List;
      expect(steps.length, 2);
      expect(steps[0]['kind'], 'time');
      expect(steps[0]['target'], 300);
      expect(steps[0]['say'], 'Sun salutation, 5 minutes.');
      expect(p.totalS, 780);
    });

    test(
      'kept as sealed items; nonsense from another phone is left out',
      () async {
        final b = FakeBackend();
        final items = StrengthItems(b);
        final saved = await items.savePlan(
          const SessionPlan(
            id: '',
            name: 'Stretch',
            blocks: [PlanBlock('Hamstrings', 120)],
          ),
        );
        expect(b.strengthStore[saved.id]!['type'], 'plan');
        b.strengthStore['c' * 32] = {
          'type': 'plan',
          'v': 1,
          'name': 'Bad',
          'blocks': [
            {'name': '', 'seconds': 60},
            {'name': 'Too short', 'seconds': 1},
          ],
        };
        final again = StrengthItems(b);
        await again.load();
        expect(again.plans.map((p) => p.name), ['Stretch']);
      },
    );

    test('only timed sports take a plan', () {
      expect(takesSessionPlan(code('yoga')), isTrue);
      expect(takesSessionPlan(code('hiit')), isTrue);
      expect(takesSessionPlan(code('run')), isFalse);
      expect(takesSessionPlan(code('strength')), isFalse);
    });

    testWidgets(
      'a plan made for yoga is chosen for yoga and survives a restart',
      (t) async {
        final b = FakeBackend();
        final deps = AppDeps(backend: b);
        await deps.init();
        final yoga = code('yoga');
        await t.pumpWidget(
          MaterialApp(
            theme: buildTheme(WaypointColors.light, Brightness.light),
            home: Builder(
              builder: (c) => TextButton(
                onPressed: () => showSessionPlanSheet(c, deps, yoga),
                child: const Text('open'),
              ),
            ),
          ),
        );
        await t.tap(find.text('open'));
        await t.pumpAndSettle();
        await t.tap(find.text('Make a plan'));
        await t.pumpAndSettle();
        await t.enterText(
          find.widgetWithText(TextField, 'Name, like Morning flow'),
          'Flow',
        );
        await t.enterText(
          find.widgetWithText(TextField, 'Block 1'),
          'Breathing',
        );
        await t.tap(find.text('Save plan'));
        await t.pumpAndSettle();
        final id = deps.settings.sessionPlanFor(yoga)!;
        expect(deps.strength.plan(id)!.name, 'Flow');
        expect(b.prefs['sessionplans'], '$yoga:$id');
        final again = AppDeps(backend: b);
        again.settings.restore(b.prefs);
        expect(again.settings.sessionPlanFor(yoga), id);
      },
    );
  });

  testWidgets('a plain number is minutes, for number pads without a colon', (
    t,
  ) async {
    final deps = AppDeps(backend: FakeBackend());
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: SessionPlanEditor(deps: deps),
      ),
    );
    await t.enterText(find.widgetWithText(TextField, 'Minutes or m:ss'), '12');
    await t.pump();
    expect(find.text('Total 12:00'), findsOneWidget);
    await t.enterText(
      find.widgetWithText(TextField, 'Minutes or m:ss'),
      '1:30',
    );
    await t.pump();
    expect(find.text('Total 1:30'), findsOneWidget);
  });

  testWidgets('wide screen, yoga: no laps pane, a plain note instead', (
    t,
  ) async {
    final deps = AppDeps(backend: FakeBackend())
      ..settings.useSport(code('yoga'));
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: Scaffold(
          body: RecordLive(
            deps: deps,
            status: const LiveStatus(
              state: RunState.moving,
              distanceM: 0,
              elapsedMs: 60000,
              movingMs: 60000,
              points: 60,
              laps: 0,
              indoor: true,
            ),
            strap: const HrStatus('none', null, null),
            awake: false,
            onAwake: (_) {},
            pane: LivePane.right,
          ),
        ),
      ),
    );
    expect(find.textContaining('this sport has no distance'), findsOneWidget);
    expect(find.text('Press Lap to mark a lap.'), findsNothing);
  });
}
