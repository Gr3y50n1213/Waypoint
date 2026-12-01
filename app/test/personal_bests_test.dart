import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/models.dart';
import 'package:waypoint_app/personal_bests.dart';

import 'support/fake_backend.dart';

LogItem run(String id, int day, double tenK, {String sport = 'run'}) => LogItem(
  id,
  sampleSummary(
    name: id,
    sport: sport,
    startMs: DateTime(2026, 10, day, 7).millisecondsSinceEpoch,
    records: [RecordEntry('10 km', tenK), RecordEntry('5 km', tenK / 2)],
  ),
);

void main() {
  test('only the fastest activity at a distance holds the personal best', () {
    final bests = PersonalBests.compute([
      run('slow', 1, 3300),
      run('fast', 2, 3000),
      run('slower', 3, 3400),
      run('ride', 4, 1200, sport: 'ride'),
    ]);
    expect(bests['fast'], unorderedEquals(['10 km', '5 km']));
    expect(
      bests['slow'],
      isNull,
      reason: 'its own splits are not a personal best',
    );
    expect(bests['slower'], isNull);
    // Each sport has its own bests.
    expect(bests['ride'], unorderedEquals(['10 km', '5 km']));
  });

  test('a tie goes to the earlier activity, and the words read plainly', () {
    final bests = PersonalBests.compute([
      run('later', 5, 3000),
      run('first', 2, 3000),
    ]);
    expect(bests.keys, ['first']);
    expect(personalBestWords(['5 km']), 'Personal best: 5 km');
    expect(personalBestWords(['5 km', '10 km']), '2 personal bests');
  });
}
