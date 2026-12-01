import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'design/wp_layout.dart';
import 'design/wp_tab_frame.dart';
import 'settings_page.dart';

import 'account_screens.dart';
import 'detail.dart';
import 'progress.dart' show GoalPeriod, activeSeconds, goalStatus;
import 'progress_screen.dart'
    show GoalCard, GoalPage, showGoalActions, showGoalSheet;
import 'design/wp_controls.dart';
import 'log_rows.dart';
import 'record_cards.dart';
import 'week_summary.dart';
import 'backend.dart';
import 'deps.dart';
import 'diagnostics.dart';
import 'design/components.dart';
import 'format.dart';
import 'medals_screens.dart';
import 'models.dart';
import 'profile_screens.dart';
import 'theme.dart';
import 'design/wp_icons.dart';

/// You: your profile, streak, this week, goals and recent activities. Settings are behind the gear
/// (settings_page.dart). Signed out, the profile is local and says so, with a way to sign in.
class YouScreen extends StatefulWidget {
  const YouScreen({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<YouScreen> createState() => _YouScreenState();
}

class _YouScreenState extends State<YouScreen> {
  List<LogItem>? _items;

  AppDeps get _d => widget.deps;

  @override
  void initState() {
    super.initState();
    _d.logRevision.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    _d.logRevision.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final items = await _d.logItems();
      if (mounted) setState(() => _items = items);
    } on BackendError catch (e) {
      // The totals are decoration; the settings below still work, so no banner.
      AppLog.add('you totals', e);
    }
  }

  /// This week's bars, as on the approved You screen.
  List<Widget> _week(List<LogItem> items, DateTime now, bool imp) {
    final c = context.wp;
    final week = WeekSummary.of(items, now, _d.goals.goals);
    return [
      WpGroupLabel(
        'This week',
        trailing: Text(
          distance(week.metres, imp),
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            color: c.ink,
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: Sp.xs),
        child: WeekBars(
          perDay: week.perDayMetres,
          today: week.today,
          barColor: c.selected,
          todayColor: c.primary,
          labelColor: c.inkMuted,
        ),
      ),
    ];
  }

  /// The two newest activities, with See all (the Log).
  List<Widget> _recent(List<LogItem> items, bool imp) {
    final newest = [...items]
      ..sort((a, b) => b.summary.startMs.compareTo(a.summary.startMs));
    final recent = newest.take(2).toList();
    return [
      WpGroupLabel(
        'Recent',
        trailing: WpButton.tonal(
          onPressed: () => _d.openTab?.call('log'),
          child: const Text('See all'),
        ),
      ),
      for (var i = 0; i < recent.length; i++)
        LogRow(
          item: recent[i],
          imperial: imp,
          first: i == 0,
          last: i == recent.length - 1,
          subtitle:
              '${_shortDay(recent[i].summary.startMs)} \u00B7 ${clock(activeSeconds(recent[i].summary))}',
          onTap: () => _open(DetailPage(deps: _d, id: recent[i].id)),
        ),
    ];
  }

  /// Your goals where you see your week: the active ones and how far along they are, or a way to
  /// set one (a weekly distance to start with). All of them, paused ones too, are on Progress.
  List<Widget> _goals(List<LogItem> items, DateTime now, bool imp) {
    final goals = [
      for (final g in _d.goals.goals)
        if (!g.paused) g,
    ];
    return [
      WpGroupLabel(
        'Goals',
        trailing: goals.isEmpty || _d.goals.full
            ? null
            : WpButton.tonal(
                onPressed: () => showGoalSheet(context, _d, now: now),
                child: const Text('Add a goal'),
              ),
      ),
      if (goals.isEmpty)
        WpGroup([
          WpGroupRow(
            'Set a goal',
            icon: WpIcons.flag,
            subtitle: 'A distance to aim for this week, month or year.',
            onTap: () =>
                showGoalSheet(context, _d, now: now, period: GoalPeriod.week),
          ),
        ])
      else
        for (final g in goals.take(3))
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: GoalCard(
              goal: g,
              status: goalStatus(g, items, now),
              imperial: imp,
              now: now,
              onTap: () => _open(GoalPage(deps: _d, goalId: g.id)),
              onLongPress: () => showGoalActions(context, _d, g, now),
            ),
          ),
    ];
  }

