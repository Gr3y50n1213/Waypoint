import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'wp_controls.dart';

import '../format.dart';
import '../models.dart';
import '../theme.dart';
import 'wp_icons.dart';
import 'wp_haptics.dart';
import 'wp_press.dart';

// ---------------------------------------------------------------------------------------------
// Sports: an icon and a label. One accent colour for every sport, so the Feed and the Log read
// as one app (the visionary, 2026-11-05); the icon and the word tell sports apart.
// ---------------------------------------------------------------------------------------------

/// The icon for a sport: its gear (shoe, bicycle, footprints, boot, pool, barbell, lotus) or, in
/// Settings, a figure. Unknown sports get a chart.
IconData sportIcon(String key) => key == 'locked'
    ? WpIcons.lock
    : WpIcons.sport(key) == WpIcons.activities
    ? WpIcons.chart
    : WpIcons.sport(key);

/// The colour of a sport's badge: the accent, the same for every sport.
Color sportColor(BuildContext context, String key) => context.wp.primary;

/// Colours for parts of a whole (a split of sports), by size: the accent, moss green, clay,
/// then muted ink for the rest.
Color shareColor(BuildContext context, int rank) {
  final c = context.wp;
  return switch (rank) {
    0 => c.primary,
    1 => c.secondary,
    2 => c.tertiary,
    _ => c.inkMuted,
  };
}

/// Round sport icon on a tint of the sport colour.
class SportBadge extends StatelessWidget {
  const SportBadge(this.sport, {super.key, this.size = 40});
  final String sport;
  final double size;

  @override
  Widget build(BuildContext context) {
    final color = sportColor(context, sport);
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: Color.alphaBlend(
            color.withValues(alpha: 0.12),
            context.wp.surface,
          ),
          shape: BoxShape.circle,
        ),
        child: Icon(sportIcon(sport), color: color, size: size * 0.58),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Basic building blocks
// ---------------------------------------------------------------------------------------------

/// A flat card with a 1 px border and 20-point corners; tappable when [onTap] is given, and
/// then it presses in slightly and springs back.
class WpCard extends StatelessWidget {
  const WpCard({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.padding = const EdgeInsets.all(Sp.l),
    this.selected = false,
    this.margin,
  });
  final Widget child;
  final VoidCallback? onTap;

  /// Quick actions when held down; plays the long-press haptic.
  final VoidCallback? onLongPress;
  final EdgeInsetsGeometry padding;
  final bool selected;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final card = Container(
      width: double.infinity,
      margin: margin,
      decoration: selected
          ? BoxDecoration(
              color: c.selected,
              borderRadius: BorderRadius.circular(Rad.card),
              border: Border.all(color: c.primary, width: 2),
            )
          : c.card(),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          onLongPress: withHaptic(onLongPress, WpHaptic.longPress),
          // A tappable card is a button to a screen reader; the role joins the ink's node.
          child: Semantics(
            button: onTap != null || onLongPress != null ? true : null,
            child: Padding(padding: padding, child: child),
          ),
        ),
      ),
    );
    return onTap == null && onLongPress == null
        ? card
        : WpPress(scale: 0.985, haptic: null, child: card);
  }
}

class SectionHeader extends StatelessWidget {
  const SectionHeader(this.title, {super.key, this.trailing});
  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: Sp.xl, bottom: Sp.s),
    child: Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(title, style: Theme.of(context).textTheme.titleMedium),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

enum PillTone { neutral, positive, warning, danger, accent }

/// Short status text with an optional icon: audience, PR, data warning, "entered by hand".
class Pill extends StatelessWidget {
  const Pill(this.label, {super.key, this.icon, this.tone = PillTone.neutral});
  final String label;
  final IconData? icon;
  final PillTone tone;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final color = switch (tone) {
      PillTone.neutral => c.inkMuted,
      PillTone.positive => c.positive,
      PillTone.warning => c.warning,
      PillTone.danger => c.danger,
      PillTone.accent => c.primary,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        // 12%: every accent's words reach 4.5 to 1 on it (WCAG 1.4.3).
        color: Color.alphaBlend(color.withValues(alpha: 0.12), c.surface),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 5),
          ],
          Flexible(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: color,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One honest sentence and at most one action. No illustration.
class EmptyState extends StatelessWidget {
  const EmptyState(
    this.message, {
    super.key,
    this.icon,
    this.actionLabel,
    this.onAction,
  });
  final String message;
  final IconData? icon;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return WpCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (icon != null) ...[
            Icon(icon, color: context.wp.inkMuted),
            const SizedBox(height: Sp.s),
          ],
          Text(message, style: t.textTheme.bodyLarge),
          if (actionLabel != null) ...[
            const SizedBox(height: Sp.m),
            WpButton.primary(onPressed: onAction, child: Text(actionLabel!)),
          ],
        ],
      ),
    );
  }
}

