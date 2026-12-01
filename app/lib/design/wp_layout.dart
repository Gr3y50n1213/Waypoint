import 'package:material_ui/material_ui.dart';

import 'wp_shapes.dart';

import '../theme.dart';
import 'motion.dart';
import 'wp_controls.dart';
import 'wp_haptics.dart';
import 'wp_icons.dart';
import 'wp_press.dart';

/// Layout pieces the wireframes repeat on every screen: large titles, grouped rows, field
/// boxes and page dots. Screens use these instead of building their own.

/// A large screen title with an optional action on the right (for example Filter).
class WpLargeTitle extends StatelessWidget {
  const WpLargeTitle(
    this.title, {
    super.key,
    this.trailing,
    this.padding,
    this.big = false,
    this.actions = const [],
  });
  final String title;
  final Widget? trailing;
  final EdgeInsetsGeometry? padding;

  /// The Material 3 Expressive large app bar of a main tab (Log, You): the actions on a row of
  /// their own at the top right, the title large underneath.
  final bool big;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final heading = Semantics(
      header: true,
      child: Text(
        title,
        style: TextStyle(
          fontSize: big ? 44 : 34,
          height: 1.1,
          fontWeight: FontWeight.w700,
          letterSpacing: big ? -0.5 : -0.3,
          color: context.wp.ink,
        ),
      ),
    );
    if (big) {
      return Padding(
        padding: padding ?? const EdgeInsets.fromLTRB(23, 5, 8, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 52,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [...actions, ?trailing],
              ),
            ),
            const SizedBox(height: 22),
            heading,
          ],
        ),
      );
    }
    return Padding(
      padding: padding ?? const EdgeInsets.fromLTRB(20, Sp.m, Sp.l, Sp.s),
      child: Row(
        children: [
          Expanded(child: heading),
          ...actions,
          ?trailing,
        ],
      ),
    );
  }
}

/// A small uppercase label above a group of rows ("DISPLAY", "YOUR DATA").
class WpGroupLabel extends StatelessWidget {
  const WpGroupLabel(this.text, {super.key, this.trailing});
  final String text;

