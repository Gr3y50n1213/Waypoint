import 'package:material_ui/material_ui.dart';

import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'sport_def.dart';
import 'theme.dart';

/// Kinds of a sport that change its calorie estimate (VR workout: the kind of game,
/// docs/plan-vr-fitness.md). Other sports' kinds (a trail run, a pool swim) are set by how they
/// were recorded, so they are not offered here.
List<SportVariant> calorieKinds(SportDef d) => [
  for (final v in d.variants)
    if (v.met != null) v,
];

/// The kind an activity counts as: its own, or the first (the sport's default) when unset.
String kindOrDefault(SportDef d, String variant) {
  final kinds = calorieKinds(d);
  if (kinds.isEmpty) return variant;
  return kinds.any((k) => k.key == variant) ? variant : kinds.first.key;
}

/// What the kind means, in words, under its name. Keyed "sport/kind"; the MET values are the
/// ones in core sports.rs.
const _hints = {
  'vr/rhythm': 'Beat Saber style. Moderate, 5.0 MET',
  'vr/fitness_app': 'Supernatural, FitXR style. Vigorous, 8.3 MET',
  'vr/dance': 'Vigorous, 7.5 MET',
  'vr/light': 'Casual standing play, 4.0 MET',
};

String _title(SportDef d) => d.key == 'vr' ? 'Kind of game' : 'Kind';

/// The kinds as ticked rows, with a line on what the choice changes. Shown only when the sport
/// has [calorieKinds].
class SportKindChoice extends StatelessWidget {
  const SportKindChoice({
    super.key,
    required this.sport,
    required this.selected,
    required this.onChanged,
  });
  final SportDef sport;
  final String selected;

  /// Null while saving: the rows do nothing.
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final current = kindOrDefault(sport, selected);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        WpGroupLabel(_title(sport)),
        WpGroup([
          for (final k in calorieKinds(sport))
            Semantics(
              selected: k.key == current,
              inMutuallyExclusiveGroup: true,
              child: WpGroupRow(
                k.name,
                subtitle: _hints['${sport.key}/${k.key}'],
                trailing: k.key == current
                    ? Icon(WpIcons.check, color: c.primary)
                    : const SizedBox(width: 24),
                onTap: onChanged == null ? null : () => onChanged!(k.key),
              ),
            ),
        ]),
        Padding(
          padding: const EdgeInsets.fromLTRB(Sp.xs, Sp.xs, Sp.xs, 0),
          child: Text(
            'Calories come from lab measurements for this kind of game, times your weight and the time. You can change it later in Edit.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ],
    );
  }
}

/// The Compendium code behind each kind's calories (2024 Adult Compendium; core sports.rs).
const _sources = {
  'vr/rhythm': 'Compendium 22280',
  'vr/fitness_app': 'Compendium 02280',
  'vr/dance': 'Compendium 22320',
  'vr/light': 'Compendium 22240',
};

/// The line under the calories of an activity whose kind sets them; null for other sports.
String? kindCaloriesLine(SportDef d, String variant) {
  if (calorieKinds(d).isEmpty) return null;
  final k = d.variant(kindOrDefault(d, variant))!;
  final src = _sources['${d.key}/${k.key}'];
  return 'Calories estimated from the kind of game (${k.name}'
      '${src == null ? '' : ', $src'}, measured in lab studies), your weight and the time.';
}

/// Heart rate in a VR workout: wrist sensors misread during fast arm swings (the studies in
/// docs/plan-vr-fitness.md), so it says so. Waypoint does not know where the sensor was worn,
/// so it is said for every VR workout with heart rate.
class VrHeartRateNote extends StatelessWidget {
  const VrHeartRateNote({super.key});

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Container(
      padding: const EdgeInsets.all(Sp.m),
      decoration: BoxDecoration(
        color: Color.alphaBlend(c.warning.withValues(alpha: 0.1), c.surface),
        borderRadius: BorderRadius.circular(Rad.inner),
        border: Border.all(color: c.warning.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(WpIcons.info, size: 16, color: c.warning),
          ),
          const SizedBox(width: Sp.s),
          Expanded(
            child: Text(
              'Heart rate from a wrist tracker can lag or jump during fast arm swings. A chest strap or arm band reads more accurately in VR games.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}
