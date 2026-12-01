import 'format.dart';
import 'calories.dart';
import 'live_trail.dart';
import 'models.dart';
import 'sport_def.dart';

/// One number that can be shown on the recording screen.
class LiveField {
  const LiveField(this.key, this.name, this.hint);

  /// Stored in the sport's options.
  final String key;
  final String name;

  /// One plain sentence about what it is.
  final String hint;
}

/// Everything the recording screen can show in its tiles, in the order the chooser lists it.
const liveFields = [
  LiveField('avgpace', 'Average pace', 'Over the whole recording'),
  LiveField('pace', 'Pace now', 'Over the last 100 metres'),
  LiveField('lappace', 'Lap pace', 'In the lap you are in'),
  LiveField('laptime', 'Lap time', 'Moving time in the lap you are in'),
  LiveField('lapdist', 'Lap distance', 'How far into the lap you are'),
  LiveField('hr', 'Heart rate', 'From your strap'),
  LiveField('moving', 'Moving time', 'Time spent moving, not standing still'),
  LiveField('elapsed', 'Total time', 'Since you started, pauses included'),
  LiveField('speed', 'Speed now', 'Over the last 100 metres'),
  LiveField('avgspeed', 'Average speed', 'Over the whole recording'),
  LiveField('clock', 'Time of day', 'The clock on your phone'),
  LiveField(
    'climb',
    'Climb',
    'Height gained so far, as the saved activity counts it',
  ),
  LiveField(
    'calories',
    'Calories',
    'An estimate from your heart rate, or from distance and climb. Needs your weight',
  ),
  LiveField(
    'cadence',
    'Cadence',
    'Steps a minute on foot (a footpod or the phone\'s step counter); turns a minute on a bike',
  ),
  LiveField('power', 'Power now', 'From a power meter, a trainer or a footpod'),
  LiveField('avgpower', 'Average power', 'Over the whole recording'),
  LiveField('incline', 'Incline', 'From a smart treadmill'),
  LiveField('floors', 'Floors', 'From a stair climber that counts them'),
];

/// What is shown until you choose otherwise. The big clock is moving time, so the tiles show
/// the total time with pauses.
const defaultLiveFields = ['avgpace', 'lappace', 'hr', 'elapsed'];

/// Rides start with speed, as cyclists expect, not pace.
const rideLiveFields = ['avgspeed', 'speed', 'hr', 'elapsed'];

/// Numbers that need a distance: never offered or shown for a sport that measures none.
const distanceLiveFields = {
  'avgpace',
  'pace',
  'lappace',
  'lapdist',
  'speed',
  'avgspeed',
  'climb',
  'cadence',
  'incline',
};

/// A stair climber measures no distance but does measure height: climb and floors stay.
const stairLiveFields = {'climb', 'floors'};

/// Whether a sport offers a number: floors only on a stair climber; nothing that needs a
/// distance on a sport that measures none, apart from a stair climber's climb.
bool liveFieldOffered(SportDef d, String key) {
  final stair = d.key == 'stair_stepper';
  if (key == 'floors') return stair;
  if (d.showsDistance) return true;
  return !distanceLiveFields.contains(key) ||
      (stair && stairLiveFields.contains(key));
}

/// The numbers a sport can show: all of them, or for a gym or court sport the ones that need
/// no distance.
List<LiveField> liveFieldChoices(SportDef d) => [
  for (final f in liveFields)
    if (liveFieldOffered(d, f.key)) f,
];

/// Sports measured by time (a gym, a court, yoga) start with heart rate and calories.
const timeLiveFields = ['hr', 'calories', 'elapsed'];

/// The tiles a sport starts with until you choose: by its main number (sport table).
List<String> liveFieldsFor(SportDef d) => d.key == 'stair_stepper'
    ? stairStartFields
    : switch (d.main) {
        'speed' => rideLiveFields,
        'time' =>
          d.showsDistance
              ? const ['hr', 'calories', 'elapsed', 'clock']
              : timeLiveFields,
        _ => defaultLiveFields,
      };

/// A stair climber starts with floors and climb beside heart rate.
const stairStartFields = ['floors', 'climb', 'hr', 'elapsed'];

/// The most numbers that fit, and the fewest that make sense.
const maxLiveFields = 6;
const minLiveFields = 2;

