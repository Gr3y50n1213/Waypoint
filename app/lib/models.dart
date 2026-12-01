// Data shapes returned by the Rust core (see core/src/summary.rs and live.rs).
import 'interval_plan.dart';
import 'sports_data.dart';
import 'workout.dart';

class Split {
  const Split(this.index, this.distanceM, this.timeS);
  final int index;
  final double distanceM;
  final double timeS;

  factory Split.fromJson(Map<String, dynamic> j) => Split(
    j['index'] as int,
    (j['distance_m'] as num).toDouble(),
    (j['time_s'] as num).toDouble(),
  );
}

/// One lap of a loop course. Only present when the track clearly shows loops.
class LapEntry {
  const LapEntry(
    this.index,
    this.distanceM,
    this.timeS, {
    this.complete = true,
  });
  final int index;
  final double distanceM;
  final double timeS;

  /// False for the leftover after the last return to the start.
  final bool complete;

  factory LapEntry.fromJson(Map<String, dynamic> j) => LapEntry(
    j['index'] as int,
    (j['distance_m'] as num).toDouble(),
    (j['time_s'] as num).toDouble(),
    complete: j['complete'] != false,
  );
}

class RecordEntry {
  const RecordEntry(this.label, this.timeS);
  final String label;
  final double timeS;

  factory RecordEntry.fromJson(Map<String, dynamic> j) =>
      RecordEntry(j['label'] as String, (j['time_s'] as num).toDouble());
}

class Charts {
  const Charts({
    this.elapsedS = const [],
    this.distanceM = const [],
    this.elevationM = const [],
    this.hrBpm = const [],
    this.powerW = const [],
    this.speedMs = const [],
  });
  final List<double> elapsedS;
  final List<double> distanceM;
  final List<double?> elevationM;
  final List<double?> hrBpm;
  final List<double?> powerW;
  final List<double> speedMs;

  bool get isEmpty => elapsedS.isEmpty;

  static List<double?> _opt(dynamic v) =>
      (v as List? ?? const []).map((e) => (e as num?)?.toDouble()).toList();

  factory Charts.fromJson(Map<String, dynamic>? j) {
    if (j == null) return const Charts();
    return Charts(
      elapsedS: (j['elapsed_s'] as List? ?? const [])
          .map((e) => (e as num).toDouble())
          .toList(),
      distanceM: (j['distance_m'] as List? ?? const [])
          .map((e) => (e as num).toDouble())
          .toList(),
      elevationM: _opt(j['elevation_m']),
      hrBpm: _opt(j['hr_bpm']),
      powerW: _opt(j['power_w']),
      speedMs: (j['speed_ms'] as List? ?? const [])
          .map((e) => (e as num).toDouble())
          .toList(),
    );
  }
}

class ActivitySummary {
  const ActivitySummary({
    required this.name,
    required this.sport,
    required this.startMs,
    required this.pointCount,
    required this.distanceM,
    required this.elapsedS,
    required this.movingS,
    required this.elevationGainM,
    required this.elevationLossM,
    required this.avgHr,
    required this.maxHr,
    this.peakHr,
    this.hrSeconds = const [],
    required this.avgPower,
    this.avgCadence,
    required this.distanceSource,
    required this.splitsKm,
    this.splitsMi = const [],
    this.laps = const [],
    required this.records,
    required this.quality,
    required this.track,
    required this.charts,
    this.manual = false,
    this.notes = '',
    this.source = '',
    this.joined = const [],
    this.effort,
    this.workout,
    this.pool,
    this.variant = '',
    this.volumeKg = 0,
    this.setsDone = 0,
  });

  final String name;
  final String sport;
  final int startMs;
  final int pointCount;
  final double distanceM;
  final double elapsedS;
  final double movingS;
  final double elevationGainM;
  final double elevationLossM;
  final double? avgHr;
  final int? maxHr;

  /// The highest heart rate held for 30 seconds (core stats.rs peak_hr_30s); one glitch reading
  /// cannot raise it, so it is the one used to estimate your maximum.
  final int? peakHr;

  /// Seconds in each 5 bpm band from 60 bpm (core stats.rs hr_seconds), for training load.
  final List<double> hrSeconds;
  final double? avgPower;

