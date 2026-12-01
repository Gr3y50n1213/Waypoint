import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/format.dart';
import 'package:waypoint_app/heart_rate_public.dart';
import 'package:waypoint_app/social_service.dart';
import 'package:waypoint_app/theme.dart';

/// Heart rate in a public activity is asked about once (compliance review 2.10, mock-up 3).
void main() {
  Future<BuildContext> pump(WidgetTester t) async {
    late BuildContext ctx;
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (c) {
              ctx = c;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    return ctx;
  }

  testWidgets('asked only for a public activity that has heart rate', (t) async {
    final s = Settings();
    final ctx = await pump(t);
    for (final (a, hr) in [
      (Audience.followers, 140.0),
      (Audience.onlyYou, 140.0),
      (Audience.anyone, null),
    ]) {
      unawaited(askHeartRateOnce(ctx, s, a, hr));
      await t.pumpAndSettle();
      expect(find.byType(HeartRatePublicSheet), findsNothing);
    }
    expect(s.heartRatePublic, isNull);
  });

  testWidgets('closing the sheet leaves it out and asks again; an answer is kept', (
    t,
  ) async {
    final s = Settings();
    final ctx = await pump(t);
    unawaited(askHeartRateOnce(ctx, s, Audience.anyone, 140));
    await t.pumpAndSettle();
    expect(find.text('Show your heart rate to everyone?'), findsOneWidget);
    await t.tapAt(const Offset(10, 10));
    await t.pumpAndSettle();
    expect(s.heartRatePublic, isNull);
    unawaited(askHeartRateOnce(ctx, s, Audience.anyone, 140));
    await t.pumpAndSettle();
    await t.tap(find.text('Show it'));
    await t.pumpAndSettle();
    expect(s.heartRatePublic, isTrue);
    unawaited(askHeartRateOnce(ctx, s, Audience.anyone, 140));
    await t.pumpAndSettle();
    expect(find.byType(HeartRatePublicSheet), findsNothing);
  });
}
