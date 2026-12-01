import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:waypoint_app/design/wp_controls.dart';
import 'package:waypoint_app/design/wp_loading.dart';
import 'package:waypoint_app/theme.dart';

import 'parity.dart';

/// Frames of the loading indicator and the choice rows, to look at. Does nothing unless
/// `WP_PARITY_OUT` is set.
void main() {
  if (parityOut == null) return;
  setUpAll(loadParityFonts);

  testWidgets('Loading indicator frames', (t) async {
    t.view.devicePixelRatio = 2;
    t.view.physicalSize = const Size(120 * 2, 120 * 2);
    addTearDown(t.view.reset);
    final key = GlobalKey();
    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: Scaffold(
          body: RepaintBoundary(
            key: key,
            child: Container(
              color: WaypointColors.light.paper,
              alignment: Alignment.center,
              child: const WpLoading(size: 72),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 12; i++) {
      await parityShot(t, key, 'loading-${i.toString().padLeft(2, '0')}');
      await t.pump(const Duration(milliseconds: 190));
    }
  });

  testWidgets('Choice row', (t) async {
    t.view.devicePixelRatio = 2;
    t.view.physicalSize = const Size(412 * 2, 160 * 2);
    addTearDown(t.view.reset);
    final key = GlobalKey();
    var on = 'Photo';
    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(WaypointColors.light, Brightness.light),
        home: Scaffold(
          body: RepaintBoundary(
            key: key,
            child: Container(
              color: WaypointColors.light.paper,
              padding: const EdgeInsets.all(16),
              child: StatefulBuilder(
                builder: (c, set) => Column(
                  children: [
                    WpSegmented<String>(
                      segments: const [
                        WpSegment('Plain', 'Plain'),
                        WpSegment('Photo', 'Photo'),
                        WpSegment('Clear', 'Clear'),
                      ],
                      selected: on,
                      onChanged: (v) => set(() => on = v),
                    ),
                    const SizedBox(height: 16),
                    WpSegmented<String>(
                      segments: const [
                        WpSegment('Picture', 'Picture'),
                        WpSegment('Link', 'Link'),
                        WpSegment('File', 'File'),
                      ],
                      selected: 'Picture',
                      onChanged: (_) {},
                      disabled: const {'Link'},
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await parityShot(t, key, 'choice-0');
    await t.tap(find.text('Clear'));
    await t.pump(const Duration(milliseconds: 60));
    await parityShot(t, key, 'choice-1-moving');
    await t.pumpAndSettle();
    await parityShot(t, key, 'choice-2-after');
  });
}