  /// Average cadence as stored (strides a minute on foot; see cadenceShown).
  final double? avgCadence;
  final String distanceSource;
  final List<Split> splitsKm;

  /// Every mile, for miles users (empty from an older core).
  final List<Split> splitsMi;

  /// The splits to show: miles for miles users when there are any, else kilometres.
  List<Split> splitsFor(bool imperial) =>
      imperial && splitsMi.isNotEmpty ? splitsMi : splitsKm;

  /// Laps of a loop course; empty when the track is not obviously laps.
  final List<LapEntry> laps;
  final List<RecordEntry> records;
  final List<String> quality;
  final List<(double, double)> track;
  final Charts charts;

  /// Typed in by hand: no sensor data, so no records, splits or charts.
  final bool manual;
  final String notes;

  /// The app it was imported from ("Samsung Health"), or '' when recorded or entered here.
  final String source;

  /// Where copies of this same workout came from that were joined into it ("Health Connect").
  final List<String> joined;

  /// How hard it felt, 1 (very easy) to 10 (maximal), if you said (Borg CR-10).
  final int? effort;

  /// A strength workout's exercises and sets (Stage 5), with its volume (kg, ticked non-warm-up
  /// sets) and sets done; null for other sports.
  final WorkoutLog? workout;
  final double volumeKg;
  final int setsDone;

  /// A pool swim's pool, laps and stroke (Stage 5); null otherwise.
  final PoolSwim? pool;

  /// The sport's kind ("pool", "trail", "treadmill"); empty for none.
  final String variant;

  ActivitySummary copyWith({
    List<LapEntry>? laps,
    String? name,
    String? notes,
    String? sport,
    double? elapsedS,
    double? movingS,
    // How hard it felt; 0 clears it.
    int? effort,
    String? variant,
  }) => ActivitySummary(
    name: name ?? this.name,
    sport: sport ?? this.sport,
    startMs: startMs,
    pointCount: pointCount,
    distanceM: distanceM,
    elapsedS: elapsedS ?? this.elapsedS,
    movingS: movingS ?? this.movingS,
    elevationGainM: elevationGainM,
    elevationLossM: elevationLossM,
    avgHr: avgHr,
    maxHr: maxHr,
    peakHr: peakHr,
    hrSeconds: hrSeconds,
    avgPower: avgPower,
    avgCadence: avgCadence,
    distanceSource: distanceSource,
    splitsKm: splitsKm,
    splitsMi: splitsMi,
    laps: laps ?? this.laps,
    records: records,
    quality: quality,
    track: track,
    charts: charts,
    manual: manual,
    notes: notes ?? this.notes,
    source: source,
    joined: joined,
    effort: effort == null ? this.effort : (effort == 0 ? null : effort),
    workout: workout,
    volumeKg: volumeKg,
    setsDone: setsDone,
    pool: pool,
    variant: variant ?? this.variant,
  );

  /// Sports where pace (time per distance) is shown instead of speed.
  bool get usesPace => sport == 'run' || sport == 'walk' || sport == 'hike';

