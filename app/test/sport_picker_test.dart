import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/calories.dart';
import 'package:waypoint_app/design/wp_icons.dart';
import 'package:waypoint_app/design/wp_sport_icons.dart';
import 'package:waypoint_app/format.dart';
import 'package:waypoint_app/live_fields.dart';
import 'package:waypoint_app/live_trail.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/sport_def.dart';
import 'package:waypoint_app/sport_picker.dart';
import 'package:waypoint_app/sports_data.dart';
import 'package:waypoint_app/theme.dart';

// Stage 5 (ADR 0026): every sport from the core's table, each with its own gear icon, picked
// from one sheet with search, stars and groups.

Widget host(Widget child) => MaterialApp(
  theme: buildTheme(WaypointColors.light, Brightness.light),
  home: Scaffold(body: child),
);

void main() {
  group('the sport table in the app', () {
    test('every sport, numbered as the core numbers them', () {
      expect(sportDefs.length, 40);
      for (final (i, d) in sportDefs.indexed) {
        expect(d.code, i);
      }
      expect(sportKeys.take(8), [
        'run',
        'ride',
        'walk',
        'hike',
        'swim',
        'strength',
        'yoga',
        'other',
      ]);
      expect(sportByKey('ski_alpine').name, 'Downhill ski');
      expect(sportByKey('no_such_sport').key, 'other');
    });

    test('every sport has its own gear icon', () {
      final seen = <int, String>{};
      WpIcons.figureSports = false;
      for (final d in sportDefs) {
        final icon = WpIcons.byName(d.icon);
        expect(icon, isNotNull, reason: '${d.key} has no icon "${d.icon}"');
        final id = icon!.codePoint * 31 + icon.fontFamily.hashCode;
        expect(
          seen[id],
          isNull,
          reason: '${d.key} shares an icon with ${seen[id]}',
        );
        seen[id] = d.key;
        expect(WpIcons.sport(d.key), icon);
      }
    });

    test('sport icons come from the sport fonts, with a bold weight each', () {
      for (final d in sportDefs) {
        final i = WpIcons.byName(d.icon)!;
        expect(i.fontFamily, 'WaypointSport', reason: d.key);
        expect(WpIcons.bold(i).fontFamily, 'WaypointSportBold', reason: d.key);
        expect(WpIcons.bold(i).codePoint, i.codePoint, reason: d.key);
        expect(
          WpIcons.filled(i).fontFamily,
          'WaypointSportBold',
          reason: d.key,
        );
      }
      // Run and Ride show their gear unless figures are chosen.
      expect(WpIcons.sport('run'), WpSportIcons.run);
      WpIcons.figureSports = true;
      expect(WpIcons.sport('run'), WpSportIcons.runFigure);
      expect(WpIcons.sport('kayak'), WpSportIcons.kayak);
      WpIcons.figureSports = false;
    });

    test('distance only where it can be measured; no GPS where it measures nothing', () {
      expect(sportByKey('tennis').showsDistance, isFalse);
      expect(sportByKey('strength').showsDistance, isFalse);
      expect(sportByKey('indoor_rower').showsDistance, isTrue);
      expect(sportByKey('tennis').usesGps, isFalse);
      expect(sportByKey('soccer').usesGps, isTrue);
      expect(indoorSources(sportByKey('strength')), isEmpty);
      expect(indoorSources(sportByKey('tennis')), isEmpty);
      expect(indoorSources(sportByKey('run')), contains('treadmill'));
    });

    test('search finds names and other words', () {
      expect(sportByKey('sup').matches('paddle'), isTrue);
      expect(sportByKey('sup').matches('SUP'), isTrue);
      expect(sportByKey('ski_xc').matches('nordic'), isTrue);
      expect(sportByKey('run').matches('ski'), isFalse);
    });
  });

  group('the sports sheet', () {
    testWidgets('groups, search and picking', (t) async {
      t.view.physicalSize = const Size(412, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final settings = Settings();
      int? picked;
      await t.pumpWidget(
        host(SportPickerSheet(settings: settings, onPick: (s) => picked = s)),
      );
      expect(find.text('SNOW AND ICE'), findsOneWidget);
      expect(find.text('TEAM AND RACKET'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'ski');
      await t.pump();
      expect(find.text('Downhill ski'), findsOneWidget);
      expect(find.text('Cross-country ski'), findsOneWidget);
      expect(find.text('Run'), findsNothing);
      await t.tap(find.text('Downhill ski'));
      expect(picked, sportByKey('ski_alpine').code);
    });

    testWidgets('a search with no match points to Other', (t) async {
      await t.pumpWidget(
        host(SportPickerSheet(settings: Settings(), onPick: (_) {})),
      );
      await t.enterText(find.byType(TextField), 'curling');
      await t.pump();
      expect(find.textContaining('Choose Other'), findsOneWidget);
    });

    testWidgets('a long press stars a sport, and starred sports come first', (
      t,
    ) async {
      t.view.physicalSize = const Size(412, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final saved = <String, String>{};
      final settings = Settings()..persist = (k, v) => saved[k] = v;
      await t.pumpWidget(
        host(SportPickerSheet(settings: settings, onPick: (_) {})),
      );
      expect(find.text('STARRED'), findsNothing);
      await t.longPress(find.text('Rowing'));
      await t.pumpAndSettle();
      expect(settings.favouriteSports, ['rowing']);
      expect(saved['favsports'], 'rowing');
      expect(find.text('STARRED'), findsOneWidget);
      expect(find.bySemanticsLabel('Rowing, starred'), findsNWidgets(2));
      // It comes back after a restart.
      expect((Settings()..restore(saved)).favouriteSports, ['rowing']);
    });

    testWidgets('the choice can be limited (routes: GPS sports only)', (
      t,
    ) async {
      t.view.physicalSize = const Size(412, 2400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        host(
          SportPickerSheet(
            settings: Settings(),
            onPick: (_) {},
            only: (d) => d.usesGps,
          ),
        ),
      );
      expect(find.text('Strength'), findsNothing);
      expect(find.text('Kayak'), findsOneWidget);
      expect(find.text('GYM AND MACHINES'), findsNothing);
    });
  });

  group('settings keep every sport', () {
    test(
      'options and recent sports past the launch seven survive a restart',
      () {
        final saved = <String, String>{};
        final s = Settings()..persist = (k, v) => saved[k] = v;
        final kayak = sportByKey('kayak').code;
        s.useSport(kayak);
        s.setOptions(kayak, s.optionsFor(kayak).copyWith(autoPause: false));
        final back = Settings()..restore(saved);
        expect(back.recentSports.first, kayak);
        expect(back.optionsFor(kayak).autoPause, isFalse);
      },
    );
  });

  group('each sport starts with options that suit it', () {
    test('a gym or court sport never auto-pauses and starts with time and heart rate', () {
      final s = Settings();
      for (final key in ['strength', 'tennis', 'yoga', 'climbing']) {
        final o = s.optionsFor(sportByKey(key).code);
        expect(o.autoPause, isFalse, reason: key);
        expect(o.fields, ['hr', 'calories', 'elapsed'], reason: key);
      }
      // Always indoors: the recording never starts GPS.
      expect(s.optionsFor(sportByKey('strength').code).indoor, isTrue);
      expect(s.optionsFor(sportByKey('tennis').code).indoor, isTrue);
      expect(s.optionsFor(sportByKey('kayak').code).indoor, isFalse);
      // Even if it was saved on (an older version), it reads as off.
      final strength = sportByKey('strength').code;
      s.setOptions(strength, s.optionsFor(strength).copyWith(autoPause: true));
      expect(s.optionsFor(strength).autoPause, isFalse);
    });

    test('a gym sport is never offered numbers that need a distance', () {
      final keys = [
        for (final f in liveFieldChoices(sportByKey('strength'))) f.key,
      ];
      expect(keys, containsAll(['hr', 'calories', 'elapsed', 'clock']));
      expect(keys.toSet().intersection(distanceLiveFields), isEmpty);
      // Everything but floors, which only a stair climber has.
      expect(liveFieldChoices(sportByKey('run')).length, liveFields.length - 1);
      // An older saved choice with pace is cleaned.
      final s = Settings();
      final yoga = sportByKey('yoga').code;
      s.setOptions(
        yoga,
        s.optionsFor(yoga).copyWith(fields: ['avgpace', 'hr', 'elapsed']),
      );
      expect(s.optionsFor(yoga).fields, ['hr', 'elapsed']);
    });

    test('a stair climber shows floors and climb, never distance', () {
      final stair = sportByKey('stair_stepper');
      final keys = [for (final f in liveFieldChoices(stair)) f.key];
      expect(keys, containsAll(['floors', 'climb', 'hr']));
      expect(keys, isNot(contains('avgpace')));
      expect(liveFieldsFor(stair).first, 'floors');
      expect(Settings().optionsFor(stair.code).fields, contains('floors'));
      final r = liveFieldReading(
        'floors',
        status: const LiveStatus(
          state: RunState.moving,
          distanceM: 0,
          elapsedMs: 60000,
          movingMs: 60000,
          points: 60,
          laps: 0,
          floors: 12,
        ),
        hr: null,
        trail: LiveTrail(),
        imperial: false,
        now: DateTime(2026, 11, 13),
      );
      expect(r.value, '12');
      expect(r.label, 'Floors');
    });

    test('distance sports keep auto-pause and their usual numbers', () {
      final s = Settings();
      expect(s.optionsFor(0).autoPause, isTrue);
      expect(s.optionsFor(0).fields, defaultLiveFields);
      expect(s.optionsFor(1).fields, rideLiveFields);
      expect(s.optionsFor(sportByKey('kayak').code).fields, rideLiveFields);
      // Downhill skiing does not auto-pause (lifts are found afterwards, not paused).
      expect(s.optionsFor(sportByKey('ski_alpine').code).autoPause, isFalse);
    });
  });

  group('calories never invent a number', () {
    test('a court sport with GPS jitter still uses only its time', () {
      const body = BodyInfo(weightKg: 70);
      final e = estimateCalories(
        sport: 'badminton',
        distanceM: 0,
        climbM: 0,
        movingS: 3600,
        body: body,
        when: DateTime(2026, 11, 12),
      )!;
      expect(e.kcal, closeTo(5.5 * 70, 0.01));
    });
  });
}
