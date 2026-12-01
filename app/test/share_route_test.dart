import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/deps.dart';
import 'package:waypoint_app/public_routes.dart';
import 'package:waypoint_app/route_page.dart';
import 'package:waypoint_app/social_service.dart';
import 'package:waypoint_app/theme.dart';

import 'support/fake_account.dart';
import 'support/fake_backend.dart';

/// A club service that only knows public routes, and records what it is asked.
class _Clubs extends NoClubService {
  _Clubs({this.on = true});
  final bool on;
  final published = <(String, String, String, List<(double, double)>)>[];
  final withdrawn = <String>[];
  SocialException? failNext;

  @override
  bool get available => on;

  @override
  Future<void> publishRoute(
    String id,
    String name,
    String sport,
    List<(double, double)> points,
  ) async {
    final f = failNext;
    if (f != null) {
      failNext = null;
      throw f;
    }
    published.add((id, name, sport, points));
  }

  @override
  Future<void> withdrawRoute(String id) async => withdrawn.add(id);
}

const session = AccountSession(token: 't', accountId: 'a1', username: 'maria');

/// About 5.4 km running north.
final longLine = [for (var i = 0; i < 180; i++) (47.0 + i * 0.00027, 8.0)];

void main() {
  Future<({AppDeps d, _Clubs c, FakeBackend b})> open(
    WidgetTester t, {
    List<(double, double)>? shape,
    bool clubs = true,
    Map<String, String> prefs = const {},
  }) async {
    t.view.physicalSize = const Size(412, 1800);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final b = FakeBackend()
      ..routeItems['r1'] = sampleRoute(
        name: 'Lake loop',
        shape: shape ?? longLine,
      );
    final c = _Clubs(on: clubs);
    b.prefs.addAll(prefs);
    final d = AppDeps(
      backend: b,
      account: FakeAccount(session: session),
      clubs: c,
    );
    // A backup run that finishes: the places list is up to date before anything is shared.
    d.privacy.pull = () async {
      await d.privacy.markPulled();
      return true;
    };
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: RoutePage(deps: d, id: 'r1'),
      ),
    );
    await t.pumpAndSettle();
    return (d: d, c: c, b: b);
  }

  testWidgets('sharing says what it means, then shares the trimmed line', (
    t,
  ) async {
    final r = await open(t);
    await t.scrollUntilVisible(
      find.text('Share with everyone'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await t.tap(find.text('Share with everyone'));
    await t.pumpAndSettle();
    expect(find.text('Share with everyone?'), findsOneWidget);
    expect(find.textContaining('your username, maria,'), findsOneWidget);
    expect(find.textContaining('first and last 300 metres'), findsOneWidget);
    expect(find.textContaining('might still recognise it'), findsOneWidget);
    await t.tap(find.text('Share'));
    await t.pumpAndSettle();

    expect(r.c.published, hasLength(1));
    final (id, name, sport, points) = r.c.published.single;
    expect(name, 'Lake loop');
    expect(sport, 'run');
    expect(
      points.length,
      lessThan(longLine.length),
      reason: 'the ends are cut',
    );
    expect(
      lineLengthM(points),
      lessThan(lineLengthM(longLine) - 300),
      reason: 'at least 300 m is gone',
    );
    expect(r.b.prefs['pubroute.r1'], id, reason: 'kept to stop sharing later');
    expect(find.text('Stop sharing'), findsOneWidget);
  });

  testWidgets('Not now shares nothing', (t) async {
    final r = await open(t);
    await t.scrollUntilVisible(
      find.text('Share with everyone'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await t.tap(find.text('Share with everyone'));
    await t.pumpAndSettle();
    await t.tap(find.text('Not now'));
    await t.pumpAndSettle();
    expect(r.c.published, isEmpty);
    expect(find.text('Share with everyone'), findsOneWidget);
  });

  testWidgets('when the places cannot be brought up to date nothing is shared', (
    t,
  ) async {
    final r = await open(t);
    r.d.privacy.pull = () async => false;
    await t.scrollUntilVisible(
      find.text('Share with everyone'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await t.tap(find.text('Share with everyone'));
    await t.pumpAndSettle();
    expect(find.text('Share with everyone?'), findsNothing);
    expect(find.textContaining('could not be brought up to date'), findsOneWidget);
    expect(r.c.published, isEmpty);
  });

  testWidgets('stopping sharing withdraws it and offers sharing again', (
    t,
  ) async {
    final r = await open(t, prefs: {'pubroute.r1': 'abc123'});
    await t.scrollUntilVisible(
      find.text('Stop sharing'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await t.tap(find.text('Stop sharing'));
    await t.pumpAndSettle();
    expect(r.c.withdrawn, ['abc123']);
    expect(r.b.prefs['pubroute.r1'], '');
    expect(find.text('Share with everyone'), findsOneWidget);
  });

  testWidgets(
    'a route that is too short once trimmed says why and shares nothing',
    (t) async {
      final short = [for (var i = 0; i < 40; i++) (47.0 + i * 0.00027, 8.0)];
      final r = await open(t, shape: short);
      await t.scrollUntilVisible(
        find.text('Share with everyone'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await t.tap(find.text('Share with everyone'));
      await t.pumpAndSettle();
      expect(find.textContaining('less than 1 km'), findsOneWidget);
      expect(
        find.text('Share with everyone?'),
        findsNothing,
        reason: 'no dialog',
      );
      expect(r.c.published, isEmpty);
    },
  );

  testWidgets('a refusal from the server is shown and nothing is kept', (
    t,
  ) async {
    final r = await open(t);
    r.c.failNext = const SocialException(
      'Too many tries. Wait a moment and try again.',
    );
    await t.scrollUntilVisible(
      find.text('Share with everyone'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await t.tap(find.text('Share with everyone'));
    await t.pumpAndSettle();
    await t.tap(find.text('Share'));
    await t.pumpAndSettle();
    expect(find.textContaining('Too many tries'), findsOneWidget);
    expect(r.b.prefs['pubroute.r1'], isNull);
    expect(find.text('Share with everyone'), findsOneWidget);
  });

  testWidgets('without an account there is no way to share', (t) async {
    await open(t, clubs: false);
    expect(find.text('Share with everyone'), findsNothing);
  });
}
