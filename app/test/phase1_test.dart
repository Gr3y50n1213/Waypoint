import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/design/wp_controls.dart';
import 'package:waypoint_app/detail.dart';
import 'package:waypoint_app/edit_page.dart';
import 'package:waypoint_app/log_screen.dart';
import 'package:waypoint_app/manual_entry_page.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_backend.dart';

Widget host(Widget child) => MaterialApp(
  theme: buildTheme(WaypointColors.light, Brightness.light),
  home: child,
);

void setSize(WidgetTester t, Size s) {
  t.view.physicalSize = s;
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
}

const phone = Size(412, 2400);

void main() {
  group('manual entry', () {
    testWidgets('saves with sensible defaults and tells the log to reload', (
      t,
    ) async {
      setSize(t, phone);
      final b = FakeBackend();
      final deps = AppDeps(backend: b);
      await t.pumpWidget(
        host(ManualEntryPage(deps: deps, now: DateTime(2026, 11, 2, 9, 47))),
      );
      await t.pumpAndSettle();
      expect(
        find.widgetWithText(TextField, 'Strength Nov 2'),
        findsOneWidget,
        reason: 'default name from sport and date',
      );
      expect(
        find.text('09:45'),
        findsOneWidget,
        reason: 'start time rounded down to 5 minutes',
      );
      await t.tap(find.widgetWithText(FilledButton, 'Save activity'));
      await t.pumpAndSettle();
      expect(b.calls, contains('addManual:Strength Nov 2:5:1800:none'));
      expect(deps.logRevision.value, 1);
    });

    testWidgets(
      'distance is offered only for sports that have one, and unit conversion is applied',
      (t) async {
        setSize(t, phone);
        final b = FakeBackend();
        final deps = AppDeps(backend: b)..settings.imperial = true;
        await t.pumpWidget(
          host(ManualEntryPage(deps: deps, now: DateTime(2026, 11, 2, 9, 47))),
        );
        await t.pumpAndSettle();
        expect(
          find.textContaining('Distance in mi'),
          findsNothing,
          reason: 'strength has no distance',
        );
        // The sport field opens the sports sheet (Stage 5).
        await t.tap(find.text('Strength'));
        await t.pumpAndSettle();
        await t.tap(find.text('Run').last);
        await t.pumpAndSettle();
        await t.enterText(
          find.widgetWithText(TextField, 'Distance in mi (optional)'),
          '3,1',
        );
        await t.tap(find.widgetWithText(FilledButton, 'Save activity'));
        await t.pumpAndSettle();
        final call = b.calls.firstWhere(
          (c) => c.startsWith('addManual:Run Nov 2:0:1800:'),
        );
        expect(
          double.parse(call.split(':').last),
          closeTo(3.1 * 1609.344, 0.01),
        );
      },
    );

    testWidgets(
      'mistakes are explained next to the form and nothing is saved',
      (t) async {
        setSize(t, phone);
        final b = FakeBackend();
        await t.pumpWidget(
          host(
            ManualEntryPage(
              deps: AppDeps(backend: b),
              now: DateTime(2026, 11, 2, 9, 47),
            ),
          ),
        );
        await t.pumpAndSettle();
        await t.enterText(find.widgetWithText(TextField, 'Minutes'), '0');
        await t.tap(find.widgetWithText(FilledButton, 'Save activity'));
        await t.pumpAndSettle();
        expect(
          find.text('The duration must be at least 1 minute.'),
          findsOneWidget,
        );

        await t.enterText(find.widgetWithText(TextField, 'Minutes'), '20');
        await t.enterText(find.widgetWithText(TextField, 'Name'), '   ');
        await t.tap(find.widgetWithText(FilledButton, 'Save activity'));
        await t.pumpAndSettle();
        expect(find.text('Give the activity a name.'), findsOneWidget);

        await t.enterText(find.widgetWithText(TextField, 'Name'), 'Hill reps');
        // The sport field opens the sports sheet (Stage 5).
        await t.tap(find.text('Strength'));
        await t.pumpAndSettle();
        await t.tap(find.text('Run').last);
        await t.pumpAndSettle();
        await t.enterText(find.widgetWithText(TextField, 'Name'), 'Hill reps');
        await t.enterText(
          find.widgetWithText(TextField, 'Distance in km (optional)'),
          'far',
        );
        await t.tap(find.widgetWithText(FilledButton, 'Save activity'));
        await t.pumpAndSettle();
        expect(
          find.textContaining('Enter the distance as a number'),
          findsOneWidget,
        );
        expect(b.calls.any((c) => c.startsWith('addManual')), isFalse);
      },
    );

    testWidgets('an error from the phone is shown and the form stays', (
      t,
    ) async {
      setSize(t, phone);
      final b = FakeBackend()
        ..failNext = BackendError(
          'the duration must be between 1 minute and 48 hours',
        );
      await t.pumpWidget(
        host(
          ManualEntryPage(
            deps: AppDeps(backend: b),
            now: DateTime(2026, 11, 2, 9, 47),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(FilledButton, 'Save activity'));
      await t.pumpAndSettle();
      expect(
        find.textContaining('between 1 minute and 48 hours'),
        findsOneWidget,
      );
      expect(find.text('Add manually'), findsOneWidget);
    });

    testWidgets('a hand-entered activity shows only what was typed', (t) async {
      setSize(t, phone);
      final b = FakeBackend();
      final id = await b.addManual(
        name: 'Leg day',
        sport: 5,
        startMs: 1767254400000,
        durationS: 2700,
        notes: 'heavy squats',
      );
      await t.pumpWidget(
        host(
          Scaffold(
            body: ActivityDetail(
              deps: AppDeps(backend: b),
              id: id,
              onDeleted: () {},
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Entered by hand'), findsOneWidget);
      expect(find.text('45:00'), findsOneWidget);
      expect(find.text('Moving time'), findsNothing);
      expect(find.text('Elevation gain'), findsNothing);
      expect(find.text('Distance'), findsNothing);
      expect(find.text('heavy squats'), findsOneWidget);
    });
  });

  group('edit page', () {
    FakeBackend backendWith(ActivitySummary s) => FakeBackend()..items['a'] = s;

    testWidgets('details can be changed and saved; an empty name is refused', (
      t,
    ) async {
      setSize(t, phone);
      final b = backendWith(sampleSummary());
      final deps = AppDeps(backend: b);
      await t.pumpWidget(host(EditActivityPage(deps: deps, id: 'a')));
      await t.pumpAndSettle();
      await t.enterText(find.widgetWithText(TextField, 'Name'), '');
      await t.tap(find.widgetWithText(FilledButton, 'Save'));
      await t.pumpAndSettle();
      expect(find.text('An activity needs a name.'), findsOneWidget);
      expect(b.calls.any((c) => c.startsWith('editActivity')), isFalse);

      await t.enterText(find.widgetWithText(TextField, 'Name'), 'Lake run');
      await t.enterText(find.widgetWithText(TextField, 'Notes'), 'windy');
      await t.tap(find.text('Sport'));
      await t.pumpAndSettle();
      await t.tap(find.text('Hike'));
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(FilledButton, 'Save'));
      await t.pumpAndSettle();
      expect(b.calls, contains('editActivity:a:Lake run:windy:3'));
      expect(b.items['a']!.name, 'Lake run');
      expect(deps.logRevision.value, 1);
    });

    testWidgets('How hard was it? on the Edit page: set, kept, cleared', (
      t,
    ) async {
      setSize(t, const Size(412, 1400));
      final b = backendWith(sampleSummary());
      final deps = AppDeps(backend: b);
      await t.pumpWidget(host(EditActivityPage(deps: deps, id: 'a')));
      await t.pumpAndSettle();
      Future<void> pick(String option) async {
        final field = find.text('How hard was it? (optional)');
        await t.ensureVisible(field);
        await t.tap(field);
        await t.pumpAndSettle();
        await t.tap(find.text(option));
        await t.pumpAndSettle();
      }

      Future<void> save() async {
        final save = find.widgetWithText(FilledButton, 'Save');
        await t.ensureVisible(save);
        await t.tap(save);
        await t.pumpAndSettle();
      }

      await pick('7 \u00b7 Very hard');
      await save();
      expect(b.calls.last, endsWith(':effort7'));
      expect(b.items['a']!.effort, 7);
      expect(find.text('7 of 10 \u00b7 Very hard'), findsOneWidget);
      // Saving other details leaves the rating alone.
      await save();
      expect(b.calls.last, isNot(contains('effort')));
      expect(b.items['a']!.effort, 7);
      // Not set clears it.
      await pick('Not set');
      await save();
      expect(b.calls.last, endsWith(':effort0'));
      expect(b.items['a']!.effort, isNull);
    });

    /// Opens the Edit page, then one of its tools.
    Future<void> openTool(WidgetTester t, FakeBackend b, String row) async {
      await t.pumpWidget(
        host(
          EditActivityPage(
            deps: AppDeps(backend: b),
            id: 'a',
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.ensureVisible(find.text(row));
      await t.tap(find.text(row));
      await t.pumpAndSettle();
    }

    testWidgets(
      'the page holds only the details; fixing the recording is a list of plain choices',
      (t) async {
        setSize(t, phone);
        await t.pumpWidget(
          host(
            EditActivityPage(
              deps: AppDeps(backend: backendWith(sampleSummary())),
              id: 'a',
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(find.byType(RangeSlider), findsNothing);
        expect(find.byType(Slider), findsNothing);
        expect(find.text('Fix the recording'.toUpperCase()), findsWidgets);
        for (final row in [
          'Cut the start or end',
          'Split into two',
          'Join with another',
        ]) {
          expect(find.text(row), findsOneWidget, reason: row);
        }
        // Outdoors: no distance to correct.
        expect(find.text('Correct the distance'), findsNothing);
        expect(t.takeException(), isNull);
      },
    );

    testWidgets(
      'cut: shows what is kept and the result, asks first and warns it cannot be undone',
      (t) async {
        setSize(t, phone);
        final b = backendWith(
          sampleSummary(),
        ); // 3300 s long, started 1767254400000
        await openTool(t, b, 'Cut the start or end');
        // Nothing cut yet: nothing to do.
        expect(
          t
              .widget<FilledButton>(find.widgetWithText(FilledButton, 'Cut'))
              .onPressed,
          isNull,
        );
        final slider = t.widget<RangeSlider>(find.byType(RangeSlider));
        slider.onChanged!(const RangeValues(600, 1800));
        await t.pumpAndSettle();
        expect(find.textContaining('Keep 10:00 to 30:00'), findsOneWidget);
        expect(find.textContaining('20:00 long'), findsOneWidget);
        // Letting go works out the result.
        slider.onChangeEnd!(const RangeValues(600, 1800));
        await t.pumpAndSettle();
        expect(
          b.calls,
          contains(
            'trimPreview:a:${1767254400000 + 600000}:${1767254400000 + 1800000}',
          ),
        );
        expect(
          find.textContaining('After cutting: 3.60 km in 20:00'),
          findsOneWidget,
        );

        await t.tap(find.widgetWithText(FilledButton, 'Cut'));
        await t.pumpAndSettle();
        expect(find.textContaining('This cannot be undone'), findsOneWidget);
        await t.tap(find.text('Cancel'));
        await t.pumpAndSettle();
        expect(b.calls.any((c) => c.startsWith('trim:')), isFalse);

        await t.tap(find.widgetWithText(FilledButton, 'Cut'));
        await t.pumpAndSettle();
        await t.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.widgetWithText(FilledButton, 'Cut'),
          ),
        );
        await t.pumpAndSettle();
        expect(
          b.calls,
          contains(
            'trim:a:${1767254400000 + 600000}:${1767254400000 + 1800000}',
          ),
        );
        // Back on the Edit page, which looked again.
        expect(find.text('Edit activity'), findsOneWidget);
        expect(find.byType(RangeSlider), findsNothing);
      },
    );

    testWidgets('a cut keeping under ten seconds is not offered', (t) async {
      setSize(t, phone);
      final b = backendWith(sampleSummary());
      await openTool(t, b, 'Cut the start or end');
      t.widget<RangeSlider>(find.byType(RangeSlider)).onChanged!(
        const RangeValues(100, 105),
      );
      await t.pumpAndSettle();
      expect(
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Cut'))
            .onPressed,
        isNull,
      );
      expect(find.text('Keep at least ten seconds.'), findsOneWidget);
    });

    testWidgets(
      'split asks first, replaces the activity and closes the pages',
      (t) async {
        setSize(t, phone);
        final b = backendWith(sampleSummary());
        final deps = AppDeps(backend: b);
        bool? popped;
        await t.pumpWidget(
          host(
            Builder(
              builder: (c) => Scaffold(
                body: TextButton(
                  onPressed: () async => popped = await Navigator.of(c)
                      .push<bool>(
                        MaterialPageRoute(
                          builder: (_) => EditActivityPage(deps: deps, id: 'a'),
                        ),
                      ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await t.tap(find.text('open'));
        await t.pumpAndSettle();
        await t.ensureVisible(find.text('Split into two'));
        await t.tap(find.text('Split into two'));
        await t.pumpAndSettle();
        expect(find.textContaining('First 27:30, then 27:30'), findsOneWidget);
        await t.tap(find.widgetWithText(FilledButton, 'Split'));
        await t.pumpAndSettle();
        expect(find.textContaining('The original is replaced'), findsOneWidget);
        await t.tap(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.widgetWithText(FilledButton, 'Split'),
          ),
        );
        await t.pumpAndSettle();
        expect(b.calls.any((c) => c.startsWith('split:a:')), isTrue);
        expect(popped, isTrue);
        expect(find.text('Edit activity'), findsNothing);
        expect(b.items.keys.every((k) => k.startsWith('split-')), isTrue);
        expect(deps.logRevision.value, 1);
      },
    );

    testWidgets('join offers only other GPS activities of the same sport', (
      t,
    ) async {
      setSize(t, phone);
      final b = FakeBackend()
        ..items['a'] = sampleSummary(name: 'Morning run')
        ..items['b'] = sampleSummary(name: 'Cool-down jog')
        ..items['c'] = sampleSummary(name: 'Evening ride', sport: 'ride')
        ..items['m'] = sampleSummary(name: 'Treadmill')
            .copyWith(); // not manual: appears
      b.items['d'] = (await (() async {
        final id = await b.addManual(
          name: 'Typed run',
          sport: 0,
          startMs: 1767254400000,
          durationS: 1200,
        );
        return b.items[id]!;
      })());
      await openTool(t, b, 'Join with another');
      expect(find.text('Join with which activity?'), findsOneWidget);
      expect(find.text('Cool-down jog'), findsOneWidget);
      expect(find.text('Treadmill'), findsOneWidget);
      expect(
        find.text('Evening ride'),
        findsNothing,
        reason: 'different sport',
      );
      expect(
        find.text('Typed run'),
        findsNothing,
        reason: 'hand-entered activities cannot be joined',
      );
      await t.tap(find.text('Cool-down jog'));
      await t.pumpAndSettle();
      expect(
        find.textContaining('Both originals are replaced'),
        findsOneWidget,
      );
      await t.tap(find.widgetWithText(FilledButton, 'Join'));
      await t.pumpAndSettle();
      expect(b.calls, contains('merge:a:b'));
    });

    testWidgets('join with nothing to join says so', (t) async {
      setSize(t, phone);
      final b = backendWith(sampleSummary());
      await openTool(t, b, 'Join with another');
      expect(find.textContaining('no other run to join with'), findsOneWidget);
    });

    testWidgets('a hand-entered activity has nothing to fix', (t) async {
      setSize(t, phone);
      final b = FakeBackend();
      final id = await b.addManual(
        name: 'Yoga',
        sport: 6,
        startMs: 1767254400000,
        durationS: 1800,
      );
      await t.pumpWidget(
        host(
          EditActivityPage(
            deps: AppDeps(backend: b),
            id: id,
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(
        find.textContaining('Typed in by hand, so there is no recording'),
        findsOneWidget,
      );
      expect(find.text('Cut the start or end'), findsNothing);
      expect(find.widgetWithText(FilledButton, 'Save'), findsOneWidget);
    });

    testWidgets('the Edit button on the detail screen opens the page', (
      t,
    ) async {
      setSize(t, phone);
      final b = backendWith(sampleSummary());
      await t.pumpWidget(
        host(
          Scaffold(
            body: ActivityDetail(
              deps: AppDeps(backend: b),
              id: 'a',
              onDeleted: () {},
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('More actions'));
      await t.pumpAndSettle();
      await t.tap(find.text('Edit'));
      await t.pumpAndSettle();
      expect(find.text('Edit activity'), findsOneWidget);
    });
  });

  group('Summary and Records', () {
    testWidgets('the Log switches between activities, progress and records', (
      t,
    ) async {
      setSize(t, phone);
      final b = FakeBackend();
      await t.pumpWidget(
        host(
          Scaffold(
            body: LogScreen(deps: AppDeps(backend: b)),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Activities'), findsOneWidget);
      expect(find.text('Progress'), findsOneWidget);
      expect(find.text('Records'), findsOneWidget);
      expect(find.textContaining('Nothing here yet'), findsOneWidget);
      await t.tap(find.text('Progress'));
      await t.pumpAndSettle();
      expect(find.textContaining('Your progress builds up'), findsOneWidget);
      await t.tap(find.text('Records'));
      await t.pumpAndSettle();
      expect(find.textContaining('No records yet'), findsOneWidget);
    });

    testWidgets(
      'records show times, distances and climbs and open the activity',
      (t) async {
        setSize(t, phone);
        final b = FakeBackend()
          ..items['best'] = sampleSummary(name: 'Race day')
          ..records = {
            0: const [
              PersonalRecord(
                label: '5 km',
                value: 1500,
                kind: 'time',
                activityId: 'best',
                startMs: 1767254400000,
              ),
              PersonalRecord(
                label: 'Longest distance',
                value: 21097,
                kind: 'distance',
                activityId: 'best',
                startMs: 1767254400000,
              ),
              PersonalRecord(
                label: 'Biggest climb',
                value: 320,
                kind: 'climb',
                activityId: 'best',
                startMs: 1767254400000,
              ),
            ],
          };
        await t.pumpWidget(
          host(
            Scaffold(
              body: LogScreen(deps: AppDeps(backend: b)),
            ),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.text('Records'));
        await t.pumpAndSettle();
        expect(find.text('25:00'), findsOneWidget);
        expect(find.text('21.10 km'), findsOneWidget);
        expect(find.text('320 m'), findsOneWidget);
        expect(
          find.textContaining('Anything typed in by hand never counts'),
          findsOneWidget,
        );
        await t.tap(find.text('5 km'));
        await t.pumpAndSettle();
        expect(find.text('Back'), findsOneWidget);
        expect(find.text('Race day'), findsOneWidget);
      },
    );

    testWidgets('records are per sport', (t) async {
      setSize(t, phone);
      final b = FakeBackend();
      await t.pumpWidget(
        host(
          Scaffold(
            body: LogScreen(deps: AppDeps(backend: b)),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Records'));
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(WpChip, 'Ride'));
      await t.pumpAndSettle();
      expect(b.calls, contains('logRecords:1'));
    });

    testWidgets('hand-entered activities are labelled in the list', (t) async {
      setSize(t, phone);
      final b = FakeBackend();
      await b.addManual(
        name: 'Pool swim',
        sport: 4,
        startMs: 1767254400000,
        durationS: 1800,
        distanceM: 1000,
      );
      await t.pumpWidget(
        host(
          Scaffold(
            body: LogScreen(deps: AppDeps(backend: b)),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.bySemanticsLabel('List'));
      await t.pumpAndSettle();
      expect(find.textContaining('Entered by hand'), findsOneWidget);
    });

    testWidgets('an error loading progress is explained', (t) async {
      setSize(t, phone);
      final b = FakeBackend()..failNext = BackendError('database is locked');
      await t.pumpWidget(
        host(
          Scaffold(
            body: LogScreen(deps: AppDeps(backend: b)),
          ),
        ),
      );
      await t.pumpAndSettle();
      b.failNext = BackendError('database is locked');
      await t.tap(find.text('Progress'));
      await t.pumpAndSettle();
      expect(
        find.textContaining('Could not load your progress: database is locked'),
        findsOneWidget,
      );
    });
  });
}
