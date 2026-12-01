import 'dart:math' show pow;

import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:material_ui/material_ui.dart';

import 'design/wp_icons.dart';
import 'design/wp_palette.dart';

/// The status bar and gesture bar: see-through, with no scrim, and icons dark on the light
/// theme and light on the dark one.
SystemUiOverlayStyle systemBars(Brightness b) {
  final dark = b == Brightness.dark;
  return SystemUiOverlayStyle(
    statusBarColor: const Color(0x00000000),
    systemNavigationBarColor: const Color(0x00000000),
    systemNavigationBarDividerColor: const Color(0x00000000),
    statusBarIconBrightness: dark ? Brightness.light : Brightness.dark,
    statusBarBrightness: dark ? Brightness.dark : Brightness.light,
    systemNavigationBarIconBrightness: dark
        ? Brightness.light
        : Brightness.dark,
    systemStatusBarContrastEnforced: false,
    systemNavigationBarContrastEnforced: false,
  );
}

/// Colour tokens (ADR 0007). Every colour comes from one accent through [WpPalette], so the
/// person's chosen accent recolours the whole app, light and dark, with every pair checked for
/// WCAG AA (test/palette_test.dart). Screens reach these as `context.wp`. The first group of
/// names is the one the app already used; the roles the overhaul added follow.
class WaypointColors {
  const WaypointColors._(this.palette);
  final WpPalette palette;

  factory WaypointColors.of(WpAccent accent, Brightness brightness) =>
      WaypointColors._(WpPalette.of(accent, brightness));

  /// The default (Moss green) in light and dark.
  static final light = WaypointColors.of(WpAccent.moss, Brightness.light);
  static final dark = WaypointColors.of(WpAccent.moss, Brightness.dark);

  /// The route and every recorded-data line, as drawn on a map. One fixed colour, never changed
  /// by the user. [route] is the same line colour in the lighter shade the dark theme needs on
  /// flat surfaces.
  Color get route => palette.trail;

  Color get paper => palette.background;
  Color get surface => palette.surface1;
  Color get surfaceAlt => palette.surface2;

  /// The third step of raised surface (sheets, menus, a pressed tile).
  Color get surfaceHigh => palette.surface3;
  Color get ink => palette.ink;
  Color get inkMuted => palette.muted;
  Color get primary => palette.primary;
  Color get onPrimary => palette.onPrimary;
  Color get primaryContainer => palette.primaryContainer;
  Color get onPrimaryContainer => palette.onPrimaryContainer;

  /// Selected items, icon tiles and tonal buttons.
  Color get selected => palette.selected;
  Color get onSelected => palette.onSelected;

  /// Badges and best efforts.
  Color get badge => palette.badge;
  Color get onBadge => palette.onBadge;

  /// Soft outline: dividers, the hairline edge of every card, and the edge of a field that is
  /// not focused.
  Color get contour => palette.outlineSoft;

  /// The one card look (polish pass, 2026-11-09): the card surface with a hairline edge, no
  /// shadow. Every card, tile and grouped row uses it, so they all match.
  BoxDecoration card({
    double radius = Rad.card,
    BorderRadiusGeometry? borderRadius,
    Color? color,
  }) => BoxDecoration(
    color: color ?? surface,
    borderRadius: borderRadius ?? BorderRadius.circular(radius),
    border: Border.all(color: contour),
  );

  /// What floats over content (the bottom bar, sheets): white in light mode, a step above the
  /// cards in dark mode, so it reads as on top.
  Color get raised =>
      palette.brightness == Brightness.light ? surface : surfaceAlt;

  /// The one shadow, for things that float over content (the bottom bar, the Record tray,
  /// sheets); cards stay flat.
  List<BoxShadow> get floatShadow => palette.brightness == Brightness.light
      ? const [
          BoxShadow(
            color: Color(0x24101412),
            blurRadius: 24,
            offset: Offset(0, 8),
          ),
          BoxShadow(
            color: Color(0x1A101412),
            blurRadius: 3,
            offset: Offset(0, 1),
          ),
        ]
      : const [
          BoxShadow(
            color: Color(0x8C000000),
            blurRadius: 28,
            offset: Offset(0, 8),
          ),
          BoxShadow(
            color: Color(0x80000000),
            blurRadius: 3,
            offset: Offset(0, 1),
          ),
        ];

  /// Strong outline: unselected controls that need to be seen (3 to 1).
  Color get outline => palette.outline;
  Color get warning => palette.warning;
  Color get positive => palette.positive;
  Color get danger => palette.danger;

