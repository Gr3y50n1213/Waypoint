import 'sports_data.dart';

/// One sport (ADR 0026). The rows live in `sports_data.dart`, generated from the core's table
/// (`core/src/sports.rs`) so the app and the core never disagree.
class SportDef {
  const SportDef({
    required this.code,
    required this.key,
    required this.name,
    required this.group,
    required this.groupName,
    required this.icon,
    required this.records,
    required this.main,
    required this.distance,
    required this.climb,
    required this.downhill,
    required this.autoPause,
    required this.jumpMs,
    required this.calories,
    required this.calorieSource,
    required this.hrCalories,
    required this.load,
    required this.bests,
    required this.segments,
    required this.variants,
    required this.healthConnect,
    required this.aliases,
  });

  /// Stable number (0 to 7 the launch sports, then the rest). Settings are saved by it.
  final int code;
  final String key;
  final String name;
  final String group;
  final String groupName;

  /// The `WpIcons` name of its gear icon.
  final String icon;

  /// 'gps', 'indoor' or 'either' (an Indoors switch).
  final String records;

  /// 'pace', 'pace500', 'pace100', 'speed' or 'time'.
  final String main;

  /// 'gps', 'machine', 'court' (GPS cannot measure a court honestly) or 'none'.
  final String distance;
  final bool climb;
  final bool downhill;
  final bool autoPause;
  final double jumpMs;
  final SportCalories calories;
  final String calorieSource;

  /// The heart-rate calorie formula applies (steady aerobic sports only).
  final bool hrCalories;

  /// Training Load per minute when nothing was measured.
  final double load;
  final bool bests;
  final bool segments;
  final List<SportVariant> variants;
  final String healthConnect;
  final List<String> aliases;

  /// Distance is measured and shown (not on a court or in a gym).
  bool get showsDistance => distance == 'gps' || distance == 'machine';

  /// Records with GPS outdoors.
  bool get usesGps => records != 'indoor';

  bool get indoorOnly => records == 'indoor';

  SportVariant? variant(String key) {
    for (final v in variants) {
      if (v.key == key) return v;
    }
    return null;
  }

  /// Whether a search matches its name, key or other words.
  bool matches(String query) {
    final q = _squash(query);
    if (q.isEmpty) return true;
    if (_squash(name).contains(q) || _squash(key).contains(q)) return true;
    return aliases.any((a) => _squash(a).contains(q));
  }
}

String _squash(String s) => s.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');

class SportVariant {
  const SportVariant({
    required this.key,
    required this.name,
    required this.indoor,
    this.met,
  });
  final String key;
  final String name;
  final bool indoor;

  /// Overrides the sport's calorie value for this variant.
  final double? met;
}

/// How calories are estimated without usable heart rate (docs/metrics.md, plan section 3a).
class SportCalories {
  const SportCalories.met(double this.metValue)
    : kind = 'met',
      bands = const [],
      top = null,
      indoor = null;
  const SportCalories.bySpeed(
    this.bands, {
    required double this.top,
    required double this.indoor,
  }) : kind = 'met_by_speed',
       metValue = null;
  const SportCalories.formula(this.kind)
    : metValue = null,
      bands = const [],
      top = null,
      indoor = null;

  /// 'met', 'met_by_speed', 'acsm_run', 'acsm_walk', 'ride', 'swim' or 'heart_rate_only'.
  final String kind;
  final double? metValue;

  /// (upper bound in km/h, MET), in order.
  final List<(double, double)> bands;
  final double? top;
  final double? indoor;

  /// The MET for an average speed in km/h (null: no speed, as indoors).
  double? metAt(double? kmh) {
    switch (kind) {
      case 'met':
        return metValue;
      case 'met_by_speed':
        if (kmh == null || kmh <= 0) return indoor;
        for (final (upper, met) in bands) {
          if (kmh < upper) return met;
        }
        return top;
      default:
        return null;
    }
  }
}

/// Every sport, by number.
List<SportDef> get allSports => sportDefs;

/// One line under the Indoors switch, or on Record for a sport that is always indoors: where
/// the distance comes from, or plainly that there is none.
String indoorNote(SportDef d) => switch (d.key) {
  'ride' => 'Distance and speed from a smart trainer or a wheel sensor. Pair one under Sensor.',
  'run' || 'walk' || 'hike' => 'Distance from a smart treadmill or a footpod, or else from your steps. Pair one under Sensor.',
  'wheelchair' => 'Distance from a wheel sensor if you pair one under Sensor; without one, time and heart rate.',
  'indoor_rower' || 'elliptical' => 'Distance from the machine if it connects over Bluetooth; without it, time and heart rate.',
  'swim' =>
    'A pool swim is added after you swim: phones cannot count laps in a pool.',
  _ when !d.showsDistance =>
    'Time and heart rate. No distance: it cannot be measured honestly here.',
  _ => 'Time and heart rate indoors; no GPS is used.',
};

/// The Bluetooth sources a sport's indoor distance may come from (the recording service
/// takes the first that is sending). None where distance is not measured (a court, a gym, a
/// pool, yoga): a treadmill paired nearby never puts distance on a strength workout. Walking,
/// running and hiking also use the phone's steps when nothing is paired (in the service).
List<String> indoorSources(SportDef d) {
  if (!d.showsDistance) return const [];
  return switch (d.key) {
    'run' || 'walk' || 'hike' => const ['treadmill', 'footpod'],
    'ride' => const ['bike', 'cadence_speed'],
    'wheelchair' => const ['cadence_speed'],
    'indoor_rower' => const ['rower'],
    'elliptical' => const ['cross_trainer'],
    'other' => const ['treadmill', 'bike', 'footpod', 'cadence_speed'],
    _ => const [],
  };
}

/// The sport with this number; Other for one this version does not know.
SportDef sportByCode(int code) =>
    code >= 0 && code < sportDefs.length ? sportDefs[code] : sportDefs[7];

/// The sport with this key; Other for one this version does not know.
SportDef sportByKey(String key) {
  for (final d in sportDefs) {
    if (d.key == key) return d;
  }
  return sportDefs[7];
}

/// The groups in the order the sports sheet shows them, each with its sports.
List<(String, List<SportDef>)> get sportGroups {
  final out = <(String, List<SportDef>)>[];
  for (final d in sportDefs) {
    final i = out.indexWhere((g) => g.$1 == d.groupName);
    if (i < 0) {
      out.add((d.groupName, [d]));
    } else {
      out[i].$2.add(d);
    }
  }
  // Other comes last, after every named group.
  final other = out.indexWhere((g) => g.$1 == 'Other');
  if (other >= 0) out.add(out.removeAt(other));
  return out;
}
