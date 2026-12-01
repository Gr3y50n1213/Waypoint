import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Screens use only the wrapper layer in lib/design/ (CLAUDE.md, ADR 0005), so the look can be
/// changed in one place and each platform can get its own controls later. This test fails if a
/// screen reaches for a Material control directly.
void main() {
  const banned = [
    'FilledButton',
    'OutlinedButton',
    'TextButton',
    'ElevatedButton',
    'SegmentedButton',
    'NavigationBar',
    'NavigationRail',
    'ChoiceChip',
    'ActionChip',
    'FilterChip',
    'SwitchListTile',
    'AlertDialog',
    'showDialog',
    'showModalBottomSheet',
    'PopupMenuButton',
    'TabBar',
    'TabBarView',
    'DefaultTabController',
    'Slider',
    'RangeSlider',
    'IconButton',
    'ListTile',
    'TextField',
    'AppBar',
  ];
  // The wrapper layer itself, and the theme, which only sets styles.
  bool allowed(String path) =>
      path.contains(
        '${Platform.pathSeparator}design${Platform.pathSeparator}',
      ) ||
      path.endsWith('theme.dart');

  test('screens use only the wrappers in lib/design/', () {
    final pattern = RegExp('\\b(${banned.join('|')})\\b');
    final problems = <String>[];
    for (final f in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart') || allowed(f.path)) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].trimLeft();
        if (line.startsWith('//')) continue;
        final m = pattern.firstMatch(line);
        if (m != null) problems.add('${f.path}:${i + 1} uses ${m.group(1)}');
      }
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('the check itself catches a raw control', () {
    final pattern = RegExp('\\b(${banned.join('|')})\\b');
    expect(pattern.hasMatch('child: FilledButton(onPressed: go)'), isTrue);
    expect(pattern.hasMatch('child: WpButton.primary(onPressed: go)'), isFalse);
  });
}
