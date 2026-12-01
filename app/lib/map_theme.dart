// The stock theme is imported from the package's source folder: it is not part of the public
// API but is the only way to start from the Protomaps style definition and adjust it.
// ignore_for_file: implementation_imports

import 'package:vector_map_tiles_pmtiles/src/themes/protomaps_themes.dart'
    show ProtomapsThemes;
import 'package:vector_map_tiles_pmtiles/src/themes/v4/_package.dart' as v4;
import 'package:vector_tile_renderer/vector_tile_renderer.dart' as vtr;

/// Our own map theme, derived from the Protomaps style (CC0).
///
/// Differences from the stock theme, all deliberate:
/// - **No network addresses.** The stock theme names sprite and glyph servers on the internet.
///   Ours has none, so a map can never ask any server for anything (PLAN.md section 2).
/// - **Simple labels.** The stock label expressions (script detection, alternate-name fallbacks)
///   are more than the renderer can evaluate, so no name was drawn. Labels here use the
///   feature's `name` only.
/// - **No icon images** (they would need the sprite sheet); place and street names remain.
vtr.Theme buildMapTheme({required bool dark}) {
  final base = dark ? v4.themeDark : v4.themeLight;
  final layers = [for (final l in base) _simplify(l)];
  return const ProtomapsThemes(glyphs: '', sprites: null).build(layers);
}

/// Visible for tests.
Map<String, Object> simplifyLayerForTest(Map<String, Object> layer) =>
    _simplify(layer);

Map<String, Object> _simplify(Map<String, Object> layer) {
  if (layer['type'] != 'symbol') return layer;
  final out = Map<String, Object>.from(layer);
  final layout = Map<String, Object>.from(
    (layer['layout'] as Map?) ?? const {},
  );
  layout['text-field'] = const ['get', 'name'];
  for (final k in const [
    'icon-image',
    'icon-size',
    'icon-allow-overlap',
    'icon-anchor',
    'icon-offset',
  ]) {
    layout.remove(k);
  }
  out['layout'] = layout;
  return out;
}