  void _open(Widget page) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    return ListenableBuilder(
      listenable: Listenable.merge([
        _d.settings,
        _d.maps,
        _d.settingsNotice,
        _d.account,
        _d.social,
        _d.goals,
      ]),
      builder: (context, _) {
        final imp = _d.settings.imperial;
        final items = _items;
        final meters = items == null
            ? 0.0
            : items.fold<double>(0, (a, i) => a + i.summary.distanceM);
        final secs = items == null
            ? 0.0
            : items.fold<double>(0, (a, i) => a + i.summary.movingS);
        final signedIn = _d.account.session != null;
        final now = DateTime.now();
        if (!_d.goals.loaded) unawaited(_d.goals.load());
        return WpTabFrame(
          header: WpLargeTitle(
            'You',
            actions: [
              WpIconButton(
                icon: const Icon(WpIcons.gear),
                tooltip: 'Settings',
                size: 28,
                onPressed: () => _open(SettingsPage(deps: _d)),
              ),
            ],
          ),
          // Inside the frame, so the list makes room for the title bar above it (asked from
          // outside, the room was zero and the picture and name sat under the title).
          body: Builder(
            builder: (context) => ListView(
              padding: wpListPadding(
                context,
                const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.xl),
              ),
              children: [
                if (_d.settingsNotice.value != null) ...[
                  NoticeBanner(_d.settingsNotice.value!),
                  const SizedBox(height: Sp.l),
                ],
                if (_d.profile.available && signedIn)
                  ProfileSection(deps: _d, items: items)
                else ...[
                  Row(
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: c.surfaceAlt,
                          shape: BoxShape.circle,
                          border: Border.all(color: c.contour),
                        ),
                        child: Icon(WpIcons.person, color: c.ink, size: 26),
                      ),
                      const SizedBox(width: Sp.m),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('You', style: t.textTheme.titleMedium),
                            Text(
                              signedIn
                                  ? 'Signed in as ${_d.account.session!.username}'
                                  : 'Stored on this phone, no account yet',
                              style: t.textTheme.bodyMedium,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (!signedIn && _d.account.available) ...[
                    const SizedBox(height: Sp.m),
                    WpButton.primary(
                      onPressed: () => _open(SignInPage(deps: _d)),
                      child: const Text('Sign in or create an account'),
                    ),
                  ],
                  const SizedBox(height: Sp.m),
                  Row(
                    children: [
                      Expanded(
                        child: _TotalTile(
                          '${items?.length ?? 0}',
                          null,
                          'Activities',
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: _TotalTile(
                          distance(meters, imp).split(' ').first,
                          distanceUnit(imp),
                          'Distance',
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(child: _TotalTile(clock(secs), null, 'Time')),
                    ],
                  ),
                ],
                if (items != null && items.isNotEmpty)
                  ..._week(items, now, imp),
                ..._goals(items ?? const [], now, imp),
                if (items != null && items.isNotEmpty) ...[
                  const SizedBox(height: Sp.l),
                  WpGroup([
                    WpGroupRow(
                      'Medals',
                      icon: WpIcons.medal,
                      subtitle: 'Earned from your own log, never taken away',
                      onTap: () => _open(MedalsPage(deps: _d)),
                    ),
                  ]),
                ],
                if (items != null && items.isNotEmpty) ..._recent(items, imp),
                if (signedIn) ...[
                  const SizedBox(height: Sp.l),
                  WpGroup([
                    WpGroupRow(
                      'Your stats',
                      icon: WpIcons.chart,
                      subtitle: 'Your week, records and sports',
                      onTap: () => _open(OwnStatsPage(deps: _d)),
                    ),
                  ]),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

String _shortDay(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${_months[d.month - 1]} ${d.day}';
}

/// A total in a tonal tile: the number large, its name under it.
class _TotalTile extends StatelessWidget {
  const _TotalTile(this.value, this.unit, this.label);
  final String value;
  final String? unit;
  final String label;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Semantics(
      label: '$label $value ${unit ?? ''}',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
        decoration: c.card(radius: Rad.tile),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text.rich(
                TextSpan(
                  text: value,
                  style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                    color: c.ink,
                  ),
                  children: [
                    if (unit != null)
                      TextSpan(
                        text: ' $unit',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: c.inkMuted,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 2),
            Text(label, style: TextStyle(fontSize: 15, color: c.inkMuted)),
          ],
        ),
      ),
    );
  }
}
