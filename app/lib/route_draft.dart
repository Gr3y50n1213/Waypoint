import 'package:flutter/foundation.dart';
import 'package:latlong2/latlong.dart';

/// A route being drawn: the points the user taps, and the way between each one and the next,
/// either along real paths (routed on the phone) or a straight line.
class RouteDraft extends ChangeNotifier {
  final List<(double, double)> _taps = [];

  /// The way from tap i to tap i + 1, without its first point (which is tap i).
  final List<List<(double, double)>> _legs = [];

  /// Heights along each leg (null for a straight leg), and at the first tap.
  final List<List<double?>?> _legHeights = [];
  double? _firstHeight;

  /// The taps themselves.
  List<(double, double)> get taps => List.unmodifiable(_taps);

  /// Every point of the route, in order, as it is drawn and saved.
  List<(double, double)> get points => List.unmodifiable([
    if (_taps.isNotEmpty) _taps.first,
    for (final leg in _legs) ...leg,
  ]);
  bool get isEmpty => _taps.isEmpty;
  bool get canSave => _taps.length >= 2;

  /// How many of the legs follow paths (for the line under the map).
  int get routedLegs => _routed.where((r) => r).length;
  final List<bool> _routed = [];

  double get distanceM {
    const d = Distance();
    final pts = points;
    var total = 0.0;
    for (var i = 1; i < pts.length; i++) {
      total += d(
        LatLng(pts[i - 1].$1, pts[i - 1].$2),
        LatLng(pts[i].$1, pts[i].$2),
      );
    }
    return total;
  }

  /// One height for every point, when every leg follows paths and the data had heights; null
  /// otherwise, so a route with straight lines keeps an honest "unknown" climb.
  List<double?>? get elevations {
    if (_legs.isEmpty || _legHeights.any((h) => h == null)) return null;
    return [_firstHeight, for (final h in _legHeights) ...h!];
  }

  /// A new tap joined by a straight line.
  void add(double lat, double lon) {
    if (_taps.isNotEmpty) {
      _legs.add([(lat, lon)]);
      _legHeights.add(null);
      _routed.add(false);
    }
    _taps.add((lat, lon));
    notifyListeners();
  }

  /// A new tap joined along [way] (from the last tap to this one, as the router found it).
  void addRouted(
    double lat,
    double lon,
    List<(double, double)> way, {
    List<double?> heights = const [],
  }) {
    if (_taps.isEmpty || way.length < 2) {
      add(lat, lon);
      return;
    }
    final endsShort = way.last != (lat, lon);
    _legs.add([...way.skip(1), if (endsShort) (lat, lon)]);
    final h = heights.length == way.length ? heights : null;
    if (_legs.length == 1) _firstHeight = h?.first;
    _legHeights.add(h == null ? null : [...h.skip(1), if (endsShort) h.last]);
    _routed.add(true);
    _taps.add((lat, lon));
    notifyListeners();
  }

  void undo() {
    if (_taps.isEmpty) return;
    _taps.removeLast();
    if (_legs.isNotEmpty) {
      _legs.removeLast();
      _legHeights.removeLast();
      _routed.removeLast();
    }
    notifyListeners();
  }

  void clear() {
    if (_taps.isEmpty) return;
    _taps.clear();
    _legs.clear();
    _legHeights.clear();
    _routed.clear();
    _firstHeight = null;
    notifyListeners();
  }
}
