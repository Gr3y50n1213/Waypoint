import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/calories.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_icons.dart';
import 'package:waypoint_app/design/wp_layout.dart';
import 'package:waypoint_app/detail.dart';
import 'package:waypoint_app/edit_page.dart';
import 'package:waypoint_app/sport_def.dart';
import 'package:waypoint_app/sport_kind.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

// VR workouts (docs/plan-vr-fitness.md): calories from the kind of game, never the heart-rate
// formula, and the kind chosen on Save and in Edit.

const body = BodyInfo(weightKg: 70, birthYear: 1991, sex: BodySex.male);

({double kcal, CalorieBasis basis})? vr(String variant, {double? hr}) =>
    estimateCalories(
      sport: 'vr',
      distanceM: 0,
      climbM: 0,
      movingS: 3600,
      avgHr: hr,
      body: body,
      when: DateTime(2026, 11, 26),
      variant: variant,
    );

Future<FakeBackend> pumpPage(WidgetTester t, Widget Function(AppDeps) page,
    {String variant = '', bool withHr = true}) async {
  t.view.physicalSize = const Size(412, 1400);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  final b = FakeBackend()
    ..items['a'] = sampleSummary(
      name: 'Evening VR workout',
      sport: 'vr',
      distanceM: 0,
      records: const [],
      withHr: withHr,
      indoor: true,
    ).copyWith(variant: variant);
  final deps = AppDeps(backend: b);
  deps.settings.body = body;
  await t.pumpWidget(
    MaterialApp(
      theme: buildTheme(WaypointColors.light, Brightness.light),
      home: Scaffold(body: page(deps)),
    ),
  );
  await t.pumpAndSettle();
  return b;
}

void main() {
  group('calories by kind of game', () {
    test('each kind uses its measured value: MET x kg x hours', () {
      expect(vr('rhythm')!.kcal, closeTo(5.0 * 70, 0.01));
      expect(vr('fitness_app')!.kcal, closeTo(8.3 * 70, 0.01));
      expect(vr('dance')!.kcal, closeTo(7.5 * 70, 0.01));
      expect(vr('light')!.kcal, closeTo(4.0 * 70, 0.01));
      // No kind yet (a recording before Save): the rhythm-game default.
      expect(vr('')!.kcal, closeTo(5.0 * 70, 0.01));
    });

    test('heart rate never switches it to the heart-rate formula', () {
      final e = vr('rhythm', hr: 160)!;
      expect(e.kcal, closeTo(350, 0.01));
      expect(e.basis, CalorieBasis.activity);
    });

    test('the kinds and their lines', () {
      final d = sportByKey('vr');
      expect(calorieKinds(d).map((k) => k.key), [
        'rhythm',
        'fitness_app',
        'dance',
        'light',
      ]);
      expect(kindOrDefault(d, ''), 'rhythm');
      expect(kindOrDefault(d, 'dance'), 'dance');
      expect(
        kindCaloriesLine(d, 'fitness_app'),
        contains('Boxing or fitness app, Compendium 02280'),
      );
      // Sports whose kinds come from how they were recorded offer no choice.
      expect(calorieKinds(sportByKey('run')), isEmpty);
      expect(kindCaloriesLine(sportByKey('run'), 'trail'), isNull);
    });
  });

  group('activity page', () {
    testWidgets('says where the calories came from and the wrist caveat', (
      t,
    ) async {
      await pumpPage(
        t,
        (d) => ActivityDetail(
          deps: d,
          id: 'a',
          showBack: true,
          onDeleted: () {},
        ),
        variant: 'dance',
      );
      expect(
        find.textContaining('Dance or full-body game, Compendium 22320'),
        findsOneWidget,
      );
      expect(find.textContaining('wrist tracker can lag'), findsOneWidget);
    });

    testWidgets('no wrist caveat without heart rate', (t) async {
      await pumpPage(
        t,
        (d) => ActivityDetail(
          deps: d,
          id: 'a',
          showBack: true,
          onDeleted: () {},
        ),
        withHr: false,
      );
      expect(find.textContaining('Rhythm game, Compendium 22280'), findsOneWidget);
      expect(find.textContaining('wrist tracker can lag'), findsNothing);
    });
  });

  group('Edit', () {
    testWidgets('the kind of game is shown, changed and saved', (t) async {
      final b = await pumpPage(t, (d) => EditActivityPage(deps: d, id: 'a'));
      expect(find.text('KIND OF GAME'), findsOneWidget);
      // Unset counts as the default, rhythm game.
      expect(
        find.descendant(
          of: find.widgetWithText(WpGroupRow, 'Rhythm game'),
          matching: find.byIcon(WpIcons.check),
        ),
        findsOneWidget,
      );
      await t.tap(find.text('Boxing or fitness app'));
      await t.pumpAndSettle();
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(
        b.calls.where((c) => c.startsWith('editActivity:a:')).single,
        endsWith(':variantfitness_app'),
      );
      expect(b.items['a']!.variant, 'fitness_app');
    });

    testWidgets('saving only the notes sends no kind', (t) async {
      final b = await pumpPage(
        t,
        (d) => EditActivityPage(deps: d, id: 'a'),
        variant: 'light',
      );
      await t.enterText(find.widgetWithText(TextField, 'Notes'), 'arms');
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      final call = b.calls.where((c) => c.startsWith('editActivity:a:')).single;
      expect(call.contains('variant'), isFalse);
      expect(b.items['a']!.variant, 'light');
    });
  });
}
