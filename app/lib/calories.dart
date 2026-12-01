import 'dart:math' as math;

import 'sport_def.dart';

/// What the calorie estimate needs to know about you. Kept in this phone's settings (and in
/// your encrypted backup with them); never sent anywhere else and never shown to anyone.
enum BodySex { female, male }

class BodyInfo {
  const BodyInfo({
    this.weightKg,
    this.birthYear,
    this.sex,
    this.maxHr,
    this.restingHr,
  });

  final double? weightKg;
  final int? birthYear;

  /// Null: not given. The heart-rate formula then takes the middle of its two forms.
  final BodySex? sex;

  /// Your maximum heart rate, if you know it (for training load); null: Waypoint estimates it.
  final int? maxHr;

  /// Your resting heart rate (lying still, first thing in the morning), if you know it: the
  /// zones then come from your heart-rate reserve, which fits you better.
  final int? restingHr;

  bool get known => weightKg != null;

  int? ageAt(DateTime when) {
    final y = birthYear;
    if (y == null) return null;
    return (when.year - y).clamp(10, 100);
  }
}

/// Which formula an estimate used, for the line under it.
enum CalorieBasis { heartRate, movement, activity }

/// Energy spent in an activity, in kilocalories (the "Calories" on food labels), as accurately
/// as the numbers allow. Null without a body weight: any figure would be a guess.
///
/// 1. **With heart rate** (an average of at least 90 bpm): Keytel et al. 2005, J Sports Sci
///    23(3):289-97, from heart rate, weight, age and sex. Studies put it within about 10 to 20
///    percent for most people. Never less than resting (1 MET).
/// 2. **Running, walking, hiking** without heart rate: the ACSM metabolic equations (ACSM's
///    Guidelines for Exercise Testing and Prescription), from distance, climb and moving time:
///    running 0.2 ml/kg per metre, 0.9 ml/kg per metre climbed; walking 0.1 and 1.8; plus 3.5
///    ml/kg a minute at rest, at 5 kcal per litre of oxygen.
/// 3. **Riding** without heart rate: Compendium of Physical Activities (Ainsworth 2011) values by
///    average speed, plus the work of the climb at 24 percent efficiency.
/// 4. **Every other sport**: its row in the sport table (sport_def.dart, from core sports.rs,
///    docs/plan-stage5.md section 3a): a 2024 Compendium value for the time spent, by speed where
///    the Compendium gives speed bands; swimming by pace.
///
/// Heart rate is used only for steady aerobic sports, where Keytel was validated. Lifting, yoga,
/// climbing, swimming, downhill skiing, surfing and wheelchair sports raise heart rate for other
/// reasons (held weight, cold, fear, a smaller working muscle mass) and the formula overstates,
/// so they use the table's value even with a strap. Other without heart rate has no estimate:
/// nothing honest can be said about an activity we know nothing about.
///
/// Uses moving time, so standing still at a crossing does not count as running.
({double kcal, CalorieBasis basis})? estimateCalories({
  required String sport,
  required double distanceM,
  required double climbM,
  required double movingS,
  double? avgHr,
  required BodyInfo body,
  required DateTime when,
  String variant = '',
}) {
  final def = sportByKey(sport);
  final w = body.weightKg;
  if (w == null || w <= 0 || movingS <= 0) return null;
  final minutes = movingS / 60;
  final restPerMin = w / 60; // 1 MET: 1 kcal per kg per hour

  if (avgHr != null && avgHr >= 90 && def.hrCalories) {
    final age = body.ageAt(when) ?? 35;
    // Keytel 2005, kJ per minute, divided by 4.184 for kcal.
    final male =
        (-55.0969 + 0.6309 * avgHr + 0.1988 * w + 0.2017 * age) / 4.184;
    final female =
        (-20.4022 + 0.4472 * avgHr - 0.1263 * w + 0.074 * age) / 4.184;
    final perMin = switch (body.sex) {
      BodySex.male => male,
      BodySex.female => female,
      null => (male + female) / 2,
    };
    return (
      kcal: math.max(perMin, restPerMin) * minutes,
      basis: CalorieBasis.heartRate,
    );
  }

  final climb = math.max(0.0, climbM);
  switch (sport) {
    case 'run':
      final o2 = 0.2 * distanceM + 0.9 * climb + 3.5 * minutes; // ml per kg
      return (kcal: o2 * w * 5 / 1000, basis: CalorieBasis.movement);
    case 'walk' || 'hike':
      final o2 = 0.1 * distanceM + 1.8 * climb + 3.5 * minutes;
      return (kcal: o2 * w * 5 / 1000, basis: CalorieBasis.movement);
    case 'ride':
      final kmh = distanceM / 1000 / (minutes / 60);
      // The Compendium's bands are in miles an hour: under 10, 10 to 12, 12 to 14, 14 to 16,
      // 16 to 20, and 20 or more.
      final met = kmh < 16.09
          ? 4.0
          : kmh < 19.31
          ? 6.8
          : kmh < 22.53
          ? 8.0
          : kmh < 25.75
          ? 10.0
          : kmh < 32.19
          ? 12.0
          : 15.8;
      // Lifting rider and bike (about 10 kg) up the climb, at 24 percent efficiency.
      final climbKcal = (w + 10) * 9.81 * climb / 0.24 / 4184;
      return (
        kcal: met * w * minutes / 60 + climbKcal,
        basis: CalorieBasis.movement,
      );
    case 'swim':
      // Freestyle by pace (Compendium 18292, 18290, 18280, 18294), metres a minute; slow
      // recreational (18240) without a distance.
      final perMin = distanceM / minutes;
      final met = distanceM <= 0
          ? 5.8
          : perMin < 41
          ? 5.8
          : perMin < 55
          ? 8.0
          : perMin < 78
          ? 10.5
          : 14.5;
      return (kcal: met * w * minutes / 60, basis: CalorieBasis.activity);
  }
  if (def.calories.kind == 'heart_rate_only') return null;
  final kmh = distanceM > 0 ? distanceM / 1000 / (minutes / 60) : null;
  final met = def.variant(variant)?.met ?? def.calories.metAt(kmh);
  if (met == null) return null;
  return (
    kcal: met * w * minutes / 60,
    basis: def.calories.kind == 'met_by_speed' && kmh != null
        ? CalorieBasis.movement
        : CalorieBasis.activity,
  );
}

String calorieBasisText(CalorieBasis b) => switch (b) {
  CalorieBasis.heartRate => 'From your heart rate, weight, age and sex',
  CalorieBasis.movement => 'From distance, climb and your weight',
  CalorieBasis.activity => 'From the time and your weight',
};

/// Running and walking cadence is stored as strides a minute (watches do the same); people
/// read it as steps a minute, twice that. A bike's is revolutions a minute, as stored.
double cadenceShown(String sport, double stored) =>
    sport == 'run' || sport == 'walk' || sport == 'hike' ? stored * 2 : stored;

String cadenceUnit(String sport) =>
    sport == 'run' || sport == 'walk' || sport == 'hike' ? 'spm' : 'rpm';
