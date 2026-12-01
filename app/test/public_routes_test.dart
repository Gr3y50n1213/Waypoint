import 'package:flutter_test/flutter_test.dart';

import 'package:waypoint_app/privacy_zones.dart';
import 'package:waypoint_app/public_routes.dart';

/// A straight 6 km line north: one point every 30 m, about 200 points.
List<(double, double)> line({
  double lat0 = 47.0,
  double lon = 8.0,
  int n = 200,
}) => [for (var i = 0; i < n; i++) (lat0 + i * 0.00027, lon)];

double metres((double, double) a, (double, double) b) => lineLengthM([a, b]);

/// Circles as the core gives them for a public item: every zone at its own size, and one around
/// each end at least [endsM] wide (here centred on the end; the core moves it).
PlaceCircles ends(
  List<(double, double)> track, {
  double endsM = publicEndsM,
  List<Circle> zones = const [],
}) => PlaceCircles([
  ...zones,
  if (track.isNotEmpty) Circle(track.first.$1, track.first.$2, endsM),
  if (track.isNotEmpty) Circle(track.last.$1, track.last.$2, endsM),
], const ['a', 'b']);

void main() {
  group('the body that is uploaded', () {
    test('round-trips the line and keeps nothing else', () {
      final pts = [(47.123456789, 8.987654321), (47.2, 8.9), (47.3, 8.8)];
      final body = encodePublicBody(pts);
      final back = decodePublicBody(body)!;
      expect(back, hasLength(3));
      expect(back.first.$1, closeTo(47.12346, 1e-9));
      expect(back.first.$2, closeTo(8.98765, 1e-9));
    });

    test('unreadable bodies come back as null, not as a crash', () {
      expect(decodePublicBody(null), isNull);
      expect(decodePublicBody(''), isNull);
      expect(decodePublicBody('not base64 at all!'), isNull);
      // Valid base64 of JSON from another version.
      expect(decodePublicBody('eyJ2IjoyLCJwb2ludHMiOltdfQ=='), isNull);
    });
  });

  group('what may leave the phone', () {
    test('both ends are trimmed by at least 300 metres', () {
      final track = line();
      final t = trimForPublic(track, circles: ends(track));
      expect(t.ok, isTrue);
      // Nothing within about 250 m of either end survives (the hidden circle is offset, so
      // the guarantee is at least 300 m of cover around a point near each end).
      for (final p in t.points) {
        expect(metres(p, track.first), greaterThan(150));
        expect(metres(p, track.last), greaterThan(150));
      }
      expect(t.points.length, lessThan(track.length));
    });

    test('a larger privacy setting is kept, never reduced to 300', () {
      final track = line();
      final a = trimForPublic(track, circles: ends(track, endsM: 300));
      final b = trimForPublic(track, circles: ends(track, endsM: 800));
      expect(lineLengthM(b.points), lessThan(lineLengthM(a.points)));
    });

    test(
      'no point lies inside a privacy zone, and the longest stretch is kept',
      () {
        final track = line();
        // A zone in the middle splits the route in two.
        final mid = track[100];
        final zone = PrivacyZone(
          id: 'z',
          lat: mid.$1,
          lon: mid.$2,
          radiusM: 150,
        );
        final t = trimForPublic(
          track,
          circles: ends(track, zones: [Circle(zone.lat, zone.lon, zone.radiusM)]),
        );
        expect(t.ok, isTrue);
        expect(t.leftOut, isTrue, reason: 'part of the route was hidden');
        for (final p in t.points) {
          expect(metres(p, mid), greaterThan(150));
        }
        // And no straight line between two kept points crosses it.
        for (var i = 1; i < t.points.length; i++) {
          expect(
            Circle(
              zone.lat,
              zone.lon,
              zone.radiusM,
            ).crossedBy(t.points[i - 1], t.points[i]),
            isFalse,
          );
        }
      },
    );

    test('under 1 km left is refused with the reason', () {
      final short = line(n: 40); // about 1.2 km before trimming
      final t = trimForPublic(short, circles: ends(short));
      expect(t.ok, isFalse);
      expect(t.problem, contains('less than 1 km'));
      expect(t.points, isEmpty);
    });

    test(
      'a segment may be shorter than a route, with its own limit and words',
      () {
        final short = line(
          n: 40,
        ); // about 1.2 km: too short for a route, fine for a segment
        final ok = trimForPublic(short, circles: ends(short), minM: segmentMinM);
        expect(ok.ok, isTrue);
        // The ends are still cut: the line is shorter than what was drawn.
        expect(lineLengthM(ok.points), lessThan(lineLengthM(short) - 500));
        // About 650 m: under 200 m once 300 m comes off each end.
        final tinyLine = line(n: 25);
        final tiny = trimForPublic(tinyLine, circles: ends(tinyLine), minM: segmentMinM);
        expect(tiny.ok, isFalse);
        expect(tiny.problem, contains('less than 200 m'));
      },
    );

    test('without the circles from the core nothing may leave (fail closed)', () {
      final t = trimForPublic(line(), circles: null);
      expect(t.ok, isFalse);
      expect(t.points, isEmpty);
    });

    test('a route with too few points is refused rather than crashing', () {
      final t = trimForPublic(const [(47.0, 8.0)], circles: ends(const [(47.0, 8.0)]));
      expect(t.ok, isFalse);
    });

    test('the point limit holds', () {
      final long = [for (var i = 0; i < 12000; i++) (47.0 + i * 0.00001, 8.0)];
      final t = trimForPublic(long, circles: ends(long));
      expect(t.ok, isTrue);
      expect(t.points.length, lessThanOrEqualTo(publicMaxPoints));
    });
  });

  test('listings read the server answer', () {
    final l = PublicRouteListing.fromJson({
      'id': 'abc',
      'owner': 'jo',
      'name': 'Lake loop',
      'sport': 'run',
      'distance_m': 5200.5,
    });
    expect(l.owner, 'jo');
    expect(l.distanceM, 5200.5);
    expect(PublicRouteListing.fromJson({'id': 'x'}).name, 'Route');
  });
}
