import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/privacy_zones.dart';

import 'support/fake_backend.dart';

/// ADR 0032: the app asks the Rust core for each item's circles (its zones and the places hiding
/// its ends), waits for them before anything is shown or shared, and asks again whenever the list
/// may have changed. The geometry itself is tested in the core and the bridge.
void main() {
  // A straight run north, a point every ~11 m for ~2.2 km (simulated Paris).
  final track = [for (var i = 0; i < 200; i++) (48.6059 + i * 1e-4, 2.0167)];

  test('the route is drawn only out of the circles the core gives', () async {
    final b = FakeBackend();
    final p = PrivacyStore(b);
    expect(await p.readyFor('act1', track), isTrue);
    final shown = p.apply(track, 'act1');
    expect(shown, isNotEmpty);
    final c = (await p.circlesFor('act1', track))!;
    for (final piece in shown) {
      for (final q in piece) {
        expect(c.circles.any((k) => k.contains(q.$1, q.$2)), isFalse);
      }
    }
    expect(c.places, hasLength(2));
  });

  test(
    'without the circles nothing is shown, and a share waits for nothing',
    () async {
      final b = FakeBackend();
      final p = PrivacyStore(b);
      expect(await p.ready(), isTrue);
      b.places.fail = true;
      expect(await p.readyFor('act2', track), isFalse);
      expect(p.apply(track, 'act2'), isEmpty, reason: 'fail closed');
      expect(p.isReadyFor('act2', track), isFalse);
    },
  );

  test('a reply that is not circles is no reply', () async {
    final b = _Bad();
    final p = PrivacyStore(b);
    expect(await p.ready(), isTrue);
    expect(await p.circlesFor('act3', track), isNull);
  });

  test('before the circles arrive the route is not drawn, and listeners hear when they do', () async {
    final p = PrivacyStore(FakeBackend());
    await p.ready();
    var heard = 0;
    p.addListener(() => heard++);
    expect(p.apply(track, 'act4'), isEmpty);
    await pumpEventQueue();
    expect(heard, greaterThan(0));
    expect(p.apply(track, 'act4'), isNotEmpty);
  });

  test('with the circles known but the places unreadable, nothing is drawn (review #4)', () async {
    final b = FakeBackend();
    final p = PrivacyStore(b);
    expect(await p.circlesFor('act5', track), isNotNull);
    b.failNext = BackendError('Something went wrong. Try again.');
    expect(await p.readyFor('act5', track), isFalse);
    expect(p.apply(track, 'act5'), isEmpty, reason: 'home would show');
  });

  test('an edit that moves an end asks again: no circles outlive an edit (review #6)', () async {
    final b = FakeBackend();
    final p = PrivacyStore(b);
    await p.ready();
    await p.circlesFor('act6', track);
    final asked = b.places.calls.where((c) => c == 'places_circles').length;
    await p.circlesFor('act6', track.sublist(20));
    expect(
      b.places.calls.where((c) => c == 'places_circles').length,
      asked + 1,
    );
  });

  test("another account signed in is asked for its own circles, not the last one's", () async {
    final b = FakeBackend();
    var who = 'acc-a';
    final p = PrivacyStore(b, account: () => who);
    await p.ready();
    await p.circlesFor('act7', track);
    who = 'acc-b';
    final asked = b.places.calls.where((c) => c == 'places_circles').length;
    await p.circlesFor('act7', track);
    expect(
      b.places.calls.where((c) => c == 'places_circles').length,
      asked + 1,
    );
  });

  test('a zone added or the hide distance changed asks again, and the stamp follows (review #3)', () async {
    final b = FakeBackend();
    final p = PrivacyStore(b);
    await p.ready();
    final first = (await p.circlesFor('act8', track))!.stamp;
    expect(first, startsWith('v4|'));
    await p.add(48.6059, 2.0167, 300);
    expect(
      p.isReadyFor('act8', track),
      isFalse,
      reason: 'not known until asked again',
    );
    final zoned = (await p.circlesFor('act8', track))!.stamp;
    expect(zoned, isNot(first));
    expect(zoned, isNot(contains('34.')), reason: 'no place in it');
    await p.setEnds(400);
    expect((await p.circlesFor('act8', track))!.stamp, isNot(zoned));
  });

  test(
    'signed out there is nothing to pull: the list counts as pulled',
    () async {
      final b = FakeBackend();
      final p = PrivacyStore(b);
      expect(p.pulled, isFalse);
      expect(await p.ensurePulled(), isTrue);
      expect(b.places.pulledCalls, 1);
    },
  );

  test('signed in, a share waits for the pull, and fails closed when it cannot run', () async {
    final b = FakeBackend();
    final p = PrivacyStore(b, account: () => 'acc-a');
    expect(await p.ensurePulled(), isFalse, reason: 'no way to pull');
    var runs = 0;
    p.pull = () async {
      runs++;
      await p.markPulled();
      return true;
    };
    expect(await p.ensurePulled(), isTrue);
    expect(runs, 1);
    expect(await p.ensurePulled(), isTrue);
    expect(runs, 1, reason: 'once since the app started');
  });

  test('an area made for a share is sent before the share goes out', () async {
    final b = FakeBackend();
    final p = PrivacyStore(b, account: () => 'acc-a');
    var runs = 0;
    var ok = true;
    p.pull = () async {
      runs++;
      return ok;
    };
    await p.ready();
    expect(await p.sendIfChanged(), isTrue);
    expect(runs, 0, reason: 'nothing new to send');
    await p.circlesFor('act9', track);
    ok = false;
    expect(
      await p.sendIfChanged(),
      isFalse,
      reason: 'could not send: nothing is shared',
    );
    ok = true;
    expect(await p.sendIfChanged(), isTrue);
    expect(runs, 2);
    expect(await p.sendIfChanged(), isTrue);
    expect(runs, 2, reason: 'sent once');
  });

  test('circles to share come after every change they made is sent, asked again after (second review)', () async {
    final b = FakeBackend();
    final p = PrivacyStore(b, account: () => 'acc-a');
    var runs = 0;
    var ok = true;
    p.pull = () async {
      runs++;
      // A real run reloads the list, dropping every circle asked for before it.
      await p.markPulled();
      return ok;
    };
    final c = await p.circlesToShare('act12', track, use: 'public', minM: 200);
    expect(c, isNotNull);
    expect(runs, 2, reason: 'the pull, then sending the area made for it');
    expect(b.places.uses.where((u) => u == 'public').length, greaterThanOrEqualTo(2),
        reason: 'asked again after the backup run');
    expect(await p.circlesToShare('act12', track, use: 'public', minM: 200), isNotNull);
    expect(runs, 2, reason: 'nothing new to send');
    // A run that fails shares nothing.
    ok = false;
    final far = [for (final (a, b) in track) (a + 0.1, b)];
    expect(await p.circlesToShare('act13', far), isNull);
  });

  test('live share hides every place, zones and areas alike', () async {
    final b = FakeBackend();
    final p = PrivacyStore(b);
    await p.ready();
    await p.circlesFor('act10', track);
    await p.markPulled();
    expect(p.liveCircles, isNotEmpty);
    expect(
      p.liveCircles.any((c) => c.contains(track.first.$1, track.first.$2)),
      isTrue,
    );
  });

  test('items are cleaned of the mark the core keeps for itself', () {
    expect(placeItem('segment:a|b'), 'segment:a/b');
    expect(placeItem('x' * 300).length, 128);
    // Review L10: what the bridge takes is counted in bytes.
    final wide = placeItem('é' * 100 + 'x' * 100);
    expect(utf8.encode(wide).length, lessThanOrEqualTo(128));
    expect(wide.startsWith('_'), isTrue);
  });

  test('another account signing in is not pulled and has nothing unsent (review M3)', () async {
    final b = FakeBackend();
    var who = 'acc-a';
    final p = PrivacyStore(b, account: () => who);
    var runs = 0;
    p.pull = () async {
      runs++;
      await p.markPulled();
      return true;
    };
    expect(await p.ensurePulled(), isTrue);
    await p.circlesFor('act11', track);
    who = 'acc-b';
    expect(p.pulled, isFalse);
    expect(await p.sendIfChanged(), isTrue);
    expect(runs, 1, reason: "acc-a's change is not sent as acc-b's");
    expect(await p.ensurePulled(), isTrue);
    expect(runs, 2, reason: 'pulled again for acc-b');
  });
}

class _Bad extends FakeBackend {
  @override
  Future<Map<String, dynamic>> placesStep(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    if (method == 'places_circles') {
      return {
        'circles': [
          {'lat': double.nan, 'lon': 1.0, 'r': 3.0},
        ],
        'places': ['x'],
      };
    }
    return super.placesStep(method, args);
  }
}
