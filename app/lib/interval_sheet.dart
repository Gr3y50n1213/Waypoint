import 'package:material_ui/material_ui.dart';

import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'format.dart';
import 'interval_plan.dart';
import 'theme.dart';

/// Record, a sport's options, Interval workout: turn it on and set the warm-up, the repeats of
/// work and recovery, and the cool-down. Kept per sport, like the other options.
Future<void> showIntervalSheet(
  BuildContext context,
  Settings settings,
  int sport,
) => showWpSheet<void>(
  context,
  tall: true,
  builder: (c) => ListenableBuilder(
    listenable: settings,
    builder: (c, _) {
      final k = c.wp;
      final o = settings.optionsFor(sport);
      final p = o.intervals;
      void set(IntervalPlan plan) =>
          settings.setOptions(sport, o.copyWith(intervals: plan));

      Future<void> pick<T>(
        String title,
        List<(T, String)> options,
        T selected,
        void Function(T) apply,
      ) async {
        final v = await showWpChoiceSheet<T>(
          c,
          title: title,
          options: options,
          selected: selected,
        );
        if (v != null) apply(v);
      }

      String offOr(int s) => s == 0 ? 'Off' : timeLabel(s);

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
                    'Interval workout',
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
                  'The phone says each step out loud and buzzes, even with the screen off, and starts a new lap at each one. Time keeps counting while you stand still, but not while you pause.',
                  style: TextStyle(fontSize: 16, color: k.inkMuted),
                ),
              ),
              WpGroup([
                WpGroupSwitch(
                  'Use this workout',
                  subtitle: p.summary,
                  value: o.intervalsOn,
                  onChanged: (v) =>
                      settings.setOptions(sport, o.copyWith(intervalsOn: v)),
                ),
              ]),
              const SizedBox(height: Sp.m),
              WpGroup([
                WpGroupRow(
                  'Warm-up',
                  value: offOr(p.warmupS),
                  onTap: () => pick<int>(
                    'Warm-up',
                    [for (final s in IntervalPlan.warmupChoices) (s, offOr(s))],
                    p.warmupS,
                    (v) => set(p.copyWith(warmupS: v)),
                  ),
                ),
                WpGroupRow(
                  'Repeats',
                  value: '${p.repeats}',
                  onTap: () => pick<int>(
                    'Repeats',
                    [for (final n in IntervalPlan.repeatChoices) (n, '$n')],
                    p.repeats,
                    (v) => set(p.copyWith(repeats: v)),
                  ),
                ),
                WpGroupRow(
                  'Work',
                  value: p.work.label,
                  onTap: () => pick<IntervalStep>(
                    'Work',
                    [
                      for (final s in IntervalPlan.workChoices)
                        (s, s.byDistance ? s.label : 'For ${s.label}'),
                    ],
                    p.work,
                    (v) => set(p.copyWith(work: v)),
                  ),
                ),
                WpGroupRow(
                  'Recovery',
                  value: p.rest.label,
                  onTap: () => pick<IntervalStep>(
                    'Recovery',
                    [
                      for (final s in IntervalPlan.restChoices)
                        (
                          s,
                          s.byDistance ? '${s.label} easy' : 'For ${s.label}',
                        ),
                    ],
                    p.rest,
                    (v) => set(p.copyWith(rest: v)),
                  ),
                ),
                WpGroupRow(
                  'Cool-down',
                  value: offOr(p.cooldownS),
                  onTap: () => pick<int>(
                    'Cool-down',
                    [
                      for (final s in IntervalPlan.cooldownChoices)
                        (s, offOr(s)),
                    ],
                    p.cooldownS,
                    (v) => set(p.copyWith(cooldownS: v)),
                  ),
                ),
              ]),
            ],
          ),
        ),
      );
    },
  ),
);