  /// The support green (the same as [positive]); not a user choice.
  Color get secondary => palette.positive;
  Color get onSecondary => palette.background;

  /// Warm clay: the third colour for a third series in a chart or split (never for actions).
  Color get tertiary => palette.brightness == Brightness.dark
      ? const Color(0xFFE59A72)
      : const Color(0xFFA4532B);

  /// Streak flame: a fixed warm hue in every accent.
  Color get flame => palette.flame;
  Color get onFlame => palette.onFlame;
  Color get flameContainer => palette.flameContainer;
  Color get onFlameContainer => palette.onFlameContainer;
}

/// The tokens, reachable from any widget as `context.wp`.
class WaypointTokens extends ThemeExtension<WaypointTokens> {
  const WaypointTokens(this.c);
  final WaypointColors c;

  @override
  WaypointTokens copyWith() => this;

  @override
  WaypointTokens lerp(covariant WaypointTokens? other, double t) =>
      t < 0.5 ? this : (other ?? this);
}

extension WaypointContext on BuildContext {
  WaypointColors get wp =>
      Theme.of(this).extension<WaypointTokens>()?.c ?? WaypointColors.light;
}

/// WCAG 2.x contrast ratio between two opaque colors (1.0 to 21.0).
double contrastRatio(Color a, Color b) {
  double lum(Color c) {
    double ch(double v) =>
        v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4).toDouble();
    return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
  }

  final la = lum(a), lb = lum(b);
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

/// Corner radii (ADR 0007, the Android Material 3 Expressive scale): buttons and chips are
/// [pill] (full round); fields use [field]; cards, grouped rows, maps and banners [card]; menus
/// [menu]; sheets and dialogs [sheet]; tiles and thumbnails inside a card [inner] so nested
/// corners run parallel; tiny chart marks [mark].
class Rad {
  static const double mark = 4,
      inner = 16,
      field = 21,
      menu = 29,
      card = 31,
          // A small card or tile (a ready tile on Record, a note): the same look, a smaller corner.
          tile =
          26,
          // A photo or video inside a card: the card corner less the 8 dp it is inset by, so the
          // two curves run parallel (Material 3: nested shapes get smaller corners).
          media =
          23,
      sheet = 36,
      pill = 999;
}

/// Spacing on a 4-point grid (spec 2.3).

class Sp {
  static const double xs = 4,
      s = 8,
      m = 12,
      l = 16,
      xl = 24,
      xxl = 32,
      huge = 48;
}

/// The app typeface (style guide "Typeface and numbers"): Google Sans Flex, bundled in
/// assets/fonts under the SIL Open Font Licence, never downloaded.
const wpFontFamily = 'GoogleSansFlex';

/// Equal-width digits, so times, paces and counts never shift sideways as they change.
const wpTabular = [FontFeature.tabularFigures()];

/// Every style in [t] with the app typeface and equal-width digits.
TextTheme _everywhere(TextTheme t) {
  TextStyle? f(TextStyle? x) => x?.copyWith(
    fontFamily: wpFontFamily,
    fontFeatures: wpTabular,
    // Material adds 0.1 to 0.5 of tracking; the approved design has none.
    letterSpacing: 0,
  );
  return t.copyWith(
    displayLarge: f(t.displayLarge),
    displayMedium: f(t.displayMedium),
    displaySmall: f(t.displaySmall),
    headlineLarge: f(t.headlineLarge),
    headlineMedium: f(t.headlineMedium),
    headlineSmall: f(t.headlineSmall),
    titleLarge: f(t.titleLarge),
    titleMedium: f(t.titleMedium),
    titleSmall: f(t.titleSmall),
    bodyLarge: f(t.bodyLarge),
    bodyMedium: f(t.bodyMedium),
    bodySmall: f(t.bodySmall),
    labelLarge: f(t.labelLarge),
    labelMedium: f(t.labelMedium),
    labelSmall: f(t.labelSmall),
  );
}

