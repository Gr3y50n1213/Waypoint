import 'dart:async';

import 'package:flutter/foundation.dart';

import 'backend.dart';
import 'diagnostics.dart';
import 'privacy_zones.dart';

/// Your zones, the areas made for you, and how far the start and end are hidden, kept on this
/// phone and in your end-to-end encrypted backup (ADR 0032). The list itself lives in the Rust
/// core; this keeps what the screens need and asks the core for each item's circles.
class PrivacyStore extends ChangeNotifier {
  PrivacyStore(this._backend, {String? Function()? account})
    : _account = account ?? (() => null);
  final Backend _backend;

  /// Who is signed in: circles are kept per account, so a switch starts afresh.
  final String? Function() _account;

  /// Runs a backup run (pull, then send) and says whether it finished; set by AppDeps. Null or
  /// false: the list could not be brought up to date or sent now.
  Future<bool> Function()? pull;

  /// Whether the places copy in the backup cannot be opened on this phone, so sharing waits until
  /// the person replaces it on the Privacy zones page; set by AppDeps.
  bool Function()? backupCopyBroken;

  /// What a share that was held back says, ending "so [what].": where to fix it when the backup's
  /// copy cannot be opened, otherwise to try again.
  String sharePaused(String what) => backupCopyBroken?.call() == true
      ? 'Sharing is paused: the copy of your places in your backup could not be opened, so $what. Fix it under You, Settings, Privacy center, Privacy zones.'
      : 'Your privacy zones could not be brought up to date, so $what. Try again in a moment.';

  List<PrivacyZone> zones = const [];
  List<PlaceArea> areas = const [];
  double endsM = defaultEndsM;
  bool loaded = false;

  /// Every place's widest circle: live share hides any point inside one.
  List<Circle> liveCircles = const [];

  /// Whether the list has been pulled since the app started (or there was nothing to pull), for
  /// the account signed in now (review M3).
  bool get pulled => _pulled && _pulledFor == _account();
  bool _pulled = false;
  String? _pulledFor;

  /// The list changed here (an area was made) since the last backup run, for the account
  /// signed in now: another account's change was set aside with its list.
  bool get _unsent => _unsentFor != null && _unsentFor == (_account() ?? '');
  set _unsent(bool v) => _unsentFor = v ? (_account() ?? '') : null;
  String? _unsentFor;

  static const _endsKey = 'privacy.ends';

  Future<bool>? _ready;

  /// Each item's circles, once asked for, and the asks in flight. Cleared whenever the list may
  /// have changed (a sync run, a zone added, the hide distance), so no circles outlive an edit
  /// (review of ADR 0032, #6).
  final _circles = <String, PlaceCircles>{};
  final _asking = <String, Future<PlaceCircles?>>{};

  String _key(String item, List<(double, double)> track, String use) {
    final (a, b) = (track.first, track.last);
    return '${_account() ?? ''}|$use|${placeItem(item)}|$endsM|${a.$1},${a.$2}|${b.$1},${b.$2}';
  }

  /// The circles keeping [track] of [item] out of every zone and of the places hiding its ends,
  /// from the Rust core. [use] is 'app', 'public' (with [minM]) or 'file'. Null when they cannot
  /// be had: nothing is then shown or shared.
  Future<PlaceCircles?> circlesFor(
    String item,
    List<(double, double)> track, {
    String use = 'app',
    double? minM,
  }) {
    if (track.length < 2) return Future.value(const PlaceCircles([], []));
    final key = _key(item, track, use);
    final known = _circles[key];
    if (known != null) return Future.value(known);
    return _asking[key] ??= () async {
      try {
        final r = await _backend.placesStep('places_circles', {
          'item': placeItem(item),
          'start': [track.first.$1, track.first.$2],
          'finish': [track.last.$1, track.last.$2],
          'use': use,
          'min_m': ?minM,
        });
        final c = _parseCircles(r['circles']);
        final ids = r['places'];
        final stamp = r['stamp'];
        if (c == null ||
            ids is! List ||
            ids.any((i) => i is! String) ||
            stamp is! String ||
            !stamp.startsWith('v4|')) {
          throw BackendError(
            'Something went wrong. Try again.',
            detail: 'bad_circles',
          );
        }
        final out = PlaceCircles(c, ids.cast<String>(), stamp);
        if (r['changed'] == true) {
          // The circles kept for this item's other uses may have changed with it (review of
          // a380b70, 2): they are asked for again.
          final mine = '|${placeItem(item)}|';
          _circles.removeWhere((k, _) => k != key && k.contains(mine));
        }
        _circles[key] = out;
        if (r['changed'] == true) {
          // An area was made: the lists on the zones page and for live share change too. The
          // circles just given stay: they are what the core keeps for this item now.
          _unsent = true;
          unawaited(load());
        }
        notifyListeners();
        return out;
      } on Object catch (e) {
        AppLog.add('places', e);
        return null;
      } finally {
        _asking.remove(key);
      }
    }();
  }

