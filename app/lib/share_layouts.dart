import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'design/components.dart';
import 'design/wp_palette.dart';
import 'format.dart';
import 'models.dart';
import 'theme.dart';

/// How the numbers and the route are laid out on a share picture. Each works on its own colour,
/// over a photo, and as a see-through sticker to lay over a photo or video in another app.
enum ShareLayout {
  /// Name, the route, the numbers in a row (the first design).
  classic('Classic'),

  /// The route above, the numbers one under another, large: the usual sticker.
  stacked('Stacked'),

  /// The photo or route in a rounded window of a card, the facts beneath, like a print.
  framed('Framed'),

  /// The route and one big number.
  minimal('Minimal');

  const ShareLayout(this.label);
  final String label;
}

/// One number on the picture: its name, the value, and its unit (or none).
typedef ShareNumber = (String label, String value, String? unit);

/// Draws [layout] for one activity, 360 logical pixels wide. Words are white with a soft shadow
/// over a photo or on nothing, so they read on light and dark pictures alike; on its own colour
/// it uses the chosen accent's palette.
class ShareLayoutArt extends StatelessWidget {
  const ShareLayoutArt({
    super.key,
    required this.layout,
    required this.summary,
    required this.numbers,
    required this.accent,
    required this.dark,
    required this.track,
    required this.pieces,
    required this.background,
    required this.route,
    this.photo,
  });

  final ShareLayout layout;
  final ActivitySummary summary;
  final List<ShareNumber> numbers;
  final WpAccent accent;
  final bool dark;
  final List<(double, double)> track;
  final List<List<(double, double)>> pieces;

  /// 'plain', 'photo' or 'clear' (CardBackground in share_card.dart).
  final String background;
  final String? photo;

  /// Draws the route in white for over a photo; given by the share page.
  final Widget Function() route;

  static const _white = Color(0xFFFFFFFF);
  static const _shade = [Shadow(color: Color(0x99000000), blurRadius: 6)];

  bool get _hasPhoto => background == 'photo' && photo != null;
  bool get _over => background != 'plain';

  WaypointColors get _colors =>
      WaypointColors.of(accent, dark ? Brightness.dark : Brightness.light);

  String get _when {
    final d = DateTime.fromMillisecondsSinceEpoch(summary.startMs);
    return '${sportLabelForKey(summary.sport)}   ${monthName(d.month)} ${d.day}, ${d.year}';
  }

  Widget _photo() =>
      Image.file(File(photo!), fit: BoxFit.cover, cacheWidth: 1080);

  /// The route in the look of the layer it sits on.
  Widget _routeArt(WaypointColors c, {bool over = false}) {
    if (track.length < 2) return const SizedBox.shrink();
    if (over) return route();
    return TrackThumb(
      track,
      height: double.infinity,
      segments: pieces,
      framed: false,
    );
  }

  Widget _themed(Widget child) => Theme(
    data: buildTheme(_colors, dark ? Brightness.dark : Brightness.light),
    child: child,
  );

