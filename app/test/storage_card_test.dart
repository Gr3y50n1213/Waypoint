import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/account_service.dart';
import 'package:waypoint_app/theme.dart';
import 'package:waypoint_app/you_pages.dart';

const _mb = 1024 * 1024;
const _gb = 1024 * _mb;

void main() {
  test('sizes read as people say them', () {
    expect(bytesText(212 * _mb), '212 MB');
    expect(bytesText(_gb), '1 GB');
    expect(bytesText((1.7 * _gb).round()), '1.7 GB');
    expect(bytesText(3 * _mb), '3 MB');
    expect(bytesText(0), '0 MB');
    expect(bytesText(1), '1 KB');
  });

  test('the server reply is read, and anything odd is no reading at all', () {
    final ok = StorageUse.fromJson({
      'backups': {'used': 212 * _mb, 'limit': _gb},
      'media': {'used': 0, 'limit': 2 * _gb},
      'written': {'used': 3 * _mb, 'limit': 256 * _mb},
    })!;
    expect(ok.backups.share, closeTo(0.207, 0.001));
    expect(StorageUse.fromJson({'backups': {'used': 1, 'limit': 0}}), isNull);
    expect(StorageUse.fromJson({}), isNull);
  });

  testWidgets('each allowance shows used of limit, and only a nearly full one has a note', (t) async {
    await t.pumpWidget(
      MaterialApp(
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: StorageCard(
              StorageUse(
                backups: const Allowance(212 * _mb, _gb),
                media: Allowance((1.7 * _gb).round(), 2 * _gb),
                written: const Allowance(3 * _mb, 256 * _mb),
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('212 MB of 1 GB'), findsOneWidget);
    expect(find.text('1.7 GB of 2 GB'), findsOneWidget);
    expect(find.text('3 MB of 256 MB'), findsOneWidget);
    expect(find.textContaining('Getting full'), findsOneWidget);
    expect(find.textContaining('Deleting old posts with videos'), findsOneWidget);
    expect(find.bySemanticsLabel('85 percent used'), findsOneWidget);
  });
}
