import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import 'adaptive.dart';
import 'club_screens.dart' show BusyButton, RankRow, dayLabel, runAction;
import 'deps.dart';
import 'design/components.dart';
import 'design/motion.dart';
import 'design/wp_appear.dart';
import 'design/wp_controls.dart';
import 'design/wp_haptics.dart';
import 'design/wp_health.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_tab_frame.dart';
import 'design/wp_overlays.dart';
import 'design/wp_press.dart';
import 'diagnostics.dart';
import 'feed_screen.dart' show hoursMinutes;
import 'format.dart';
import 'models.dart' show sportLabelForKey;
import 'social_service.dart';
import 'theme.dart';
import 'safety_sheets.dart';

// Challenges (wireframes docs/design/wireframes/clubs-screens.html, sections 4 and 5): the
// Challenges view of the Feed, one challenge with its standings, and starting one.

Future<T?> _open<T>(BuildContext context, Widget page) =>
    Navigator.of(context).push<T>(MaterialPageRoute<T>(builder: (_) => page));

/// Kilometres (or miles) with one decimal, or none for a whole number: "62.3", "100".
String km(double meters, bool imperial) {
  final v = imperial ? meters / 1609.344 : meters / 1000;
  final one = v.toStringAsFixed(1);
  return one.endsWith('.0') && v >= 10 ? v.round().toString() : one;
}

/// A challenge amount in its own units: "62.3 km", "12 h 30 m", "1,200 m", "12 days".
String challengeAmount(ChallengeKind kind, int value, bool imperial) =>
    switch (kind) {
      ChallengeKind.distance =>
        '${km(value.toDouble(), imperial)} ${distanceUnit(imperial)}',
      ChallengeKind.time => hoursMinutes(value.toDouble()),
      ChallengeKind.climb => elevation(value.toDouble(), imperial),
      ChallengeKind.count => '$value ${value == 1 ? 'day' : 'days'}',
    };

/// The number alone, for inside a ring.
String _bare(ChallengeKind kind, int value, bool imperial) => switch (kind) {
  ChallengeKind.distance => km(value.toDouble(), imperial),
  ChallengeKind.time => (value / 3600).toStringAsFixed(1),
  ChallengeKind.climb => elevation(value.toDouble(), imperial).split(' ').first,
  ChallengeKind.count => '$value',
};

/// When it starts or how long is left: "Starts in 3 days", "26 days left", "Ended".
String challengeWhen(Challenge c, DateTime now) {
  final ms = now.millisecondsSinceEpoch;
  if (!c.started(ms)) {
    final d = ((c.startsMs - ms) / 86400000).ceil();
    return d <= 1 ? 'Starts tomorrow' : 'Starts in $d days';
  }
  if (c.ended(ms)) return 'Ended';
  final d = ((c.endsMs - ms) / 86400000).ceil();
  return d <= 1 ? 'Last day' : '$d days left';
}

double _accentHue(BuildContext context) =>
    HSLColor.fromColor(context.wp.primary).hue;

// ---------------------------------------------------------------------------------------------
// The Challenges view of the Feed
// ---------------------------------------------------------------------------------------------

class ChallengesView extends StatefulWidget {
  const ChallengesView({super.key, required this.deps, this.now});
  final AppDeps deps;
  final DateTime Function()? now;

  @override
  State<ChallengesView> createState() => _ChallengesViewState();
}

class _ChallengesViewState extends State<ChallengesView> {
  List<Challenge>? _list;
  String? _error;