  static List<Circle>? _parseCircles(Object? v) {
    if (v is! List) return null;
    final out = <Circle>[];
    for (final c in v) {
      if (c is! Map) return null;
      final lat = (c['lat'] as num?)?.toDouble(),
          lon = (c['lon'] as num?)?.toDouble();
      final r = (c['r'] as num?)?.toDouble();
      if (lat == null ||
          lon == null ||
          r == null ||
          !lat.isFinite ||
          !lon.isFinite ||
          !(r > 0)) {
        return null;
      }
      out.add(Circle(lat, lon, r));
    }
    return out;
  }

  /// The places are known and so are [item]'s circles: every share of [item] waits for this and
  /// shares nothing when it is false (fail closed).
  Future<bool> readyFor(String item, List<(double, double)> track) async =>
      await ready() && await circlesFor(item, track) != null;

  /// Whether [readyFor] would answer true at once.
  bool isReadyFor(String item, List<(double, double)> track) =>
      loaded &&
      (track.length < 2 || _circles.containsKey(_key(item, track, 'app')));

  /// Before anything leaves the phone (ADR 0032, point 12): the list is pulled since the app
  /// started, so no second area is made for a place another phone already has. Signed out there
  /// is nothing to pull. False: nothing may be shared.
  Future<bool> ensurePulled() async {
    if (pulled) return true;
    if (_account() == null) {
      await markPulled();
      return pulled;
    }
    final p = pull;
    if (p == null || !await p()) return false;
    return pulled;
  }

  /// After an area was made for a share, the list goes into the backup before the share goes
  /// out (ADR 0032, point 12). False: it could not be sent, so nothing may be shared.
  Future<bool> sendIfChanged() async {
    if (!_unsent || _account() == null) return true;
    final p = pull;
    if (p == null || !await p()) return false;
    _unsent = false;
    return true;
  }

  /// The circles to share [item] with, once the list is pulled and every change it makes for
  /// them is backed up (ADR 0032, point 12). Asked again after each backup run, which can bring
  /// another phone's changes and reload the list, until asking makes nothing new to send (second
  /// review, M2 and M3). Null: nothing may be shared now.
  Future<PlaceCircles?> circlesToShare(
    String item,
    List<(double, double)> track, {
    String use = 'app',
    double? minM,
  }) async {
    if (!await ensurePulled() || !await ready()) return null;
    for (var i = 0; i < 3; i++) {
      final c = await circlesFor(item, track, use: use, minM: minM);
      if (c == null) return null;
      // Signed out there is no backup to send to.
      if (!_unsent || _account() == null) return c;
      if (!await sendIfChanged()) return null;
    }
    return null;
  }

  /// The list was pulled (a sync run, or there is nothing to pull): provisional areas settle,
  /// later ends are pinned, and every circle is asked for again.
  Future<void> markPulled() async {
    try {
      await _backend.placesStep('places_pulled');
      _pulled = true;
      _pulledFor = _account();
    } on BackendError catch (e) {
      AppLog.add('places', e);
    }
    await _reload();
  }

