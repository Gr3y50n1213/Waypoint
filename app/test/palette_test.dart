import 'dart:convert';
import 'dart:math' as math;
import 'dart:io';
import 'dart:ui';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:waypoint_app/design/wp_palette.dart';

// test/support/palette_reference.json was produced by running the approved prototype's own
// colour code (revision 8) for every accent in light and dark, with the neutrals (page, surfaces,
// ink, muted, soft outline) from the approved polish-pass mock-ups of 2026-11-09. The app must
// agree with it. One change since: the dark selected colour (sc) is darker, lightness 24 instead
// of 27 (docs/accessibility-2026-11-17.md, proposal 2, adopted 2026-11-17).
Map<String, dynamic> _reference() =>
    jsonDecode(File('test/support/palette_reference.json').readAsStringSync())
        as Map<String, dynamic>;

Color _hex(String s) =>
    Color(0xFF000000 | int.parse(s.substring(1), radix: 16));

int _channel(double v) => (v * 255).round();

void main() {
  final ref = _reference();

  test('the palette matches the approved prototype for every accent and mode', () {
    expect(ref.length, WpAccent.all.length * 2);
    for (final a in WpAccent.all) {
      for (final b in Brightness.values) {
        final mode = b == Brightness.light ? 'light' : 'dark';
        final want = ref['${a.name}/$mode'] as Map<String, dynamic>;
        final p = WpPalette.of(a, b);
        final got = <String, Color>{
          'p': p.primary,
          'onp': p.onPrimary,
          'pc': p.primaryContainer,
          'onpc': p.onPrimaryContainer,
          'bg': p.background,
          's1': p.surface1,
          's2': p.surface2,
          's3': p.surface3,
          'ink': p.ink,
          'mut': p.muted,
          'outs': p.outline,
          'outv': p.outlineSoft,
          'pos': p.positive,
          'wrn': p.warning,
          'dng': p.danger,
          'sc': p.selected,
          'onsc': p.onSelected,
          'tc': p.badge,
          'ontc': p.onBadge,
          'fl': p.flame,
          'onfl': p.onFlame,
          'flc': p.flameContainer,
          'onflc': p.onFlameContainer,
        };
        // The route follows the accent since 2026-11-07 (the visionary), so it no longer matches
        // the prototype's fixed pink; its own test is below.
        expect(got.keys.toSet(), want.keys.toSet()..remove('trail'));
        for (final k in got.keys) {
          final w = _hex(want[k] as String), g = got[k]!;
          for (final f in <double Function(Color)>[
            (c) => c.r,
            (c) => c.g,
            (c) => c.b,
          ]) {
            expect(
              (_channel(f(g)) - _channel(f(w))).abs() <= 1,
              isTrue,
              reason:
                  '${a.name} $mode $k: app ${g.toARGB32().toRadixString(16)} vs prototype ${want[k]}',
            );
          }
        }
      }
    }
  });

  test('every text and fill pair passes WCAG AA in every accent and mode', () {
    for (final a in WpAccent.all) {
      for (final b in Brightness.values) {
        final p = WpPalette.of(a, b);
        for (final (name, text, fill, need) in p.pairs) {
          expect(
            wpContrast(text, fill),
            greaterThanOrEqualTo(need - 0.001),
            reason: '${a.name} ${b.name} $name',
          );
        }
      }
    }
  });

  test(
    'the route follows the accent and stands out from the map and its casing',
    () {
      double ratio(Color a, Color b) {
        final x = a.computeLuminance(), y = b.computeLuminance();
        return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
      }

      final light = <Color>{};
      for (final a in WpAccent.all) {
        final l = WpPalette.of(a, Brightness.light);
        final d = WpPalette.of(a, Brightness.dark);
        light.add(l.trail);
        expect(
          ratio(l.trail, const Color(0xFFFFFFFF)),
          greaterThanOrEqualTo(3),
          reason: '${a.name}: against the white casing',
        );
        expect(
          ratio(l.trail, l.surface3),
          greaterThanOrEqualTo(3),
          reason: a.name,
        );
        expect(
          ratio(d.trail, d.surface3),
          greaterThanOrEqualTo(3),
          reason: a.name,
        );
        expect(
          HSLColor.fromColor(l.trail).hue,
          closeTo(a.hue, 2),
          reason: a.name,
        );
      }
      expect(
        light.length,
        WpAccent.all.length,
        reason: 'each accent its own route colour',
      );
    },
  );

  test('an unknown accent name falls back to Moss', () {
    expect(WpAccent.byName('nope'), WpAccent.moss);
    expect(WpAccent.byName('Teal').hue, 178);
  });
}