  ClubService get _c => widget.deps.clubs;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!_c.available) {
      setState(() => _list = const []);
      return;
    }
    try {
      final l = await _c.challenges();
      if (mounted) {
        setState(() {
          _list = l;
          _error = null;
        });
      }
    } on SocialException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _openChallenge(Challenge c) async {
    await _open<void>(context, ChallengePage(deps: widget.deps, challenge: c));
    if (mounted) unawaited(_load());
  }

  Future<void> _start() async {
    final made = await _open<Challenge>(
      context,
      ChallengeFormPage(deps: widget.deps),
    );
    if (made != null && mounted) await _openChallenge(made);
  }

  /// Held down: open it, or leave it.
  Future<void> _actions(Challenge c) async {
    final a = await showWpActions<int>(
      context,
      title: c.title,
      subtitle: challengeWhen(c, widget.now?.call() ?? DateTime.now()),
      actions: const [
        WpAction(0, 'Open', WpIcons.chevronRight),
        WpAction(1, 'Leave challenge', WpIcons.close, destructive: true),
      ],
    );
    if (!mounted || a == null) return;
    if (a == 0) return _openChallenge(c);
    final ok = await showWpConfirm(
      context,
      title: 'Leave this challenge?',
      message: 'Your total is removed from the standings.',
      confirm: 'Leave',
      cancel: 'Stay',
      destructive: true,
    );
    if (!ok || !mounted) return;
    if (await runAction(context, () => _c.leaveChallenge(c))) {
      unawaited(_load());
    }
  }

  Future<void> _join(Challenge c) async {
    Challenge? joined;
    if (!await runAction(context, () async {
      joined = await _c.joinChallenge(c);
    })) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _list = [
        for (final x in _list ?? const <Challenge>[])
          x.id == c.id ? joined! : x,
      ];
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_c.available) {
      return ListView(
        padding: wpListPadding(context, const EdgeInsets.all(Sp.l)),
        children: const [
          EmptyState(
            'Sign in to join challenges: a distance, time or climbing goal with exact numbers, counted on your phone.',
            icon: WpIcons.trophy,
          ),
        ],
      );
    }
    final list = _list;
    if (list == null && _error == null) {
      return const Center(child: WpSpinner(size: 28));
    }
    final now = widget.now?.call() ?? DateTime.now();
    final imp = widget.deps.settings.imperial;
    final mine = [
      for (final c in list ?? const <Challenge>[])
        if (c.joined) c,
    ];
    final open = [
      for (final c in list ?? const <Challenge>[])
        if (!c.joined && !c.ended(now.millisecondsSinceEpoch)) c,
    ];
    return RefreshIndicator(
      edgeOffset: wpListTop(context),
      onRefresh: _load,
      child: ListView(
        padding: wpListPadding(
          context,
          const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, Sp.xl),
        ),
        children: [
          if (_error != null) ...[
            NoticeBanner(
              'Could not load challenges: $_error',
              icon: WpIcons.offline,
              tone: PillTone.warning,
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: WpButton.text(
                onPressed: _load,
                child: const Text('Try again'),
              ),
            ),
            const SizedBox(height: Sp.m),
          ],
          Row(
            children: [
              const Expanded(child: WpGroupLabel('Your challenges')),
              WpButton.text(
                onPressed: _start,
                child: const Text('Start a challenge'),
              ),
            ],
          ),
          // Not "none joined" when the list could not be loaded.
          if (mine.isEmpty && _error != null)
            const SizedBox.shrink()
          else if (mine.isEmpty)
            const EmptyState(
              'You have not joined a challenge yet. Join one below, or start your own.',
              icon: WpIcons.trophy,
            )
          else
            for (final (i, c) in mine.indexed)
              WpAppear(
                index: i,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: Sp.s),
                  child: _ChallengeCard(
                    challenge: c,
                    imperial: imp,
                    now: now,
                    onTap: () => _openChallenge(c),
                    onLongPress: () => _actions(c),
                  ),
                ),
              ),
          if (open.isNotEmpty) ...[
            const WpGroupLabel('Join a challenge'),
            WpGroup([
              for (final c in open)
                WpGroupRow(
                  c.title,
                  subtitle:
                      '${challengeAmount(c.kind, c.target, imp)} · ${challengeWhen(c, now)} · ${c.entrants} joined',
                  leading: _KindBadge(c.kind),
                  onTap: () => _openChallenge(c),
                  trailing: BusyButton(
                    label: 'Join',
                    compact: true,
                    onPressed: () => _join(c),
                  ),
                ),
            ]),
          ],
        ],
      ),
    );
  }
}