  factory ActivitySummary.fromJson(Map<String, dynamic> j) => ActivitySummary(
    name: j['name'] as String,
    sport: j['sport'] as String,
    startMs: j['start_ms'] as int,
    pointCount: j['point_count'] as int,
    // A number the core could not give (an older activity with "inf" in its file comes back as
    // null) reads as 0, so one bad activity never stops the Log loading.
    distanceM: (j['distance_m'] as num?)?.toDouble() ?? 0,
    elapsedS: (j['elapsed_s'] as num?)?.toDouble() ?? 0,
    movingS: (j['moving_s'] as num?)?.toDouble() ?? 0,
    elevationGainM: (j['elevation_gain_m'] as num?)?.toDouble() ?? 0,
    elevationLossM: (j['elevation_loss_m'] as num?)?.toDouble() ?? 0,
    avgHr: (j['avg_hr'] as num?)?.toDouble(),
    maxHr: (j['max_hr'] as num?)?.toInt(),
    peakHr: (j['peak_hr'] as num?)?.toInt(),
    hrSeconds: [
      for (final v in (j['hr_seconds'] as List? ?? const []))
        (v as num?)?.toDouble() ?? 0,
    ],
    avgPower: (j['avg_power'] as num?)?.toDouble(),
    avgCadence: (j['avg_cadence'] as num?)?.toDouble(),
    distanceSource: j['distance_source'] as String,
    splitsKm: (j['splits_km'] as List)
        .map((e) => Split.fromJson(e as Map<String, dynamic>))
        .toList(),
    splitsMi: ((j['splits_mi'] as List?) ?? const [])
        .map((e) => Split.fromJson(e as Map<String, dynamic>))
        .toList(),
    laps: ((j['laps'] as List?) ?? const [])
        .map((e) => LapEntry.fromJson(e as Map<String, dynamic>))
        .toList(),
    records: (j['records'] as List)
        .map((e) => RecordEntry.fromJson(e as Map<String, dynamic>))
        .toList(),
    quality: (j['quality'] as List).map((e) => e as String).toList(),
    track: (j['track'] as List)
        .map((e) => ((e as List)[0] as num, e[1] as num))
        .map((p) => (p.$1.toDouble(), p.$2.toDouble()))
        .toList(),
    charts: Charts.fromJson(j['charts'] as Map<String, dynamic>?),
    manual: j['manual'] == true,
    notes: (j['notes'] as String?) ?? '',
    source: (j['source'] as String?) ?? '',
    joined: (j['joined'] as List? ?? const []).cast<String>(),
    effort: (j['effort'] as num?)?.toInt(),
    workout: j['workout'] is Map
        ? WorkoutLog.fromJson((j['workout'] as Map).cast<String, dynamic>())
        : null,
    volumeKg: (j['volume_kg'] as num?)?.toDouble() ?? 0,
    setsDone: (j['sets_done'] as num?)?.toInt() ?? 0,
    pool: j['pool'] is Map
        ? PoolSwim.fromJson((j['pool'] as Map).cast<String, dynamic>())
        : null,
    variant: (j['variant'] as String?) ?? '',
  );
}

class LogItem {
  const LogItem(this.id, this.summary);
  final String id;
  final ActivitySummary summary;

  factory LogItem.fromJson(Map<String, dynamic> j) => LogItem(
    j['id'] as String,
    ActivitySummary.fromJson(j['summary'] as Map<String, dynamic>),
  );
}

enum RunState { moving, autoPaused, paused }

class LiveStatus {
  const LiveStatus({
    required this.state,
    required this.distanceM,
    required this.elapsedMs,
    required this.movingMs,
    required this.points,
    required this.laps,
    this.lastHr,
    this.lastLat,
    this.lastLon,
    this.interval,
    this.elevationGainM = 0,
    this.avgHr,
    this.lastCadence,
    this.avgCadence,
    this.lastPower,
    this.avgPower,
    this.speedMs,
    this.inclinePct,
    this.floors,
    this.distanceFrom,
    this.indoor = false,
    this.storageFull = false,
  });
  final RunState state;
  final double distanceM;
  final int elapsedMs;
  final int movingMs;
  final int points;
  final int laps;
  final int? lastHr;

  /// The last position recorded, for the live map.
  final double? lastLat;
  final double? lastLon;

  /// A running interval workout, when there is one.
  final LiveInterval? interval;

  /// Climb so far, counted as the saved activity will count it.
  final double elevationGainM;

  /// Average heart rate so far, as the saved activity will count it (for calories).
  final double? avgHr;

  /// Cadence now and on average, as stored: strides a minute on foot (see cadenceShown).
  final int? lastCadence;
  final double? avgCadence;

  /// Power now and on average (watts), from a power meter, trainer or treadmill.
  final int? lastPower;
  final double? avgPower;

  /// Indoors: the sensor's speed now (m/s), the treadmill's incline (%), and where distance
  /// comes from ("treadmill", "footpod", "bike", "cadence_speed", "steps"; null when nothing).
  final double? speedMs;
  final double? inclinePct;

  /// Floors climbed in this recording, from a stair climber that counts them.
  final int? floors;
  final String? distanceFrom;

  /// Recording indoors: no GPS, no map.
  final bool indoor;

  /// Storage is full: new points are not being written to the recording.
  final bool storageFull;

