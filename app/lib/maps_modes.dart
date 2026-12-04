import 'package:material_ui/material_ui.dart';

import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_press.dart';
import 'design/wp_shapes.dart';
import 'format.dart';
import 'models.dart';
import 'public_routes.dart';
import 'route_widgets.dart';
import 'theme.dart';

/// What the Maps tab shows: routes people have shared with everyone (Explore), your own routes,
/// or segments (ADR 0008). Explore and Segments need an account.
enum MapMode { explore, routes, segments }

/// The three modes as pills over the map.
class MapModeRow extends StatelessWidget {
  const MapModeRow({
    super.key,
    required this.mode,
    required this.onChanged,
    this.trailing,
  });
  final MapMode mode;
  final ValueChanged<MapMode> onChanged;

  /// After the three modes: the Filters button in Routes.
  final Widget? trailing;

  static const _labels = {
    MapMode.explore: 'Explore',
    MapMode.routes: 'Routes',
    MapMode.segments: 'Segments',
  };

  static const _style = TextStyle(fontSize: 16, fontWeight: FontWeight.w700);

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    // A 360 dp phone fits the three modes and the Filters button only with less padding.
    final narrow = width < 400;
    final scaler = MediaQuery.textScalerOf(context);
    // On a phone the row spans the search bar above it exactly (12 on each side), each mode as
    // wide as its label needs plus an equal share of the rest. Tablets, and very large text,
    // keep a row that scrolls sideways.
    if (width < 600 && scaler.scale(16) <= 20) {
      final pad = narrow ? 12.0 : 18.0;
      // The label with its tick when chosen: what a chip must hold.
      double label(MapMode m) {
        final p = TextPainter(
          // Measured in the font the chip draws with (the app font, from the theme).
          text: TextSpan(
            text: _labels[m],
            style: DefaultTextStyle.of(context).style.merge(_style),
          ),
          textDirection: TextDirection.ltr,
          textScaler: scaler,
          maxLines: 1,
        )..layout();
        final w = p.width;
        p.dispose();
        return w + (m == mode ? 24 : 0);
      }

      final gap = narrow ? 6.0 : 8.0;
      return SizedBox(
        height: 48,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              for (final m in MapMode.values) ...[
                Expanded(
                  // Shares of the row follow the labels, with the usual side room around each.
                  flex: (label(m) + 2 * pad).round(),
                  child: LayoutBuilder(
                    builder: (context, box) {
                      final chip = _chip(context, m, narrow, fill: true);
                      // The chip itself keeps 4 on each side; only with less room than that
                      // does it shrink to fit, never clipping its label.
                      final n = label(m) + 12;
                      return box.maxWidth >= n
                          ? chip
                          : FittedBox(
                              fit: BoxFit.scaleDown,
                              child: SizedBox(
                                width: n,
                                height: 42,
                                child: chip,
                              ),
                            );
                    },
                  ),
                ),
                SizedBox(width: gap),
              ],
              ?trailing,
            ],
          ),
        ),
      );
    }
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: narrow ? 8 : 12),
        children: [
          for (final m in MapMode.values)
            Padding(
              padding: EdgeInsets.only(right: narrow ? 6 : 8),
              child: _chip(context, m, narrow),
            ),
          ?trailing,
        ],
      ),
    );
  }

  Widget _chip(
    BuildContext context,
    MapMode m,
    bool narrow, {
    bool fill = false,
  }) {
    final c = context.wp;
    return Semantics(
      button: true,
      selected: m == mode,
      label: _labels[m],
      excludeSemantics: true,
      onTap: () => onChanged(m),
      child: WpPress(
        scale: 0.96,
        onTap: () => onChanged(m),
        child: Container(
          height: 42,
          padding: EdgeInsets.symmetric(
            horizontal: fill ? 4 : (narrow ? 12 : 18),
          ),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: m == mode ? c.selected : c.surface,
            borderRadius: BorderRadius.circular(Rad.pill),
            boxShadow: m == mode
                ? null
                : const [
                    BoxShadow(
                      color: Color(0x14000000),
                      blurRadius: 6,
                      offset: Offset(0, 1),
                    ),
                  ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (m == mode) ...[
                Icon(WpIcons.check, size: 18, color: c.onSelected),
                const SizedBox(width: 6),
              ],
              Text(
                _labels[m]!,
                style: _style.copyWith(color: m == mode ? c.onSelected : c.ink),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// How the Explore list is ordered. Closest uses the area each route covers (sent by newer
/// servers) and the middle of the map that was searched, worked out on this phone.
enum ExploreOrder { closest, shortest, longest, name }

String exploreOrderLabel(ExploreOrder o) => switch (o) {
  ExploreOrder.closest => 'Closest',
  ExploreOrder.shortest => 'Shortest',
  ExploreOrder.longest => 'Longest',
  ExploreOrder.name => 'Name',
};

/// Whether Closest can be offered: at least one route says where it is.
bool canOrderByCloseness(List<PublicRouteListing> routes) =>
    routes.any((r) => r.bbox != null);

List<PublicRouteListing> orderExplore(
  List<PublicRouteListing> routes,
  ExploreOrder order, {
  (double, double)? from,
}) {
  final out = [...routes];
  switch (order) {
    case ExploreOrder.closest:
      if (from == null) {
        out.sort((a, b) => a.distanceM.compareTo(b.distanceM));
        break;
      }
      // Routes that do not say where they are go last, shortest first.
      double away(PublicRouteListing r) {
        final m = r.middle;
        return m == null ? double.infinity : lineLengthM([from, m]);
      }
      out.sort((a, b) {
        final c = away(a).compareTo(away(b));
        return c != 0 ? c : a.distanceM.compareTo(b.distanceM);
      });
    case ExploreOrder.shortest:
      out.sort((a, b) => a.distanceM.compareTo(b.distanceM));
    case ExploreOrder.longest:
      out.sort((a, b) => b.distanceM.compareTo(a.distanceM));
    case ExploreOrder.name:
      out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }
  return out;
}

/// One shared route: its name and who shared it, its length, and when it is the chosen one the
/// ways to use it.
class ExploreRow extends StatelessWidget {
  const ExploreRow({
    super.key,
    required this.route,
    required this.imperial,
    required this.selected,
    required this.loading,
    required this.onTap,
    required this.onSave,
    required this.onFollow,
    this.shape,
    this.onReport,
  });
  final PublicRouteListing route;
  final bool imperial;
  final bool selected;
  final bool loading;

  /// The line, once loaded (shown as the preview).
  final List<(double, double)>? shape;
  final VoidCallback onTap;
  final VoidCallback onSave;
  final VoidCallback onFollow;

  /// Reports the route; null for one of your own.
  final VoidCallback? onReport;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Semantics(
      button: true,
      selected: selected,
      label:
          '${route.name}, by ${route.owner}, ${sportLabelForKey(route.sport)}, ${distance(route.distanceM, imperial)}',
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Container(
          decoration: BoxDecoration(
            color: selected ? c.selected : c.surface,
            borderRadius: BorderRadius.circular(Rad.card),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(Rad.card),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (shape != null)
                          RouteThumb(shape: shape!, size: 64)
                        else
                          WpIconTile(
                            icon: WpIcons.sport(route.sport),
                            size: 64,
                            radius: 20,
                            iconSize: 30,
                          ),
                        const SizedBox(width: Sp.m),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                route.name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 19,
                                  fontWeight: FontWeight.w800,
                                  color: selected ? c.onSelected : c.ink,
                                ),
                              ),
                              Text(
                                '${sportLabelForKey(route.sport)} · ${distance(route.distanceM, imperial)}',
                                style: TextStyle(
                                  fontSize: 15,
                                  color: selected ? c.onSelected : c.inkMuted,
                                ),
                              ),
                              Text(
                                'Shared by ${route.owner}',
                                style: TextStyle(
                                  fontSize: 14,
                                  color: selected ? c.onSelected : c.inkMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (loading) const WpSpinner(size: 22),
                        if (selected && onReport != null)
                          WpMenuButton<int>(
                            items: const [
                              WpMenuItem(0, 'Report route', icon: WpIcons.flag),
                            ],
                            onSelected: (_) => onReport!(),
                          ),
                      ],
                    ),
                    if (selected && shape != null) ...[
                      const SizedBox(height: Sp.m),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          WpButton.primary(
                            compact: true,
                            onPressed: onFollow,
                            child: const Text('Follow this route'),
                          ),
                          WpButton.secondary(
                            compact: true,
                            onPressed: onSave,
                            child: const Text('Save to my routes'),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
