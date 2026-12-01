import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'deps.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'interval_plan.dart' show spokenTime, timeLabel;
import 'sport_def.dart';
import 'theme.dart';
import 'workout.dart' show shortClock;

/// The sports a session plan is for (plan section 8): timed blocks rather than distance.
bool takesSessionPlan(int sport) => const {
  'yoga',
  'pilates',
  'stretching',
  'hiit',
  'circuit',
  'dance',
}.contains(sportByCode(sport).key);

/// One named block of a session ("Sun salutation, 5:00").
class PlanBlock {
  const PlanBlock(this.name, this.seconds);
  final String name;
  final int seconds;

  Map<String, Object?> toJson() => {'name': name, 'seconds': seconds};

  static PlanBlock? fromJson(Object? j) {
    if (j is! Map) return null;
    final name = (j['name'] as String?)?.trim() ?? '';
    final s = (j['seconds'] as num?)?.toInt() ?? 0;
    if (name.isEmpty || s < 5 || s > 4 * 3600) return null;
    return PlanBlock(name.length > 40 ? name.substring(0, 40) : name, s);
  }
}

/// A session plan: named blocks with times, followed by the recording's coach, which says each
/// block as it starts. Kept as a sealed strength item, so it is backed up and synced.
class SessionPlan {
  const SessionPlan({
    required this.id,
    required this.name,
    required this.blocks,
    this.updatedMs = 0,
  });
  final String id;
  final String name;
  final List<PlanBlock> blocks;
  final int updatedMs;

  int get totalS => blocks.fold(0, (a, b) => a + b.seconds);

  /// The steps the recording's coach follows (the interval coach's format).
  List<Map<String, Object>> steps() => [
    for (var i = 0; i < blocks.length; i++)
      {
        'name': blocks[i].name,
        'kind': 'time',
        'target': blocks[i].seconds,
        'say': '${blocks[i].name}, ${spokenTime(blocks[i].seconds)}.',
        'label': timeLabel(blocks[i].seconds),
        'work': true,
      },
  ];

  String stepsJson() => jsonEncode(steps());

  Map<String, Object?> toJson() => {
    'name': name,
    'blocks': [for (final b in blocks) b.toJson()],
    'updated_ms': updatedMs,
  };

  factory SessionPlan.fromJson(Map<String, dynamic> j) => SessionPlan(
    id: (j['id'] as String?) ?? '',
    name: ((j['name'] as String?) ?? 'Session').trim(),
    updatedMs: (j['updated_ms'] as num?)?.toInt() ?? 0,
    blocks: [
      for (final b in (j['blocks'] as List? ?? const []).take(100))
        ?PlanBlock.fromJson(b),
    ],
  );
}

