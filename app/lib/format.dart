import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'calories.dart';

import 'package:material_ui/material_ui.dart' show ThemeMode;

import 'design/wp_icons.dart' show WpIcons;
import 'design/wp_palette.dart' show WpAccent;
import 'live_fields.dart' show liveFieldOffered, liveFieldsFor;
import 'models.dart' show SportOptions, sportKeys;
import 'sport_def.dart';
import 'voice_cues.dart' show VoiceSettings;
import 'workout.dart' show Exercise;
import 'workout_controller.dart' show Routine;

/// User-visible settings shared across screens. Changes are saved on the phone through
/// [persist], which the app wires to the native preferences.
class Settings extends ChangeNotifier {
  /// Called with a key and value whenever a setting changes.
  void Function(String key, String value)? persist;

  bool _imperial = false;
  bool get imperial => _imperial;
  set imperial(bool v) {
    if (v == _imperial) return;
    _imperial = v;
    persist?.call('imperial', v ? '1' : '0');
    notifyListeners();
  }

  ThemeMode _theme = ThemeMode.system;
  ThemeMode get themeMode => _theme;
  set themeMode(ThemeMode v) {
    if (v == _theme) return;
    _theme = v;
    persist?.call('theme', v.name);
    notifyListeners();
  }

  /// The accent colour the whole app is built from (Settings, Appearance). Moss green until
  /// the person picks another.
  WpAccent _accent = WpAccent.moss;
  WpAccent get accent => _accent;
  set accent(WpAccent v) {
    if (v.name == _accent.name) return;
    _accent = v;
    persist?.call('accent', v.name);
    notifyListeners();
  }

  /// The home-screen icon in the accent colour instead of black on white (Settings,
  /// Appearance; ADR 0020). Off unless turned on.
  bool _iconAccent = false;
  bool get iconAccent => _iconAccent;
  set iconAccent(bool v) {
    if (v == _iconAccent) return;
    _iconAccent = v;
    persist?.call('iconaccent', v ? '1' : '0');
    notifyListeners();
  }

  /// Live share leaves out where you are inside your privacy zones (on unless turned off).
  bool _liveHidesZones = true;
  bool get liveHidesZones => _liveHidesZones;
  set liveHidesZones(bool v) {
    if (v == _liveHidesZones) return;
    _liveHidesZones = v;
    persist?.call('live.zones', v ? '1' : '0');
    notifyListeners();
  }

  /// About you, for the calorie estimate (calories.dart). Nothing is set until you set it.
  BodyInfo _body = const BodyInfo();
  BodyInfo get body => _body;
  set body(BodyInfo b) {
    _body = b;
    persist?.call('body.weight', b.weightKg?.toStringAsFixed(1) ?? '');
    persist?.call('body.born', b.birthYear?.toString() ?? '');
    persist?.call('body.sex', b.sex?.name ?? '');
    persist?.call('body.maxhr', b.maxHr?.toString() ?? '');
    persist?.call('body.resthr', b.restingHr?.toString() ?? '');
    notifyListeners();
  }

  /// How many activities make a week count toward your streak: 2 to 5, three by default.
  int _streakTarget = 3;
  int get streakTarget => _streakTarget;
  set streakTarget(int v) {
    if (v == _streakTarget || v < 2 || v > 5) return;
    _streakTarget = v;
    persist?.call('streaktarget', '$v');
    notifyListeners();
  }

  /// The sports shown on your profile, in your order, or null to pick them from your log (the
  /// three you do most). Kept on this phone only; never sent.
  List<String>? _profileSports;
  List<String>? get profileSports => _profileSports;
  set profileSports(List<String>? v) {
    final clean = v == null ? null : cleanProfileSports(v);
    final next = clean == null || clean.isEmpty ? null : clean;
    if (_sameList(next, _profileSports)) return;
    _profileSports = next;
    persist?.call('profile.sports', next?.join(',') ?? '');
    notifyListeners();
  }