/// A banner for offline, data-quality and similar notices.
class NoticeBanner extends StatelessWidget {
  const NoticeBanner(
    this.text, {
    super.key,
    this.tone = PillTone.warning,
    this.icon = WpIcons.info,
    this.action,
    this.title,
    this.actionBelow = false,
  });
  final String text;
  final PillTone tone;
  final IconData icon;

  /// A button at the end, for a notice you can act on at once (Follow back).
  final Widget? action;

  /// A short heading above [text], for a notice that needs explaining.
  final String? title;

  /// Puts [action] under the text instead of beside it, for a longer notice.
  final bool actionBelow;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final t = Theme.of(context).textTheme;
    final color = tone == PillTone.danger
        ? c.danger
        : tone == PillTone.positive
        ? c.positive
        : c.warning;
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title != null) Text(title!, style: t.titleSmall),
        Text(text, style: t.bodyMedium),
        if (action != null && actionBelow) ...[const SizedBox(height: Sp.s), action!],
      ],
    );
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(
        color: Color.alphaBlend(color.withValues(alpha: 0.16), c.surface),
        borderRadius: BorderRadius.circular(Rad.field + 4),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 24),
          const SizedBox(width: Sp.m),
          Expanded(child: words),
          if (action != null && !actionBelow) ...[const SizedBox(width: Sp.m), action!],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Stats
// ---------------------------------------------------------------------------------------------

/// A number with a small label above it (statLarge or statHero).
class StatTile extends StatelessWidget {
  const StatTile(
    this.label,
    this.value, {
    super.key,
    this.unit,
    this.hero = false,
    this.valueSize,
  });
  final String label;
  final String value;
  final String? unit;
  final bool hero;

  /// Size of the number when it is not the hero (default 28).
  final double? valueSize;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Semantics(
      label: '$label ${unit == null ? value : '$value $unit'}',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: t.textTheme.labelMedium),
          const SizedBox(height: 2),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    value,
                    style: TextStyle(
                      color: t.colorScheme.onSurface,
                      fontSize: hero ? 56 : (valueSize ?? 28),
                      height: hero ? 60 / 56 : 1.15,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
              if (unit != null) ...[
                const SizedBox(width: 4),
                Text(unit!, style: t.textTheme.labelMedium),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// Stat tiles in an evenly spaced row, wrapping on narrow or very large text.
class StatRow extends StatelessWidget {
  const StatRow(this.tiles, {super.key});
  final List<Widget> tiles;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final scale = MediaQuery.textScalerOf(context).scale(1);
      final perRow = scale > 1.5 ? 2 : math.min(tiles.length, 4);
      final gap = Sp.l;
      final w = (box.maxWidth - gap * (perRow - 1)) / perRow;
      return Wrap(
        spacing: gap,
        runSpacing: Sp.l,
        children: [for (final t in tiles) SizedBox(width: w, child: t)],
      );
    },
  );
}

// ---------------------------------------------------------------------------------------------
// Route thumbnail (offline, drawn from the track; privacy zones will trim it later)
// ---------------------------------------------------------------------------------------------

class TrackThumb extends StatelessWidget {
  const TrackThumb(
    this.track, {
    super.key,
    this.height = 132,
    this.segments = const [],
    this.framed = true,
    this.radius = Rad.inner,
  });
  final List<(double, double)> track;

  /// Null fills the parent.
  final double? height;

  /// The route in pieces where privacy zones hide parts of it; empty draws [track] whole.
  final List<List<(double, double)>> segments;

  /// A border and rounded corners; off when it sits inside a frame of its own.
  final bool framed;

  /// The corner radius when [framed].
  final double radius;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Semantics(
      label: 'Route shape',
      child: Container(
        height: height,
        width: double.infinity,
        decoration: BoxDecoration(
          color: c.surfaceAlt,
          borderRadius: framed ? BorderRadius.circular(radius) : null,
          border: framed ? Border.all(color: c.contour) : null,
        ),
        clipBehavior: framed ? Clip.antiAlias : Clip.none,
        child: CustomPaint(
          painter: _TrackPainter(
            segments.isNotEmpty ? segments : [track],
            c.route,
            c.ink,
            c.contour,
          ),
        ),
      ),
    );
  }
}