  factory LiveStatus.fromJson(Map<String, dynamic> j) => LiveStatus(
    state: switch (j['state']) {
      'paused' => RunState.paused,
      'auto_paused' => RunState.autoPaused,
      _ => RunState.moving,
    },
    distanceM: (j['distance_m'] as num).toDouble(),
    elapsedMs: (j['elapsed_ms'] as num).toInt(),
    movingMs: (j['moving_ms'] as num).toInt(),
    points: (j['points'] as num).toInt(),
    laps: (j['laps'] as num).toInt(),
    lastHr: (j['last_hr'] as num?)?.toInt(),
    lastLat: (j['last_lat'] as num?)?.toDouble(),
    lastLon: (j['last_lon'] as num?)?.toDouble(),
    interval: LiveInterval.fromJson(j['interval']),
    elevationGainM: (j['elevation_gain_m'] as num?)?.toDouble() ?? 0,
    avgHr: (j['avg_hr'] as num?)?.toDouble(),
    lastCadence: (j['last_cadence'] as num?)?.toInt(),
    avgCadence: (j['avg_cadence'] as num?)?.toDouble(),
    lastPower: (j['last_power'] as num?)?.toInt(),
    avgPower: (j['avg_power'] as num?)?.toDouble(),
    speedMs: (j['speed_ms'] as num?)?.toDouble(),
    inclinePct: (j['incline_pct'] as num?)?.toDouble(),
    floors: (j['floors'] as num?)?.toInt(),
    distanceFrom: j['distance_from'] as String?,
    indoor: j['indoor'] as bool? ?? false,
    storageFull: j['storage_full'] as bool? ?? false,
  );
}

/// An unfinished recording found on disk after the app or phone died.
class PendingRecovery {
  const PendingRecovery({
    required this.startMs,
    required this.points,
    required this.sport,
    required this.droppedBytes,
    this.indoor = false,
  });
  final int startMs;
  final int points;
  final int sport;
  final int droppedBytes;

  /// It was recording indoors (no GPS).
  final bool indoor;

  factory PendingRecovery.fromJson(Map<String, dynamic> j) => PendingRecovery(
    startMs: (j['start_ms'] as num).toInt(),
    points: (j['points'] as num).toInt(),
    sport: (j['sport'] as num).toInt(),
    droppedBytes: (j['dropped_bytes'] as num).toInt(),
    indoor: j['indoor'] as bool? ?? false,
  );
}

class PermissionState {
  const PermissionState({required this.location, required this.notifications});
  final bool location;
  final bool notifications;
}

/// Record's GPS tile: whether location is on and allowed, and how good the latest fix is (never
/// where it is).
class GpsState {
  const GpsState({
    required this.enabled,
    required this.permitted,
    this.accuracyM,
    this.ageMs,
  });
  final bool enabled;
  final bool permitted;
  final double? accuracyM;
  final int? ageMs;

  /// A fix from the last 10 seconds, good to 30 m: ready to start.
  bool get ready =>
      enabled &&
      permitted &&
      accuracyM != null &&
      accuracyM! <= 30 &&
      (ageMs ?? 1 << 30) <= 10000;

  /// "Location off", "Searching", "Ready, 5 m".
  String get words => !enabled
      ? 'Location off'
      : !permitted
      ? 'Not allowed'
      : ready
      ? 'Ready, ${accuracyM!.round()} m'
      : 'Searching';

  factory GpsState.fromJson(Map<String, dynamic> j) => GpsState(
    enabled: j['enabled'] == true,
    permitted: j['permitted'] == true,
    accuracyM: (j['accuracy_m'] as num?)?.toDouble(),
    ageMs: (j['age_ms'] as num?)?.toInt(),
  );
}

/// Every sport's name, by the core's sport number (ADR 0026; sports_data.dart).
final List<String> sportLabels = [for (final d in sportDefs) d.name];

/// Every sport's key, by the core's sport number. 'other' is number 7.
final List<String> sportKeys = [for (final d in sportDefs) d.key];

String sportLabelForKey(String key) {
  final i = sportKeys.indexOf(key);
  return i >= 0 ? sportLabels[i] : 'Activity';
}

enum Difficulty { easy, moderate, hard }

enum RouteSource { drawn, fromActivity, imported }