  /// Something on the right of the label (a total, a See all button).
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Sp.s, Sp.xl, Sp.s, Sp.s),
    child: Row(
      children: [
        Expanded(
          child: Semantics(
            header: true,
            child: Text(
              text.toUpperCase(),
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.2,
                color: context.wp.inkMuted,
              ),
            ),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

/// Marks a bottom sheet: the rows and fields inside it use the deeper tonal step, because the
/// sheet itself is on the lighter one.
class WpSheetScope extends InheritedWidget {
  const WpSheetScope({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WpSheetScope>() != null;

  @override
  bool updateShouldNotify(WpSheetScope old) => false;
}

/// Rows grouped as one connected set of tonal tiles: the first and last have the big card
/// corners, the ones between have small corners, with a thin gap between every pair (ADR 0007).
class WpGroup extends StatelessWidget {
  const WpGroup(this.children, {super.key, this.margin});
  final List<Widget> children;
  final EdgeInsetsGeometry? margin;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final n = children.length;
    return Padding(
      padding: margin ?? EdgeInsets.zero,
      child: Column(
        children: [
          for (var i = 0; i < n; i++) ...[
            if (i > 0) const SizedBox(height: 3),
            Material(
              color: WpSheetScope.of(context) ? c.surfaceAlt : c.surface,
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(
                // The hairline edge every card has (theme.dart, card()).
                side: BorderSide(color: c.contour),
                borderRadius: BorderRadius.vertical(
                  top: Radius.circular(i == 0 ? Rad.card : Rad.inner),
                  bottom: Radius.circular(i == n - 1 ? Rad.card : Rad.inner),
                ),
              ),
              child: children[i],
            ),
          ],
        ],
      ),
    );
  }
}

/// One row in a [WpGroup]: a label, a value on the right and a ">" when it opens something.
class WpGroupRow extends StatelessWidget {
  const WpGroupRow(
    this.label, {
    super.key,
    this.value,
    this.subtitle,
    this.onTap,
    this.onLongPress,
    this.trailing,
    this.leading,
    this.icon,
    this.dim = false,
    this.soon = false,
    this.danger = false,
  });

  /// Deletes something for good (Delete data on this phone): the label and icon in the danger
  /// colour. Such a row sits in a group of its own, last, and always asks before it acts.
  final bool danger;

  /// A feature that is not built yet: the label is muted and a small "Soon" tag sits at the end.
  final bool soon;

  /// A Phosphor icon shown in a round tonal tile at the start of the row.
  final IconData? icon;

  /// Quick actions when held down; plays the long-press haptic.
  final VoidCallback? onLongPress;
  final String label;

  /// Shown muted, for an item that is not available yet.
  final bool dim;
  final String? value;
  final String? subtitle;
  final VoidCallback? onTap;
  final Widget? trailing;
  final Widget? leading;

  /// Whether the value fits beside the title on one line, each at its full width with the
  /// phone's text size (measured in the same font they are drawn in).
  bool _valueBeside(
    BuildContext context,
    BoxConstraints box,
    TextStyle labelStyle,
    TextStyle valueStyle,
  ) {
    final base = DefaultTextStyle.of(context).style;
    final scaler = MediaQuery.textScalerOf(context);
    double width(String s, TextStyle style) => (TextPainter(
      text: TextSpan(text: s, style: base.merge(style)),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout()).width;
    final title = width(label, labelStyle);
    final v = width(value!, valueStyle);
    return title + Sp.m + v <= box.maxWidth && v <= box.maxWidth * 0.6;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final t = Theme.of(context);
    // At large text sizes a control at the end (a button, a bpm range) would crush the words
    // into a sliver: it goes under them instead.
    final under =
        trailing != null && MediaQuery.textScalerOf(context).scale(10) >= 15;
    return InkWell(
      onTap: onTap,
      onLongPress: withHaptic(onLongPress, WpHaptic.longPress),
      // A row that opens something is a button to a screen reader; the role joins the ink's
      // node.
      child: Semantics(
        button: onTap != null || onLongPress != null ? true : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: Sp.l,
              vertical: Sp.m,
            ),
            child: _trailingUnder(
              under,
              Row(
                children: [
                  if (icon != null) ...[
                    WpIconTile(
                      icon: icon!,
                      size: 44,
                      radius: 22,
                      iconSize: 22,
                      fill: danger ? c.danger.withValues(alpha: 0.12) : null,
                      color: danger ? c.danger : null,
                    ),
                    const SizedBox(width: Sp.m),
                  ],
                  if (leading != null) ...[
                    leading!,
                    const SizedBox(width: Sp.m),
                  ],
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, box) {
                        final labelStyle = TextStyle(
                          fontSize: 17,
                          fontWeight: (dim || soon)
                              ? FontWeight.w500
                              : FontWeight.w700,
                          color: danger
                              ? c.danger
                              : (dim || soon)
                              ? c.inkMuted
                              : c.ink,
                        );
                        final valueStyle = TextStyle(
                          fontSize: 15,
                          color: c.inkMuted,
                        );
                        final words = Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(label, style: labelStyle),
                            if (subtitle != null)
                              Text(subtitle!, style: t.textTheme.bodySmall),
                            // Too long to sit beside the title: under it, so neither is crushed.
                            if (value != null &&
                                !_valueBeside(
                                  context,
                                  box,
                                  labelStyle,
                                  valueStyle,
                                ))
                              Padding(
                                padding: const EdgeInsets.only(top: 2),
                                child: Text(value!, style: valueStyle),
                              ),
                          ],
                        );
                        if (value == null ||
                            !_valueBeside(
                              context,
                              box,
                              labelStyle,
                              valueStyle,
                            )) {
                          return words;
                        }
                        return Row(
                          children: [
                            Expanded(child: words),
                            const SizedBox(width: Sp.m),
                            Text(
                              value!,
                              textAlign: TextAlign.end,
                              maxLines: 1,
                              style: valueStyle,
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                  if (soon) ...[
                    const SizedBox(width: Sp.m),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: c.outline, width: 1.5),
                      ),
                      child: Text(
                        'Soon',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: c.inkMuted,
                        ),
                      ),
                    ),
                  ],
                  if (trailing != null && !under) ...[
                    const SizedBox(width: Sp.s),
                    trailing!,
                  ],
                  if (onTap != null && trailing == null)
                    Padding(
                      padding: const EdgeInsets.only(left: Sp.xs),
                      child: Icon(WpIcons.forward, color: c.inkMuted),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// [row], with the trailing control under it when [under] (lined up with the words when there
  /// is an icon tile before them).
  Widget _trailingUnder(bool under, Widget row) => !under
      ? row
      : Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            row,
            const SizedBox(height: Sp.s),
            Padding(
              padding: EdgeInsetsDirectional.only(
                start: icon != null ? 44 + Sp.m : 0,
              ),
              child: trailing,
            ),
          ],
        );
}

/// A row in a [WpGroup] with an on and off switch.
class WpGroupSwitch extends StatelessWidget {
  const WpGroupSwitch(
    this.label, {
    super.key,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.icon,
  });
  final IconData? icon;
  final String label;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  void _flip(bool v) {
    WpHaptics.play(v ? WpHaptic.toggleOn : WpHaptic.toggleOff);
    onChanged!(v);
  }

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: WpGroupRow(
      label,
      subtitle: subtitle,
      onTap: onChanged == null ? null : () => _flip(!value),
      trailing: Switch(
        value: value,
        onChanged: onChanged == null ? null : _flip,
      ),
    ),
  );
}

/// A box with a small label above its value (Sport, Who can see it, How hard was it?): a
/// read-only filled field that opens a choice, drawn exactly like the text fields beside it
/// (same fill, corners, inset, label and value styles) so a form lines up.
class WpFieldBox extends StatelessWidget {
  const WpFieldBox({
    super.key,
    required this.label,
    required this.value,
    this.onTap,
  });
  final String label;
  final String value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final t = Theme.of(context);
    return Container(
      constraints: const BoxConstraints(minHeight: 56),
      decoration: BoxDecoration(
        color: c.surfaceAlt,
        borderRadius: BorderRadius.circular(Rad.field),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          // It opens a choice: a button to a screen reader.
          child: Semantics(
            button: onTap != null ? true : null,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 9, 12, 9),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          label,
                          style: t.textTheme.bodySmall?.copyWith(
                            fontSize: 12,
                            color: c.inkMuted,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          value,
                          style: t.textTheme.bodyLarge?.copyWith(color: c.ink),
                        ),
                      ],
                    ),
                  ),
                  if (onTap != null) Icon(WpIcons.expand, color: c.inkMuted),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Dots under a set of swipeable pages: the page you are on is a short pill, the others quiet
/// dots. Each sits in a wide slot, so it is easy to see where you are at a glance.
class WpPageDots extends StatelessWidget {
  const WpPageDots({
    super.key,
    required this.count,
    required this.index,
    this.caption,
  });
  final int count;
  final int index;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final (curve, duration) = WpMotion.curve(context, WpMotion.effectsDefault);
    return Semantics(
      label: 'Page ${index + 1} of $count',
      excludeSemantics: true,
      child: Column(
        children: [
          SizedBox(
            height: 36,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < count; i++)
                  SizedBox(
                    width: 47,
                    child: Center(
                      child: AnimatedContainer(
                        duration: duration,
                        curve: curve,
                        width: i == index ? 22 : 8,
                        height: 8,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(4),
                          color: i == index ? c.ink : c.outline,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (caption != null) ...[
            const SizedBox(height: Sp.xs),
            Text(caption!, style: Theme.of(context).textTheme.bodySmall),
          ],
        ],
      ),
    );
  }
}

/// A small bar for pages with a short title (Leaderboard, Event): Back on the left, an optional
/// action on the right, and the title centred on the screen, not between the two buttons, so it
/// sits in the middle whatever is on either side. A long title ends with an ellipsis instead of
/// running into the buttons.
class WpTopBar extends StatelessWidget {
  const WpTopBar({
    super.key,
    required this.title,
    this.backTooltip = 'Back',
    this.trailing,
  });
  final String title;
  final String backTooltip;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(Sp.s, Sp.xs, Sp.s, 0),
    child: SizedBox(
      height: 52,
      child: NavigationToolbar(
        middleSpacing: Sp.s,
        leading: WpIconButton(
          icon: const Icon(WpIcons.back),
          tooltip: backTooltip,
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        middle: Semantics(
          header: true,
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        trailing: trailing,
      ),
    ),
  );
}

/// A page opened on top of a tab (Privacy center, Share, Backup health, Training load): Back and
/// a large title, then the content. Scrolling down shrinks the title to one line and then slides
/// the bar away; any scroll up brings it back (polish pass, 2026-11-09: the same rule as the
/// tabs). Content passing under it gets a hairline edge. [bottom] stays pinned under the content
/// (a Share button).
class WpPage extends StatelessWidget {
  const WpPage({
    super.key,
    required this.title,
    this.children = const [],
    this.body,
    this.bottom,
    this.header,
    this.maxWidth = 720,
  });
  final String title;

  /// Shown between the Back pill and the title (a brand mark on Sign in).
  final Widget? header;
  final List<Widget> children;

  /// Content that scrolls or loads by itself (a form, a FutureBuilder). Used instead of
  /// [children]; the title then sits above it.
  final Widget? body;
  final Widget? bottom;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final page = body == null
        ? _ListPage(
            title: title,
            header: header,
            maxWidth: maxWidth,
            children: children,
          )
        : _BodyPage(
            title: title,
            header: header,
            maxWidth: maxWidth,
            body: body!,
          );
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Expanded(child: page),
            if (bottom != null)
              Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxWidth),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, Sp.l),
                    child: bottom,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Sizes and spacing of a page's title bar: Back and the title on one line, as on the approved
/// screens. Large at the top of the page; small (one line) once the page has scrolled, like the
/// Material 3 large top app bar.
abstract final class _Bar {
  static const big = 34.0;
  static const small = 22.0;

  /// The smallest a title may be shrunk to fit on one line where the bar does not collapse.
  static const fitMin = 26.0;
  static const backSize = 52.0;
  static const pad = Sp.s;

  /// Width left for the title in a bar [width] wide.
  static double textWidth(double width) =>
      (width - pad - backSize - Sp.xs - Sp.l).clamp(40.0, double.infinity);

  static TextStyle style(double size, Color ink) => TextStyle(
    fontSize: size,
    height: 1.15,
    fontWeight: FontWeight.lerp(
      FontWeight.w700,
      FontWeight.w800,
      ((size - small) / (big - small)).clamp(0.0, 1.0),
    ),
    color: ink,
  );

  /// Height of [title] at [size] in at most [lines] lines.
  static double textHeight(
    String title,
    double size,
    int lines,
    double width,
    TextScaler scaler,
    TextStyle base,
  ) {
    final p = TextPainter(
      // In the font the page draws the title in (the app's), not the system default.
      text: TextSpan(
        text: title,
        style: base.merge(style(size, const Color(0xFF000000))),
      ),
      maxLines: lines,
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      ellipsis: '…',
    )..layout(maxWidth: textWidth(width));
    final h = p.height;
    p.dispose();
    return h;
  }

  /// True when [title] fits on one line at [size].
  static bool fitsOneLine(
    String title,
    double size,
    double width,
    TextScaler scaler,
    TextStyle base,
  ) {
    final p = TextPainter(
      // In the font the page draws the title in (the app's), not the system default.
      text: TextSpan(
        text: title,
        style: base.merge(style(size, const Color(0xFF000000))),
      ),
      maxLines: 1,
      textDirection: TextDirection.ltr,
      textScaler: scaler,
    )..layout(maxWidth: textWidth(width));
    final fits = !p.didExceedMaxLines;
    p.dispose();
    return fits;
  }
}

/// The bar itself. [under]: content is passing beneath it, so it takes the tinted surface
/// (Material 3 scrolled-under colour) and the page's edge is a clean line, never a cut through
/// the letters.
class _TitleBar extends StatelessWidget {
  const _TitleBar({
    required this.title,
    required this.size,
    required this.lines,
    required this.under,
    required this.maxWidth,
  });
  final String title;
  final double size;
  final int lines;
  final bool under;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final (curve, duration) = WpMotion.curve(context, WpMotion.effectsDefault);
    return AnimatedContainer(
      duration: duration,
      curve: curve,
      decoration: BoxDecoration(
        color: c.paper,
        border: Border(bottom: BorderSide(color: under ? c.contour : c.paper)),
      ),
      child: ClipRect(
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                _Bar.pad,
                _Bar.pad,
                Sp.l,
                _Bar.pad,
              ),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Back',
                    iconSize: 28,
                    constraints: const BoxConstraints(
                      minWidth: _Bar.backSize,
                      minHeight: _Bar.backSize,
                    ),
                    icon: Icon(WpIcons.back, color: c.ink),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(width: Sp.xs),
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        title,
                        maxLines: lines,
                        overflow: TextOverflow.ellipsis,
                        style: _Bar.style(size, c.ink),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A page of [children]: the title bar collapses as the page scrolls (Material 3 large top app
/// bar), then slides away. Scrolling up brings it back, growing as you keep scrolling. (Not
/// snapped: a snap would bring back the whole tall bar after a small scroll up.)
class _ListPage extends StatelessWidget {
  const _ListPage({
    required this.title,
    required this.children,
    required this.maxWidth,
    this.header,
  });
  final String title;
  final List<Widget> children;
  final double maxWidth;
  final Widget? header;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final width = box.maxWidth;
      final inner = width.clamp(0.0, maxWidth);
      // Content keeps the page's width limit; the bar's colour spans the whole window.
      final side = (width - inner) / 2;
      return CustomScrollView(
        slivers: [
          SliverPersistentHeader(
            floating: true,
            delegate: _CollapsingBar(
              title: title,
              width: inner,
              maxWidth: maxWidth,
              scaler: MediaQuery.textScalerOf(context),
              base: DefaultTextStyle.of(context).style,
            ),
          ),
          if (header != null)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                side + Sp.l + Sp.xs,
                Sp.m,
                side + Sp.l,
                0,
              ),
              sliver: SliverToBoxAdapter(child: header),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(side + Sp.l, Sp.s, side + Sp.l, Sp.xl),
            sliver: SliverList(delegate: SliverChildListDelegate(children)),
          ),
        ],
      );
    },
  );
}

class _CollapsingBar extends SliverPersistentHeaderDelegate {
  _CollapsingBar({
    required this.title,
    required this.width,
    required this.maxWidth,
    required this.scaler,
    required this.base,
  }) {
    final big = _Bar.textHeight(title, _Bar.big, 2, width, scaler, base);
    final small = _Bar.textHeight(title, _Bar.small, 1, width, scaler, base);
    _min = 2 * _Bar.pad + (small > _Bar.backSize ? small : _Bar.backSize);
    final max = 2 * _Bar.pad + (big > _Bar.backSize ? big : _Bar.backSize);
    _max = max < _min ? _min : max;
  }
  final String title;
  final double width;
  final double maxWidth;
  final TextScaler scaler;

  /// The page's text style (the app's font), so the title is measured as it is drawn.
  final TextStyle base;
  late final double _min;
  late final double _max;

  @override
  double get minExtent => _min;

  @override
  double get maxExtent => _max;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final range = _max - _min;
    // The title shrinks over at least 40 px of scrolling, also when the bar keeps its height
    // (a short title on one line).
    final t = (shrinkOffset / (range < 40 ? 40.0 : range)).clamp(0.0, 1.0);
    final size = _Bar.small + (_Bar.big - _Bar.small) * (1 - t);
    // Two lines only while there is room for them; then one, ending in "…".
    final room = (_max - shrinkOffset).clamp(_min, _max) - 2 * _Bar.pad;
    // Collapsed, the bar is one line (as the Material 3 small top app bar).
    final lines =
        room > _Bar.backSize + 0.5 &&
            _Bar.textHeight(title, size, 2, width, scaler, base) <= room + 0.5
        ? 2
        : 1;
    return _TitleBar(
      title: title,
      size: size,
      lines: lines,
      under: overlapsContent || shrinkOffset > range + 0.5,
      maxWidth: maxWidth,
    );
  }

  @override
  bool shouldRebuild(_CollapsingBar old) =>
      old.title != title ||
      old.width != width ||
      old.maxWidth != maxWidth ||
      old.scaler != scaler ||
      old.base != base;
}

/// A page whose [body] scrolls by itself (a form): the title stays at the top, on one line when
/// it fits at a slightly smaller size, and takes the tinted surface once the body has scrolled.
class _BodyPage extends StatefulWidget {
  const _BodyPage({
    required this.title,
    required this.body,
    required this.maxWidth,
    this.header,
  });
  final String title;
  final Widget body;
  final double maxWidth;
  final Widget? header;

  @override
  State<_BodyPage> createState() => _BodyPageState();
}

class _BodyPageState extends State<_BodyPage> {
  bool _under = false;

  bool _onScroll(ScrollNotification n) {
    if (n.depth == 0 && n.metrics.axis == Axis.vertical) {
      final under = n.metrics.extentBefore > 0.5;
      if (under != _under) setState(() => _under = under);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final inner = box.maxWidth.clamp(0.0, widget.maxWidth);
      final scaler = MediaQuery.textScalerOf(context);
      final base = DefaultTextStyle.of(context).style;
      // The largest size from big down to fitMin at which the title is one line; else two lines.
      var size = _Bar.big;
      while (size > _Bar.fitMin &&
          !_Bar.fitsOneLine(widget.title, size, inner, scaler, base)) {
        size -= 2;
      }
      final one = _Bar.fitsOneLine(widget.title, size, inner, scaler, base);
      return Column(
        children: [
          _TitleBar(
            title: widget.title,
            size: size,
            lines: one ? 1 : 2,
            under: _under,
            maxWidth: widget.maxWidth,
          ),
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: widget.maxWidth),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (widget.header != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          Sp.l + Sp.xs,
                          Sp.m,
                          Sp.l,
                          0,
                        ),
                        child: widget.header,
                      ),
                    Expanded(
                      child: NotificationListener<ScrollNotification>(
                        onNotification: _onScroll,
                        child: widget.body,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    },
  );
}

/// The scrolling body of a form: [children] from the top, and [bottom] (the main button and what
/// goes with it) pinned to the foot of the screen when there is room, or following the content
/// when there is not.
class WpFormBody extends StatelessWidget {
  const WpFormBody({
    super.key,
    required this.children,
    this.bottom = const [],
    this.padding = const EdgeInsets.fromLTRB(Sp.l, Sp.xs, Sp.l, Sp.xl),
  });
  final List<Widget> children;
  final List<Widget> bottom;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            padding.left,
            padding.top,
            padding.right,
            0,
          ),
          sliver: SliverList(delegate: SliverChildListDelegate(children)),
        ),
        SliverFillRemaining(
          hasScrollBody: false,
          child: Padding(
            // With the keyboard open the pinned part sits close above it, so it stays in view.
            padding: EdgeInsets.fromLTRB(
              padding.left,
              keyboardOpen ? Sp.s : Sp.l,
              padding.right,
              keyboardOpen ? Sp.s : padding.bottom,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: bottom,
            ),
          ),
        ),
      ],
    );
  }
}

/// The Waypoint pin and name, small, above a screen title.
class WpBrandMark extends StatelessWidget {
  const WpBrandMark({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return ExcludeSemantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(WpIcons.place, size: 20, color: c.ink),
          const SizedBox(width: Sp.xs),
          Text(
            'Waypoint',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: c.ink,
            ),
          ),
        ],
      ),
    );
  }
}
