import 'package:material_ui/material_ui.dart';

import 'backend.dart';
import 'challenge_screens.dart';
import 'club_screens.dart';
import 'social_service.dart';
import 'deps.dart';
import 'design/wp_tab_frame.dart';
import 'design/wp_press.dart';
import 'diagnostics.dart';
import 'format.dart';
import 'log_weeks.dart';
import 'models.dart';
import 'theme.dart';

/// The Feed's side column on a tablet (redesign option B): your week, what is coming up in
/// your clubs, and your challenges. Each card appears only when it has something to show.
class FeedSide extends StatefulWidget {
  const FeedSide({super.key, required this.deps, this.week});
  final AppDeps deps;

  /// The Feed's own week card, shown first in place of the short one here.
  final Widget? week;

  @override
  State<FeedSide> createState() => _FeedSideState();
}

class _FeedSideState extends State<FeedSide> {
  List<LogItem> _mine = const [];
  List<ClubEvent> _events = const [];
  List<Challenge> _challenges = const [];

  @override
  void initState() {
    super.initState();
    widget.deps.logRevision.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    widget.deps.logRevision.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final mine = await widget.deps.logItems();
      if (mounted) setState(() => _mine = mine);
    } on BackendError catch (e) {
      AppLog.add('feed side log', e);
    }
    // Clubs need an account: signed out there is nothing to ask for (and nothing to log).
    if (widget.deps.account.session == null) return;
    try {
      final events = await widget.deps.clubs.upcoming();
      final challenges = await widget.deps.clubs.challenges();
      if (!mounted) return;
      setState(() {
        _events = events.take(3).toList();
        _challenges = challenges.where((c) => c.joined).take(3).toList();
      });
    } on Exception catch (e) {
      // Signed out or offline: the side column just shows less.
      AppLog.add('feed side clubs', e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final week = weekStart(now);
    final imp = widget.deps.settings.imperial;
    final thisWeek = [
      for (final i in _mine)
        if (!DateTime.fromMillisecondsSinceEpoch(i.summary.startMs)
            .isBefore(week))
          i,
    ];
    final metres = thisWeek.fold(0.0, (a, i) => a + i.summary.distanceM);
    final secs = thisWeek.fold(
      0.0,
      (a, i) => a + (i.summary.manual ? i.summary.elapsedS : i.summary.movingS),
    );
    final km = imp ? metres / 1609.344 : metres / 1000;
    return ListView(
      padding: wpListPadding(
        context,
        const EdgeInsets.fromLTRB(0, Sp.xs, Sp.l, Sp.l),
      ),
      children: [
        if (widget.week != null) ...[
          widget.week!,
          const SizedBox(height: Sp.m),
        ] else
          _SideCard(
            title: 'This week',
            child: Row(
              children: [
                Expanded(child: _Big(km.toStringAsFixed(1), distanceUnit(imp))),
                Expanded(child: _Big(hoursMinutes(secs), 'h')),
                Expanded(
                  child: _Big(
                    '${thisWeek.length}',
                    thisWeek.length == 1 ? 'activity' : 'activities',
                  ),
                ),
              ],
            ),
          ),
        if (_events.isNotEmpty)
          _SideCard(
            title: 'Coming up',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final e in _events)
                  _SideRow(
                    title: e.title ?? 'Event',
                    subtitle:
                        '${dayLabel(e.startsMs)} · ${timeLabel(context, e.startsMs)} · ${e.going} going',
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => EventPage(deps: widget.deps, event: e),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        if (_challenges.isNotEmpty)
          _SideCard(
            title: 'Your challenges',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final ch in _challenges)
                  _SideRow(
                    title: ch.title,
                    subtitle: ch.value == null || ch.target <= 0
                        ? challengeWhen(ch, now)
                        : '${(100 * ch.value! / ch.target).clamp(0, 100).round()}% · ${challengeWhen(ch, now)}',
                    progress: ch.value == null || ch.target <= 0
                        ? null
                        : (ch.value! / ch.target).clamp(0.0, 1.0),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            ChallengePage(deps: widget.deps, challenge: ch),
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _SideCard extends StatelessWidget {
  const _SideCard({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Container(
      margin: const EdgeInsets.only(bottom: Sp.m),
      padding: const EdgeInsets.fromLTRB(Sp.l, Sp.m, Sp.l, Sp.m),
      decoration: c.card(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            // Like the week card's title beside it.
            child: Text(title, style: Theme.of(context).textTheme.titleSmall),
          ),
          const SizedBox(height: Sp.s),
          child,
        ],
      ),
    );
  }
}

class _Big extends StatelessWidget {
  const _Big(this.value, this.unit);
  final String value;
  final String unit;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: value,
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w900,
                color: c.ink,
                fontFeatures: wpTabular,
              ),
            ),
            TextSpan(
              text: ' $unit',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: c.inkMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SideRow extends StatelessWidget {
  const _SideRow({
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.progress,
  });
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Semantics(
      button: true,
      label: '$title, $subtitle',
      excludeSemantics: true,
      onTap: onTap,
      child: WpPress(
        onTap: onTap,
        scale: 0.98,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Sp.s),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: c.ink,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: c.inkMuted,
                  fontFeatures: wpTabular,
                ),
              ),
              if (progress != null) ...[
                const SizedBox(height: Sp.s),
                ClipRRect(
                  borderRadius: BorderRadius.circular(Rad.pill),
                  child: SizedBox(
                    height: 6,
                    child: Stack(
                      children: [
                        Positioned.fill(child: ColoredBox(color: c.surfaceAlt)),
                        FractionallySizedBox(
                          widthFactor: progress,
                          child: ColoredBox(color: c.primary),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
