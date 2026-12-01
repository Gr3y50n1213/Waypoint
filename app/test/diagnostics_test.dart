import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/diagnostics.dart';
import 'package:waypoint_app/hr_card.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/record_screen.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/you_pages.dart';
import 'package:waypoint_app/settings_page.dart';
import 'package:waypoint_app/you_screen.dart';

import 'support/fake_backend.dart';

Widget host(Widget child) => MaterialApp(
  theme: buildTheme(WaypointColors.light, Brightness.light),
  home: Scaffold(body: child),
);

void setSize(WidgetTester t, Size s) {
  t.view.physicalSize = s;
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
}

void main() {
  setUp(AppLog.clear);

  group('AppLog keeps no places, ids or paths', () {
    test('coordinates, long numbers and file paths are removed', () {
      final c = AppLog.clean(
        'failed at 48.605912,2.016699 for activity 1767254400000 in '
        '/data/user/0/org.waypoint/files/maps/home.pmtiles and C:\\Users\\Someone\\a.gpx',
      );
      expect(c, isNot(contains('48.605')));
      expect(c, isNot(contains('2.0166')));
      expect(c, isNot(contains('1767254400000')));
      expect(c, isNot(contains('home.pmtiles')));
      expect(c, isNot(contains('Someone')));
      expect(c, contains('failed at'));
    });

    test('plain short numbers stay, and long messages are cut', () {
      expect(AppLog.clean('needs 5 points'), 'needs 5 points');
      final long = AppLog.clean('x' * 500);
      expect(long.length, lessThanOrEqualTo(163));
      expect(long, endsWith('...'));
    });

    test('keeps the newest 200 entries', () {
      for (var i = 0; i < 230; i++) {
        AppLog.add('t', 'entry $i');
      }
      expect(AppLog.entries.length, 200);
      expect(AppLog.entries.last, contains('entry 229'));
      expect(AppLog.entries.first, contains('entry 30'));
    });

    test('the entries list cannot be changed from outside', () {
      AppLog.add('t', 'one');
      expect(() => AppLog.entries.add('hacked'), throwsUnsupportedError);
    });
  });

  group('failures are logged and the user is told', () {
    testWidgets(
      'a setting that cannot be saved says so and is logged, and the app keeps working',
      (t) async {
        setSize(t, const Size(412, 1400));
        final b = FakeBackend();
        final deps = AppDeps(backend: b);
        await deps.init();
        await t.pumpWidget(host(SettingsPage(deps: deps)));
        await t.pumpAndSettle();
        expect(find.textContaining('could not be saved'), findsNothing);
        await t.tap(find.text('Units'));
        await t.pumpAndSettle();
        b.failNext = BackendError('disk is full');
        await t.tap(find.textContaining('Imperial'));
        await t.pumpAndSettle();
        expect(
          deps.settings.imperial,
          isTrue,
          reason: 'the screen still changes',
        );
        expect(
          find.textContaining('That setting could not be saved'),
          findsOneWidget,
        );
        expect(
          AppLog.entries.any(
            (e) => e.contains('settings save') && e.contains('disk is full'),
          ),
          isTrue,
        );
      },
    );

    testWidgets(
      'unreadable saved settings fall back to defaults with a notice',
      (t) async {
        final b = FakeBackend()..failNext = BackendError('corrupt');
        final deps = AppDeps(backend: b);
        await deps.init();
        expect(deps.settings.imperial, isFalse);
        expect(
          deps.settingsNotice.value,
          contains('saved settings could not be read'),
        );
        expect(AppLog.entries.single, contains('settings restore'));
      },
    );

    testWidgets('keep-the-screen-on failing is shown while recording', (
      t,
    ) async {
      setSize(t, const Size(412, 1100));
      final b = FakeBackend()
        ..live = const LiveStatus(
          state: RunState.moving,
          distanceM: 100,
          elapsedMs: 60000,
          movingMs: 60000,
          points: 10,
          laps: 0,
        );
      await t.pumpWidget(
        host(
          RecordScreen(
            deps: AppDeps(backend: b),
            pollEvery: const Duration(hours: 1),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Keep the screen on'));
      b.failNext = BackendError('window not available');
      await t.tap(find.text('Keep the screen on'));
      await t.pumpAndSettle();
      expect(
        find.textContaining('Could not keep the screen on'),
        findsOneWidget,
      );
      expect(AppLog.entries.single, contains('keep screen on'));
    });

    testWidgets('a failing strap status poll is logged, not shown', (t) async {
      setSize(t, const Size(412, 900));
      final b = FakeBackend()..failNext = BackendError('bluetooth off');
      await t.pumpWidget(host(HeartRateCard(backend: b)));
      await t.pumpAndSettle();
      expect(AppLog.entries.any((e) => e.contains('strap status')), isTrue);
      expect(find.textContaining('bluetooth off'), findsNothing);
      expect(find.text('Find a strap'), findsOneWidget);
    });
  });

  group('Diagnostics page', () {
    testWidgets('empty: says nothing has gone wrong', (t) async {
      setSize(t, const Size(412, 900));
      await t.pumpWidget(host(const DiagnosticsPage()));
      await t.pumpAndSettle();
      expect(find.textContaining('Nothing has gone wrong'), findsOneWidget);
      expect(
        t
            .widget<OutlinedButton>(
              find.widgetWithText(OutlinedButton, 'Copy the list'),
            )
            .onPressed,
        isNull,
      );
    });

    testWidgets(
      'shows entries newest first, copies on request, and can be cleared',
      (t) async {
        setSize(t, const Size(412, 900));
        AppLog.add('first', 'older problem');
        AppLog.add('second', 'newer problem');
        String? clipboard;
        t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              clipboard = (call.arguments as Map)['text'] as String;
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
        await t.pumpWidget(host(const DiagnosticsPage()));
        await t.pumpAndSettle();
        final text = t
            .widget<SelectableText>(find.byType(SelectableText))
            .data!;
        expect(
          text.indexOf('newer problem'),
          lessThan(text.indexOf('older problem')),
        );
        await t.tap(find.text('Copy the list'));
        await t.pumpAndSettle();
        expect(clipboard, text);
        expect(
          find.textContaining('Nothing was sent anywhere'),
          findsOneWidget,
        );
        await t.tap(find.text('Clear the list'));
        await t.pumpAndSettle();
        expect(AppLog.entries, isEmpty);
        expect(find.textContaining('Nothing has gone wrong'), findsOneWidget);
      },
    );

    testWidgets('is reachable from You > Settings > Diagnostics', (t) async {
      setSize(t, const Size(412, 2600));
      await t.pumpWidget(
        host(YouScreen(deps: AppDeps(backend: FakeBackend()))),
      );
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Settings'));
      await t.pumpAndSettle();
      await t.ensureVisible(find.text('Diagnostics'));
      await t.tap(find.text('Diagnostics'));
      await t.pumpAndSettle();
      expect(find.textContaining('holds no activity data'), findsOneWidget);
    });
  });
}
