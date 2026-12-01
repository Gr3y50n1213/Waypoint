import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'wp_icons.dart';
import 'wp_shapes.dart';

/// Up to two letters for a picture with no photo: first letters of the first two words, else the
/// first two letters.
String initialsOf(String name) {
  final words = name
      .trim()
      .split(RegExp(r'[\s._-]+'))
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.isEmpty) return '?';
  String first(String w) => String.fromCharCode(w.runes.first);
  if (words.length == 1) {
    final w = words.first.runes.take(2);
    return String.fromCharCodes(w).toUpperCase();
  }
  return (first(words[0]) + first(words[1])).toUpperCase();
}

/// A profile picture in the cookie shape: the photo when there is one, else the same plain figure
/// for everyone (no letters guessed from a name), on a quiet neutral.
class WpAvatar extends StatelessWidget {
  const WpAvatar({
    super.key,
    required this.name,
    this.photo,
    this.size = 44,
    this.ring = false,
    this.own = false,
  });
  final String name;

  /// Your own picture (kept for callers: every picture without a photo now looks the same).
  final bool own;
  final Uint8List? photo;
  final double size;

  /// A ring in the page colour, so the picture sits cleanly over a cover.
  final bool ring;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final photo = this.photo;
    final (bg, fg) = (c.surfaceHigh, c.inkMuted);
    final face = WpCookie(
      size: size,
      color: photo != null ? c.surfaceAlt : bg,
      child: photo != null
          ? Image.memory(
              photo,
              width: size * 1.2,
              height: size * 1.2,
              fit: BoxFit.cover,
              // Decoded at the size drawn, not the photo's own size: lists hold many faces.
              cacheWidth: (size * 1.2 * MediaQuery.devicePixelRatioOf(context))
                  .ceil(),
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => _figure(fg),
            )
          : _figure(fg),
    );
    return Semantics(
      label: 'Profile picture of $name',
      image: true,
      excludeSemantics: true,
      child: ring
          ? WpCookie(size: size + 8, color: c.paper, child: face)
          : face,
    );
  }

  Widget _figure(Color fg) => Icon(
    WpIcons.personFilled,
    size: size * 0.56,
    color: fg,
  );
}

/// A person's own colours for their picture when they have none: a pastel tint and dark text of
/// the same hue (light), or a deep tint and pale text (dark). The text passes 4.5 to 1.
(Color, Color) personTint(String name, Brightness brightness) {
  var h = 0;
  for (final u in name.codeUnits) {
    h = (h * 31 + u) & 0x7fffffff;
  }
  final hue = (h % 360).toDouble();
  return brightness == Brightness.light
      ? (
          HSLColor.fromAHSL(1, hue, 0.38, 0.86).toColor(),
          HSLColor.fromAHSL(1, hue, 0.50, 0.24).toColor(),
        )
      : (
          HSLColor.fromAHSL(1, hue, 0.26, 0.26).toColor(),
          HSLColor.fromAHSL(1, hue, 0.60, 0.88).toColor(),
        );
}

/// The cover across the top of a profile: the person's photo, or contour lines in the theme's
/// colours so a profile with no photo still looks finished.
class WpCover extends StatelessWidget {
  const WpCover({super.key, this.photo, this.aspect = 3});
  final Uint8List? photo;
  final double aspect;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final p = photo;
    return AspectRatio(
      aspectRatio: aspect,
      child: ExcludeSemantics(
        child: ClipRect(
          child: p != null
              ? Image.memory(
                  p,
                  fit: BoxFit.cover,
                  cacheWidth:
                      (MediaQuery.sizeOf(context).width *
                              MediaQuery.devicePixelRatioOf(context))
                          .ceil()
                          .clamp(320, 2048),
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => _pattern(c),
                )
              : _pattern(c),
        ),
      ),
    );
  }

  Widget _pattern(WaypointColors c) => CustomPaint(
    painter: _ContourPainter(back: c.surfaceAlt, line: c.contour),
    child: const SizedBox.expand(),
  );
}

class _ContourPainter extends CustomPainter {
  _ContourPainter({required this.back, required this.line});
  final Color back;
  final Color line;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = back);
    final stroke = Paint()
      ..color = line
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;
    for (var i = 0; i < 6; i++) {
      final y = size.height * (0.12 + i * 0.15);
      final path = Path()..moveTo(-10, y + size.height * 0.1);
      path.cubicTo(
        size.width * 0.18,
        y - size.height * 0.2,
        size.width * 0.34,
        y + size.height * 0.3,
        size.width * 0.52,
        y + size.height * 0.05,
      );
      path.cubicTo(
        size.width * 0.7,
        y - size.height * 0.22,
        size.width * 0.86,
        y + size.height * 0.12,
        size.width + 10,
        y - size.height * 0.02,
      );
      canvas.drawPath(path, stroke);
    }
  }

  @override
  bool shouldRepaint(_ContourPainter old) =>
      old.back != back || old.line != line;
}

/// The top of a profile: the cover, with the picture overlapping its lower left and [actions] to
/// the right of the picture.
class WpProfileHeader extends StatelessWidget {
  const WpProfileHeader({
    super.key,
    required this.name,
    this.cover,
    this.avatar,
    this.actions = const [],
    this.avatarSize = 80,
  });

  /// The cover's rounded corners, matching the cards on the page.
  static const double coverRadius = 20;
  final String name;
  final Uint8List? cover;
  final Uint8List? avatar;
  final List<Widget> actions;
  final double avatarSize;

  @override
  Widget build(BuildContext context) {
    // The picture sits half over the cover and half over the row of buttons below it.
    final overlap = avatarSize * 0.5;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Stack(
          clipBehavior: Clip.none,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(coverRadius),
              child: WpCover(photo: cover),
            ),
            Positioned(
              left: Sp.l,
              bottom: -overlap,
              child: WpAvatar(
                name: name,
                photo: avatar,
                size: avatarSize,
                ring: true,
              ),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, 0),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: overlap + Sp.s),
            child: Align(
              alignment: Alignment.topRight,
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: Sp.s,
                runSpacing: Sp.s,
                children: actions,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Labels along the top of a section with a line under the chosen one.
class WpTabStrip extends StatelessWidget {
  const WpTabStrip({
    super.key,
    required this.labels,
    required this.selected,
    required this.onChanged,
  });
  final List<String> labels;
  final int selected;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.contour, width: 1.5)),
      ),
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++)
            Expanded(
              child: Semantics(
                button: true,
                selected: i == selected,
                child: InkWell(
                  onTap: () => onChanged(i),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 48),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: i == selected ? c.primary : Colors.transparent,
                          width: 3,
                        ),
                      ),
                    ),
                    child: Text(
                      labels[i],
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: i == selected ? c.primary : c.inkMuted,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
