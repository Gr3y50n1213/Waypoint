import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import 'diagnostics.dart';

/// The parts of the phone outside the app: home-screen widgets, news notifications while the
/// app is closed, and being opened from either of them.
abstract class PhoneLink {
  /// False for the stand-in used by tests and builds without a phone layer.
  bool get active;

  /// Saves the small summary the home-screen widgets draw, and redraws them.
  Future<void> saveWidgets(Map<String, Object?> snapshot);

  /// What the recording notification says about live share ("Live: Jordan, Samir"), or null.
  Future<void> liveLabel(String? text);

  /// What the recording notification says about a route being followed ("2.1 mi to go"), or
  /// null.
  Future<void> routeLeft(String? text);

  /// Off a followed route ([off]) or back on it: voice cues say so when they are on.
  Future<void> routeCue({required bool off});

  /// A turn on a followed route coming up ("Left in 150 metres.") or here ([now]): the phone
  /// buzzes, and says it when voice cues for routes are on.
  Future<void> routeTurn(String text, {required bool now});

  /// A strength rest: the card counts down to [endsMs] and the phone signals its end (with
  /// [next] said when voice cues are on); null ends it early.
  Future<void> workoutRest(int? endsMs, String? next);

  /// A strength workout's line on the card and widget (12 sets done), or null.
  Future<void> workoutLine(String? text);

  /// The voice the phone speaks cues with, in words ("English (US), high quality"), or null.
  Future<String?> voiceInfo();

  /// Says [text] in that voice at [rate] (0 slower, 1 normal, 2 faster), for Settings.
  Future<void> voiceSample(String text, int rate);

  /// Turns the background check for news on (signed in) or off (signed out). [forget] after
  /// signing out: the news shown goes from the screen, and where the check had got to is
  /// forgotten, so whoever signs in next starts clean.
  Future<void> news({required bool on, Uri? server, bool forget = false});

  /// The name of the push app that wakes the phone for news (for example "ntfy"), or null
  /// when there is none and news is checked about every 15 minutes.
  Future<String?> pushApp();

  /// Where the app was opened from, once: "record:0", "finish", "log", "progress", "last", "alerts",
  /// "messages"; null when opened normally.
  Future<String?> takeLaunch();

  /// Called when the open app is brought back by a widget or a notification.
  set onLaunch(void Function(String target)? f);

  /// A push arrived while the app is open: something changed on the server (an open chat
  /// fetches new messages at once instead of waiting for its next check).
  Stream<void> get wakes;

  /// The conversation open on screen, so the phone does not also notify about it; null when
  /// none is.
  Future<void> chatOpen(String? id);
}

class NoPhoneLink implements PhoneLink {
  @override
  bool get active => false;
  @override
  Future<void> saveWidgets(Map<String, Object?> snapshot) async {}
  @override
  Future<void> liveLabel(String? text) async {}
  @override
  Future<void> routeLeft(String? text) async {}
  @override
  Future<void> routeCue({required bool off}) async {}
  @override
  Future<void> routeTurn(String text, {required bool now}) async {}
  @override
  Future<void> workoutRest(int? endsMs, String? next) async {}
  @override
  Future<void> workoutLine(String? text) async {}
  @override
  Future<String?> voiceInfo() async => null;
  @override
  Future<void> voiceSample(String text, int rate) async {}
  @override
  Future<void> news({required bool on, Uri? server, bool forget = false}) async {}
  @override
  Future<String?> takeLaunch() async => null;
  @override
  Future<String?> pushApp() async => null;
  @override
  set onLaunch(void Function(String target)? f) {}
  @override
  Stream<void> get wakes => const Stream.empty();
  @override
  Future<void> chatOpen(String? id) async {}
}

class NativePhoneLink implements PhoneLink {
  NativePhoneLink() {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'launch' && call.arguments is String) {
        _onLaunch?.call(call.arguments as String);
      } else if (call.method == 'news') {
        _wakes.add(null);
      }
      return null;
    });
  }

  static const _ch = MethodChannel('org.waypoint/phone');
  void Function(String target)? _onLaunch;
  final _wakes = StreamController<void>.broadcast();

  @override
  Stream<void> get wakes => _wakes.stream;

  @override
  Future<void> chatOpen(String? id) => _call<void>('chatOpen', {'id': id});

  @override
  bool get active => true;

  @override
  set onLaunch(void Function(String target)? f) => _onLaunch = f;

  Future<T?> _call<T>(String method, [Object? args]) async {
    try {
      return await _ch.invokeMethod<T>(method, args);
    } on PlatformException catch (e) {
      AppLog.add('phone $method', e.message ?? e.code);
    } on MissingPluginException {
      // Not on Android (or the phone layer is missing): nothing to do.
    }
    return null;
  }

  @override
  Future<void> liveLabel(String? text) =>
      _call<void>('liveLabel', {'text': text});

  @override
  Future<void> routeLeft(String? text) =>
      _call<void>('routeLeft', {'text': text});

  @override
  Future<void> routeCue({required bool off}) =>
      _call<void>('routeCue', {'off': off});

  @override
  Future<void> routeTurn(String text, {required bool now}) =>
      _call<void>('routeTurn', {'text': text, 'now': now});

  @override
  Future<void> workoutRest(int? endsMs, String? next) =>
      _call<void>('workoutRest', {'ends_ms': endsMs, 'next': next});

  @override
  Future<void> workoutLine(String? text) =>
      _call<void>('workoutLine', {'text': text});

  @override
  Future<String?> voiceInfo() => _call<String>('voiceInfo');

  @override
  Future<void> voiceSample(String text, int rate) =>
      _call<void>('voiceSample', {'text': text, 'rate': rate});

  @override
  Future<void> saveWidgets(Map<String, Object?> snapshot) =>
      _call<void>('widgetsSave', {'json': jsonEncode(snapshot)});

  @override
  Future<void> news({required bool on, Uri? server, bool forget = false}) => _call<void>('news', {
    'on': on && server != null,
    'server': server?.toString() ?? '',
    'forget': forget,
  });

  @override
  Future<String?> takeLaunch() => _call<String>('launchTake');

  @override
  Future<String?> pushApp() => _call<String>('pushApp');
}
