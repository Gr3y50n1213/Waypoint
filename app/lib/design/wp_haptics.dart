import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../diagnostics.dart';

/// What a haptic means, not how it feels. Each platform plays its own native effect (style
/// guide "Motion, button states and haptics").
enum WpHaptic {
  /// An ordinary button or icon tap.
  tap,

  /// Something was done: cheer, follow, send.
  confirm,

  /// A tab, segment or choice changed.
  select,
  toggleOn,
  toggleOff,

  /// A menu opened from a long press.
  longPress,

  /// Something was refused or failed.
  reject,

  /// A finished save or a personal best.
  success,

  /// Start or stop a recording.
  heavy,

  /// A drag reached the point where letting go acts (pull to refresh).
  threshold,
}

/// Plays haptics. Android goes through the system's own constants (CONFIRM, SEGMENT_TICK and so
/// on) via the native channel; iPhone uses UIKit's impact, selection and notification
/// generators through Flutter. Both follow the phone's touch-feedback setting; [enabled] is the
/// app's own Haptics switch on top of that.
class WpHaptics {
  static const _channel = MethodChannel('org.waypoint/native');

  /// The app's Haptics setting. On by default.
  static bool enabled = true;

  /// Set when the native side is missing (widget tests, an old build), so the log gets one line
  /// and Flutter's own feedback is used after that.
  static bool _noNative = false;

  /// The last haptics asked for, newest last, kept in debug builds only so tests can check them.
  @visibleForTesting
  static final List<WpHaptic> played = [];

  static Future<void> play(WpHaptic h) async {
    if (!enabled) return;
    if (kDebugMode) {
      played.add(h);
      if (played.length > 50) played.removeAt(0);
    }
    if (defaultTargetPlatform == TargetPlatform.iOS) return _apple(h);
    if (defaultTargetPlatform != TargetPlatform.android) return;
    if (!_noNative) {
      try {
        await _channel.invokeMethod<bool>('haptic', {'kind': h.name});
        return;
      } on MissingPluginException catch (e) {
        _noNative = true;
        AppLog.add('haptics', e);
      } on PlatformException catch (e) {
        AppLog.add('haptics', e);
        return;
      }
    }
    await _fallback(h);
  }

  static Future<void> _apple(WpHaptic h) => switch (h) {
    WpHaptic.tap || WpHaptic.confirm => HapticFeedback.lightImpact(),
    WpHaptic.select ||
    WpHaptic.toggleOn ||
    WpHaptic.toggleOff ||
    WpHaptic.threshold => HapticFeedback.selectionClick(),
    WpHaptic.longPress => HapticFeedback.mediumImpact(),
    WpHaptic.heavy => HapticFeedback.heavyImpact(),
    // Flutter has no notification generator: a medium impact stands in for success and a heavy
    // one for an error, until the native iOS layer plays UINotificationFeedbackGenerator.
    WpHaptic.success => HapticFeedback.mediumImpact(),
    WpHaptic.reject => HapticFeedback.heavyImpact(),
  };

  static Future<void> _fallback(WpHaptic h) => switch (h) {
    WpHaptic.select ||
    WpHaptic.toggleOn ||
    WpHaptic.toggleOff ||
    WpHaptic.threshold => HapticFeedback.selectionClick(),
    WpHaptic.longPress ||
    WpHaptic.heavy ||
    WpHaptic.reject => HapticFeedback.heavyImpact(),
    _ => HapticFeedback.lightImpact(),
  };
}