/// A route (a path to follow). Difficulty and time are estimates from documented formulas.
class RouteSummary {
  const RouteSummary({
    required this.name,
    required this.sport,
    required this.source,
    required this.createdMs,
    required this.pointCount,
    required this.distanceM,
    required this.ascentM,
    required this.descentM,
    required this.estTimeS,
    required this.difficulty,
    required this.minLat,
    required this.minLon,
    required this.maxLat,
    required this.maxLon,
    required this.shape,
  });

  final String name;
  final String sport;
  final RouteSource source;
  final int createdMs;
  final int pointCount;
  final double distanceM;

  /// Null when the route has no elevation data (for example a hand-drawn route).
  final double? ascentM;
  final double? descentM;
  final double estTimeS;
  final Difficulty difficulty;
  final double minLat, minLon, maxLat, maxLon;

  /// A thinned (lat, lon) shape for previews.
  final List<(double, double)> shape;

  bool intersects(double minLat, double minLon, double maxLat, double maxLon) =>
      this.minLat <= maxLat &&
      this.maxLat >= minLat &&
      this.minLon <= maxLon &&
      this.maxLon >= minLon;

  factory RouteSummary.fromJson(Map<String, dynamic> j) {
    final bbox = (j['bbox'] as List).map((e) => (e as num).toDouble()).toList();
    return RouteSummary(
      name: j['name'] as String,
      sport: j['sport'] as String,
      source: switch (j['source']) {
        'from_activity' => RouteSource.fromActivity,
        'imported' => RouteSource.imported,
        _ => RouteSource.drawn,
      },
      createdMs: (j['created_ms'] as num).toInt(),
      pointCount: (j['point_count'] as num).toInt(),
      distanceM: (j['distance_m'] as num).toDouble(),
      ascentM: (j['ascent_m'] as num?)?.toDouble(),
      descentM: (j['descent_m'] as num?)?.toDouble(),
      estTimeS: (j['est_time_s'] as num).toDouble(),
      difficulty: switch (j['difficulty']) {
        'moderate' => Difficulty.moderate,
        'hard' => Difficulty.hard,
        _ => Difficulty.easy,
      },
      minLat: bbox[0],
      minLon: bbox[1],
      maxLat: bbox[2],
      maxLon: bbox[3],
      shape: (j['shape'] as List)
          .map((e) => ((e as List)[0] as num, e[1] as num))
          .map((p) => (p.$1.toDouble(), p.$2.toDouble()))
          .toList(),
    );
  }
}

class RouteItem {
  const RouteItem(this.id, this.summary);
  final String id;
  final RouteSummary summary;

  factory RouteItem.fromJson(Map<String, dynamic> j) => RouteItem(
    j['id'] as String,
    RouteSummary.fromJson(j['summary'] as Map<String, dynamic>),
  );
}

/// A route with its full path.
class RouteDetail {
  const RouteDetail(this.summary, this.points, this.elevations);
  final RouteSummary summary;
  final List<(double, double)> points;
  final List<double?> elevations;

  factory RouteDetail.fromJson(Map<String, dynamic> j) {
    final pts = (j['points'] as List).cast<List>();
    return RouteDetail(
      RouteSummary.fromJson(j['summary'] as Map<String, dynamic>),
      [
        for (final p in pts)
          ((p[0] as num).toDouble(), (p[1] as num).toDouble()),
      ],
      [for (final p in pts) (p.length > 2 ? (p[2] as num?)?.toDouble() : null)],
    );
  }
}

class PhoneLocation {
  const PhoneLocation(this.lat, this.lon, this.ageS);
  final double lat, lon;
  final int ageS;
}

/// Totals for one week, month or year.
class PeriodTotal {
  const PeriodTotal({
    required this.key,
    required this.startDate,
    required this.count,
    required this.distanceM,
    required this.movingS,
    required this.ascentM,
  });
  final String key;

  /// First day of the period, "YYYY-MM-DD".
  final String startDate;
  final int count;
  final double distanceM;
  final double movingS;
  final double ascentM;

  factory PeriodTotal.fromJson(Map<String, dynamic> j) => PeriodTotal(
    key: j['key'] as String,
    startDate: j['start_date'] as String,
    count: (j['count'] as num).toInt(),
    distanceM: (j['distance_m'] as num).toDouble(),
    movingS: (j['moving_s'] as num).toDouble(),
    ascentM: (j['ascent_m'] as num).toDouble(),
  );
}