ThemeData buildTheme(WaypointColors c, Brightness b) {
  final scheme = ColorScheme(
    brightness: b,
    primary: c.primary,
    onPrimary: c.onPrimary,
    secondary: c.secondary,
    onSecondary: c.onSecondary,
    tertiary: c.tertiary,
    onTertiary: c.paper,
    error: c.danger,
    onError: c.paper,
    surface: c.paper,
    onSurface: c.ink,
    onSurfaceVariant: c.inkMuted,
    outline: c.outline,
    outlineVariant: c.contour,
    surfaceContainerHighest: c.surfaceHigh,
    surfaceContainerHigh: c.surfaceHigh,
    surfaceContainer: c.surfaceAlt,
    surfaceContainerLow: c.surface,
    primaryContainer: c.primaryContainer,
    onPrimaryContainer: c.onPrimaryContainer,
    secondaryContainer: c.selected,
    onSecondaryContainer: c.onSelected,
    tertiaryContainer: c.badge,
    onTertiaryContainer: c.onBadge,
    surfaceContainerLowest: c.paper,
  );
  const cardRadius = BorderRadius.all(Radius.circular(Rad.card));
  const inputRadius = BorderRadius.all(Radius.circular(Rad.field));
  final base = b == Brightness.dark
      ? Typography.material2021().white
      : Typography.material2021().black;
  const tab = wpTabular;
  final text = _everywhere(
    base
        .apply(bodyColor: c.ink, displayColor: c.ink)
        .copyWith(
          headlineSmall: base.headlineSmall?.copyWith(
            color: c.ink,
            fontWeight: FontWeight.w700,
          ),
          titleLarge: base.titleLarge?.copyWith(
            color: c.ink,
            fontWeight: FontWeight.w700,
            fontSize: 22,
            height: 1.2,
          ),
          titleMedium: base.titleMedium?.copyWith(
            color: c.ink,
            fontWeight: FontWeight.w700,
          ),
          titleSmall: base.titleSmall?.copyWith(
            color: c.ink,
            fontWeight: FontWeight.w700,
          ),
          bodyLarge: base.bodyLarge?.copyWith(color: c.ink, fontFeatures: tab),
          bodyMedium: base.bodyMedium?.copyWith(
            color: c.ink,
            fontFeatures: tab,
          ),
          bodySmall: base.bodySmall?.copyWith(
            color: c.inkMuted,
            fontFeatures: tab,
          ),
          labelMedium: base.labelMedium?.copyWith(
            color: c.inkMuted,
            fontWeight: FontWeight.w600,
          ),
          labelSmall: base.labelSmall?.copyWith(
            color: c.inkMuted,
            fontFeatures: tab,
          ),
        ),
  );
  return ThemeData(
    useMaterial3: true,
    fontFamily: wpFontFamily,
    colorScheme: scheme,
    extensions: [WaypointTokens(c)],
    scaffoldBackgroundColor: c.paper,
    dividerColor: c.contour,
    dividerTheme: DividerThemeData(color: c.contour, space: 1, thickness: 1),
    textTheme: text,
    appBarTheme: AppBarTheme(
      backgroundColor: c.paper,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      systemOverlayStyle: systemBars(b),
      titleTextStyle: text.titleLarge,
      iconTheme: IconThemeData(color: c.ink),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: c.surface,
      surfaceTintColor: Colors.transparent,
      margin: EdgeInsets.zero,
      shape: const RoundedRectangleBorder(borderRadius: cardRadius),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 48),
        textStyle: const TextStyle(
          fontFamily: wpFontFamily,
          fontWeight: FontWeight.w700,
          fontSize: 14,
          fontFeatures: wpTabular,
        ),
        shape: const StadiumBorder(),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(48, 48),
        foregroundColor: c.ink,
        textStyle: const TextStyle(
          fontFamily: wpFontFamily,
          fontWeight: FontWeight.w600,
          fontSize: 15,
          fontFeatures: wpTabular,
        ),
        side: BorderSide(color: c.contour),
        shape: const StadiumBorder(),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 48),
        foregroundColor: c.ink,
        textStyle: const TextStyle(
          fontFamily: wpFontFamily,
          fontWeight: FontWeight.w700,
          fontSize: 15,
          fontFeatures: wpTabular,
          decoration: TextDecoration.underline,
        ),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: c.paper,
      selectedColor: c.selected,
      checkmarkColor: c.onSelected,
      showCheckmark: true,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      side: WidgetStateBorderSide.resolveWith(
        (s) => s.contains(WidgetState.selected)
            ? const BorderSide(color: Colors.transparent)
            : BorderSide(color: c.outline),
      ),
      labelStyle: TextStyle(
        fontFamily: wpFontFamily,
        fontSize: 16,
        color: c.ink,
        fontWeight: FontWeight.w600,
        fontFeatures: wpTabular,
      ),
      secondaryLabelStyle: TextStyle(
        fontFamily: wpFontFamily,
        fontSize: 16,
        color: c.onSelected,
        fontWeight: FontWeight.w600,
        fontFeatures: wpTabular,
      ),
      shape: const StadiumBorder(),
    ),
    // Sliders in the accent: the filled part and the handle, a quiet track, the value in a
    // filled bubble while dragging (WpSlider).
    sliderTheme: SliderThemeData(
      // The 2024 Material design (slim handle, gap in the track), for every slider.
      // ignore: deprecated_member_use
      year2023: false,
      activeTrackColor: c.primary,
      // The empty part in the outline colour, at least 3 to 1 on the page (WCAG 1.4.11).
      inactiveTrackColor: c.outline,
      thumbColor: c.primary,
      activeTickMarkColor: c.onPrimary.withValues(alpha: 0.7),
      inactiveTickMarkColor: c.primary.withValues(alpha: 0.5),
      valueIndicatorColor: c.ink,
      valueIndicatorTextStyle: TextStyle(
        fontFamily: wpFontFamily,
        color: c.paper,
        fontSize: 14,
        fontWeight: FontWeight.w700,
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? c.selected : c.surface,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected)
              ? c.onSelected
              : s.contains(WidgetState.disabled)
              ? c.inkMuted.withValues(alpha: 0.55)
              : c.ink,
        ),
        side: WidgetStatePropertyAll(BorderSide(color: c.contour)),
        shape: const WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: inputRadius),
        ),
        // The app font must be named here: a button style replaces the inherited style, so
        // without it the labels fell back to the phone's own font.
        textStyle: const WidgetStatePropertyAll(
          TextStyle(
            fontFamily: wpFontFamily,
            fontSize: 14,
            fontWeight: FontWeight.w700,
            fontFeatures: wpTabular,
          ),
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.surfaceAlt,
      // The Material 3 filled field: the label sits inside, and the shape is a full round
      // rectangle with no outline.
      border: const UnderlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide.none,
      ),
      enabledBorder: const UnderlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide.none,
      ),
      focusedBorder: UnderlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide(color: c.primary, width: 2),
      ),
      errorBorder: UnderlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide(color: c.danger, width: 2),
      ),
      focusedErrorBorder: UnderlineInputBorder(
        borderRadius: inputRadius,
        borderSide: BorderSide(color: c.danger, width: 2),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.surfaceAlt,
      indicatorColor: c.selected,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      height: 72,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (s) => TextStyle(
          color: s.contains(WidgetState.selected) ? c.primary : c.inkMuted,
          fontSize: 12,
          fontWeight: FontWeight.w700,
          fontFeatures: wpTabular,
        ),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (s) => IconThemeData(
          color: s.contains(WidgetState.selected) ? c.primary : c.inkMuted,
        ),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: c.surface,
      indicatorColor: c.selected,
      selectedIconTheme: IconThemeData(color: c.onSelected),
      unselectedIconTheme: IconThemeData(color: c.inkMuted),
      // The same labels as the bottom bar, so a phone and a tablet read alike.
      minWidth: 88,
      selectedLabelTextStyle: TextStyle(
        color: c.primary,
        fontSize: 12,
        fontWeight: FontWeight.w700,
        fontFeatures: wpTabular,
      ),
      unselectedLabelTextStyle: TextStyle(
        color: c.inkMuted,
        fontSize: 12,
        fontWeight: FontWeight.w700,
        fontFeatures: wpTabular,
      ),
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: c.primary,
      unselectedLabelColor: c.inkMuted,
      indicatorColor: c.primary,
      dividerColor: c.contour,
      labelStyle: const TextStyle(
        fontWeight: FontWeight.w700,
        fontSize: 14,
        fontFeatures: wpTabular,
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbIcon: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected)
            ? Icon(WpIcons.check, size: 16, color: c.primary)
            : null,
      ),
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? c.onPrimary : c.outline,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? c.primary : c.surfaceHigh,
      ),
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected)
            ? const Color(0x00000000)
            : c.outline,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: c.ink,
      contentTextStyle: TextStyle(color: c.paper, fontFeatures: wpTabular),
      behavior: SnackBarBehavior.floating,
      shape: const RoundedRectangleBorder(borderRadius: inputRadius),
    ),
    dialogTheme: DialogThemeData(
      // Wide enough for two side-by-side buttons in the app typeface; never wider than 560.
      constraints: const BoxConstraints(minWidth: 340, maxWidth: 560),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      backgroundColor: c.surfaceAlt,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(Rad.sheet)),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      // The lighter surface, so the tonal rows and fields inside stand out from it (ADR 0007).
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Rad.sheet)),
      ),
    ),
    listTileTheme: ListTileThemeData(iconColor: c.inkMuted, textColor: c.ink),
  );
}
