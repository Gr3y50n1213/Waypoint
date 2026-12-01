import 'package:material_ui/material_ui.dart';

import 'body_sheet.dart';

import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'format.dart';
import 'live_fields.dart';
import 'models.dart';
import 'theme.dart';
import 'sport_def.dart';

/// Choose the number for one place on the recording screen. A number already shown elsewhere is
/// tagged Shown, and choosing it swaps the two. [slot] equal to the current count adds a number.
Future<void> showFieldChooser(
  BuildContext context,
  Settings settings,
  int sport,
  int slot, {

  /// Asks for the Physical activity permission, which Cadence needs (the step counter).
  Future<bool> Function()? askSteps,
}) => showWpSheet<void>(
  context,
  tall: true,
  builder: (c) => ListenableBuilder(
    listenable: settings,
    builder: (c, _) {
      final k = c.wp;
      final fields = settings.optionsFor(sport).fields;
      final adding = slot >= fields.length;
      final current = adding ? null : fields[slot];
      void apply(List<String> next) {
        settings.setOptions(
          sport,
          settings.optionsFor(sport).copyWith(fields: next),
        );
        Navigator.of(c).pop();
      }

      Future<void> pick(String key) async {
        // Cadence counts steps: Android asks once for Physical activity.
        if (key == 'cadence' && askSteps != null) await askSteps();
        // Calories need a weight: ask for it right away rather than show a dash.
        if (key == 'calories' && settings.body.weightKg == null && c.mounted) {
          await showBodySheet(c, settings);
        }
        final next = [...fields];
        if (adding) {
          next.add(key);
        } else {
          final other = next.indexOf(key);
          if (other >= 0 && other != slot) {
            // Already shown: the two swap places.
            next[other] = next[slot];
          }
          next[slot] = key;
        }
        apply(next);
      }

      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: Sp.xs),
                child: Semantics(
                  header: true,
                  child: Text(
                    'Choose a number',
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w800,
                      color: k.ink,
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(
                  left: Sp.xs,
                  top: 4,
                  bottom: Sp.m,
                ),
                child: Text(
                  adding
                      ? 'Adds a number to the recording screen.'
                      : 'Replaces number ${slot + 1} on the recording screen.',
                  style: TextStyle(fontSize: 16, color: k.inkMuted),
                ),
              ),
              WpGroup([
                for (final f in liveFieldChoices(sportByCode(sport)))
                  WpGroupRow(
                    f.name,
                    subtitle: f.hint,
                    onTap: () => pick(f.key),
                    trailing: f.key == current
                        ? Icon(WpIcons.check, color: k.ink)
                        : fields.contains(f.key)
                        ? const _ShownTag()
                        : null,
                  ),
              ]),
              if (!adding && fields.length > minLiveFields) ...[
                const SizedBox(height: Sp.m),
                Center(
                  child: WpButton.text(
                    destructive: true,
                    onPressed: () => apply([...fields]..removeAt(slot)),
                    child: const Text('Remove this number'),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    },
  ),
);

class _ShownTag extends StatelessWidget {
  const _ShownTag();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: context.wp.outline, width: 1.5),
    ),
    child: Text(
      'Shown',
      style: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w700,
        color: context.wp.inkMuted,
      ),
    ),
  );
}

/// The Data fields sheet from Run options: the numbers on the recording screen, to change, add
/// to (up to six) or put back to the standard four.
Future<void> showDataFields(
  BuildContext context,
  Settings settings,
  int sport, {
  Future<bool> Function()? askSteps,
}) => showWpSheet<void>(
  context,
  tall: true,
  builder: (c) => ListenableBuilder(
    listenable: settings,
    builder: (c, _) {
      final k = c.wp;
      final fields = settings.optionsFor(sport).fields;
      final standard = const SportOptions().fields;
      final isStandard =
          fields.length == standard.length &&
          [for (var i = 0; i < fields.length; i++) fields[i] == standard[i]]
              .every((x) => x);
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: Sp.xs),
                child: Semantics(
                  header: true,
                  child: Text(
                    'Data fields',
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w800,
                      color: k.ink,
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(
                  left: Sp.xs,
                  top: 4,
                  bottom: Sp.m,
                ),
                child: Text(
                  'The numbers under Time and Distance while you ${sportLabels[sport].toLowerCase()}. You can also hold one on the recording screen to swap it.',
                  style: TextStyle(fontSize: 16, color: k.inkMuted),
                ),
              ),
              WpGroup([
                for (final (i, key) in fields.indexed)
                  WpGroupRow(
                    liveFieldByKey(key)?.name ?? key,
                    subtitle: liveFieldByKey(key)?.hint,
                    value: 'Number ${i + 1}',
                    onTap: () => showFieldChooser(
                      c,
                      settings,
                      sport,
                      i,
                      askSteps: askSteps,
                    ),
                  ),
                if (fields.length < maxLiveFields)
                  WpGroupRow(
                    'Add a number',
                    icon: WpIcons.add,
                    onTap: () => showFieldChooser(
                      c,
                      settings,
                      sport,
                      fields.length,
                      askSteps: askSteps,
                    ),
                  ),
              ]),
              if (!isStandard) ...[
                const SizedBox(height: Sp.m),
                Center(
                  child: WpButton.text(
                    onPressed: () => settings.setOptions(
                      sport,
                      settings.optionsFor(sport).copyWith(fields: standard),
                    ),
                    child: const Text('Use the standard four'),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    },
  ),
);