class _KindBadge extends StatelessWidget {
  const _KindBadge(this.kind);
  final ChallengeKind kind;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: Color.alphaBlend(c.primary.withValues(alpha: 0.14), c.surface),
        borderRadius: BorderRadius.circular(Rad.inner),
      ),
      child: Icon(
        WpIcons.filled(switch (kind) {
          ChallengeKind.distance => WpIcons.distance,
          ChallengeKind.time => WpIcons.timer,
          ChallengeKind.climb => WpIcons.climb,
          ChallengeKind.count => WpIcons.calendar,
        }),
        color: c.primary,
        size: 22,
      ),
    );
  }
}

class _ChallengeCard extends StatelessWidget {
  const _ChallengeCard({
    required this.challenge,
    required this.imperial,
    required this.now,
    this.onTap,
    this.onLongPress,
  });
  final VoidCallback? onLongPress;
  final Challenge challenge;
  final bool imperial;
  final DateTime now;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = challenge;
    final pct = (c.progress * 100).round();
    return WpPress(
      onTap: onTap,
      onLongPress: onLongPress,
      scale: 0.98,
      child: WpCard(
        padding: const EdgeInsets.all(Sp.m),
        child: Row(
          children: [
            WpRing(
              progress: c.progress,
              hue: _accentHue(context),
              size: 64,
              stroke: 7,
              child: Text(
                c.done ? 'Done' : '$pct%',
                style: t.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                  fontFeatures: wpTabular,
                ),
              ),
            ),
            const SizedBox(width: Sp.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    c.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${challengeAmount(c.kind, c.value ?? 0, imperial)} of ${challengeAmount(c.kind, c.target, imperial)}',
                    style: t.textTheme.bodySmall,
                  ),
                  Text(
                    '${challengeWhen(c, now)}${c.clubId != null ? ' · Club' : ''}',
                    style: t.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            if (c.done)
              Icon(WpIcons.filled(WpIcons.trophy), color: context.wp.primary),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// One challenge
// ---------------------------------------------------------------------------------------------

class ChallengePage extends StatefulWidget {
  const ChallengePage({
    super.key,
    required this.deps,
    required this.challenge,
    this.now,
  });
  final AppDeps deps;
  final Challenge challenge;
  final DateTime Function()? now;

  @override
  State<ChallengePage> createState() => _ChallengePageState();
}

class _ChallengePageState extends State<ChallengePage> {
  late Challenge _c = widget.challenge;
  List<Standing>? _rows;
  String? _error;

  ClubService get _s => widget.deps.clubs;

  @override
  void initState() {
    super.initState();
    _load();
    // A finished challenge is a moment: the success haptic once, as the page opens.
    if (_c.done) unawaited(WpHaptics.play(WpHaptic.success));
  }

  Future<void> _load() async {
    try {
      final r = await _s.standings(_c);
      if (mounted) {
        setState(() {
          _rows = r;
          _error = null;
        });
      }
    } on SocialException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _join() async {
    Challenge? joined;
    if (!await runAction(context, () async {
      joined = await _s.joinChallenge(_c);
    })) {
      return;
    }
    if (!mounted) return;
    setState(() => _c = joined!);
    if (_c.done) unawaited(WpHaptics.play(WpHaptic.success));
    unawaited(_load());
  }

  Future<void> _leave() async {
    final ok = await showWpConfirm(
      context,
      title: 'Leave this challenge?',
      message: 'Your total is removed from the standings.',
      confirm: 'Leave',
      cancel: 'Stay',
      destructive: true,
    );
    if (!ok || !mounted) return;
    if (await runAction(context, () => _s.leaveChallenge(_c))) {
      if (!mounted) return;
      setState(
        () => _c = _c.copyWith(
          joined: false,
          entrants: (_c.entrants - 1).clamp(0, 1 << 30),
        ),
      );
      unawaited(_load());
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final w = context.wp;
    final c = _c;
    final now = widget.now?.call() ?? DateTime.now();
    final ms = now.millisecondsSinceEpoch;
    final imp = widget.deps.settings.imperial;
    final daysLeft = c.ended(ms)
        ? 0
        : ((c.endsMs - max(ms, c.startsMs)) / 86400000).ceil();
    final left = (c.target - (c.value ?? 0)).clamp(0, c.target);
    final perDay = daysLeft <= 0 ? 0 : (left / daysLeft).ceil();
    final rows = _rows;
    final (curve, duration) = WpMotion.curve(context, WpMotion.spatialDefault);
    return Scaffold(
      body: SafeArea(
        child: ContentColumn(
          child: Column(
            children: [
              WpTopBar(
                title: c.title,
                trailing: WpMenuButton<int>(
                  items: const [
                    WpMenuItem(0, 'Report challenge', icon: WpIcons.flag),
                  ],
                  onSelected: (_) => showReport(
                    context,
                    widget.deps,
                    kind: ReportKind.challenge,
                    id: c.id,
                  ),
                ),
              ),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: _load,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, Sp.xl),
                    children: [
                      if (c.done)
                        TweenAnimationBuilder<double>(
                          tween: Tween(begin: 0.8, end: 1),
                          duration: duration,
                          curve: curve,
                          builder: (_, s, child) =>
                              Transform.scale(scale: s, child: child),
                          child: WpCard(
                            padding: const EdgeInsets.all(Sp.l),
                            child: Column(
                              children: [
                                Icon(
                                  WpIcons.filled(WpIcons.flag),
                                  size: 40,
                                  color: w.primary,
                                ),
                                const SizedBox(height: Sp.s),
                                Text(
                                  'Challenge complete',
                                  style: t.textTheme.titleLarge?.copyWith(
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                const SizedBox(height: Sp.xs),
                                Text(
                                  '${challengeAmount(c.kind, c.value ?? 0, imp)} of ${challengeAmount(c.kind, c.target, imp)}.',
                                  textAlign: TextAlign.center,
                                  style: t.textTheme.bodyMedium,
                                ),
                                const SizedBox(height: Sp.m),
                                const WpAchievement(
                                  'Finisher',
                                  icon: WpIcons.medal,
                                ),
                              ],
                            ),
                          ),
                        )
                      else
                        Row(
                          children: [
                            WpRing(
                              progress: c.progress,
                              hue: _accentHue(context),
                              size: 140,
                              stroke: 12,
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  // Counts up with the ring as it fills.
                                  TweenAnimationBuilder<double>(
                                    tween: Tween(
                                      begin: 0,
                                      end: (c.value ?? 0).toDouble(),
                                    ),
                                    duration: WpMotion.of(
                                      context,
                                      WpMotion.spatialSlow.duration,
                                    ),
                                    curve: WpMotion.calm.curve,
                                    builder: (_, v, _) => Text(
                                      _bare(c.kind, v.round(), imp),
                                      style: t.textTheme.headlineMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w800,
                                            fontFeatures: wpTabular,
                                          ),
                                    ),
                                  ),
                                  Text(
                                    'of ${challengeAmount(c.kind, c.target, imp)}',
                                    style: t.textTheme.bodySmall,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: Sp.l),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _Fact(
                                    icon: WpIcons.calendar,
                                    value: challengeWhen(c, now),
                                    label: c.started(ms)
                                        ? 'until ${dayLabel(c.endsMs)}'
                                        : 'from ${dayLabel(c.startsMs)}',
                                  ),
                                  const SizedBox(height: Sp.m),
                                  if (c.joined && daysLeft > 0)
                                    _Fact(
                                      icon: WpIcons.pace,
                                      value: challengeAmount(
                                        c.kind,
                                        perDay,
                                        imp,
                                      ),
                                      label: c.kind == ChallengeKind.count
                                          ? 'active days left to find'
                                          : 'a day to finish',
                                    )
                                  else
                                    _Fact(
                                      icon: WpIcons.club,
                                      value: '${c.entrants}',
                                      label: c.entrants == 1
                                          ? 'person joined'
                                          : 'people joined',
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      const SizedBox(height: Sp.l),
                      if (!c.joined && !c.ended(ms))
                        BusyButton(
                          label: 'Join challenge',
                          icon: WpIcons.add,
                          onPressed: _join,
                        ),
                      const WpGroupLabel('Standings'),
                      if (_error != null)
                        NoticeBanner(_error!, icon: WpIcons.offline)
                      else if (rows == null)
                        const Center(child: WpSpinner())
                      else if (rows.isEmpty)
                        Text(
                          'No one has joined yet. Be the first.',
                          style: t.textTheme.bodyMedium,
                        )
                      else
                        for (final (i, r) in rows.take(100).indexed)
                          WpAppear(
                            index: i,
                            child: RankRow(
                              rank: r.rank,
                              name: r.mine ? 'You' : r.name,
                              face: r.name,
                              value: challengeAmount(c.kind, r.value, imp),
                              share: (r.value / c.target)
                                  .clamp(0, 1)
                                  .toDouble(),
                              mine: r.mine,
                            ),
                          ),
                      const SizedBox(height: Sp.m),
                      Text(
                        'Counted on your phone from your own ${c.sport.isEmpty ? '' : '${sportLabelForKey(c.sport).toLowerCase()} '}activities between ${dayLabel(c.startsMs)} and ${dayLabel(c.endsMs)}. Only your total is sent, signed; never the activities.',
                        style: t.textTheme.bodySmall,
                      ),
                      if (c.joined) ...[
                        const SizedBox(height: Sp.l),
                        WpButton.text(
                          onPressed: _leave,
                          child: const Text('Leave challenge'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact({required this.icon, required this.value, required this.label});
  final IconData icon;
  final String value;
  final String label;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    return Row(
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: c.surfaceAlt,
            shape: BoxShape.circle,
          ),
          child: Icon(WpIcons.filled(icon), size: 17, color: c.ink),
        ),
        const SizedBox(width: Sp.s),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                value,
                style: t.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                  fontFeatures: wpTabular,
                ),
              ),
              Text(label, style: t.textTheme.bodySmall),
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Starting a challenge
// ---------------------------------------------------------------------------------------------

class ChallengeFormPage extends StatefulWidget {
  const ChallengeFormPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<ChallengeFormPage> createState() => _ChallengeFormPageState();
}

class _ChallengeFormPageState extends State<ChallengeFormPage> {
  final _title = TextEditingController();
  final _target = TextEditingController();
  ChallengeKind _kind = ChallengeKind.distance;
  String _sport = '';
  late DateTime _starts = _today();
  late DateTime _ends = DateTime(_starts.year, _starts.month + 1);
  List<Club> _adminOf = const [];
  String? _club;
  bool _busy = false;

  static DateTime _today() {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  bool get _imp => widget.deps.settings.imperial;

  String get _unit => switch (_kind) {
    ChallengeKind.distance => distanceUnit(_imp),
    ChallengeKind.time => 'hours',
    ChallengeKind.climb => _imp ? 'ft' : 'm',
    ChallengeKind.count => 'days',
  };

  /// The target typed, in the server's units (metres, seconds, days), or null.
  int? get _targetValue {
    final v = double.tryParse(_target.text.trim().replaceAll(',', '.'));
    if (v == null || v <= 0) return null;
    return switch (_kind) {
      ChallengeKind.distance => (v * (_imp ? 1609.344 : 1000)).round(),
      ChallengeKind.time => (v * 3600).round(),
      ChallengeKind.climb => (v * (_imp ? 0.3048 : 1)).round(),
      ChallengeKind.count => v.round(),
    };
  }

  @override
  void initState() {
    super.initState();
    _loadClubs();
  }

  Future<void> _loadClubs() async {
    try {
      final clubs = await widget.deps.clubs.myClubs();
      if (mounted) {
        setState(
          () => _adminOf = [
            for (final c in clubs)
              if (c.isAdmin) c,
          ],
        );
      }
    } on SocialException catch (e) {
      AppLog.add('clubs for challenge', e);
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _target.dispose();
    super.dispose();
  }

  Future<void> _pick(bool start) async {
    final first = _today();
    final d = await showDatePicker(
      context: context,
      initialDate: start ? _starts : _ends.subtract(const Duration(days: 1)),
      firstDate: start ? first : _starts,
      lastDate: first.add(const Duration(days: 730)),
    );
    if (d == null) return;
    setState(() {
      if (start) {
        _starts = d;
        if (!_ends.isAfter(_starts)) {
          // A week later by the calendar (a clock change in between does not move the day).
          _ends = DateTime(
            _starts.year,
            _starts.month,
            _starts.day + 7,
            _starts.hour,
            _starts.minute,
          );
        }
      } else {
        // The end day counts in full.
        _ends = DateTime(d.year, d.month, d.day + 1);
      }
    });
  }

  Future<void> _create() async {
    final target = _targetValue;
    if (target == null) return;
    setState(() => _busy = true);
    Challenge? made;
    final ok = await runAction(context, () async {
      made = await widget.deps.clubs.createChallenge(
        title: _title.text,
        kind: _kind,
        sport: _sport,
        target: target,
        starts: _starts,
        ends: _ends.subtract(const Duration(milliseconds: 1)),
        clubId: _club,
      );
    }, done: WpHaptic.success);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) Navigator.of(context).pop(made);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    const sports = ['', 'run', 'ride', 'walk', 'hike', 'swim'];
    final ready =
        !_busy && _title.text.trim().isNotEmpty && _targetValue != null;
    return WpPage(
      title: 'Start a challenge',
      body: WpFormBody(
        bottom: [
          WpButton.primary(
            onPressed: ready ? _create : null,
            haptic: null,
            child: _busy
                ? const WpSpinner(size: 20)
                : const Text('Start and join'),
          ),
        ],
        children: [
          const WpGroupLabel('Goal'),
          WpSegmented<ChallengeKind>(
            pill: true,
            segments: [
              for (final k in ChallengeKind.values) WpSegment(k, k.label),
            ],
            selected: _kind,
            onChanged: (k) => setState(() => _kind = k),
          ),
          const SizedBox(height: Sp.m),
          WpTextField(
            controller: _title,
            textCapitalization: TextCapitalization.sentences,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'Name',
              hintText: 'November 100 km',
            ),
          ),
          const SizedBox(height: Sp.m),
          WpTextField(
            controller: _target,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(labelText: 'Target', suffixText: _unit),
          ),
          const WpGroupLabel('Dates'),
          WpGroup([
            WpGroupRow(
              'Starts',
              value: dayLabel(_starts.millisecondsSinceEpoch),
              leading: const Icon(WpIcons.calendar),
              onTap: () => _pick(true),
            ),
            WpGroupRow(
              'Ends',
              value: dayLabel(
                _ends.subtract(const Duration(days: 1)).millisecondsSinceEpoch,
              ),
              leading: const Icon(WpIcons.flag),
              onTap: () => _pick(false),
            ),
          ]),
          const WpGroupLabel('Sport'),
          Wrap(
            spacing: Sp.s,
            runSpacing: Sp.s,
            children: [
              for (final s in sports)
                WpChip(
                  label: Text(s.isEmpty ? 'Any sport' : sportLabelForKey(s)),
                  selected: _sport == s,
                  onSelected: (_) => setState(() => _sport = s),
                ),
            ],
          ),
          const WpGroupLabel('Who can join'),
          WpGroup([
            _Who(
              title: 'Anyone on this server',
              line: 'Public, listed for everyone',
              selected: _club == null,
              onTap: () => setState(() => _club = null),
            ),
            for (final c in _adminOf)
              _Who(
                title: '${c.name} only',
                line: 'Members of the club',
                selected: _club == c.id,
                onTap: () => setState(() => _club = c.id),
              ),
          ]),
          const SizedBox(height: Sp.m),
          Text(
            _adminOf.isEmpty
                ? 'Club challenges are started by a club\'s admins.'
                : 'You can start a challenge for clubs where you are an admin.',
            style: t.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _Who extends StatelessWidget {
  const _Who({
    required this.title,
    required this.line,
    required this.selected,
    required this.onTap,
  });
  final String title;
  final String line;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final (curve, duration) = WpMotion.curve(context, WpMotion.spatialFast);
    return Semantics(
      selected: selected,
      child: WpGroupRow(
        title,
        subtitle: line,
        trailing: AnimatedScale(
          scale: selected ? 1 : 0,
          duration: duration,
          curve: curve,
          child: Icon(WpIcons.check, color: c.primary, size: 26),
        ),
        onTap: () {
          if (selected) return;
          WpHaptics.play(WpHaptic.select);
          onTap();
        },
      ),
    );
  }
}