class _TrackPainter extends CustomPainter {
  _TrackPainter(this.pieces, this.line, this.start, this.grid);
  final List<List<(double, double)>> pieces;
  final Color line, start, grid;

  @override
  void paint(Canvas canvas, Size size) {
    final g = Paint()
      ..color = grid.withValues(alpha: 0.7)
      ..strokeWidth = 1;
    for (var i = 1; i < 6; i++) {
      canvas.drawLine(
        Offset(size.width * i / 6, 0),
        Offset(size.width * i / 6, size.height),
        g,
      );
    }
    for (var i = 1; i < 3; i++) {
      canvas.drawLine(
        Offset(0, size.height * i / 3),
        Offset(size.width, size.height * i / 3),
        g,
      );
    }
    final all = [for (final p in pieces) ...p];
    if (all.length < 2) return;
    var minLat = 90.0, maxLat = -90.0, minLon = 180.0, maxLon = -180.0;
    for (final (la, lo) in all) {
      minLat = math.min(minLat, la);
      maxLat = math.max(maxLat, la);
      minLon = math.min(minLon, lo);
      maxLon = math.max(maxLon, lo);
    }
    final kx = math.cos((minLat + maxLat) / 2 * math.pi / 180);
    final w = math.max((maxLon - minLon) * kx, 1e-7),
        h = math.max(maxLat - minLat, 1e-7);
    const pad = 14.0;
    final scale = math.min(
      (size.width - 2 * pad) / w,
      (size.height - 2 * pad) / h,
    );
    final ox = (size.width - w * scale) / 2, oy = (size.height - h * scale) / 2;
    Offset pt((double, double) p) =>
        Offset(ox + (p.$2 - minLon) * kx * scale, oy + (maxLat - p.$1) * scale);
    // Thin the drawing for very long tracks; each piece is drawn on its own (gaps are hidden).
    final step = math.max(1, all.length ~/ 600);
    final path = Path();
    for (final track in pieces) {
      if (track.length < 2) continue;
      path.moveTo(pt(track.first).dx, pt(track.first).dy);
      for (var i = step; i < track.length; i += step) {
        final o = pt(track[i]);
        path.lineTo(o.dx, o.dy);
      }
      path.lineTo(pt(track.last).dx, pt(track.last).dy);
    }
    final first = pt(all.first), last = pt(all.last);
    // A white casing under the route keeps it apart from the map and from other colours.
    Paint stroke(Color c, double w) => Paint()
      ..color = c
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(path, stroke(const Color(0xFFFFFFFF), 7));
    canvas.drawPath(path, stroke(line, 4));
    canvas.drawCircle(first, 6, Paint()..color = start);
    canvas.drawCircle(last, 7, Paint()..color = const Color(0xFFFFFFFF));
    canvas.drawCircle(last, 5, stroke(line, 3));
  }

  @override
  bool shouldRepaint(covariant _TrackPainter old) =>
      old.pieces != pieces || old.line != line;
}

// ---------------------------------------------------------------------------------------------
// Activity card: the core component of the Feed and the Log
// ---------------------------------------------------------------------------------------------

/// "Today 9:15 AM", "Yesterday 6:02 PM", otherwise "Nov 2, 2026, 9:15 AM" (24-hour where the
/// phone uses it).
String whenLabel(int ms, {DateTime? now}) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final n = now ?? DateTime.now();
  final days = calendarDays(d, n);
  final time = clockTime(d);
  if (days == 0) return 'Today $time';
  if (days == 1) return 'Yesterday $time';
  return dateTime(ms);
}

