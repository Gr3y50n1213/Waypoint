import 'dart:async';

import 'backend.dart';
import 'diagnostics.dart';

/// Keeps secrets off screenshots, screen recordings and the recent-apps preview while a screen
/// that shows one is open (Android's FLAG_SECURE): the recovery key and the pairing code. Such a
/// screen calls [hold] when it opens and [release] when it closes; protection stays on until the
/// last one closes.
class SecretScreen {
  SecretScreen._();

  static int _open = 0;

  static void hold(Backend b) {
    if (_open++ == 0) _set(b, true);
  }

  static void release(Backend b) {
    if (_open > 0 && --_open == 0) _set(b, false);
  }

  static void _set(Backend b, bool on) => unawaited(
    b.secureScreen(on).catchError((Object e) => AppLog.add('secret screen', e)),
  );
}
