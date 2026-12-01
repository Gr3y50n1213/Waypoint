import 'dart:math' as math;
import 'dart:ui';

/// One accent a person can choose in Settings: a name, a hue (0 to 360) and a saturation (0 to
/// 100). Everything else in the palette is worked out from these two numbers.
class WpAccent {
  const WpAccent(this.name, this.hue, this.sat);
  final String name;
  final double hue;
  final double sat;

  /// Moss green, the default.
  static const moss = WpAccent('Moss', 154, 40);
  static const all = <WpAccent>[
    moss,
    WpAccent('Blue', 212, 66),
    WpAccent('Trail orange', 18, 86),
    WpAccent('Teal', 178, 62),
    WpAccent('Clay', 8, 56),
    WpAccent('Gold', 42, 74),
    WpAccent('Plum', 292, 34),
    WpAccent('Slate', 210, 14),
  ];

  static WpAccent byName(String? name) =>
      all.firstWhere((a) => a.name == name, orElse: () => moss);
}

/// Every colour the app uses, worked out from one accent for light or dark. This is the single
/// place colours are decided (ADR 0007). Each text-on-fill pair is nudged until it passes WCAG
/// AA (4.5 to 1); the test in test/palette_test.dart checks every accent in both modes.
///
/// The recipe is the one the approved prototype uses, so the app and the prototype agree.
class WpPalette {
  const WpPalette._({
    required this.brightness,
    required this.primary,
    required this.onPrimary,
    required this.primaryContainer,
    required this.onPrimaryContainer,
    required this.background,
    required this.surface1,
    required this.surface2,
    required this.surface3,
    required this.ink,
    required this.muted,
    required this.outline,
    required this.outlineSoft,
    required this.positive,
    required this.warning,
    required this.danger,
    required this.selected,
    required this.onSelected,
    required this.badge,
    required this.onBadge,
    required this.flame,
    required this.onFlame,
    required this.flameContainer,
    required this.onFlameContainer,
    required this.trail,
  });

  final Brightness brightness;

  /// The main action, the active tab, the Record button, the current selection (UI spec 2.1).
  final Color primary, onPrimary;
  final Color primaryContainer, onPrimaryContainer;

  /// The page and three steps of raised surface, each a little further from the page.
  final Color background, surface1, surface2, surface3;
  final Color ink, muted;

  /// Strong outline (fields, unselected controls) and soft outline (dividers, card edges).
  final Color outline, outlineSoft;
  final Color positive, warning, danger;

  /// Secondary container: selected items, icon tiles, tonal buttons.
  final Color selected, onSelected;

  /// Tertiary container: badges and best efforts.
  final Color badge, onBadge;

  /// Streak flame: a fixed warm hue, checked in every accent.
  final Color flame, onFlame, flameContainer, onFlameContainer;

  /// The route and every recorded-data line. One fixed colour, never user-changed.
  /// The route on maps, charts and share pictures: a vivid version of the chosen accent (the
  /// visionary, 2026-11-07), always with a white casing on maps.
  final Color trail;

  /// The palette for [accent] in [brightness].
  factory WpPalette.of(WpAccent accent, Brightness brightness) {
    final h = accent.hue, s = accent.sat;
    return brightness == Brightness.light ? _light(h, s) : _dark(h, s);
  }

  static WpPalette _light(double h, double s) {
    var l = 42.0;
    while ((_cr(_hsl(h, s, l), _white) < 4.5 ||
            _cr(_hsl(h, s, l), _hsl(h, 24, 92)) < 4.5) &&
        l > 8) {
      l--;
    }
    var f = 46.0;
    while (_cr(_hsl(18, 88, f), _white) < 4.5 && f > 8) {
      f--;
    }
    final rs = math.max(s, 62.0);
    var rl = 46.0;
    // Against its white casing, the light map land (E4DFD0) and the lightest surface.
    while ((_cr(_hsl(h, rs, rl), _white) < 3 ||
            _cr(_hsl(h, rs, rl), const Color(0xFFE4DFD0)) < 3 ||
            _cr(_hsl(h, rs, rl), _hsl(h, 22, 88)) < 3) &&
        rl > 10) {
      rl--;
    }
    return WpPalette._(
      brightness: Brightness.light,
      primary: _hsl(h, s, l),
      onPrimary: _white,
      primaryContainer: _hsl(h, math.min(s + 10, 40), 87),
      onPrimaryContainer: _hsl(h, s, 14),
      // Polish pass (2026-11-09): a soft grey page with white cards and a hairline edge, and
      // darker text, so cards stand out and grey text reads easily.
      background: _hsl(h, 10, 94),
      surface1: _white,
      surface2: _hsl(h, 12, 92),
      surface3: _hsl(h, 12, 88),
      ink: _hsl(h, 10, 7),
      muted: _hsl(h, 6, 32),
      outline: _hsl(h, 7, 46),
      outlineSoft: _hsl(h, 8, 86),
      positive: const Color(0xFF2F6B4F),
      warning: const Color(0xFF8F5A06),
      danger: const Color(0xFFB3261E),
      selected: _hsl(h + 22, 34, 87),
      onSelected: _hsl(h + 22, 44, 14),
      badge: _hsl(h + 66, 46, 85),
      onBadge: _hsl(h + 66, 52, 14),
      flame: _hsl(18, 88, f),
      onFlame: _white,
      flameContainer: _hsl(30, 92, 90),
      onFlameContainer: _hsl(18, 70, 15),
      trail: _hsl(h, rs, rl),
    );
  }

