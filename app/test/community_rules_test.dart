import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/community_rules.dart';

void main() {
  test('Waypoint is for adults', () {
    expect(minimumAge, 18);
  });

  test('only the year is known, so a birthday later this year has not come yet', () {
    final today = DateTime(2026, 11, 16);
    expect(oldEnough(2013, today, 13), isFalse, reason: 'may still be 12');
    expect(oldEnough(2012, today, 13), isTrue);
    expect(oldEnough(2010, today, 16), isFalse);
    expect(oldEnough(2009, today, 16), isTrue);
  });
}
