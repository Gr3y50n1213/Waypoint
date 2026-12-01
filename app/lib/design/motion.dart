import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

/// Motion tokens (skill section 4.1, style guide "Motion, button states and haptics"). Screens
/// and wrappers use these names, never raw durations or curves.
///
/// Spatial motion moves or reshapes something and may overshoot a little. Effects motion
/// changes appearance (opacity, colour) and never overshoots. Both are real damped springs
/// (Material 3 Expressive values). Data-dense screens (the recording view, charts) use [calm]
/// and never bounce.
class WpMotion {
  /// Movement: fast taps and presses, the default for most moves, slow for large surfaces.
  static const WpSpring spatialFast = WpSpring(0.6, 800);
  static const WpSpring spatialDefault = WpSpring(0.8, 380);
  static const WpSpring spatialSlow = WpSpring(0.8, 200);

  /// Appearance: critically damped, so colour and fades never overshoot.
  static const WpSpring effectsFast = WpSpring(1, 3800);
  static const WpSpring effectsDefault = WpSpring(1, 1600);
  static const WpSpring effectsSlow = WpSpring(1, 800);

  /// No bounce at all, for the Record screen and charts.
  static const WpSpring calm = WpSpring(1, 700);

  /// The Record dock turning Start into Pause and back (ADR 0024): calm like [calm] (no
  /// overshoot, so nothing near the numbers bounces) but slow enough to follow, about 0.6 s.
  static const WpSpring morph = WpSpring(1, 200);

  /// With "reduce motion" on, movement is replaced by an instant change.
  static Duration of(BuildContext context, Duration d) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : d;

  /// [spring] as a curve and the time it takes to settle, for implicit animations.
  static (Curve, Duration) curve(BuildContext context, WpSpring spring) =>
      (spring.curve, of(context, spring.duration));
}

/// A damped spring with unit mass: [damping] is the damping ratio (1 = no overshoot) and
/// [stiffness] how hard it pulls.
class WpSpring {
  const WpSpring(this.damping, this.stiffness);
  final double damping;
  final double stiffness;

  SpringDescription get description => SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: stiffness,
    ratio: damping,
  );

  /// How long until the spring is within 0.2% of its target and nearly still.
  Duration get duration {
    final sim = SpringSimulation(description, 0, 1, 0);
    var end = 0.05;
    for (var t = 0.0; t < 3; t += 0.004) {
      if ((sim.x(t) - 1).abs() > 0.002) end = t;
    }
    return Duration(milliseconds: (end * 1000).round());
  }

  /// The spring's path from 0 to 1 over [duration], for widgets that take a curve.
  Curve get curve => _SpringCurve(this);

  /// A simulation from [from] to [to], starting at [velocity], for animateWith.
  SpringSimulation simulation(double from, double to, [double velocity = 0]) =>
      SpringSimulation(description, from, to, velocity);
}

class _SpringCurve extends Curve {
  _SpringCurve(this.spring)
    : _sim = SpringSimulation(spring.description, 0, 1, 0),
      _seconds = spring.duration.inMicroseconds / 1e6;
  final WpSpring spring;
  final SpringSimulation _sim;
  final double _seconds;

  @override
  double transformInternal(double t) => _sim.x(t * _seconds);
}