/// The sport's session plan: pick one, make one, or none. Returns when the sheet closes.
Future<void> showSessionPlanSheet(
  BuildContext context,
  AppDeps deps,
  int sport,
) => showWpSheet<void>(
  context,
  tall: true,
  builder: (c) => ListenableBuilder(
    listenable: Listenable.merge([deps.strength, deps.settings]),
    builder: (c, _) {
      final chosen = deps.settings.sessionPlanFor(sport);
      final plans = deps.strength.plans;
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
          child: ListView(
            shrinkWrap: true,
            children: [
              Text('Session plan', style: Theme.of(c).textTheme.headlineSmall),
              const SizedBox(height: Sp.s),
              Text(
                'Named blocks with times. Each block is announced as it starts, with a buzz.',
                style: TextStyle(color: c.wp.inkMuted),
              ),
              const SizedBox(height: Sp.m),
              WpGroup([
                WpGroupRow(
                  'None, a plain timer',
                  trailing: chosen == null ? Icon(WpIcons.check) : null,
                  onTap: () => deps.settings.setSessionPlanFor(sport, null),
                ),
                for (final p in plans)
                  WpGroupRow(
                    p.name,
                    subtitle:
                        '${p.blocks.length} ${p.blocks.length == 1 ? 'block' : 'blocks'} · ${shortClock(p.totalS)}',
                    trailing: chosen == p.id ? Icon(WpIcons.check) : null,
                    onTap: () => deps.settings.setSessionPlanFor(sport, p.id),
                    onLongPress: () => Navigator.of(c).push(
                      MaterialPageRoute<void>(
                        builder: (_) => SessionPlanEditor(deps: deps, plan: p),
                      ),
                    ),
                  ),
              ]),
              const SizedBox(height: Sp.m),
              WpButton.secondaryIcon(
                onPressed: () async {
                  final made = await Navigator.of(c).push<SessionPlan>(
                    MaterialPageRoute(
                      builder: (_) => SessionPlanEditor(deps: deps),
                    ),
                  );
                  if (made != null) {
                    deps.settings.setSessionPlanFor(sport, made.id);
                  }
                },
                icon: Icon(WpIcons.add),
                label: const Text('Make a plan'),
              ),
              if (plans.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: Sp.s),
                  child: Text(
                    'Hold a plan to change or delete it.',
                    style: TextStyle(color: c.wp.inkMuted),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  ),
);

/// Makes or changes a session plan: its name and blocks.
class SessionPlanEditor extends StatefulWidget {
  const SessionPlanEditor({super.key, required this.deps, this.plan});
  final AppDeps deps;
  final SessionPlan? plan;

  @override
  State<SessionPlanEditor> createState() => _SessionPlanEditorState();
}

class _SessionPlanEditorState extends State<SessionPlanEditor> {
  late final _name = TextEditingController(text: widget.plan?.name ?? '');
  late final List<(TextEditingController, TextEditingController)> _rows = [
    for (final b in widget.plan?.blocks ?? const [PlanBlock('', 300)])
      (
        TextEditingController(text: b.name),
        TextEditingController(text: shortClock(b.seconds)),
      ),
  ];
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    for (final (a, b) in _rows) {
      a.dispose();
      b.dispose();
    }
    super.dispose();
  }

  /// "5:00" or "1:30:00" into seconds; a plain number is minutes ("5" is 5:00), since many
  /// phones' number pads have no colon.
  static int? _secondsOf(String t) {
    final x = t.trim();
    if (x.isEmpty) return null;
    if (!x.contains(':')) {
      final m = int.tryParse(x);
      return m == null ? null : m * 60;
    }
    final parts = x.split(':').map(int.tryParse).toList();
    if (parts.isEmpty || parts.any((p) => p == null || p < 0)) return null;
    return parts.fold<int>(0, (a, p) => a * 60 + p!);
  }

  Future<void> _save() async {
    final blocks = <PlanBlock>[];
    for (final (n, t) in _rows) {
      final s = _secondsOf(t.text);
      if (n.text.trim().isEmpty && t.text.trim().isEmpty) continue;
      if (n.text.trim().isEmpty || s == null || s < 5 || s > 4 * 3600) {
        setState(
          () => _error = 'Each block needs a name and a time from 0:05 to 4:00:00, like 5:00.',
        );
        return;
      }
      blocks.add(PlanBlock(n.text.trim(), s));
    }
    if (_name.text.trim().isEmpty || blocks.isEmpty) {
      setState(() => _error = 'Give the plan a name and at least one block.');
      return;
    }
    final saved = await widget.deps.strength.savePlan(
      SessionPlan(
        id: widget.plan?.id ?? '',
        name: _name.text.trim(),
        blocks: blocks,
        updatedMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    if (mounted) Navigator.of(context).pop(saved);
  }

  Future<void> _delete() async {
    final p = widget.plan;
    if (p == null) return;
    if (await showWpConfirm(
      context,
      title: 'Delete ${p.name}?',
      confirm: 'Delete',
      destructive: true,
    )) {
      unawaited(widget.deps.strength.deletePlan(p.id));
      if (mounted) Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = _rows.fold<int>(
      0,
      (a, r) => a + (_secondsOf(r.$2.text) ?? 0),
    );
    return WpPage(
      title: widget.plan == null ? 'New session plan' : 'Session plan',
      children: [
        WpTextField(
          controller: _name,
          maxLength: 40,
          decoration: const InputDecoration(
            labelText: 'Name, like Morning flow',
          ),
        ),
        const WpGroupLabel('Blocks'),
        for (var i = 0; i < _rows.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: Sp.s),
            child: Row(
              children: [
                Expanded(
                  flex: 3,
                  child: WpTextField(
                    controller: _rows[i].$1,
                    maxLength: 40,
                    decoration: InputDecoration(labelText: 'Block ${i + 1}'),
                  ),
                ),
                const SizedBox(width: Sp.s),
                Expanded(
                  flex: 2,
                  child: WpTextField(
                    controller: _rows[i].$2,
                    keyboardType: TextInputType.datetime,
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp('[0-9:]')),
                      LengthLimitingTextInputFormatter(8),
                    ],
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      labelText: 'Minutes or m:ss',
                    ),
                  ),
                ),
                WpIconButton(
                  icon: Icon(WpIcons.remove),
                  tooltip: 'Remove block ${i + 1}',
                  onPressed: _rows.length == 1
                      ? null
                      : () => setState(() {
                          final r = _rows.removeAt(i);
                          r.$1.dispose();
                          r.$2.dispose();
                        }),
                ),
              ],
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: WpButton.text(
            onPressed: _rows.length >= 100
                ? null
                : () => setState(
                    () => _rows.add((
                      TextEditingController(),
                      TextEditingController(text: '5'),
                    )),
                  ),
            child: const Text('Add block'),
          ),
        ),
        Text(
          'Total ${shortClock(total)}',
          style: TextStyle(color: context.wp.inkMuted),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: Sp.s),
            child: NoticeBanner(_error!, tone: PillTone.warning),
          ),
        const SizedBox(height: Sp.l),
        WpButton.primary(onPressed: _save, child: const Text('Save plan')),
        if (widget.plan != null)
          WpButton.text(onPressed: _delete, child: const Text('Delete plan')),
        const SizedBox(height: Sp.l),
      ],
    );
  }
}