class ActivityCard extends StatelessWidget {
  const ActivityCard({
    super.key,
    required this.summary,
    required this.imperial,
    this.onTap,
    this.selected = false,
    this.showThumb = true,
    this.now,
  });
  final ActivitySummary summary;
  final bool imperial;
  final VoidCallback? onTap;
  final bool selected;
  final bool showThumb;
  final DateTime? now;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final s = summary;
    final hasDistance = !s.manual || s.distanceM > 0;
    // "Only you" sits in the top row; anything unusual is listed under the numbers.
    final pills = <Widget>[
      if (s.manual) const Pill('Entered by hand', icon: WpIcons.edit),
      if (s.quality.isNotEmpty)
        const Pill(
          'Data warning',
          icon: WpIcons.warning,
          tone: PillTone.warning,
        ),
      if (s.records.isNotEmpty)
        Pill(
          '${s.records.length} best ${s.records.length == 1 ? 'effort' : 'efforts'}',
          icon: WpIcons.trophy,
          tone: PillTone.positive,
        ),
    ];
    return WpCard(
      onTap: onTap,
      selected: selected,
      padding: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(Sp.l),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                SportBadge(s.sport, size: 36),
                const SizedBox(width: Sp.m),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'You',
                        style: t.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        '${whenLabel(s.startMs, now: now)}, ${sportLabelForKey(s.sport)}',
                        style: t.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: Sp.s),
                // Gives way to the date at very large text sizes instead of overflowing.
                const Flexible(child: Pill('Only you', icon: WpIcons.lock)),
              ],
            ),
            const SizedBox(height: Sp.m),
            Text(
              s.name,
              style: t.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: Sp.m),
            StatRow([
              if (hasDistance)
                StatTile(
                  'Distance',
                  _distanceValue(s.distanceM, imperial),
                  unit: distanceUnit(imperial),
                ),
              StatTile(
                s.manual ? 'Time' : 'Moving time',
                clock(s.manual ? s.elapsedS : s.movingS),
              ),
              if (hasDistance && !s.manual)
                s.usesPace
                    ? StatTile(
                        'Pace',
                        pace(
                          s.distanceM,
                          s.movingS,
                          imperial,
                        ).replaceAll(RegExp(r' /.*'), ''),
                        unit: '/${distanceUnit(imperial)}',
                      )
                    : StatTile(
                        'Speed',
                        speed(
                          s.distanceM,
                          s.movingS,
                          imperial,
                        ).split(' ').first,
                        unit: imperial ? 'mph' : 'km/h',
                      ),
            ]),
            if (showThumb && s.track.length > 1) ...[
              const SizedBox(height: Sp.m),
              TrackThumb(s.track, height: 110),
            ],
            if (pills.isNotEmpty) ...[
              const SizedBox(height: Sp.m),
              Wrap(spacing: Sp.s, runSpacing: Sp.s, children: pills),
            ],
          ],
        ),
      ),
    );
  }
}

String _distanceValue(double m, bool imperial) =>
    distance(m, imperial).split(' ').first;

/// A small status chip: a green dot when ready, plain when not. Words, not sentences.
class ReadyChip extends StatelessWidget {
  const ReadyChip(this.label, {super.key, required this.ok});
  final String label;
  final bool ok;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Semantics(
      label: '$label, ${ok ? 'ready' : 'not ready'}',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: Sp.s, vertical: 3),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(99),
          border: Border.all(color: c.contour),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (ok) ...[
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: c.positive,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 5),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: c.inkMuted,
                height: 1.3,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Stands in for a map when none is installed: a plain contour grid, no data.
class MapPlaceholder extends StatelessWidget {
  const MapPlaceholder({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return CustomPaint(
      painter: _GridPainter(c.surfaceAlt, c.contour),
      child: const SizedBox.expand(),
    );
  }
}

class _GridPainter extends CustomPainter {
  _GridPainter(this.fill, this.line);
  final Color fill, line;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = fill);
    final p = Paint()
      ..color = line
      ..strokeWidth = 1;
    for (var x = 0.0; x < size.width; x += 48) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), p);
    }
    for (var y = 0.0; y < size.height; y += 48) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    }
  }

  @override
  bool shouldRepaint(covariant _GridPainter old) =>
      old.fill != fill || old.line != line;
}

/// A floating control over a map or other content (layer 2). A solid pill with an icon and a
/// word; [primary] fills it with the accent colour, for the one action on the screen.
class FloatingAction extends StatelessWidget {
  const FloatingAction({
    super.key,
    required this.label,
    required this.icon,
    required this.onPressed,
    this.primary = false,
  });
  final String label;
  final IconData icon;
  final VoidCallback onPressed;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final fg = primary ? c.onPrimary : c.ink;
    // The pill is drawn 44 high; a band of 2 above and below that also takes the tap makes the
    // place to touch 48 (the Android minimum) without changing how it looks. A screen reader
    // hears one button.
    return Semantics(
      button: true,
      label: label,
      onTap: onPressed,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Material(
            color: primary ? c.primary : c.surface,
            shape: StadiumBorder(
              side: BorderSide(color: primary ? c.primary : c.contour),
            ),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: onPressed,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Sp.l),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 18, color: fg),
                      const SizedBox(width: Sp.s),
                      Text(
                        label,
                        style: TextStyle(
                          color: fg,
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
