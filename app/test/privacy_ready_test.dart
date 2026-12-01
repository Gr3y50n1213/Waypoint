import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/privacy_zones.dart';

import 'support/fake_backend.dart';

/// Shares wait for the privacy zones (fail closed): before they are read the store holds no
/// zones, and a share made then would show the places they hide.
void main() {
  test('the zones are not known until read, and then they are', () async {
    final backend = FakeBackend()
      ..prefs['privacy.zones'] =
          '[{"lat":47.1,"lon":8.1,"r":400,"name":"Home"}]';
    final store = PrivacyStore(backend);
    expect(store.loaded, isFalse);
    expect(store.zones, isEmpty);
    expect(await store.ready(), isTrue);
    expect(store.loaded, isTrue);
  });

  test(
    'a store that cannot be read says so, and tries again next time',
    () async {
      final backend = FakeBackend()..failNext = BackendError('disk');
      final store = PrivacyStore(backend);
      expect(await store.ready(), isFalse);
      expect(store.loaded, isFalse);
      expect(await store.ready(), isTrue);
    },
  );

  test('asking twice while it loads reads the store once', () async {
    final backend = FakeBackend();
    final store = PrivacyStore(backend);
    final a = store.ready();
    final b = store.ready();
    expect(identical(a, b), isTrue);
    expect(await a, isTrue);
  });
}
