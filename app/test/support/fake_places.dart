import 'dart:convert';
import 'dart:math' as math;

import 'package:waypoint_app/backend.dart';
import 'package:waypoint_app/privacy_zones.dart';

/// The places list as the fake phone keeps it (ADR 0032). The real list, its sizes, rings, pins,
/// merges and the attack simulation live and are tested in the Rust core (core/tests/places.rs)
/// and the bridge (ffi/tests/places.rs); this only answers the app's calls in their shape, so
/// app tests can check what the app does with the answers. An end inside a zone uses the zone
/// grown by the hide distance; any other end gets an area of its own, centred on it, 1.5 times
/// the hide distance wide, kept for later ends within that distance.
class FakePlaces {
  FakePlaces(this.prefs);
  final Map<String, String> Function() prefs;

  final zones = <Map<String, Object?>>[];
  final areas = <Map<String, Object?>>[];
  bool _moved = false;
  int pulledCalls = 0;
  bool fail = false;
  final calls = <String>[];

  /// The `use` of each places_circles call ('app' when not said).
  final uses = <String>[];
  var _n = 0;

  double get _hide =>
      double.tryParse(prefs()['privacy.ends'] ?? '') ?? defaultEndsM;

  /// The zones the app kept in its settings come in once, as the bridge moves them.
  void _move() {
    if (_moved) return;
    _moved = true;
    final raw = prefs()['privacy.zones'];
    if (raw == null || raw.isEmpty) return;
    for (final z in jsonDecode(raw) as List) {
      zones.add({
        'id': z['id'] ?? '',
        'kind': 'zone',
        'lat': (z['lat'] as num).toDouble(),
        'lon': (z['lon'] as num).toDouble(),
        'r': (z['r'] as num).toDouble(),
        'name': z['name'] ?? '',
        'made_ms': 0,
      });
    }
  }

  Map<String, Object?>? _zoneAt(double lat, double lon) {
    for (final z in zones) {
      if (metresBetween(z['lat']! as double, z['lon']! as double, lat, lon) <=
          (z['r']! as double)) {
        return z;
      }
    }
    return null;
  }

  Map<String, Object?> step(String method, Map<String, Object?> a) {
    calls.add(method);
    if (fail) {
      throw BackendError(
        'Something went wrong. Try again.',
        detail: 'places_unreadable',
      );
    }
    _move();
    final hide = _hide;
    switch (method) {
      case 'places_pulled':
        pulledCalls++;
        return {};
      case 'places_list':
        return {
          'zones': [...zones],
          'areas': [
            for (final x in areas) {...x, 'r': 1.5 * hide},
          ],
          'hide_m': hide,
        };
      case 'places_live_circles':
        return {
          'circles': [
            for (final z in zones)
              {
                'lat': z['lat'],
                'lon': z['lon'],
                'r': (z['r']! as double) + hide,
              },
            for (final x in areas)
              {'lat': x['lat'], 'lon': x['lon'], 'r': 1.5 * hide},
          ],
        };
      case 'places_circles':
        uses.add(a['use'] as String? ?? 'app');
        final item = a['item'] as String? ?? '';
        if (item.isEmpty || item.contains('|')) {
          throw BackendError('bad item', detail: 'bad item');
        }
        final r = a['use'] == 'public' ? math.max(hide, defaultEndsM) : hide;
        final minM = (a['min_m'] as num?)?.toDouble() ?? 0;
        final circles = <Map<String, Object?>>[
          for (final z in zones)
            {'lat': z['lat'], 'lon': z['lon'], 'r': z['r']},
        ];
        final ids = <String>[];
        var changed = false;
        for (final key in ['finish', 'start']) {
          final p = (a[key]! as List).cast<num>();
          final (lat, lon) = (p[0].toDouble(), p[1].toDouble());
          final z = _zoneAt(lat, lon);
          if (z != null) {
            ids.add(z['id']! as String);
            circles.add({
              'lat': z['lat'],
              'lon': z['lon'],
              'r': math.max((z['r']! as double) + r, minM),
            });
            continue;
          }
          if (r <= 0) continue;
          var area = areas
              .where(
                (x) =>
                    metresBetween(
                      x['lat']! as double,
                      x['lon']! as double,
                      lat,
                      lon,
                    ) <=
                    r,
              )
              .firstOrNull;
          if (area == null) {
            area = {
              'id': 'area${_n++}',
              'kind': 'area',
              'lat': lat,
              'lon': lon,
              'made_ms': _n,
            };
            areas.add(area);
            changed = true;
          }
          ids.add(area['id']! as String);
          final k =
              1.5 * r +
              metresBetween(
                area['lat']! as double,
                area['lon']! as double,
                lat,
                lon,
              );
          circles.add({
            'lat': area['lat'],
            'lon': area['lon'],
            'r': math.max(a['use'] == 'file' ? 1.25 * k : k, minM),
          });
        }
        // As the core does: a stamp that changes with any circle's place or size, the places and
        // the route's ends, never readable as places (the core keeps a SHA-256; a hash here).
        final stamp = 'v4|${'$circles|$ids|${a['start']}|${a['finish']}'.hashCode}';
        return {
          'circles': circles,
          'places': ids,
          'changed': changed,
          'stamp': stamp,
        };
      case 'places_add_zone':
        final pin = (a['pin']! as List).cast<num>();
        final id = 'zone${_n++}';
        zones.add({
          'id': id,
          'kind': 'zone',
          // Moved a little, as the core moves a zone's centre from your pin.
          'lat': pin[0].toDouble() + 0.0003,
          'lon': pin[1].toDouble(),
          'r': (a['r']! as num).toDouble(),
          'name': a['name'] ?? '',
          'made_ms': _n,
        });
        return {'id': id};
      case 'places_update_zone':
        final z = zones.firstWhere((z) => z['id'] == a['id']);
        z['r'] = (a['r']! as num).toDouble();
        z['name'] = a['name'] ?? '';
        return {};
      case 'places_remove_zone':
        zones.removeWhere((z) => z['id'] == a['id']);
        return {};
      case 'places_forget':
        areas.removeWhere((x) => x['id'] == a['id']);
        return {};
    }
    throw BackendError('unknown method', detail: 'unknown');
  }
}
