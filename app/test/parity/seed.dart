import 'dart:convert';

import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/profile_service.dart';
import 'package:waypoint_app/social_service.dart';
import 'package:waypoint_app/models.dart';

import '../support/fake_backend.dart';

/// The week the prototype shows: three activities this week adding to 11.8 mi, the last one
/// yesterday at 4:12 PM ("Afternoon run", 5.10 mi in 47:38), and a 20 mi weekly goal.
Future<AppDeps> seededDeps({
  AccountService? account,
  ProfileService? profile,
  SocialService? social,
}) async {
  final b = FakeBackend();
  final now = DateTime.now();
  final monday = DateTime(now.year, now.month, now.day - (now.weekday - 1));
  int at(DateTime d, int h, int m) =>
      DateTime(d.year, d.month, d.day, h, m).millisecondsSinceEpoch;
  final yesterday = DateTime(now.year, now.month, now.day - 1);
  final days = now.weekday >= 3 ? 2 : 0;
  ActivitySummary run(String name, double mi, int startMs, {double s = 2858}) =>
      sampleSummary(
        name: name,
        distanceM: mi * 1609.344,
        startMs: startMs,
      ).copyWith(elapsedS: s, movingS: s);
  b.items['a'] = run('Morning run', 3.4, at(monday, 7, 5), s: 1860);
  b.items['b'] = run(
    'Hill repeats',
    3.3,
    at(DateTime(monday.year, monday.month, monday.day + days), 6, 40),
    s: 1900,
  );
  b.items['c'] = run(
    'Afternoon run',
    5.1,
    at(now.weekday == 1 ? now : yesterday, 16, 12),
  );
  // Four earlier weeks of three activities each: with this week, a 5-week streak.
  for (var k = 1; k <= 4; k++) {
    for (var j = 0; j < 3; j++) {
      final d = DateTime(monday.year, monday.month, monday.day - 7 * k + j * 2);
      b.items['w$k$j'] = run('Run', 3, at(d, 7, 30), s: 1500);
    }
  }
  b.prefs['imperial'] = '1';
  b.prefs['goals'] = jsonEncode([
    {
      'id': 'g1',
      'kind': 'distance',
      'period': 'week',
      'target': 20 * 1609.344,
      'sports': ['run', 'ride', 'walk'],
    },
  ]);
  final deps = AppDeps(
    backend: b,
    account: account,
    profile: profile,
    social: social,
  );
  deps.settings.imperial = true;
  await deps.goals.load();
  return deps;
}
