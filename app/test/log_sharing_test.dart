import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/main.dart';

import 'support/fake_backend.dart';

void main() {
  test('screens asking at the same moment share one read of the log', () async {
    final b = FakeBackend()
      ..items['a'] = sampleSummary(name: 'One')
      ..items['b'] = sampleSummary(name: 'Two');
    final d = AppDeps(backend: b);
    final before = b.listCalls;
    final f1 = d.logItems(), f2 = d.logItems(), f3 = d.logItems();
    final (l1, l2, l3) = (await f1, await f2, await f3);
    expect(b.listCalls - before, 1);
    expect(l1, hasLength(2));
    // Each gets its own list: sorting or trimming one leaves the others alone.
    l1.removeLast();
    expect(l2, hasLength(2));
    expect(l3, hasLength(2));
    // Once read, the next question reads again: a later change is never missed.
    await d.logItems();
    expect(b.listCalls - before, 2);
  });

  test('a change during a read starts a fresh one', () async {
    final b = FakeBackend()..items['a'] = sampleSummary();
    final d = AppDeps(backend: b);
    final before = b.listCalls;
    final first = d.logItems();
    b.items['b'] = sampleSummary(name: 'New');
    d.logRevision.value++;
    final second = d.logItems();
    await first;
    expect(await second, hasLength(2));
    expect(b.listCalls - before, 2);
  });

  testWidgets('opening the Feed or the Log is not a change to the log', (
    t,
  ) async {
    t.view.physicalSize = const Size(412, 915);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final b = FakeBackend()..items['a'] = sampleSummary();
    final d = AppDeps(backend: b);
    await d.init();
    await t.pumpWidget(WaypointApp(deps: d));
    await t.pumpAndSettle();
    final rev = d.logRevision.value;
    await t.tap(find.text('Log').last);
    await t.pumpAndSettle();
    await t.tap(find.text('Feed').last);
    await t.pumpAndSettle();
    expect(d.logRevision.value, rev, reason: 'no backup, no widget refresh');
    expect(d.logOpened.value, greaterThan(0));
    expect(d.feedOpened.value, greaterThan(0));
  });
}