class CalendarDay {
  const CalendarDay(this.day, this.count, this.distanceM);
  final int day;
  final int count;
  final double distanceM;

  factory CalendarDay.fromJson(Map<String, dynamic> j) => CalendarDay(
    (j['day'] as num).toInt(),
    (j['count'] as num).toInt(),
    (j['distance_m'] as num).toDouble(),
  );
}

/// A personal record across all activities.
class PersonalRecord {
  const PersonalRecord({
    required this.label,
    required this.value,
    required this.kind,
    required this.activityId,
    required this.startMs,
  });
  final String label;

  /// Seconds ("time"), metres ("distance") or metres of climb ("climb").
  final double value;
  final String kind;
  final String activityId;
  final int startMs;

  factory PersonalRecord.fromJson(Map<String, dynamic> j) => PersonalRecord(
    label: j['label'] as String,
    value: (j['value'] as num).toDouble(),
    kind: j['kind'] as String,
    activityId: j['activity_id'] as String,
    startMs: (j['start_ms'] as num).toInt(),
  );
}

/// A heart-rate strap found by scanning.
class HrDevice {
  const HrDevice(this.name, this.address, this.rssi);
  final String name;
  final String address;
  final int rssi;

  factory HrDevice.fromJson(Map<String, dynamic> j) => HrDevice(
    j['name'] as String,
    j['address'] as String,
    (j['rssi'] as num?)?.toInt() ?? 0,
  );
}

/// "disconnected", "connecting" or "connected", with the strap's name and live heart rate.
class HrStatus {
  const HrStatus(this.state, this.name, this.bpm);
  final String state;
  final String? name;
  final int? bpm;

  bool get connected => state == 'connected';
  bool get connecting => state == 'connecting';

  static const none = HrStatus('disconnected', null, null);

  factory HrStatus.fromJson(Map<String, dynamic> j) => HrStatus(
    j['state'] as String,
    j['name'] as String?,
    (j['bpm'] as num?)?.toInt(),
  );
}

/// A sport's options from its Options sheet on Record. Saved per sport.
class SportOptions {
  const SportOptions({
    this.autoPause = true,
    this.countdownS = 0,
    this.cues = false,
    this.fields = _standardFields,
    this.intervalsOn = false,
    this.intervals = const IntervalPlan(),
    this.liveOn = false,
    this.liveTo = const [],
    this.indoor = false,
  });

  /// Indoors (a treadmill, a trainer): no GPS; distance from sensors or steps. Remembered per sport.
  final bool indoor;

  /// Live share for this sport: on, and the people it goes to (usernames). Kept while off.
  final bool liveOn;
  final List<String> liveTo;

  /// An interval workout for this sport, and whether it runs when recording starts. The plan is
  /// kept while it is off, so turning it back on finds it as it was.
  final bool intervalsOn;
  final IntervalPlan intervals;

  /// The numbers on the recording screen's tiles, in order (see live_fields.dart).
  final List<String> fields;

  static const _standardFields = ['avgpace', 'lappace', 'hr', 'elapsed'];

  /// Stop moving time and recording when you stand still.
  final bool autoPause;

  /// Seconds to count down before recording starts (0 = start at once).
  final int countdownS;

  /// Spoken distance, time and pace every kilometre or mile.
  final bool cues;

  static const countdownChoices = [0, 3, 5, 10];

  SportOptions copyWith({
    bool? autoPause,
    int? countdownS,
    bool? cues,
    List<String>? fields,
    bool? intervalsOn,
    IntervalPlan? intervals,
    bool? liveOn,
    List<String>? liveTo,
    bool? indoor,
  }) => SportOptions(
    autoPause: autoPause ?? this.autoPause,
    countdownS: countdownS ?? this.countdownS,
    cues: cues ?? this.cues,
    fields: fields ?? this.fields,
    intervalsOn: intervalsOn ?? this.intervalsOn,
    intervals: intervals ?? this.intervals,
    liveOn: liveOn ?? this.liveOn,
    liveTo: liveTo ?? this.liveTo,
    indoor: indoor ?? this.indoor,
  );

