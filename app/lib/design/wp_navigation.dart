import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'motion.dart';
import 'wp_haptics.dart';
import 'wp_press.dart';

/// One place a person can go from the bottom bar or side rail. [emphasised] marks Record.
class WpDestination {
  const WpDestination(
    this.label,
    this.icon, {
    this.selectedIcon,
    this.emphasised = false,
  });
  final String label;
  final IconData icon;

  /// The filled version shown while this destination is open.
  final IconData? selectedIcon;
  final bool emphasised;
}

/// Changing destination ticks; Record, the emphasised one, thumps.
ValueChanged<int> _withTick(
  List<WpDestination> destinations,
  int selected,
  ValueChanged<int> onSelected,
) => (i) {
  if (i != selected) {
    WpHaptics.play(
      destinations[i].emphasised ? WpHaptic.heavy : WpHaptic.select,
    );
  }
  onSelected(i);
};

/// The bottom bar used on compact windows (phones, a foldable's cover screen).
class WpNavigationBar extends StatelessWidget {
  const WpNavigationBar({
    super.key,
    required this.destinations,
    required this.selected,
    required this.onSelected,
  });
  final List<WpDestination> destinations;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final tick = _withTick(destinations, selected, onSelected);
    // A floating pill, five equal slots. The selected pill is sized from its own slot, so a
    // neighbour can never be overlapped, and every label sits on one baseline (ADR 0007).
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 10),
          // Floats over the content, which runs on behind it (polish pass, 2026-11-09).
          decoration: BoxDecoration(
            color: c.raised,
            borderRadius: BorderRadius.circular(39),
            border: Border.all(color: c.contour),
            boxShadow: c.floatShadow,
          ),
          child: Row(
            children: [
              for (var i = 0; i < destinations.length; i++)
                Expanded(
                  child: _NavItem(
                    destination: destinations[i],
                    selected: i == selected,
                    onTap: () => tick(i),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.destination,
    required this.selected,
    required this.onTap,
  });
  final WpDestination destination;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final d = destination;
    final rec = d.emphasised;
    final fill = rec ? c.primary : (selected ? c.selected : null);
    final fg = rec ? c.onPrimary : (selected ? c.onSelected : c.inkMuted);
    final (curve, duration) = WpMotion.curve(context, WpMotion.effectsDefault);
    return Semantics(
      button: true,
      selected: selected,
      label: d.label,
      excludeSemantics: true,
      onTap: onTap,
      child: InkResponse(
        onTap: onTap,
        radius: 40,
        highlightShape: BoxShape.rectangle,
        borderRadius: BorderRadius.circular(24),
        child: SizedBox(
          height: 76,
          child: LayoutBuilder(
            builder: (context, box) {
              // 53 wide for a tab, 58 for Record, never wider than the slot less 5.
              final w = math.min(rec ? 58.0 : 53.0, box.maxWidth - 5);
              return Column(
                mainAxisAlignment: MainAxisAlignment.start,
                children: [
                  const SizedBox(height: 3),
                  TweenAnimationBuilder<double>(
                    key: ValueKey(selected),
                    tween: Tween(begin: selected && !rec ? 0.45 : 1, end: 1),
                    duration: selected && !rec
                        ? WpMotion.of(
                            context,
                            const Duration(milliseconds: 460),
                          )
                        : Duration.zero,
                    curve: const Cubic(.2, .9, .25, 1),
                    builder: (_, s, child) =>
                        Transform.scale(scaleX: s, child: child),
                    // Record is always filled, so the stretch the other tabs show on selection
                    // never plays for it: it presses in under the finger and springs back
                    // instead, so a tap on it is seen (owner, 2026-11-26). Movement only: the
                    // tap, its haptic and its semantics stay with the bar.
                    child: WpPress(
                      enabled: rec,
                      scale: 0.86,
                      haptic: null,
                      // A tap lasts a frame or two: held this long, the press is seen
                      // (owner, 2026-11-28).
                      minPress: const Duration(milliseconds: 120),
                      child: AnimatedContainer(
                        duration: duration,
                        curve: curve,
                        width: w,
                        height: 42,
                        decoration: BoxDecoration(
                          color: fill,
                          borderRadius: BorderRadius.circular(rec ? 20 : 21),
                        ),
                        alignment: Alignment.center,
                        child: Icon(d.icon, size: rec ? 31 : 29, color: fg),
                      ),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    d.label,
                    maxLines: 1,
                    overflow: TextOverflow.clip,
                    softWrap: false,
                    // The bar keeps one height; its labels grow with the text setting up to
                    // where they still fit under the icon.
                    textScaler: MediaQuery.textScalerOf(context)
                        .clamp(maxScaleFactor: 1.3),
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.2,
                      fontWeight: FontWeight.w600,
                      color: selected ? c.ink : c.inkMuted,
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// The side rail used from 600 dp wide (tablets, unfolded foldables, wide windows).
class WpNavigationRail extends StatelessWidget {
  const WpNavigationRail({
    super.key,
    required this.destinations,
    required this.selected,
    required this.onSelected,
  });
  final List<WpDestination> destinations;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final tick = _withTick(destinations, selected, onSelected);
    // The same tonal items as the bottom bar, stacked: the chosen one a rounded pill in the
    // selected colour, Record always in the main colour (ADR 0007).
    return Semantics(
      container: true,
      label: 'Navigation',
      child: SizedBox(
        width: 96,
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < destinations.length; i++) ...[
                  if (i > 0) const SizedBox(height: 6),
                  SizedBox(
                    width: 88,
                    child: _NavItem(
                      destination: destinations[i],
                      selected: i == selected,
                      onTap: () => tick(i),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class WpTab {
  const WpTab(this.label, this.builder);
  final String label;
  final WidgetBuilder builder;
}

/// A row of tabs with a page for each. The tabs share the width; when a label would not fit
/// its share (a narrow phone, larger text) they scroll sideways instead of clipping.
class WpTabs extends StatelessWidget {
  const WpTabs({super.key, required this.tabs});
  final List<WpTab> tabs;

  static const _labelStyle = TextStyle(
    fontSize: 15,
    fontWeight: FontWeight.w800,
  );

  /// Whether every label fits its equal share of [width] (bold, at the phone's text size).
  bool _fits(BuildContext context, double width) {
    final scaler = MediaQuery.textScalerOf(context);
    final share = (width - 2 * Sp.s) / tabs.length - 12;
    for (final t in tabs) {
      final p = TextPainter(
        // Measured in the font the tabs are drawn in (the theme font), not the default one.
        text: TextSpan(
          text: t.label,
          style: DefaultTextStyle.of(context).style.merge(_labelStyle),
        ),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final w = p.width;
      p.dispose();
      if (w > share - 4) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: tabs.length,
      child: Column(
        children: [
          // Pill tabs: the chosen one is a rounded tonal fill (ADR 0007).
          LayoutBuilder(
            builder: (context, box) {
              final c = context.wp;
              final big =
                  !box.maxWidth.isFinite || !_fits(context, box.maxWidth);
              return Padding(
                padding: const EdgeInsets.fromLTRB(Sp.s, 0, Sp.s, Sp.xs),
                child: TabBar(
                  isScrollable: big,
                  tabAlignment: big ? TabAlignment.start : TabAlignment.fill,
                  dividerColor: Colors.transparent,
                  indicatorSize: TabBarIndicatorSize.tab,
                  indicator: BoxDecoration(
                    color: c.selected,
                    borderRadius: BorderRadius.circular(Rad.pill),
                  ),
                  indicatorPadding: const EdgeInsets.symmetric(vertical: 4),
                  labelPadding: const EdgeInsets.symmetric(horizontal: 6),
                  labelColor: c.onSelected,
                  unselectedLabelColor: c.inkMuted,
                  labelStyle: _labelStyle,
                  unselectedLabelStyle: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                  splashBorderRadius: BorderRadius.circular(Rad.pill),
                  tabs: [for (final t in tabs) Tab(height: 48, text: t.label)],
                ),
              );
            },
          ),
          Expanded(
            child: TabBarView(
              children: [for (final t in tabs) Builder(builder: t.builder)],
            ),
          ),
        ],
      ),
    );
  }
}

/// Tabs that switch what a screen shows (Activities, Summary, Records). The selected tab is
/// underlined in the accent colour. Each tab shares the width; large text scrolls instead.
class WpTabRow extends StatelessWidget {
  const WpTabRow({
    super.key,
    required this.labels,
    required this.selected,
    required this.onSelected,
  });
  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final big = MediaQuery.textScalerOf(context).scale(14) > 18;
    Widget tab(int i) {
      final on = i == selected;
      return Semantics(
        selected: on,
        button: true,
        child: InkWell(
          onTap: () {
            if (i != selected) WpHaptics.play(WpHaptic.select);
            onSelected(i);
          },
          child: AnimatedContainer(
            duration: WpMotion.of(context, WpMotion.effectsDefault.duration),
            curve: WpMotion.effectsDefault.curve,
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: Sp.m),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: on ? c.primary : Colors.transparent,
                  width: 3,
                ),
              ),
            ),
            child: Text(
              labels[i],
              style: TextStyle(
                fontSize: 15,
                fontWeight: on ? FontWeight.w800 : FontWeight.w600,
                color: on ? c.primary : c.inkMuted,
              ),
            ),
          ),
        ),
      );
    }

    final row = big
        ? SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [for (var i = 0; i < labels.length; i++) tab(i)],
            ),
          )
        : Row(
            children: [
              for (var i = 0; i < labels.length; i++) Expanded(child: tab(i)),
            ],
          );
    return Material(
      type: MaterialType.transparency,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: c.contour)),
        ),
        child: row,
      ),
    );
  }
}