LiveField? liveFieldByKey(String key) {
  for (final f in liveFields) {
    if (f.key == key) return f;
  }
  return null;
}

/// A value and its label ("8:20" and "Avg pace /mi") for one field, as the tile shows them.
({String value, String label}) liveFieldReading(
  String key, {
  required LiveStatus status,
  required int? hr,
  required LiveTrail trail,
  required bool imperial,
  required DateTime now,
  BodyInfo body = const BodyInfo(),
  String sport = 'run',
}) {
  final unit = distanceUnit(imperial);
  final s = status;
  String paceOf(double m, int ms) => m < 50 || ms < 10000
      ? '--'
      : shortPace(pace(m, ms / 1000, imperial).replaceAll(RegExp(r' /.*'), ''));
  String speedOf(double m, int ms) =>
      m <= 0 || ms <= 0 ? '--' : speed(m, ms / 1000, imperial).split(' ').first;
  final speedUnit = imperial ? 'mph' : 'km/h';
  final lapM = s.distanceM - trail.lapStartM;
  final lapMs = s.movingMs - trail.lapStartMs;
  // Indoors, a treadmill's or footpod's speed is exact: pace and speed now come from it.
  final sensorSpeed = s.indoor ? s.speedMs : null;
  final recent = sensorSpeed != null
      ? (sensorSpeed <= 0 ? null : (sensorSpeed * 100, 100 * 1000))
      : trail.recent(100, s);
  switch (key) {
    case 'pace':
      return (
        value: recent == null ? '--' : paceOf(recent.$1, recent.$2),
        label: 'Pace /$unit',
      );
    case 'lappace':
      return (
        value: paceOf(lapM, lapMs),
        label: 'Lap ${s.laps + 1} pace /$unit',
      );
    case 'laptime':
      return (value: clock(lapMs / 1000), label: 'Lap ${s.laps + 1} time');
    case 'lapdist':
      return (
        value: (imperial ? lapM / 1609.344 : lapM / 1000).toStringAsFixed(2),
        label: 'Lap ${s.laps + 1} distance $unit',
      );
    case 'hr':
      return (value: hr == null ? '--' : '$hr', label: 'Heart rate bpm');
    case 'moving':
      return (value: clock(s.movingMs / 1000), label: 'Moving time');
    case 'elapsed':
      return (value: clock(s.elapsedMs / 1000), label: 'Total time');
    case 'speed':
      return (
        value: recent == null ? '--' : speedOf(recent.$1, recent.$2),
        label: 'Speed $speedUnit',
      );
    case 'avgspeed':
      return (
        value: speedOf(s.distanceM, s.movingMs),
        label: 'Avg speed $speedUnit',
      );
    case 'climb':
      return (
        value: imperial
            ? (s.elevationGainM * 3.28084).round().toString()
            : s.elevationGainM.round().toString(),
        label: 'Climb ${imperial ? 'ft' : 'm'}',
      );
    case 'calories':
      final e = estimateCalories(
        sport: sport,
        distanceM: s.distanceM,
        climbM: s.elevationGainM,
        movingS: s.movingMs / 1000,
        avgHr: s.avgHr,
        body: body,
        when: now,
      );
      return (
        value: e == null ? '--' : e.kcal.round().toString(),
        label: e == null ? 'Calories: add your weight' : 'Calories kcal',
      );
    case 'cadence':
      final c = s.lastCadence;
      return (
        value: c == null
            ? '--'
            : cadenceShown(sport, c.toDouble()).round().toString(),
        label: 'Cadence ${cadenceUnit(sport)}',
      );
    case 'power':
      final w = s.lastPower;
      return (value: w == null ? '--' : '$w', label: 'Power W');
    case 'avgpower':
      final w = s.avgPower;
      return (
        value: w == null ? '--' : w.round().toString(),
        label: 'Avg power W',
      );
    case 'incline':
      final i = s.inclinePct;
      return (
        value: i == null ? '--' : i.toStringAsFixed(1),
        label: 'Incline %',
      );
    case 'floors':
      final f = s.floors;
      return (value: f == null ? '--' : '$f', label: 'Floors');
    case 'clock':
      return (
        value: '${now.hour}:${now.minute.toString().padLeft(2, '0')}',
        label: 'Time of day',
      );
    case 'avgpace':
    default:
      return (value: paceOf(s.distanceM, s.movingMs), label: 'Avg pace /$unit');
  }
}