  /// A dark rounded band behind words that sit on a photo.
  Widget _band(Widget child) => _hasPhoto
      ? Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: const Color(0x8C000000),
            borderRadius: BorderRadius.circular(18),
          ),
          child: child,
        )
      : child;

  Text _value(
    ShareNumber n,
    Color ink,
    double size, {
    List<Shadow> shade = const [],
  }) => Text.rich(
    TextSpan(
      children: [
        TextSpan(text: n.$2),
        if (n.$3 != null)
          TextSpan(
            text: ' ${n.$3}',
            style: TextStyle(
              fontSize: size * 0.48,
              fontWeight: FontWeight.w700,
            ),
          ),
      ],
    ),
    maxLines: 1,
    style: TextStyle(
      color: ink,
      fontSize: size,
      height: 1.05,
      fontWeight: FontWeight.w800,
      fontFeatures: const [ui.FontFeature.tabularFigures()],
      shadows: shade,
    ),
  );

  /// The sport's icon, in the style the person chose (gear or figures, Appearance), as on the
  /// rest of the app.
  Widget _sport(Color ink, double size, {List<Shadow> shade = const []}) =>
      Icon(
        sportIcon(summary.sport),
        color: ink,
        size: size,
        shadows: shade,
        semanticLabel: sportLabelForKey(summary.sport),
      );

  Widget _wordmark(Color ink, {List<Shadow> shade = const []}) => Text(
    'Waypoint',
    style: TextStyle(
      color: ink,
      fontSize: 13,
      fontWeight: FontWeight.w800,
      letterSpacing: 0.6,
      shadows: shade,
    ),
  );

  Widget _stacked() {
    final c = _colors;
    final ink = _over ? _white : c.ink;
    final muted = _over ? _white : c.inkMuted;
    final shade = _over ? _shade : const <Shadow>[];
    final big = numbers.length > 3 ? 26.0 : 32.0;
    final content = Padding(
      padding: const EdgeInsets.all(Sp.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _sport(ink, 28, shade: shade),
          const SizedBox(height: Sp.xs),
          Text(
            summary.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: ink,
              fontSize: 17,
              fontWeight: FontWeight.w800,
              shadows: shade,
            ),
          ),
          const SizedBox(height: Sp.m),
          Expanded(child: _routeArt(c, over: _over)),
          const SizedBox(height: Sp.m),
          _band(
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final n in numbers) ...[
                  Text(
                    n.$1.toUpperCase(),
                    style: TextStyle(
                      color: muted,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.1,
                      shadows: shade,
                    ),
                  ),
                  _value(n, ink, big, shade: shade),
                  if (n != numbers.last) const SizedBox(height: 6),
                ],
              ],
            ),
          ),
          const SizedBox(height: Sp.m),
          _wordmark(ink, shade: shade),
        ],
      ),
    );
    return _ground(content);
  }

  Widget _minimal() {
    final c = _colors;
    final ink = _over ? _white : c.ink;
    final shade = _over ? _shade : const <Shadow>[];
    final head = numbers.first;
    final content = Padding(
      padding: const EdgeInsets.all(Sp.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: _routeArt(c, over: _over)),
          const SizedBox(height: Sp.l),
          _band(
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _value(head, ink, 60, shade: shade),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _sport(ink, 18, shade: shade),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        summary.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: ink,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          shadows: shade,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: Sp.s),
          _wordmark(ink, shade: shade),
        ],
      ),
    );
    return _ground(content);
  }

  Widget _framed() {
    final c = _colors;
    final sticker = background == 'clear';
    final window = ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: _hasPhoto
          ? Stack(
              fit: StackFit.expand,
              children: [
                _photo(),
                Padding(
                  padding: const EdgeInsets.all(Sp.l),
                  child: _routeArt(c, over: true),
                ),
              ],
            )
          : ColoredBox(
              color: c.surfaceAlt,
              child: Padding(
                padding: const EdgeInsets.all(Sp.l),
                child: _routeArt(c),
              ),
            ),
    );
    final card = Container(
      margin: sticker ? const EdgeInsets.all(14) : EdgeInsets.zero,
      padding: const EdgeInsets.all(14),
      decoration: c.card(radius: sticker ? 30 : 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: window),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _sport(c.primary, 20),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        summary.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: c.ink,
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    _wordmark(c.ink),
                  ],
                ),
                Text(_when, style: TextStyle(color: c.inkMuted, fontSize: 12)),
                const SizedBox(height: 10),
                Row(
                  children: [
                    for (final n in numbers)
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              n.$1,
                              style: TextStyle(
                                color: c.inkMuted,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            _value(n, c.ink, 20),
                          ],
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return _themed(card);
  }

  /// What the content sits on: the photo, nothing, or the card's own colour.
  Widget _ground(Widget content) {
    if (_hasPhoto) {
      return Stack(fit: StackFit.expand, children: [_photo(), content]);
    }
    if (_over) return content;
    return _themed(ColoredBox(color: _colors.surface, child: content));
  }

  @override
  Widget build(BuildContext context) => MediaQuery(
    // The card is a picture: the same whatever text size the phone uses.
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.noScaling),
    child: switch (layout) {
      ShareLayout.stacked => _stacked(),
      ShareLayout.framed => _framed(),
      ShareLayout.minimal => _minimal(),
      // The share page draws the classic one itself.
      ShareLayout.classic => const SizedBox.shrink(),
    },
  );
}
