import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';

import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'design/wp_press.dart';
import 'format.dart';
import 'sport_def.dart';
import 'theme.dart';

/// Opens the sports sheet (mock-up stage5-screens 1): a search field, starred sports first, then
/// every group. Returns the chosen sport's number, or null when closed. [only] limits the
/// choice (routes, for example, only for sports that use GPS). A long press stars a sport.
Future<int?> pickSport(
  BuildContext context,
  Settings settings, {
  String title = 'Sports',
  int? selected,
  bool Function(SportDef)? only,
}) => showWpSheet<int>(
  context,
  tall: true,
  builder: (c) => SportPickerSheet(
    settings: settings,
    title: title,
    selected: selected,
    only: only,
    onPick: (s) => Navigator.of(c).pop(s),
  ),
);

class SportPickerSheet extends StatefulWidget {
  const SportPickerSheet({
    super.key,
    required this.settings,
    required this.onPick,
    this.title = 'Sports',
    this.selected,
    this.only,
  });
  final Settings settings;
  final void Function(int sport) onPick;
  final String title;
  final int? selected;
  final bool Function(SportDef)? only;

  @override
  State<SportPickerSheet> createState() => _SportPickerSheetState();
}

class _SportPickerSheetState extends State<SportPickerSheet> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool _allowed(SportDef d) => widget.only?.call(d) ?? true;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final query = _search.text.trim();
    final searching = query.isNotEmpty;
    final allowed = [
      for (final d in allSports)
        if (_allowed(d)) d,
    ];
    final results = [
      for (final d in allowed)
        if (d.matches(query)) d,
    ];
    final wide = MediaQuery.sizeOf(context).width >= 600;
    final perRow = wide ? 4 : 3;
    return ListenableBuilder(
      listenable: widget.settings,
      builder: (context, _) {
        // Worked out on every change, so a new star shows at once.
        final starred = [
          for (final k in widget.settings.favouriteSports)
            if (allowed.any((d) => d.key == k)) sportByKey(k),
        ];
        return _body(
          context,
          c,
          query,
          searching,
          allowed,
          results,
          starred,
          perRow,
        );
      },
    );
  }

  Widget _body(
    BuildContext context,
    WaypointColors c,
    String query,
    bool searching,
    List<SportDef> allowed,
    List<SportDef> results,
    List<SportDef> starred,
    int perRow,
  ) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.xl),
      children: [
        Padding(
          padding: const EdgeInsets.only(left: Sp.xs, bottom: Sp.m),
          child: Text(
            widget.title,
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w800,
              color: c.ink,
            ),
          ),
        ),
        _searchField(c, allowed.length),
        if (searching) ...[
          const SizedBox(height: Sp.m),
          if (results.isEmpty)
            const EmptyState(
              'Not on the list yet. Choose Other and give it a name of its own.',
            )
          else
            WpGroup([for (final d in results) _row(d)]),
        ] else ...[
          if (starred.isNotEmpty) ...[
            const WpGroupLabel('Starred'),
            _grid(starred, perRow),
          ],
          for (final (name, sports) in sportGroups)
            if (sports.any(_allowed)) ...[
              WpGroupLabel(name),
              _grid([
                for (final d in sports)
                  if (_allowed(d)) d,
              ], perRow),
            ],
          const SizedBox(height: Sp.l),
          Text(
            'Hold a sport to star it: starred sports come first.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ],
    ),
  );

  Widget _searchField(WaypointColors c, int count) => Container(
    height: 56,
    padding: const EdgeInsets.symmetric(horizontal: 18),
    decoration: BoxDecoration(
      color: c.surfaceAlt,
      borderRadius: BorderRadius.circular(Rad.card),
    ),
    child: Row(
      children: [
        Icon(WpIcons.search, color: c.inkMuted),
        const SizedBox(width: 14),
        Expanded(
          child: WpTextField(
            controller: _search,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: 'Search $count sports',
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              filled: false,
              isCollapsed: true,
              hintStyle: TextStyle(fontSize: 18, color: c.inkMuted),
            ),
            style: TextStyle(fontSize: 18, color: c.ink),
          ),
        ),
        if (_search.text.isNotEmpty)
          WpIconButton(
            tooltip: 'Clear the search',
            icon: Icon(WpIcons.close, color: c.inkMuted),
            onPressed: () => setState(_search.clear),
          ),
      ],
    ),
  );

  Widget _grid(List<SportDef> sports, int perRow) => LayoutBuilder(
    builder: (context, box) {
      const gap = 8.0;
      final w = (box.maxWidth - gap * (perRow - 1)) / perRow;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [for (final d in sports) SizedBox(width: w, child: _tile(d))],
      );
    },
  );

  Widget _tile(SportDef d) {
    final c = context.wp;
    final starred = widget.settings.favouriteSports.contains(d.key);
    final on = widget.selected == d.code;
    final fg = on ? c.onSelected : (starred ? c.onPrimaryContainer : c.ink);
    return Semantics(
      button: true,
      selected: on,
      label: starred ? '${d.name}, starred' : d.name,
      excludeSemantics: true,
      onTap: () => widget.onPick(d.code),
      customSemanticsActions: {
        CustomSemanticsAction(label: starred ? 'Unstar' : 'Star'): () =>
            widget.settings.toggleFavouriteSport(d.key),
      },
      child: WpPress(
        scale: 0.95,
        onTap: () => widget.onPick(d.code),
        // WpPress plays the long-press haptic.
        onLongPress: () => widget.settings.toggleFavouriteSport(d.key),
        child: Container(
          constraints: const BoxConstraints(minHeight: 84),
          padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
          decoration: BoxDecoration(
            color: on
                ? c.selected
                : starred
                ? c.primaryContainer
                : c.surfaceAlt,
            borderRadius: BorderRadius.circular(Rad.field + 4),
          ),
          child: Stack(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(WpIcons.bold(WpIcons.sport(d.key)), size: 28, color: fg),
                  const SizedBox(height: 6),
                  Text(
                    d.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.2,
                      fontWeight: FontWeight.w600,
                      color: fg,
                    ),
                  ),
                ],
              ),
              if (starred)
                Positioned(
                  top: 0,
                  right: 0,
                  child: Icon(WpIcons.starFilled, size: 16, color: fg),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(SportDef d) => WpGroupRow(
    d.name,
    leading: Icon(
      WpIcons.bold(WpIcons.sport(d.key)),
      size: 28,
      color: context.wp.ink,
    ),
    value: '${d.groupName} · ${_how(d)}',
    onTap: () => widget.onPick(d.code),
  );

  static String _how(SportDef d) => switch (d.records) {
    'gps' => 'GPS',
    'indoor' => 'indoors',
    _ => 'GPS or indoors',
  };
}