  static bool _sameFields(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Stored form: "a1;c3;s0", with ";favgpace,hr" added once the numbers have been changed and
  /// ";i1w600.r6.kd400.et90.c0" once an interval workout has been set up (i0 while it is off).
  String encode() {
    var out = 'a${autoPause ? 1 : 0};c$countdownS;s${cues ? 1 : 0}';
    if (indoor) out += ';n1';
    if (!_sameFields(fields, _standardFields)) out += ';f${fields.join(',')}';
    if (intervalsOn || intervals != const IntervalPlan()) {
      out += ';i${intervalsOn ? 1 : 0}${intervals.encode()}';
    }
    if (liveOn || liveTo.isNotEmpty) {
      out += ';l${liveOn ? 1 : 0}${liveTo.join(',')}';
    }
    return out;
  }

  static SportOptions decode(String? s) {
    var o = const SportOptions();
    for (final part in (s ?? '').split(';')) {
      if (part.length < 2) continue;
      if (part[0] == 'f') {
        // Only numbers this version knows, once each; at least two, at most six.
        const known = {
          'avgpace',
          'pace',
          'lappace',
          'laptime',
          'lapdist',
          'hr',
          'moving',
          'speed',
          'avgspeed',
          'clock',
          'climb',
          'calories',
          'cadence',
          'power',
          'avgpower',
          'incline',
        };
        final keys = <String>[];
        for (final k in part.substring(1).split(',')) {
          if (known.contains(k) && !keys.contains(k)) keys.add(k);
        }
        if (keys.length >= 2) o = o.copyWith(fields: keys.take(6).toList());
        continue;
      }
      if (part[0] == 'l' && part.length >= 2) {
        final names = [
          for (final n in part.substring(2).split(','))
            if (n.trim().isNotEmpty) n.trim(),
        ];
        o = o.copyWith(
          liveOn: part[1] == '1' && names.isNotEmpty,
          liveTo: names.take(20).toList(),
        );
        continue;
      }
      if (part[0] == 'i' && part.length >= 2) {
        final plan = IntervalPlan.decode(part.substring(2));
        o = o.copyWith(
          intervalsOn: part[1] == '1' && plan != null,
          intervals: plan ?? const IntervalPlan(),
        );
        continue;
      }
      final v = int.tryParse(part.substring(1));
      if (v == null) continue;
      switch (part[0]) {
        case 'a':
          o = o.copyWith(autoPause: v != 0);
        case 'c':
          if (countdownChoices.contains(v)) o = o.copyWith(countdownS: v);
        case 's':
          o = o.copyWith(cues: v != 0);
        case 'n':
          o = o.copyWith(indoor: v != 0);
      }
    }
    return o;
  }

  @override
  bool operator ==(Object other) =>
      other is SportOptions &&
      other.autoPause == autoPause &&
      other.countdownS == countdownS &&
      other.cues == cues &&
      _sameFields(other.fields, fields) &&
      other.intervalsOn == intervalsOn &&
      other.intervals == intervals &&
      other.liveOn == liveOn &&
      _sameFields(other.liveTo, liveTo) &&
      other.indoor == indoor;

  @override
  int get hashCode => Object.hash(
    autoPause,
    countdownS,
    cues,
    Object.hashAll(fields),
    intervalsOn,
    intervals,
    liveOn,
    Object.hashAll(liveTo),
    indoor,
  );
}

/// What a Bluetooth sensor measures, in words, for its kind (SensorHub.kt).
String sensorKindText(String kind) => switch (kind) {
  'hr' => 'Heart rate',
  'footpod' => 'Running speed and cadence',
  'cadence_speed' => 'Cycling cadence and speed',
  'power' => 'Power',
  'treadmill' => 'Treadmill',
  'bike' => 'Indoor bike',
  'machine' => 'Fitness machine',
  'rower' => 'Rowing machine',
  'cross_trainer' => 'Cross trainer',
  'stair' => 'Stair climber',
  _ => 'Sensor',
};

/// A Bluetooth sensor found nearby.
class FoundSensor {
  const FoundSensor(this.name, this.address, this.rssi, this.kinds);

