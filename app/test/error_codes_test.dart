import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/backend.dart';

/// Core errors reach Dart with their code in BackendError.detail and a plain sentence in
/// BackendError.message (backend.dart plainError). Code that checks the message for a code never
/// matches on a phone (goals check 2026-11-25: one unreadable backup item stopped every sync).
void main() {
  test('a core code becomes a plain message and stays in detail', () {
    final e = BackendError(
      plainError('core', 'blob_unreadable'),
      detail: 'blob_unreadable',
    );
    expect(e.message, isNot('blob_unreadable'));
    expect(e.detail, 'blob_unreadable');
  });

  test('operating-system messages that look like sentences are said plainly', () {
    expect(plainError('io', 'Permission denied'), contains('did not let Waypoint'));
    expect(plainError('io', 'No space left on device'), contains('out of storage'));
    expect(plainError('io', 'Connection reset by peer'), contains('connection dropped'));
    // A message of Waypoint's own is kept as it is.
    expect(plainError('core', 'Give the activity a name.'), 'Give the activity a name.');
    expect(plainError('core', 'A recording is already running.'), 'A recording is already running.');
  });

  test('no code in lib/ compares an error message with a core code', () {
    final compare = RegExp(r"""\.message\s*[!=]=\s*'[a-z]+_[a-z_]+'""");
    final found = <String>[];
    for (final f in Directory('lib').listSync(recursive: true)) {
      if (f is! File || !f.path.endsWith('.dart')) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (compare.hasMatch(lines[i])) found.add('${f.path}:${i + 1}');
      }
    }
    expect(found, isEmpty, reason: 'compare e.detail instead');
  });
}
