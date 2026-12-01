import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/map_theme.dart';

void main() {
  test('both themes build', () {
    expect(buildMapTheme(dark: false), isNotNull);
    expect(buildMapTheme(dark: true), isNotNull);
  });

  test(
    'label layers are reduced to the feature name and lose icon references',
    () {
      final out = simplifyLayerForTest({
        'id': 'pois',
        'type': 'symbol',
        'source': 'protomaps',
        'layout': {
          'icon-image': ['get', 'icon'],
          'icon-size': 1,
          'text-field': [
            'case',
            ['has', 'pgf:name'],
            ['get', 'pgf:name'],
            ['get', 'name'],
          ],
          'text-size': 12,
        },
      });
      final layout = out['layout'] as Map;
      expect(layout['text-field'], ['get', 'name']);
      expect(layout.containsKey('icon-image'), isFalse);
      expect(layout.containsKey('icon-size'), isFalse);
      expect(layout['text-size'], 12, reason: 'unrelated settings are kept');
    },
  );

  test('non-label layers are left alone', () {
    final layer = {
      'id': 'water',
      'type': 'fill',
      'paint': {'fill-color': '#000'},
    };
    expect(simplifyLayerForTest(layer), same(layer));
  });
}