  /// Loads the places once and says whether they are known. Every share waits for this and
  /// shares nothing when it is false (fail closed): before the places are read, the lists above
  /// are empty, and a share made then would show the places they hide.
  Future<bool> ready() {
    if (loaded) return Future.value(true);
    return _ready ??= load().then((_) {
      if (!loaded) _ready = null;
      return loaded;
    });
  }

  Future<void> load() async {
    try {
      final p = await _backend.prefsGet();
      endsM = double.tryParse(p[_endsKey] ?? '') ?? defaultEndsM;
      final list = await _backend.placesStep('places_list');
      final live = await _backend.placesStep('places_live_circles');
      final z = list['zones'], a = list['areas'];
      final lc = _parseCircles(live['circles']);
      if (z is! List || a is! List || lc == null) {
        throw BackendError(
          'Something went wrong. Try again.',
          detail: 'bad_places',
        );
      }
      final zs = [for (final j in z) PrivacyZone.fromJson(j)];
      final as = [for (final j in a) PlaceArea.fromJson(j)];
      if (zs.contains(null) || as.contains(null)) {
        throw BackendError(
          'Something went wrong. Try again.',
          detail: 'bad_places',
        );
      }
      zones = zs.cast<PrivacyZone>();
      areas = as.cast<PlaceArea>();
      liveCircles = lc;
      loaded = true;
      notifyListeners();
    } on BackendError catch (e) {
      loaded = false;
      AppLog.add('privacy zones', e);
    }
  }

  /// Everything known may be out of date: asked for again.
  Future<void> _reload() async {
    _circles.clear();
    await load();
  }

  /// Adds a zone around your pin. The core saves its centre moved a little at random.
  Future<PrivacyZone> add(
    double pinLat,
    double pinLon,
    double radiusM, {
    String name = '',
  }) async {
    final r = await _backend.placesStep('places_add_zone', {
      'pin': [pinLat, pinLon],
      'r': radiusM.clamp(zoneMinM, zoneMaxM),
      'name': name,
    });
    _unsent = true;
    await _reload();
    final id = r['id'];
    return zones.firstWhere(
      (z) => z.id == id,
      orElse: () => throw BackendError(
        'Something went wrong. Try again.',
        detail: 'bad_places',
      ),
    );
  }

  /// Changes a zone's size or name. Its centre stays where it was saved.
  Future<void> update(PrivacyZone z, {double? radiusM, String? name}) async {
    await _backend.placesStep('places_update_zone', {
      'id': z.id,
      'r': (radiusM ?? z.radiusM).clamp(zoneMinM, zoneMaxM),
      'name': name ?? z.name,
    });
    _unsent = true;
    await _reload();
  }

  /// Removes a zone. Routes already shared from inside it keep their circle (it stays as an area
  /// while one is pinned to it).
  Future<void> remove(PrivacyZone z) async {
    await _backend.placesStep('places_remove_zone', {'id': z.id});
    _unsent = true;
    await _reload();
  }

  /// Forgets an area made for you. A later route from there gets a new one.
  Future<void> forget(PlaceArea a) async {
    await _backend.placesStep('places_forget', {'id': a.id});
    _unsent = true;
    await _reload();
  }

  Future<void> setEnds(double m) async {
    endsM = m;
    notifyListeners();
    await _backend.prefsSet(_endsKey, '$m');
    await _reload();
  }

  /// [track] as it may be shown or shared, for [item]. Until its circles are known (see
  /// [readyFor]) nothing is shown; they are asked for, and listeners hear when they come.
  List<List<(double, double)>> apply(
    List<(double, double)> track,
    String item, {
    int maxPoints = 400,
  }) {
    // Before the places are read nothing is drawn (second review of ADR 0031, #4).
    if (!loaded || track.length < 2) return const [];
    final c = _circles[_key(item, track, 'app')];
    if (c == null) unawaited(circlesFor(item, track));
    return privateRoute(track, circles: c, maxPoints: maxPoints);
  }
}