  static bool _sameList(List<String>? a, List<String>? b) {
    if (a == null || b == null) return a == b;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// The first day of the week (a DateTime.weekday), or null to follow the phone's region
  /// (weeks.dart; ADR 0014, decision 41).
  int? _weekStart;
  int? get weekStart => _weekStart;
  set weekStart(int? v) {
    if (v == _weekStart || (v != null && (v < 1 || v > 7))) return;
    _weekStart = v;
    persist?.call('weekstart', v == null ? '' : '$v');
    notifyListeners();
  }

  /// The streak length last celebrated on Progress, so the growing-flame moment plays once per
  /// new week (WpStreakFlame). Not shown anywhere; no listeners are told.
  int _streakSeen = 0;
  int get streakSeen => _streakSeen;
  set streakSeen(int v) {
    if (v == _streakSeen || v < 0) return;
    _streakSeen = v;
    persist?.call('streakseen', '$v');
  }

  /// Sport icons: the sport's gear (false, the default) or stick figures (true).
  bool _figureSports = false;
  bool get figureSports => _figureSports;
  set figureSports(bool v) {
    if (v == _figureSports) return;
    _figureSports = v;
    WpIcons.figureSports = v;
    persist?.call('sporticons', v ? 'figure' : 'gear');
    notifyListeners();
  }

  /// Maps for the places you go are downloaded from your server by themselves. On by default.
  bool _autoMaps = true;
  bool get autoMaps => _autoMaps;
  set autoMaps(bool v) {
    if (v == _autoMaps) return;
    _autoMaps = v;
    persist?.call('automaps', v ? '1' : '0');
    notifyListeners();
  }

  /// Automatic map downloads wait for Wi-Fi (or any connection that is not metered). On by default.
  bool _mapsWifiOnly = true;
  bool get mapsWifiOnly => _mapsWifiOnly;
  set mapsWifiOnly(bool v) {
    if (v == _mapsWifiOnly) return;
    _mapsWifiOnly = v;
    persist?.call('mapswifi', v ? '1' : '0');
    notifyListeners();
  }

  /// Most space the automatic maps may take, in megabytes (decimal). 2 GB by default.
  static const mapsLimits = [500, 1000, 2000, 5000, 10000];
  int _mapsLimitMb = 2000;
  int get mapsLimitMb => _mapsLimitMb;
  set mapsLimitMb(int v) {
    if (v == _mapsLimitMb || !mapsLimits.contains(v)) return;
    _mapsLimitMb = v;
    persist?.call('mapslimit', '$v');
    notifyListeners();
  }

  /// The map shown: 0 Standard, 1 Terrain (topographic), 2 Satellite.
  int _mapLayer = 0;
  int get mapLayer => _mapLayer;
  set mapLayer(int v) {
    if (v == _mapLayer || v < 0 || v > 2) return;
    _mapLayer = v;
    persist?.call('maplayer', '$v');
    notifyListeners();
  }

  /// Bigger controls on the Record screen, for gloved or sweaty hands.
  bool _glove = false;
  bool get gloveMode => _glove;
  set gloveMode(bool v) {
    if (v == _glove) return;
    _glove = v;
    persist?.call('glove', v ? '1' : '0');
    notifyListeners();
  }

  /// Heart rate in activities shared with everyone: null until asked (it is then left out), true
  /// to show it, false to leave it out. Heart rate is health information, and a public activity
  /// can be seen by anyone (docs/health-data.md). Followers-only
  /// activities are locked and always keep it.
  bool? _hrPublic;
  bool? get heartRatePublic => _hrPublic;
  set heartRatePublic(bool? v) {
    if (v == _hrPublic) return;
    _hrPublic = v;
    persist?.call('hrpublic', v == null ? '' : (v ? '1' : '0'));
    notifyListeners();
  }

  /// Backing up health data (activities and their details) to the server: null until asked, when
  /// it stays on this phone; true or false once the member chose (GDPR article 9,
  /// docs/health-data.md). [healthBackupSent] is false until the server has
  /// the choice (sync_service.dart sends it at the start of the next backup).
  bool? _healthBackup;
  bool? get healthBackup => _healthBackup;
  set healthBackup(bool? v) {
    if (v == _healthBackup) return;
    _healthBackup = v;
    persist?.call('healthbackup', v == null ? '' : (v ? '1' : '0'));
    healthBackupSent = v == null;
    notifyListeners();
  }

  bool _healthBackupSent = true;
  bool get healthBackupSent => _healthBackupSent;
  set healthBackupSent(bool v) {
    if (v == _healthBackupSent) return;
    _healthBackupSent = v;
    persist?.call('healthbackupsent', v ? '1' : '0');
    notifyListeners();
  }

  /// Posts members marked sensitive: blurred until tapped (false, the default) or never shown.
  bool _hideSensitive = false;
  bool get hideSensitive => _hideSensitive;
  set hideSensitive(bool v) {
    if (v == _hideSensitive) return;
    _hideSensitive = v;
    persist?.call('hidesensitive', v ? '1' : '0');
    notifyListeners();
  }

  /// Touch feedback from the app (cheers, taps, switches). On by default; the phone's own
  /// setting still applies on top. [onHaptics] tells the design layer.
  bool _haptics = true;
  bool get haptics => _haptics;
  void Function(bool on)? onHaptics;
  set haptics(bool v) {
    if (v == _haptics) return;
    _haptics = v;
    onHaptics?.call(v);
    persist?.call('haptics', v ? '1' : '0');
    notifyListeners();
  }

  /// Sports in order of recent use, newest first (indexes into sportKeys). Record shows the
  /// first three; the rest are under Other sports. Starts as Run, Ride, Walk and the rest.
  List<int> _recent = const [0, 1, 2, 3, 4, 5, 6];
  List<int> get recentSports => _recent;

  /// Moves [sport] to the front of the recent list.
  void useSport(int sport) {
    if (_recent.isNotEmpty && _recent.first == sport) return;
    _recent = [sport, ..._recent.where((s) => s != sport)];
    persist?.call('recent', _recent.join(','));
    notifyListeners();
  }

  /// Starred sports (keys), shown first in the sports sheet. A long press stars or unstars.
  List<String> _favSports = const [];
  List<String> get favouriteSports => _favSports;
  void toggleFavouriteSport(String key) {
    final next = _favSports.contains(key)
        ? [..._favSports.where((k) => k != key)]
        : [..._favSports, key];
    _favSports = cleanSportKeys(next);
    persist?.call('favsports', _favSports.join(','));
    notifyListeners();
  }

  /// Routines and own exercises the first Stage 5 builds kept here, before they became sealed
  /// store items (StrengthItems). Read once at start, moved, then cleared.
  List<Routine> _routines = const [];
  List<Exercise> _ownExercises = const [];
  List<Routine> get legacyRoutines => _routines;
  List<Exercise> get legacyOwnExercises => _ownExercises;

  /// The session plan chosen for each sport (store ids), for yoga and the like.
  Map<int, String> _planFor = const {};
  String? sessionPlanFor(int sport) => _planFor[sport];

  void setSessionPlanFor(int sport, String? id) {
    final m = {..._planFor};
    if (id == null) {
      m.remove(sport);
    } else {
      m[sport] = id;
    }
    _planFor = m;
    persist?.call(
      'sessionplans',
      [for (final e in m.entries) '${e.key}:${e.value}'].join(','),
    );
    notifyListeners();
  }

  void clearLegacyStrength() {
    _routines = const [];
    _ownExercises = const [];
    persist?.call('routines', '');
    persist?.call('ownexercises', '');
  }

  /// What voice cues say and when (Settings, Voice cues).
  VoiceSettings _voice = const VoiceSettings();
  VoiceSettings get voice => _voice;
  set voice(VoiceSettings v) {
    if (v == _voice) return;
    _voice = v;
    persist?.call('voice', v.encode());
    notifyListeners();
  }

  /// Each sport's Options (auto-pause, countdown, sound cues), by sport index.
  final Map<int, SportOptions> _options = {};
  SportOptions optionsFor(int sport) {
    final def = sportByCode(sport);
    var o =
        _options[sport] ??
        SportOptions(autoPause: def.autoPause, fields: liveFieldsFor(def));
    // Until their numbers are chosen, sports show what suits them (rides speed, a gym session
    // time and heart rate), not the running defaults.
    if (listEquals(o.fields, const SportOptions().fields)) {
      o = o.copyWith(fields: liveFieldsFor(def));
    }
    // Auto-pause needs movement to measure: never on for a sport that measures none (a gym,
    // a court), or a session would pause itself.
    if (!def.showsDistance && o.autoPause) o = o.copyWith(autoPause: false);
    // Tiles that need a distance never show for a sport that measures none, nor floors away
    // from a stair climber (an older saved choice included); if too few are left, the sport's
    // own start.
    if (o.fields.any((f) => !liveFieldOffered(def, f))) {
      final kept = [
        for (final f in o.fields)
          if (liveFieldOffered(def, f)) f,
      ];
      o = o.copyWith(fields: kept.length >= 2 ? kept : liveFieldsFor(def));
    }
    // Indoors follows the sport where it has no choice: a gym or court session never uses GPS
    // (found on the tablet 2026-11-12: Strength started a GPS recording), a GPS-only sport
    // always does.
    if (def.indoorOnly && !o.indoor) o = o.copyWith(indoor: true);
    if (def.records == 'gps' && o.indoor) o = o.copyWith(indoor: false);
    return o;
  }

  void setOptions(int sport, SportOptions o) {
    if (optionsFor(sport) == o) return;
    _options[sport] = o;
    persist?.call('opt.$sport', o.encode());
    notifyListeners();
  }

  /// The kinds of news that can show as a phone notification while Waypoint is closed, and
  /// their words in You, Notifications. All are on until turned off.
  static const notifyKinds = [
    ('cheers', 'Cheers'),
    ('comments', 'Comments'),
    ('follows', 'New followers and requests'),
    ('clubs', 'Clubs'),
    ('events', 'Event answers'),
    ('messages', 'Messages'),
  ];
  final Map<String, bool> _notify = {};
  bool notifyOn(String kind) => _notify[kind] ?? true;
  void setNotify(String kind, bool on) {
    if (notifyOn(kind) == on) return;
    _notify[kind] = on;
    persist?.call('notify.$kind', on ? '1' : '0');
    notifyListeners();
  }

  /// Loads saved values without writing them back.
  void restore(Map<String, String> saved) {
    _options.clear();
    for (final e in saved.entries) {
      final sport = e.key.startsWith('opt.')
          ? int.tryParse(e.key.substring(4))
          : null;
      // Every sport in the table (Other and the sports from 8 up included).
      if (sport != null && sport >= 0 && sport < sportKeys.length) {
        _options[sport] = SportOptions.decode(e.value);
      }
    }
    final parsed = (saved['recent'] ?? '')
        .split(',')
        .map(int.tryParse)
        .whereType<int>()
        .where((s) => s >= 0 && s < sportKeys.length)
        .toSet()
        .toList();
    _recent = [
      ...parsed,
      for (var i = 0; i <= 6; i++)
        if (!parsed.contains(i)) i,
    ];
    _favSports = cleanSportKeys((saved['favsports'] ?? '').split(','));
    _routines = _decodeList(saved['routines'], Routine.fromJson);
    _planFor = {
      for (final pair in (saved['sessionplans'] ?? '').split(','))
        if (pair.split(':').length == 2 &&
            int.tryParse(pair.split(':')[0]) != null &&
            RegExp(r'^[0-9a-f]{32}$').hasMatch(pair.split(':')[1]))
          int.parse(pair.split(':')[0]): pair.split(':')[1],
    };
    _ownExercises = _decodeList(saved['ownexercises'], Exercise.fromJson);
    _imperial = saved['imperial'] == '1';
    _glove = saved['glove'] == '1';
    _healthBackup = switch (saved['healthbackup']) {
      '1' => true,
      '0' => false,
      _ => null,
    };
    _healthBackupSent = saved['healthbackupsent'] != '0';
    _hrPublic = switch (saved['hrpublic']) {
      '1' => true,
      '0' => false,
      _ => null,
    };
    _voice = VoiceSettings.decode(saved['voice']);
    _mapLayer = (int.tryParse(saved['maplayer'] ?? '') ?? 0).clamp(0, 2);
    _autoMaps = saved['automaps'] != '0';
    _mapsWifiOnly = saved['mapswifi'] != '0';
    final limit = int.tryParse(saved['mapslimit'] ?? '');
    _mapsLimitMb = mapsLimits.contains(limit) ? limit! : 2000;
    _haptics = saved['haptics'] != '0';
    _hideSensitive = saved['hidesensitive'] == '1';
    for (final (k, _) in notifyKinds) {
      _notify[k] = saved['notify.$k'] != '0';
    }
    onHaptics?.call(_haptics);
    _accent = WpAccent.byName(saved['accent']);
    _iconAccent = saved['iconaccent'] == '1';
    _figureSports = saved['sporticons'] == 'figure';
    _liveHidesZones = saved['live.zones'] != '0';
    final kg = double.tryParse(saved['body.weight'] ?? '');
    final born = int.tryParse(saved['body.born'] ?? '');
    final maxHr = int.tryParse(saved['body.maxhr'] ?? '');
    final restHr = int.tryParse(saved['body.resthr'] ?? '');
    _body = BodyInfo(
      restingHr: restHr != null && restHr >= 30 && restHr <= 110
          ? restHr
          : null,
      maxHr: maxHr != null && maxHr >= 120 && maxHr <= 230 ? maxHr : null,
      weightKg: kg != null && kg >= 20 && kg <= 300 ? kg : null,
      birthYear: born != null && born >= 1900 && born <= DateTime.now().year
          ? born
          : null,
      sex: switch (saved['body.sex']) {
        'female' => BodySex.female,
        'male' => BodySex.male,
        _ => null,
      },
    );
    _streakSeen = int.tryParse(saved['streakseen'] ?? '') ?? 0;
    final ws = int.tryParse(saved['weekstart'] ?? '');
    _weekStart = ws != null && ws >= 1 && ws <= 7 ? ws : null;
    final chosen = cleanProfileSports(
      (saved['profile.sports'] ?? '').split(','),
    );
    _profileSports = chosen.isEmpty ? null : chosen;
    final target = int.tryParse(saved['streaktarget'] ?? '');
    _streakTarget = target != null && target >= 2 && target <= 5 ? target : 3;
    WpIcons.figureSports = _figureSports;
    _theme = ThemeMode.values.firstWhere(
      (m) => m.name == saved['theme'],
      orElse: () => ThemeMode.system,
    );
    notifyListeners();
  }
}

/// At most this many sports on a profile (two rows of the You header's grid).
const maxProfileSports = 6;

/// A saved JSON list, read item by item; anything unreadable is left out, never fatal.
List<T> _decodeList<T>(String? raw, T Function(Map<String, dynamic>) read) {
  if (raw == null || raw.isEmpty) return const [];
  try {
    return [
      for (final x in jsonDecode(raw) as List)
        if (x is Map) read(x.cast<String, dynamic>()),
    ];
  } catch (_) {
    return const [];
  }
}

/// Known sport keys only, each once, in the order given.
List<String> cleanSportKeys(Iterable<String> keys) {
  final out = <String>[];
  for (final k in keys) {
    final key = k.trim();
    if (sportKeys.contains(key) && !out.contains(key)) out.add(key);
  }
  return out;
}

/// Known sports only, each once, at most [maxProfileSports], in the order given.
List<String> cleanProfileSports(Iterable<String> keys) {
  final out = <String>[];
  for (final k in keys) {
    final key = k.trim();
    if (sportKeys.contains(key) && !out.contains(key)) out.add(key);
    if (out.length == maxProfileSports) break;
  }
  return out;
}

const _kmPerMile = 1.609344;
const _ftPerM = 3.280839895;

String two(int n) => n.toString().padLeft(2, '0');

/// 1:02:03 or 12:03.
String clock(num seconds) {
  final s = seconds.isFinite ? seconds.round().clamp(0, 99 * 3600 + 3599) : 0;
  final h = s ~/ 3600, m = (s ~/ 60) % 60, sec = s % 60;
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
}

String distance(double meters, bool imperial) {
  final v = imperial ? meters / 1000 / _kmPerMile : meters / 1000;
  return '${v.toStringAsFixed(2)} ${imperial ? 'mi' : 'km'}';
}

String distanceUnit(bool imperial) => imperial ? 'mi' : 'km';

/// A short length such as a privacy zone: "200 m", or for miles users "660 ft" (to 10 ft).
String shortLength(double meters, bool imperial) => imperial
    ? '${((meters * _ftPerM) / 10).round() * 10} ft'
    : '${meters.round()} m';

String elevation(double meters, bool imperial) =>
    imperial ? '${(meters * _ftPerM).round()} ft' : '${meters.round()} m';

/// Pace as min:sec per km or mile, "--:--" when there is no movement.
String pace(double distM, double seconds, bool imperial) {
  if (distM < 1 || seconds <= 0) return '--:--';
  final perUnit = seconds / (distM / 1000 / (imperial ? _kmPerMile : 1));
  return '${clock(perUnit)} /${distanceUnit(imperial)}';
}

/// A pace without a padded first minute: "9:20", not "09:20" ("10:05" stays as it is).
String shortPace(String p) =>
    RegExp(r'^0[0-9]:').hasMatch(p) ? p.substring(1) : p;

String paceFromSpeed(double ms, bool imperial) {
  if (ms < 0.1) return '--:--';
  return clock((imperial ? _kmPerMile : 1) * 1000 / ms);
}

String speed(double distM, double seconds, bool imperial) {
  if (seconds <= 0) return '0.0 ${imperial ? 'mph' : 'km/h'}';
  final v = distM / seconds * 3.6 / (imperial ? _kmPerMile : 1);
  return '${v.toStringAsFixed(1)} ${imperial ? 'mph' : 'km/h'}';
}

String speedValue(double ms, bool imperial) =>
    (ms * 3.6 / (imperial ? _kmPerMile : 1)).toStringAsFixed(1);

String dateTime(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${months[d.month - 1]} ${d.day}, ${d.year}, ${clockTime(d)}';
}

/// The time of day as the phone shows it: "16:36" with a 24-hour clock, "4:36 PM" otherwise
/// (the same choice the screens with a context make through MaterialLocalizations).
String clockTime(DateTime d) {
  if (PlatformDispatcher.instance.alwaysUse24HourFormat) {
    return '${two(d.hour)}:${two(d.minute)}';
  }
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  return '$h:${two(d.minute)} ${d.hour < 12 ? 'AM' : 'PM'}';
}

/// Plain-language explanation for each data-quality flag from the core.
String qualityText(String flag) => switch (flag) {
  'gps_gap' => 'GPS signal was lost for more than 30 seconds. Distance and time during the gap are not counted.',
  'gps_jump' => 'The track jumps faster than is physically possible for this sport. Records are not offered.',
  'time_order' => 'Some timestamps are out of order.',
  'too_few_points' => 'Too few samples to calculate anything useful.',
  _ => flag,
};

String distanceSourceText(String source) => switch (source) {
  'gps' => 'Distance from GPS',
  'device' => 'Distance reported by the device or sensor',
  'manual' => 'Distance typed in by hand',
  _ => 'No distance recorded',
};

const _monthNames = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

String monthName(int month) => _monthNames[(month - 1).clamp(0, 11)];

/// "Jan 5" from "2026-01-05".
String shortDate(String iso) {
  final p = iso.split('-');
  if (p.length != 3) return iso;
  final m = int.tryParse(p[1]) ?? 1;
  return '${monthName(m).substring(0, 3)} ${int.tryParse(p[2]) ?? 1}';
}

/// A readable name for a period total: "Week of Jan 5", "January 2026" or "2026".
String periodLabel(
  String period,
  String key,
  String startDate,
) => switch (period) {
  'week' => 'Week of ${shortDate(startDate)}',
  'month' =>
    '${monthName(int.tryParse(key.split('-').last) ?? 1)} ${key.split('-').first}',
  _ => key,
};

String dateOnly(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${monthName(d.month).substring(0, 3)} ${d.day}, ${d.year}';
}

/// "Morning run", "Afternoon ride": the part of the day (local time) plus the sport. The
/// Android recorder names saved recordings the same way.
String defaultActivityName(int startMs, String sportLabel) {
  final h = DateTime.fromMillisecondsSinceEpoch(startMs).hour;
  final part = h >= 5 && h <= 11
      ? 'Morning'
      : h >= 12 && h <= 16
      ? 'Afternoon'
      : h >= 17 && h <= 20
      ? 'Evening'
      : 'Night';
  return '$part ${sportLabel.toLowerCase()}';
}

/// Whole calendar days from [from]'s date to [to]'s date. Counted on dates, not hours, so a day
/// with a clock change (23 or 25 hours long) still counts as one.
int calendarDays(DateTime from, DateTime to) => DateTime.utc(
  to.year,
  to.month,
  to.day,
).difference(DateTime.utc(from.year, from.month, from.day)).inDays;
