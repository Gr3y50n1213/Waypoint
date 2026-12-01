import 'package:material_ui/material_ui.dart';

import 'deps.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'design/wp_shapes.dart';
import 'format.dart';
import 'design/wp_icons.dart';
import 'medals.dart';
import 'profile_service.dart';
import 'theme.dart';

/// A medal in the app's cookie shape: the accent ring and tint when earned, a quiet outline when
/// still ahead (approved mock-ups, canvas WUoatmiM8ZyCizYKSZHxG4).
class WpMedal extends StatelessWidget {
  const WpMedal(this.medal, {super.key, this.size = 62});
  final Medal medal;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final won = medal.earned;
    return Semantics(
      label: '${medal.name}, ${won ? 'earned' : 'still ahead'}',
      image: true,
      excludeSemantics: true,
      child: WpCookie(
        size: size,
        color: won ? c.primary : c.outline,
        child: WpCookie(
          size: size * (won ? 0.87 : 0.9),
          color: won ? c.primaryContainer : c.surface,
          child: Padding(
            padding: EdgeInsets.all(size * 0.08),
            child: FittedBox(
              child: Text(
                medal.mark,
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: size * 0.26,
                  color: won ? c.onPrimaryContainer : c.inkMuted,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// You, then Medals: what was earned, by group, and what is still ahead, listed plainly.
class MedalsPage extends StatefulWidget {
  const MedalsPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<MedalsPage> createState() => _MedalsPageState();
}

class _MedalsPageState extends State<MedalsPage> {
  MedalsService get _m => widget.deps.medals;

  @override
  void initState() {
    super.initState();
    _m.addListener(_changed);
    _m.load();
  }

  @override
  void dispose() {
    _m.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Widget _grid(List<Medal> medals) => medalGrid(context, medals, deps: widget.deps);

  @override
  Widget build(BuildContext context) {
    final groups = <String, List<Medal>>{};
    for (final m in _m.earned) {
      groups.putIfAbsent(m.group, () => []).add(m);
    }
    return WpPage(
      title: 'Medals',
      children: [
        Text(
          'Worked out on this phone from your own log. A medal is never taken away.',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: Sp.m),
        if (_m.earned.isEmpty)
          const EmptyState('No medals yet. Your first one comes with your first 5 km run or your first strength workout.'),
        for (final g in groups.entries) ...[
          WpGroupLabel(g.key),
          _grid(g.value),
        ],
        if (_m.ahead.isNotEmpty) ...[
          const WpGroupLabel('Still ahead'),
          _grid(_m.ahead),
        ],
      ],
    );
  }
}

/// Medals in a grid, each opening its own page ([deps]: your own, with the profile switch).
Widget medalGrid(BuildContext context, List<Medal> medals, {AppDeps? deps}) => WpGroup([
    Padding(
      padding: const EdgeInsets.symmetric(vertical: Sp.m, horizontal: Sp.s),
      child: Wrap(
        spacing: Sp.m,
        runSpacing: Sp.m,
        children: [
          for (final m in medals)
            SizedBox(
              width: 76,
              child: InkWell(
                borderRadius: BorderRadius.circular(Rad.field),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => MedalPage(medal: m, deps: deps)),
                ),
                child: Column(
                  children: [
                    WpMedal(m),
                    const SizedBox(height: Sp.xs),
                    Text(
                      m.name,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ),
  ]);

/// One medal: when and how it was earned, or what it takes. An earned one can be shown on your
/// profile (off unless you turn it on).
class MedalPage extends StatefulWidget {
  const MedalPage({super.key, required this.medal, this.deps});
  final Medal medal;
  final AppDeps? deps;

  @override
  State<MedalPage> createState() => _MedalPageState();
}

class _MedalPageState extends State<MedalPage> {
  bool _busy = false;

  Future<void> _show(AppDeps d, bool on) async {
    final keys = {...d.medals.shown};
    on ? keys.add(widget.medal.key) : keys.remove(widget.medal.key);
    setState(() => _busy = true);
    try {
      await d.profile.showMedals([
        for (final m in d.medals.earned)
          if (keys.contains(m.key)) m,
      ]);
      await d.medals.load();
    } on ProfileException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(e.message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget? _showRow(BuildContext context) {
    final d = widget.deps;
    final mine = d?.profile.mine;
    if (d == null || mine == null || !widget.medal.earned) return null;
    return WpGroup([
      WpGroupSwitch(
        'Show on your profile',
        icon: WpIcons.medal,
        subtitle: mine.isPublic
            ? 'Anyone who can see your profile sees it.'
            : 'Only your approved followers see it. It is locked, so the server cannot read it.',
        value: d.medals.shown.contains(widget.medal.key),
        onChanged: _busy ? null : (v) => _show(d, v),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final medal = widget.medal;
    final t = Theme.of(context).textTheme;
    final at = medal.earnedMs;
    final show = _showRow(context);
    return WpPage(
      title: medal.name,
      children: [
        const SizedBox(height: Sp.m),
        Center(child: WpMedal(medal, size: 168)),
        const SizedBox(height: Sp.l),
        Text(
          at == null
              ? medal.takes
              : 'Earned on ${_day(DateTime.fromMillisecondsSinceEpoch(at))}',
          textAlign: TextAlign.center,
          style: t.bodyLarge,
        ),
        const SizedBox(height: Sp.l),
        Text(
          'A medal marks something that happened. It is never taken away, and there are no reminders or countdowns.',
          textAlign: TextAlign.center,
          style: t.bodySmall?.copyWith(color: context.wp.inkMuted),
        ),
        if (show != null) ...[const SizedBox(height: Sp.l), show],
      ],
    );
  }
}

/// The medals someone chose to show, on their profile (approved mock-up "Medals on a profile"):
/// the first few with their names, all of them behind See all, and a line saying the rest stay
/// on their phone. [name] null: your own profile.
class ShownMedals extends StatelessWidget {
  const ShownMedals(this.medals, {super.key, this.name});
  final List<Medal> medals;
  final String? name;

  static const _first = 4;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final c = context.wp;
    final who = name;
    return WpCard(
      padding: const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, Sp.l),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  (who == null ? 'Medals you show' : 'Medals $who shows').toUpperCase(),
                  style: t.labelMedium?.copyWith(color: c.inkMuted, letterSpacing: 1.5, fontWeight: FontWeight.w700),
                ),
              ),
              if (medals.length > _first)
                WpButton.text(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => WpPage(
                        title: who == null ? 'Medals you show' : 'Medals $who shows',
                        children: [medalGrid(context, medals)],
                      ),
                    ),
                  ),
                  child: const Text('See all'),
                ),
            ],
          ),
          const SizedBox(height: Sp.s),
          Wrap(
            spacing: Sp.m,
            runSpacing: Sp.m,
            children: [
              for (final m in medals.take(_first))
                SizedBox(
                  width: 72,
                  child: Column(
                    children: [
                      WpMedal(m, size: 58),
                      const SizedBox(height: Sp.xs),
                      Text(m.name, textAlign: TextAlign.center, style: t.bodySmall),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: Sp.m),
          Text(
            who == null
                ? 'Only the medals you chose to show. The rest stay on your phone.'
                : 'Only the medals $who chose to show. The rest stay on their phone.',
            style: t.bodySmall?.copyWith(color: c.inkMuted),
          ),
        ],
      ),
    );
  }
}

/// The moment after a save that earned medals: one sheet, closed with Done.
Future<void> showNewMedals(BuildContext context, List<Medal> medals) => showWpSheet<void>(
  context,
  builder: (context) {
    final t = Theme.of(context).textTheme;
    final first = medals.first;
    return Padding(
      padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: Sp.m,
            alignment: WrapAlignment.center,
            children: [for (final m in medals) WpMedal(m, size: medals.length == 1 ? 120 : 76)],
          ),
          const SizedBox(height: Sp.m),
          Text(medals.length == 1 ? 'NEW MEDAL' : 'NEW MEDALS', style: t.labelLarge?.copyWith(color: context.wp.primary, letterSpacing: 1.5)),
          const SizedBox(height: Sp.xs),
          Text(
            medals.length == 1 ? first.name : medals.map((m) => m.name).join(', '),
            textAlign: TextAlign.center,
            style: t.headlineSmall,
          ),
          const SizedBox(height: Sp.s),
          Text('It is in your medals now, just for you.', textAlign: TextAlign.center, style: t.bodyMedium),
          const SizedBox(height: Sp.l),
          SizedBox(
            width: double.infinity,
            child: WpButton.primary(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Done'),
            ),
          ),
        ],
      ),
    );
  },
);

String _day(DateTime d) => '${d.day} ${monthName(d.month)} ${d.year}';