  static WpPalette _dark(double h, double s) {
    final on = _hsl(h, s, 10);
    var l = 66.0;
    while (_cr(_hsl(h, s * .85, l), on) < 4.5 && l < 96) {
      l++;
    }
    final ofl = _hsl(18, 60, 10);
    var f = 60.0;
    while (_cr(_hsl(24, 92, f), ofl) < 4.5 && f < 96) {
      f++;
    }
    final rs = math.max(s, 62.0);
    var rl = 60.0;
    while (_cr(_hsl(h, rs, rl), _hsl(h, 14, 21)) < 3 && rl < 92) {
      rl++;
    }
    return WpPalette._(
      brightness: Brightness.dark,
      primary: _hsl(h, s * .85, l),
      onPrimary: on,
      primaryContainer: _hsl(h, math.min(s * .55 + 8, 38), 26),
      onPrimaryContainer: _hsl(h, s, 92),
      // Polish pass (2026-11-09): a near-black page, cards a step up with a hairline edge,
      // and brighter text.
      background: _hsl(h, 8, 4),
      surface1: _hsl(h, 8, 11),
      surface2: _hsl(h, 8, 14),
      surface3: _hsl(h, 7, 19),
      ink: _hsl(h, 6, 95),
      muted: _hsl(h, 5, 72),
      outline: _hsl(h, 6, 52),
      outlineSoft: _hsl(h, 7, 21),
      positive: const Color(0xFF6CC59A),
      warning: const Color(0xFFE3B341),
      danger: const Color(0xFFF2877F),
      // 24, not 27: grey words in a selected row reach 4.5 to 1 with every accent.
      selected: _hsl(h + 22, 22, 24),
      onSelected: _hsl(h + 22, 34, 90),
      badge: _hsl(h + 66, 28, 29),
      onBadge: _hsl(h + 66, 40, 90),
      flame: _hsl(24, 92, f),
      onFlame: ofl,
      flameContainer: _hsl(22, 38, 22),
      onFlameContainer: _hsl(30, 80, 91),
      trail: _hsl(h, rs, rl),
    );
  }

  /// Every pair that must keep its contrast, named, with the ratio it needs: 4.5 to 1 for
  /// text, 3 to 1 for outlines, icons and the route line (WCAG AA). Same list as the prototype.
  List<(String, Color, Color, double)> get pairs => [
    ('ink / background', ink, background, 4.5),
    ('ink / surface1', ink, surface1, 4.5),
    ('ink / surface2', ink, surface2, 4.5),
    ('ink / surface3', ink, surface3, 4.5),
    ('muted / background', muted, background, 4.5),
    ('muted / surface1', muted, surface1, 4.5),
    ('muted / surface2', muted, surface2, 4.5),
    ('muted / surface3', muted, surface3, 4.5),
    ('onPrimary / primary', onPrimary, primary, 4.5),
    (
      'onPrimaryContainer / primaryContainer',
      onPrimaryContainer,
      primaryContainer,
      4.5,
    ),
    ('onSelected / selected', onSelected, selected, 4.5),
    ('onBadge / badge', onBadge, badge, 4.5),
    ('warning / surface1', warning, surface1, 4.5),
    ('danger / surface1', danger, surface1, 4.5),
    ('positive / surface1', positive, surface1, 4.5),
    ('danger / background', danger, background, 4.5),
    ('primary / background', primary, background, 4.5),
    ('primary / surface1', primary, surface1, 4.5),
    ('primary / surface2', primary, surface2, 4.5),
    ('outline / background', outline, background, 3),
    ('outline / surface1', outline, surface1, 3),
    ('trail / surface3', trail, surface3, 3),
    ('onFlame / flame', onFlame, flame, 4.5),
    (
      'onFlameContainer / flameContainer',
      onFlameContainer,
      flameContainer,
      4.5,
    ),
    ('flame / flameContainer', flame, flameContainer, 3),
  ];
}

const _white = Color(0xFFFFFFFF);

/// CSS-style hsl(): hue and saturation rounded to whole numbers and lightness to a tenth, as the
/// prototype does, then converted to 8-bit colour.
Color _hsl(double hue, double sat, double light) {
  final h = (hue.roundToDouble() % 360 + 360) % 360;
  final s = sat.roundToDouble() / 100;
  final l = (light * 10).roundToDouble() / 10 / 100;
  final a = s * math.min(l, 1 - l);
  double f(int n) {
    final k = (n + h / 30) % 12;
    return l - a * math.max(-1, math.min(math.min(k - 3, 9 - k), 1));
  }

  int c(double v) => (v * 255).round().clamp(0, 255);
  return Color.fromARGB(255, c(f(0)), c(f(8)), c(f(4)));
}

double _lum(Color c) {
  double ch(double v) =>
      v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
}

double _cr(Color a, Color b) {
  final x = _lum(a), y = _lum(b);
  return (math.max(x, y) + .05) / (math.min(x, y) + .05);
}

/// WCAG 2.x contrast ratio between two opaque colours (1.0 to 21.0).
double wpContrast(Color a, Color b) => _cr(a, b);
