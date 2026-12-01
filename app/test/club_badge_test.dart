import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/club_badge.dart';
import 'package:waypoint_app/club_screens.dart';
import 'package:waypoint_app/medals.dart';
import 'package:waypoint_app/medals_screens.dart';
import 'package:waypoint_app/profile_service.dart';
import 'package:waypoint_app/theme.dart';

Widget host(Widget child) => MaterialApp(
  theme: buildTheme(WaypointColors.light, Brightness.light),
  home: Scaffold(body: Center(child: SizedBox(width: 360, child: child))),
);

void main() {
  test('a club badge is read only when well formed, and shows plain initials', () {
    expect(ShownClub.fromJson({'club_id': 'c1', 'name': 'River Runners'})!.name, 'River Runners');
    expect(ShownClub.fromJson({'club_id': 'c1'}), isNull);
    expect(ShownClub.fromJson('River Runners'), isNull);
    expect(ClubBadgeChip.initials('River Runners'), 'RR');
    expect(ClubBadgeChip.initials('paris dawn runners'), 'PD');
    expect(ClubBadgeChip.initials('  '), '?');
    expect(ClubBadgeChip.initials('Runners'), 'RU', reason: 'as the club page shows it');
    final v = PersonView.fromJson({'username': 'sam', 'public': true, 'badge': {'club_id': 'c1', 'name': 'River Runners'}});
    expect(v.withRelation(Relation.following, followsYou: false).badge!.name, 'River Runners');
  });

  test('the switch says why it is off for a private club or a private profile', () {
    expect(badgeBlockedWhy(clubPublic: true, profilePublic: true), isNull);
    expect(badgeBlockedWhy(clubPublic: false, profilePublic: true), contains('only for its members'));
    expect(badgeBlockedWhy(clubPublic: true, profilePublic: false), contains('Your profile is private'));
  });

  testWidgets('a name with a club reads as a member of it; without one only the name shows', (t) async {
    await t.pumpWidget(host(const NameWithClub(name: Text('Samir'), club: 'River Runners')));
    expect(find.text('Samir'), findsOneWidget);
    expect(find.text('RR'), findsOneWidget);
    expect(find.bySemanticsLabel('Member of River Runners'), findsOneWidget);
    await t.pumpWidget(host(const NameWithClub(name: Text('Samir'))));
    expect(find.text('RR'), findsNothing);
  });

  testWidgets('medals on a profile: whose they are, the first few, See all, and the rest stay on the phone', (t) async {
    final shown = [
      for (final k in ['first:run:marathon', 'weeks:12', 'lifetime:ride:km:1000', 'first:run:5000', 'first:strength'])
        Medal(key: k, earnedMs: 1),
    ];
    await t.pumpWidget(host(SingleChildScrollView(child: ShownMedals(shown, name: 'Jordan'))));
    expect(find.text('MEDALS JORDAN SHOWS'), findsOneWidget);
    expect(find.text('Marathon'), findsOneWidget);
    expect(find.text('First strength workout'), findsNothing, reason: 'the fifth waits behind See all');
    expect(find.textContaining('The rest stay on their phone'), findsOneWidget);
    await t.tap(find.text('See all'));
    await t.pumpAndSettle();
    expect(find.text('First strength workout'), findsOneWidget);
  });
}