  /// A paired sensor, to connect it again.
  FoundSensor.paired(PairedSensor s) : this(s.name, s.address, 0, s.kinds);
  final String name;
  final String address;
  final int rssi;
  final List<String> kinds;

  factory FoundSensor.fromJson(Map<String, dynamic> j) => FoundSensor(
    j['name'] as String? ?? 'Sensor',
    j['address'] as String,
    (j['rssi'] as num?)?.toInt() ?? 0,
    (j['kinds'] as List? ?? const []).cast<String>(),
  );
}

/// A paired Bluetooth sensor: what it measures, whether it is connected, and its fresh values
/// ("heart_bpm", "cadence_rpm", "speed_ms", "power_w", "distance_m", "incline_pct").
class PairedSensor {
  const PairedSensor(
    this.name,
    this.address,
    this.kinds,
    this.state,
    this.values,
  );
  final String name;
  final String address;
  final List<String> kinds;
  final String state;
  final Map<String, double> values;

  bool get connected => state == 'connected';
  bool get connecting => state == 'connecting';

  /// Linked, but nothing is coming: a band with heart-rate sharing off, or one that went quiet.
  bool get waiting => state == 'waiting';

  /// Out of reach: it reconnects by itself when it is back.
  bool get away => state == 'away';

  /// It offers nothing Waypoint reads.
  bool get unsupported => state == 'unsupported';

  factory PairedSensor.fromJson(Map<String, dynamic> j) => PairedSensor(
    j['name'] as String? ?? 'Sensor',
    j['address'] as String,
    (j['kinds'] as List? ?? const []).cast<String>(),
    j['state'] as String? ?? 'disconnected',
    {
      for (final e
          in (j['values'] as Map<String, dynamic>? ?? const {}).entries)
        if (e.value is num) e.key: (e.value as num).toDouble(),
    },
  );
}

/// Saving finished recordings to Health Connect: what the person chose (off by default, the
/// route separately) and what Health Connect allows Waypoint.
class HealthWrite {
  const HealthWrite({
    this.on = false,
    this.route = false,
    this.allowed = false,
    this.routeAllowed = false,
  });
  final bool on;
  final bool route;
  final bool allowed;
  final bool routeAllowed;
}

/// A swim in a pool, typed in afterwards (core model.rs PoolSwim).
class PoolSwim {
  const PoolSwim({required this.lengthM, required this.laps, this.stroke = ''});
  final double lengthM;
  final int laps;

  /// 'freestyle', 'breaststroke', 'backstroke', 'butterfly', 'mixed' or ''.
  final String stroke;

  double get distanceM => lengthM * laps;

  /// A 25-yard pool (22.86 m) and the like: shown in yards.
  bool get inYards =>
      (lengthM / 0.9144 - (lengthM / 0.9144).round()).abs() < 0.01 &&
      (lengthM - lengthM.round()).abs() > 0.01;

  Map<String, Object?> toJson() => {
    'length_m': lengthM,
    'laps': laps,
    'stroke': stroke,
  };

  factory PoolSwim.fromJson(Map<String, dynamic> j) => PoolSwim(
    lengthM: (j['length_m'] as num?)?.toDouble() ?? 25,
    laps: (j['laps'] as num?)?.toInt() ?? 0,
    stroke: (j['stroke'] as String?) ?? '',
  );
}

/// Pool strokes in words.
String strokeName(String s) => switch (s) {
  'freestyle' => 'Freestyle',
  'breaststroke' => 'Breaststroke',
  'backstroke' => 'Backstroke',
  'butterfly' => 'Butterfly',
  'mixed' => 'Mixed',
  _ => '',
};

/// "1:52 /100 m" or "1:43 /100 yd": time per 100 of the pool's unit.
String poolPace(double distanceM, double seconds, {required bool yards}) {
  final unit = yards ? 91.44 : 100.0;
  if (distanceM <= 0 || seconds <= 0) return '--';
  final per = seconds / (distanceM / unit);
  final m = per ~/ 60, s = (per % 60).round();
  final mm = s == 60 ? m + 1 : m, ss = s == 60 ? 0 : s;
  return '$mm:${ss.toString().padLeft(2, '0')} /100 ${yards ? 'yd' : 'm'}';
}
