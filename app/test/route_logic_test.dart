import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/route_draft.dart';
import 'package:waypoint_app/route_filters.dart';

import 'support/fake_backend.dart';

RouteItem item(
  String id, {
  String name = 'r',
  String sport = 'run',
  double dist = 5000,
  double? up = 40,
  Difficulty d = Difficulty.easy,
  double lat = 47.0,
}) => RouteItem(
  id,
  sampleRoute(
    name: name,
    sport: sport,
    distanceM: dist,
    ascentM: up,
    difficulty: d,
    lat: lat,
  ),
);

void main() {
  group('filterRoutes', () {
    final all = [
      item('a', name: 'Lake loop', dist: 4000, up: 10),
      item(
        'b',
        name: 'Hill climb',
        dist: 8000,
        up: 250,
        d: Difficulty.moderate,
      ),
      item(
        'c',
        name: 'Long river run',
        dist: 15000,
        up: 90,
        d: Difficulty.moderate,
      ),
      item('d', name: 'Marathon', dist: 42000, up: null, d: Difficulty.hard),
      item('e', name: 'Road ride', sport: 'ride', dist: 40000, up: 300),
    ];

    test('only the chosen sport is shown', () {
      expect(filterRoutes(all, sportKey: 'run').map((e) => e.id), [
        'a',
        'b',
        'c',
        'd',
      ]);
      expect(filterRoutes(all, sportKey: 'ride').map((e) => e.id), ['e']);
      expect(filterRoutes(all, sportKey: 'swim'), isEmpty);
    });

    test('name search ignores case and surrounding spaces', () {
      expect(
        filterRoutes(all, sportKey: 'run', query: '  LAKE ').map((e) => e.id),
        ['a'],
      );
      expect(filterRoutes(all, sportKey: 'run', query: 'zzz'), isEmpty);
    });

    test('length bands follow the unit setting', () {
      expect(
        filterRoutes(
          all,
          sportKey: 'run',
          length: LengthBand.short,
        ).map((e) => e.id),
        ['a'],
      );
      expect(
        filterRoutes(
          all,
          sportKey: 'run',
          length: LengthBand.medium,
        ).map((e) => e.id),
        ['b'],
      );
      expect(
        filterRoutes(
          all,
          sportKey: 'run',
          length: LengthBand.long,
        ).map((e) => e.id),
        ['c'],
      );
      expect(
        filterRoutes(
          all,
          sportKey: 'run',
          length: LengthBand.epic,
        ).map((e) => e.id),
        ['d'],
      );
      // In miles the limits are 3, 6 and 12 mi (4.8, 9.7 and 19.3 km).
      expect(
        filterRoutes(
          all,
          sportKey: 'run',
          length: LengthBand.medium,
          imperial: true,
        ).map((e) => e.id),
        ['b'],
      );
      expect(
        filterRoutes(
          all,
          sportKey: 'run',
          length: LengthBand.short,
          imperial: true,
        ).map((e) => e.id),
        ['a'],
      );
    });

    test('elevation bands; routes without elevation only appear under Any', () {
      expect(
        filterRoutes(
          all,
          sportKey: 'run',
          climb: ClimbBand.flat,
        ).map((e) => e.id),
        ['a'],
      );
      expect(
        filterRoutes(
          all,
          sportKey: 'run',
          climb: ClimbBand.rolling,
        ).map((e) => e.id),
        ['c'],
      );
      expect(
        filterRoutes(
          all,
          sportKey: 'run',
          climb: ClimbBand.hilly,
        ).map((e) => e.id),
        ['b'],
      );
      expect(
        filterRoutes(all, sportKey: 'run').map((e) => e.id),
        contains('d'),
      );
      expect(
        filterRoutes(
          all,
          sportKey: 'run',
          climb: ClimbBand.hilly,
        ).map((e) => e.id),
        isNot(contains('d')),
      );
    });

    test('difficulty filter', () {
      expect(
        filterRoutes(
          all,
          sportKey: 'run',
          difficulty: Difficulty.moderate,
        ).map((e) => e.id),
        ['b', 'c'],
      );
      expect(
        filterRoutes(
          all,
          sportKey: 'run',
          difficulty: Difficulty.hard,
        ).map((e) => e.id),
        ['d'],
      );
    });

    test('map area keeps only routes that intersect it', () {
      final here = [item('n', lat: 47.0), item('f', lat: 10.0)];
      const area = Area(46.9, 7.9, 47.1, 8.1);
      expect(filterRoutes(here, sportKey: 'run', area: area).map((e) => e.id), [
        'n',
      ]);
    });

    test('filters combine', () {
      expect(
        filterRoutes(
          all,
          sportKey: 'run',
          length: LengthBand.medium,
          difficulty: Difficulty.moderate,
          climb: ClimbBand.hilly,
        ).map((e) => e.id),
        ['b'],
      );
      expect(
        filterRoutes(
          all,
          sportKey: 'run',
          length: LengthBand.short,
          difficulty: Difficulty.hard,
        ),
        isEmpty,
      );
    });
  });

  test('band edges are exact', () {
    expect(lengthBandOf(4999, false), LengthBand.short);
    expect(lengthBandOf(5000, false), LengthBand.medium);
    expect(lengthBandOf(19999, false), LengthBand.long);
    expect(lengthBandOf(20000, false), LengthBand.epic);
    expect(climbBandOf(49.9), ClimbBand.flat);
    expect(climbBandOf(50), ClimbBand.rolling);
    expect(climbBandOf(200), ClimbBand.hilly);
    expect(climbBandOf(null), isNull);
  });

  test('estimate text', () {
    expect(estimateText(20), 'Under a minute');
    expect(estimateText(37 * 60), 'About 37 min');
    expect(estimateText(3600), 'About 1 h');
    expect(estimateText(4200), 'About 1 h 10 min');
  });

  group('RouteDraft', () {
    test('adds points, measures distance, undoes and clears', () {
      final d = RouteDraft();
      expect(d.canSave, isFalse);
      d.add(47.0, 8.0);
      expect(d.canSave, isFalse);
      d.add(47.0 + 1000 / 111195, 8.0); // about 1 km north
      expect(d.canSave, isTrue);
      expect(d.distanceM, closeTo(1000, 3));
      d.add(
        47.0 + 1000 / 111195,
        8.0 + 1000 / (111195 * 0.682),
      ); // about 1 km east
      expect(d.distanceM, closeTo(2000, 8));
      d.undo();
      expect(d.points.length, 2);
      d.clear();
      expect(d.isEmpty, isTrue);
      d.undo(); // no crash on an empty draft
    });

    test('notifies listeners only when something changes', () {
      final d = RouteDraft();
      var n = 0;
      d.addListener(() => n++);
      d.clear(); // nothing to clear
      d.undo(); // nothing to undo
      expect(n, 0);
      d.add(1, 1);
      d.undo();
      expect(n, 2);
    });
  });
}
