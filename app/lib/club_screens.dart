import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'adaptive.dart';
import 'deps.dart';
import 'sensitive_gate.dart';
import 'profile_service.dart' show ProfileException;
import 'design/components.dart';
import 'design/motion.dart';
import 'design/wp_appear.dart';
import 'design/wp_controls.dart';
import 'design/wp_haptics.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_tab_frame.dart';
import 'design/wp_overlays.dart';
import 'design/wp_press.dart';
import 'design/wp_profile.dart';
import 'diagnostics.dart';
import 'feed_screen.dart' show FeedActivityCard;
import 'format.dart';
import 'models.dart';
import 'map_regions.dart';
import 'pin_picker.dart';
import 'safety_sheets.dart';
import 'track_map.dart';
import 'world_tiles.dart';
import 'profile_screens.dart' show openPerson;
import 'social_screens.dart'
    show LockedPostNote, PostActions, PostPage, postFacts;
import 'social_service.dart';
import 'theme.dart';

// Clubs and events (wireframes docs/design/wireframes/clubs-screens.html, sections 1 to 3): the
// Clubs view of the Feed, a club with its posts, events, members and leaderboard, and an event.

void _say(BuildContext context, String message) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(message)));

Future<T?> _open<T>(BuildContext context, Widget page) =>
    Navigator.of(context).push<T>(MaterialPageRoute<T>(builder: (_) => page));

/// Runs [work] for a button: the success haptic when it worked, the reject haptic and the
/// reason in a snack bar when it did not. True when it worked.
Future<bool> runAction(
  BuildContext context,
  Future<void> Function() work, {
  WpHaptic done = WpHaptic.confirm,
}) async {
  try {
    await work();
    unawaited(WpHaptics.play(done));
    return true;
  } on SocialException catch (e) {
    unawaited(WpHaptics.play(WpHaptic.reject));
    if (context.mounted) _say(context, e.message);
    return false;
  }
}

/// A button that shows a small spinner and stays disabled while its action runs.
class BusyButton extends StatefulWidget {
  const BusyButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.primary = true,
    this.compact = false,
    this.destructive = false,
  });
  final String label;
  final IconData? icon;
  final Future<void> Function()? onPressed;
  final bool primary;
  final bool compact;
  final bool destructive;

  @override
  State<BusyButton> createState() => _BusyButtonState();
}

class _BusyButtonState extends State<BusyButton> {
  bool _busy = false;

  Future<void> _go() async {
    setState(() => _busy = true);
    try {
      await widget.onPressed!();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final run = widget.onPressed == null || _busy ? null : _go;
    final (curve, duration) = WpMotion.curve(context, WpMotion.effectsFast);
    final icon = AnimatedSwitcher(
      duration: duration,
      switchInCurve: curve,
      child: _busy
          ? const SizedBox.square(
              key: ValueKey('busy'),
              dimension: 18,
              child: WpSpinner(size: 18),
            )
          : Icon(widget.icon ?? WpIcons.check, key: const ValueKey('icon')),
    );
    final label = Text(widget.label);
    if (widget.icon == null && !_busy) {
      return widget.primary
          ? WpButton.primary(
              onPressed: run,
              compact: widget.compact,
              destructive: widget.destructive,
              haptic: null,
              child: label,
            )
          : WpButton.secondary(
              onPressed: run,
              compact: widget.compact,
              child: label,
            );
    }
    return widget.primary
        ? WpButton.primaryIcon(
            onPressed: run,
            icon: icon,
            label: label,
            compact: widget.compact,
          )
        : WpButton.secondaryIcon(
            onPressed: run,
            icon: icon,
            label: label,
            compact: widget.compact,
          );
  }
}

/// A sheet that asks for one line of text and gives it back (null when dismissed). It owns its
/// text box, so the box lives exactly as long as the sheet, closing animation included.
class TextSheet extends StatefulWidget {
  const TextSheet({
    super.key,
    required this.title,
    required this.line,
    required this.label,
    required this.action,
    this.actionIcon,
    this.initial = '',
    this.prefix,
    this.username = false,
  });
  final String title;
  final String line;
  final String label;
  final String action;
  final IconData? actionIcon;
  final String initial;
  final String? prefix;

  /// No autocorrect or suggestions, for typing a username.
  final bool username;

  @override
  State<TextSheet> createState() => _TextSheetState();
}

class _TextSheetState extends State<TextSheet> {
  late final _text = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _done() => Navigator.of(context).pop(_text.text);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final empty = _text.text.trim().isEmpty;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        Sp.l,
        0,
        Sp.l,
        Sp.l + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.title, style: t.textTheme.titleLarge),
          const SizedBox(height: Sp.s),
          Text(widget.line, style: t.textTheme.bodyMedium),
          const SizedBox(height: Sp.m),
          WpTextField(
            controller: _text,
            autofocus: true,
            autocorrect: !widget.username,
            enableSuggestions: !widget.username,
            textCapitalization: widget.username
                ? TextCapitalization.none
                : TextCapitalization.words,
            textInputAction: TextInputAction.done,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => empty ? null : _done(),
            decoration: InputDecoration(
              labelText: widget.label,
              prefixText: widget.prefix,
            ),
          ),
          const SizedBox(height: Sp.m),
          widget.actionIcon == null
              ? WpButton.primary(
                  onPressed: empty ? null : _done,
                  child: Text(widget.action),
                )
              : WpButton.primaryIcon(
                  onPressed: empty ? null : _done,
                  icon: Icon(widget.actionIcon),
                  label: Text(widget.action),
                ),
        ],
      ),
    );
  }
}

/// A club's badge: its initials in a rounded square, in the accent tint (solid on its page).
class ClubBadge extends StatelessWidget {
  const ClubBadge(this.club, {super.key, this.size = 44, this.solid = false});
  final Club club;
  final double size;
  final bool solid;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: solid
              ? c.primary
              : Color.alphaBlend(c.primary.withValues(alpha: 0.14), c.surface),
          borderRadius: BorderRadius.circular(size * 0.3),
          border: solid ? Border.all(color: c.paper, width: 3) : null,
        ),
        child: Text(
          club.initials,
          style: TextStyle(
            fontSize: size * 0.34,
            fontWeight: FontWeight.w800,
            color: solid ? c.onPrimary : c.primary,
          ),
        ),
      ),
    );
  }
}

String clubLine(Club c) => [
  c.isPublic ? 'Public' : 'Private',
  '${c.members} ${c.members == 1 ? 'member' : 'members'}',
  c.policy.label,
].join(' · ');

/// "Sat 8 Nov" for a day.
String dayLabel(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  return '${days[d.weekday - 1]} ${d.day} ${monthName(d.month).substring(0, 3)}';
}

/// "7:00" (or "7:00 AM" where the phone uses a 12-hour clock).
String timeLabel(BuildContext context, int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return MaterialLocalizations.of(context).formatTimeOfDay(
    TimeOfDay(hour: d.hour, minute: d.minute),
    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
  );
}

// ---------------------------------------------------------------------------------------------
// The Clubs view of the Feed
// ---------------------------------------------------------------------------------------------

class ClubsView extends StatefulWidget {
  const ClubsView({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<ClubsView> createState() => _ClubsViewState();
}

class _ClubsViewState extends State<ClubsView> {
  List<Club>? _mine;
  List<ClubEvent> _coming = const [];
  String? _error;
  final _query = TextEditingController();
  Timer? _wait;
  List<Club>? _found;
  bool _searching = false;

  ClubService get _c => widget.deps.clubs;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _wait?.cancel();
    _query.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (!_c.available) {
      setState(() => _mine = const []);
      return;
    }
    try {
      final mine = await _c.myClubs();
      var coming = const <ClubEvent>[];
      try {
        coming = await _c.upcoming();
      } on SocialException catch (e) {
        AppLog.add('upcoming events', e);
      }
      if (!mounted) return;
      setState(() {
        _mine = mine;
        _coming = coming.where((e) => e.clubId != null).toList();
        _error = null;
      });
    } on SocialException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  void _typed(String text) {
    _wait?.cancel();
    final q = text.trim();
    if (q.length < 2) {
      setState(() => _found = null);
      return;
    }
    _wait = Timer(const Duration(milliseconds: 400), () => _search(q));
  }

  Future<void> _search(String q) async {
    setState(() => _searching = true);
    try {
      final r = await _c.searchClubs(q);
      if (mounted && _query.text.trim() == q) setState(() => _found = r);
    } on SocialException catch (e) {
      if (mounted) _say(context, e.message);
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _openClub(Club club) async {
    await _open<void>(context, ClubPage(deps: widget.deps, club: club));
    if (mounted) unawaited(_load());
  }

  Future<void> _start() async {
    final made = await _open<Club>(context, ClubFormPage(deps: widget.deps));
    if (made != null && mounted) await _openClub(made);
  }

  /// Held down: open, share an activity, or leave (or cancel your request).
  Future<void> _clubActions(Club club) async {
    final a = await showWpActions<int>(
      context,
      title: club.name,
      subtitle: clubLine(club),
      actions: [
        const WpAction(0, 'Open', WpIcons.chevronRight),
        if (club.isMember)
          const WpAction(1, 'Share an activity', WpIcons.share),
        if (club.status == ClubStatus.requested)
          const WpAction(2, 'Cancel request', WpIcons.close, destructive: true)
        else if (club.isMember && !club.isOwner)
          const WpAction(2, 'Leave club', WpIcons.close, destructive: true),
      ],
    );
    if (!mounted || a == null) return;
    switch (a) {
      case 0:
        await _openClub(club);
      case 1:
        await _open<bool>(
          context,
          _PickActivityPage(deps: widget.deps, club: club),
        );
      case 2:
        final cancel = club.status == ClubStatus.requested;
        final ok = await showWpConfirm(
          context,
          title: cancel ? 'Cancel your request?' : 'Leave ${club.name}?',
          confirm: cancel ? 'Cancel request' : 'Leave',
          cancel: 'Keep',
          destructive: true,
        );
        if (!ok || !mounted) return;
        if (await runAction(context, () => _c.leave(club))) {
          unawaited(_load());
        }
    }
  }

  /// Held down: answer an event without opening it.
  Future<void> _eventActions(ClubEvent e) async {
    final r = await showWpActions<Rsvp>(
      context,
      title: e.title ?? 'Event',
      subtitle: '${dayLabel(e.startsMs)}, ${timeLabel(context, e.startsMs)}',
      actions: [
        for (final r in Rsvp.values)
          WpAction(
            r,
            r.label,
            r == e.rsvp
                ? WpIcons.check
                : switch (r) {
                    Rsvp.going => WpIcons.done,
                    Rsvp.maybe => WpIcons.time,
                    Rsvp.no => WpIcons.close,
                  },
          ),
      ],
    );
    if (!mounted || r == null || r == e.rsvp) return;
    if (await runAction(
      context,
      () => _c.rsvp(e, r),
      done: r == Rsvp.going ? WpHaptic.success : WpHaptic.confirm,
    )) {
      unawaited(_load());
    }
  }

  Future<void> _join(Club club) async {
    Club? after;
    final ok = await runAction(context, () async {
      after = await _c.join(club);
    });
    if (!ok || !mounted) return;
    _say(
      context,
      after!.isMember
          ? 'You joined ${club.name}.'
          : 'Asked to join ${club.name}. An admin will let you in.',
    );
    setState(() {
      _found = [
        for (final c in _found ?? const <Club>[]) c.id == club.id ? after! : c,
      ];
    });
    unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    if (!_c.available) {
      return ListView(
        padding: wpListPadding(context, const EdgeInsets.all(Sp.l)),
        children: const [
          EmptyState(
            'Sign in to join clubs. A club is a group that shares activities, plans runs together and keeps its own leaderboards.',
            icon: WpIcons.club,
          ),
        ],
      );
    }
    final mine = _mine;
    if (mine == null && _error == null) {
      return const Center(child: WpSpinner(size: 28));
    }
    final invited = [
      for (final c in mine ?? const <Club>[])
        if (c.status == ClubStatus.invited) c,
    ];
    final yours = [
      for (final c in mine ?? const <Club>[])
        if (c.status != ClubStatus.invited) c,
    ];
    final found = _found;
    final left = <Widget>[
      if (_error != null) ...[
        NoticeBanner(
          'Could not load your clubs: $_error',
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
      if (invited.isNotEmpty) ...[
        const WpGroupLabel('Invitations'),
        WpGroup([
          for (final c in invited)
            _ClubRow(
              club: c,
              onTap: () => _openClub(c),
              trailing: BusyButton(
                label: 'Accept',
                compact: true,
                onPressed: () => _join(c),
              ),
            ),
        ]),
      ],
      if (yours.isEmpty && invited.isEmpty && mine == null && _error != null)
        const SizedBox.shrink()
      else if (yours.isEmpty && invited.isEmpty) ...[
        const SizedBox(height: Sp.l),
        const EmptyState(
          'No clubs yet. A club is a group that shares activities, plans runs together and keeps its own leaderboards.',
          icon: WpIcons.club,
        ),
        const SizedBox(height: Sp.m),
        WpButton.primaryIcon(
          onPressed: _start,
          icon: const Icon(WpIcons.add),
          label: const Text('Start a club'),
        ),
      ] else ...[
        Row(
          children: [
            const Expanded(child: WpGroupLabel('Your clubs')),
            WpButton.text(onPressed: _start, child: const Text('Start a club')),
          ],
        ),
        WpGroup([
          for (final c in yours)
            _ClubRow(
              club: c,
              onTap: () => _openClub(c),
              onLongPress: () => _clubActions(c),
              trailing: c.status == ClubStatus.requested
                  ? const Pill('Asked', icon: WpIcons.time)
                  : c.isAdmin
                  ? Pill(c.role!.label, tone: PillTone.accent)
                  : null,
            ),
        ]),
      ],
    ];
    final right = <Widget>[
      if (_coming.isNotEmpty) ...[
        const WpGroupLabel('Coming up'),
        for (final (i, e) in _coming.take(3).indexed)
          WpAppear(
            index: i,
            child: Padding(
              padding: const EdgeInsets.only(bottom: Sp.s),
              child: EventCard(
                event: e,
                onLongPress: () => _eventActions(e),
                onTap: () async {
                  await _open<void>(
                    context,
                    EventPage(deps: widget.deps, event: e),
                  );
                  if (mounted) unawaited(_load());
                },
              ),
            ),
          ),
      ],
      const WpGroupLabel('Find a club'),
      WpTextField(
        controller: _query,
        onChanged: _typed,
        textInputAction: TextInputAction.search,
        decoration: const InputDecoration(
          labelText: 'Search public clubs by name',
          prefixIcon: Icon(WpIcons.search),
        ),
      ),
      const SizedBox(height: Sp.m),
      if (_searching && found == null)
        const Center(child: WpSpinner())
      else if (found != null && found.isEmpty)
        Text(
          'No public club is called that. Private clubs are joined by invitation.',
          style: t.textTheme.bodyMedium,
        )
      else if (found != null)
        WpGroup([
          for (final c in found)
            _ClubRow(
              club: c,
              onTap: () => _openClub(c),
              trailing: switch (c.status) {
                ClubStatus.active => const Pill(
                  'Joined',
                  icon: WpIcons.check,
                  tone: PillTone.positive,
                ),
                ClubStatus.requested => const Pill('Asked', icon: WpIcons.time),
                _ when c.policy == JoinPolicy.invite => const Pill(
                  'Invite only',
                  icon: WpIcons.lock,
                ),
                _ => BusyButton(
                  label: c.policy == JoinPolicy.open ? 'Join' : 'Ask',
                  compact: true,
                  onPressed: () => _join(c),
                ),
              },
            ),
        ]),
    ];
    // On a tablet: your clubs on the left; what is coming up and finding a club on the right.
    return RefreshIndicator(
      edgeOffset: wpListTop(context),
      onRefresh: _load,
      child: LayoutBuilder(
        builder: (context, box) => box.maxWidth >= 760
            ? ListView(
                padding: wpListPadding(
                  context,
                  const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, Sp.xl),
                ),
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: left,
                        ),
                      ),
                      const SizedBox(width: Sp.xl),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: right,
                        ),
                      ),
                    ],
                  ),
                ],
              )
            : ListView(
                padding: wpListPadding(
                  context,
                  const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, Sp.xl),
                ),
                children: [...left, ...right],
              ),
      ),
    );
  }
}

class _ClubRow extends StatelessWidget {
  const _ClubRow({
    required this.club,
    this.onTap,
    this.onLongPress,
    this.trailing,
  });
  final Club club;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => WpGroupRow(
    club.name,
    subtitle: clubLine(club),
    leading: ClubBadge(club),
    trailing: trailing,
    onTap: onTap,
    onLongPress: onLongPress,
  );
}

// ---------------------------------------------------------------------------------------------
// A club
// ---------------------------------------------------------------------------------------------

/// Opens a club from its id (a notification about it), or says why it cannot.
Future<void> openClubById(BuildContext context, AppDeps deps, String id) async {
  try {
    final club = await deps.clubs.club(id);
    if (context.mounted) {
      await _open<void>(context, ClubPage(deps: deps, club: club));
    }
  } on SocialException catch (e) {
    if (context.mounted) _say(context, e.message);
  }
}

enum _ClubMenu { share, edit, report, leave, delete }

class ClubPage extends StatefulWidget {
  const ClubPage({super.key, required this.deps, required this.club});
  final AppDeps deps;
  final Club club;

  @override
  State<ClubPage> createState() => _ClubPageState();
}

class _ClubPageState extends State<ClubPage> {
  late Club _club = widget.club;
  int _tab = 0;
  int _reload = 0;

  ClubService get _c => widget.deps.clubs;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    try {
      final c = await _c.club(_club.id);
      if (mounted) {
        setState(() {
          _club = c;
          _reload++;
        });
      }
    } on SocialException catch (e) {
      if (mounted) _say(context, e.message);
    }
  }

  Future<void> _join() async {
    Club? after;
    if (!await runAction(context, () async => after = await _c.join(_club))) {
      return;
    }
    if (!mounted) return;
    setState(() => _club = after!);
    _say(
      context,
      after!.isMember
          ? 'Welcome to ${_club.name}.'
          : 'Asked to join. An admin will let you in.',
    );
    unawaited(_refresh());
  }

  Future<void> _leave({bool cancel = false}) async {
    final ok = await showWpConfirm(
      context,
      title: cancel ? 'Cancel your request?' : 'Leave ${_club.name}?',
      message: cancel
          ? null
          : _club.locked
          ? 'You will no longer see the club\'s posts or events. Its key changes, so new posts stay closed to you.'
          : 'You will no longer see the club\'s posts.',
      confirm: cancel ? 'Cancel request' : 'Leave',
      cancel: 'Keep',
      destructive: true,
    );
    if (!ok || !mounted) return;
    if (await runAction(context, () => _c.leave(_club))) {
      if (!mounted) return;
      if (cancel || _club.isPublic) {
        setState(() => _club = _club.withStatus(ClubStatus.none));
        unawaited(_refresh());
      } else {
        Navigator.of(context).pop();
      }
    }
  }

  Future<void> _delete() async {
    final ok = await showWpConfirm(
      context,
      title: 'Delete ${_club.name}?',
      message: 'Its posts, events and members list are removed from the server for everyone. This cannot be undone.',
      confirm: 'Delete club',
      destructive: true,
    );
    if (!ok || !mounted) return;
    if (await runAction(context, () => _c.deleteClub(_club))) {
      if (mounted) Navigator.of(context).pop();
    }
  }

  Future<void> _invite() async {
    final who = await showWpSheet<String>(
      context,
      tall: true,
      builder: (c) => TextSheet(
        title: 'Invite to ${_club.name}',
        line: 'They get a notification and join with one tap.',
        label: 'Username',
        prefix: '@',
        username: true,
        action: 'Send invitation',
        actionIcon: WpIcons.send,
      ),
    );
    if (who == null || who.trim().isEmpty || !mounted) return;
    if (await runAction(context, () => _c.memberAction(_club, who, 'invite'))) {
      if (mounted) _say(context, 'Invited @${who.trim()}.');
    }
  }

  Future<void> _share() async {
    final shared = await _open<bool>(
      context,
      _PickActivityPage(deps: widget.deps, club: _club),
    );
    if (shared == true && mounted) {
      setState(() {
        _tab = 0;
        _reload++;
      });
    }
  }

  Future<void> _menu(_ClubMenu m) async {
    switch (m) {
      case _ClubMenu.share:
        await _share();
      case _ClubMenu.edit:
        final saved = await _open<Club>(
          context,
          ClubFormPage(deps: widget.deps, club: _club),
        );
        if (saved != null) unawaited(_refresh());
      case _ClubMenu.report:
        await showReport(
          context,
          widget.deps,
          kind: ReportKind.club,
          id: _club.id,
          seen: [
            _club.name,
            if (_club.description.isNotEmpty) _club.description,
          ].join('\n'),
        );
      case _ClubMenu.leave:
        await _leave();
      case _ClubMenu.delete:
        await _delete();
    }
  }

  bool _badgeBusy = false;

  /// "Show this club beside my name": yours, off unless you turn it on, one club at a time.
  Widget _badgeRow(Club club) {
    final p = widget.deps.profile;
    final mine = p.mine;
    final why = badgeBlockedWhy(clubPublic: club.isPublic, profilePublic: mine?.isPublic ?? false);
    final on = mine?.badge?.clubId == club.id;
    return WpGroup([
      WpGroupSwitch(
        'Show this club beside my name',
        icon: WpIcons.club,
        subtitle: why ??
            (on
                ? 'Shown beside your name in the Feed. Anyone who sees your name sees it.'
                : 'Off unless you turn it on. One club at a time. Anyone who sees your name will see it.'),
        value: on,
        onChanged: (why != null && !on) || _badgeBusy
            ? null
            : (v) async {
                setState(() => _badgeBusy = true);
                try {
                  await p.setBadge(v ? club.id : '');
                } on ProfileException catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(SnackBar(content: Text(e.message)));
                  }
                } finally {
                  if (mounted) setState(() => _badgeBusy = false);
                }
              },
      ),
    ]);
  }

  List<Widget> _actions() {
    final c = _club;
    return switch (c.status) {
      ClubStatus.active => [
        Expanded(
          child: WpButton.secondaryIcon(
            onPressed: _share,
            icon: const Icon(WpIcons.share),
            label: const Text('Share'),
          ),
        ),
        const SizedBox(width: Sp.s),
        if (c.isAdmin) ...[
          Expanded(
            child: WpButton.primaryIcon(
              onPressed: _invite,
              icon: const Icon(WpIcons.person),
              label: const Text('Invite'),
            ),
          ),
          const SizedBox(width: Sp.s),
        ],
        WpMenuButton<_ClubMenu>(
          items: [
            const WpMenuItem(
              _ClubMenu.share,
              'Share an activity',
              icon: WpIcons.share,
            ),
            if (c.isAdmin)
              const WpMenuItem(_ClubMenu.edit, 'Edit club', icon: WpIcons.edit),
            if (!c.isOwner)
              const WpMenuItem(
                _ClubMenu.report,
                'Report club',
                icon: WpIcons.flag,
              ),
            if (!c.isOwner || c.members <= 1)
              const WpMenuItem(
                _ClubMenu.leave,
                'Leave club',
                destructive: true,
                dividerBefore: true,
              ),
            if (c.isOwner)
              WpMenuItem(
                _ClubMenu.delete,
                'Delete club',
                destructive: true,
                dividerBefore: c.members > 1,
                icon: WpIcons.delete,
              ),
          ],
          onSelected: _menu,
        ),
      ],
      ClubStatus.requested => [
        const Expanded(child: Pill('Waiting for an admin', icon: WpIcons.time)),
        WpButton.text(
          onPressed: () => _leave(cancel: true),
          child: const Text('Cancel request'),
        ),
      ],
      ClubStatus.invited => [
        Expanded(
          child: BusyButton(label: 'Accept invitation', onPressed: _join),
        ),
        const SizedBox(width: Sp.s),
        WpButton.text(
          onPressed: () => _leave(cancel: true),
          child: const Text('Decline'),
        ),
      ],
      ClubStatus.none => [
        Expanded(
          child: c.policy == JoinPolicy.invite
              ? const Pill('Invite only', icon: WpIcons.lock)
              : BusyButton(
                  label: c.policy == JoinPolicy.open
                      ? 'Join club'
                      : 'Ask to join',
                  icon: WpIcons.add,
                  onPressed: _join,
                ),
        ),
      ],
    };
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final club = _club;
    final (curve, duration) = WpMotion.curve(context, WpMotion.effectsDefault);
    return Scaffold(
      body: SafeArea(
        child: ContentColumn(
          child: RefreshIndicator(
            onRefresh: _refresh,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.xl),
              children: [
                Row(
                  children: [
                    FloatingAction(
                      label: 'Back',
                      icon: WpIcons.back,
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                  ],
                ),
                const SizedBox(height: Sp.m),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    ClubBadge(club, size: 64, solid: true),
                    const SizedBox(width: Sp.m),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Semantics(
                            header: true,
                            child: Text(
                              club.name,
                              style: t.textTheme.headlineSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Row(
                            children: [
                              Icon(
                                club.isPublic ? WpIcons.public : WpIcons.lock,
                                size: 14,
                                color: c.inkMuted,
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  clubLine(club),
                                  style: t.textTheme.bodySmall,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (club.description.isNotEmpty) ...[
                  const SizedBox(height: Sp.m),
                  Text(club.description, style: t.textTheme.bodyMedium),
                ],
                const SizedBox(height: Sp.m),
                AnimatedSwitcher(
                  duration: duration,
                  switchInCurve: curve,
                  child: Row(key: ValueKey(club.status), children: _actions()),
                ),
                const SizedBox(height: Sp.l),
                if (club.isMember && widget.deps.profile.mine != null) ...[
                  _badgeRow(club),
                  const SizedBox(height: Sp.l),
                ],
                if (club.isMember || club.isPublic) ...[
                  WpSegmented<int>(
                    pill: true,
                    segments: [
                      const WpSegment(0, 'Posts'),
                      const WpSegment(1, 'Events'),
                      const WpSegment(2, 'Members'),
                      const WpSegment(3, 'Board'),
                    ],
                    disabled: club.isMember ? const {} : const {0, 2, 3},
                    selected: club.isMember ? _tab : 1,
                    onChanged: (v) => setState(() => _tab = v),
                  ),
                  const SizedBox(height: Sp.m),
                  AnimatedSwitcher(
                    duration: duration,
                    switchInCurve: curve,
                    child: KeyedSubtree(
                      key: ValueKey('${club.isMember ? _tab : 1}-$_reload'),
                      child: switch (club.isMember ? _tab : 1) {
                        0 => _ClubPosts(deps: widget.deps, club: club),
                        1 => _ClubEvents(deps: widget.deps, club: club),
                        2 => _ClubMembers(
                          deps: widget.deps,
                          club: club,
                          onChanged: _refresh,
                        ),
                        _ => _ClubBoard(deps: widget.deps, club: club),
                      },
                    ),
                  ),
                ] else
                  EmptyState(
                    club.policy == JoinPolicy.invite
                        ? 'This club is private and by invitation. Ask one of its admins to invite you.'
                        : 'This club is private. Its posts and events open once you are a member.',
                    icon: WpIcons.lock,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A list that loads once and shows a spinner, an error or its rows.
class _Loader<T> extends StatefulWidget {
  const _Loader({super.key, required this.load, required this.builder});
  final Future<T> Function() load;
  final Widget Function(BuildContext context, T value, VoidCallback reload)
  builder;

  @override
  State<_Loader<T>> createState() => _LoaderState<T>();
}

class _LoaderState<T> extends State<_Loader<T>> {
  T? _value;
  String? _error;

  @override
  void initState() {
    super.initState();
    _go();
  }

  Future<void> _go() async {
    try {
      final v = await widget.load();
      if (mounted) {
        setState(() {
          _value = v;
          _error = null;
        });
      }
    } on SocialException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return NoticeBanner(
        _error!,
        icon: WpIcons.offline,
        tone: PillTone.warning,
      );
    }
    final v = _value;
    if (v == null) {
      return const Padding(
        padding: EdgeInsets.all(Sp.xl),
        child: Center(child: WpSpinner()),
      );
    }
    return widget.builder(context, v, _go);
  }
}

class _ClubPosts extends StatelessWidget {
  const _ClubPosts({required this.deps, required this.club});
  final AppDeps deps;
  final Club club;

  @override
  Widget build(BuildContext context) => _Loader<List<FeedPost>>(
    load: () => deps.clubs.clubPosts(club),
    builder: (context, posts, reload) {
      if (posts.isEmpty) {
        return const EmptyState(
          'No posts yet. Share an activity with the club and it appears here for members only.',
          icon: WpIcons.feed,
        );
      }
      return ListenableBuilder(
        listenable: deps.settings,
        builder: (context, _) => Column(
          children: [
            for (final (i, p) in posts.indexed)
              WpAppear(
                index: i,
                child: PostGate(
                  deps: deps,
                  post: p,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: Sp.m),
                    child: FeedActivityCard(
                      facts: postFacts(p),
                      imperial: deps.settings.imperial,
                      who: p.owner,
                      onPerson: p.mine
                          ? null
                          : () => openPerson(context, deps, p.owner),
                      audience: 'Club',
                      audienceIcon: WpIcons.club,
                      onTap: () =>
                          _open<void>(context, PostPage(deps: deps, post: p)),
                      footer: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (p.lock != PostLock.open) LockedPostNote(p.lock),
                          PostActions(
                            deps: deps,
                            post: p,
                            onChanged: (_) => reload(),
                            onComments: () => _open<void>(
                              context,
                              PostPage(deps: deps, post: p),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    },
  );
}

/// Your recent activities, to share one with a club.
/// Whether a club may be shown beside a name, and why not when it may not.
String? badgeBlockedWhy({required bool clubPublic, required bool profilePublic}) => !clubPublic
    ? "A private club's name is only for its members, so it is not shown beside your name."
    : !profilePublic
    ? 'Your profile is private. The server does not know who your followers are, so a club beside your name would show to everyone. Make your profile public to turn this on.'
    : null;

class _PickActivityPage extends StatelessWidget {
  const _PickActivityPage({required this.deps, required this.club});
  final AppDeps deps;
  final Club club;

  @override
  Widget build(BuildContext context) => WpPage(
    title: 'Share with ${club.name}',
    body: FutureBuilder<List<LogItem>>(
      future: deps.backend.list(),
      builder: (context, snap) {
        final items = snap.data;
        if (items == null) return const Center(child: WpSpinner());
        if (items.isEmpty) {
          return const Padding(
            padding: EdgeInsets.all(Sp.l),
            child: EmptyState(
              'Record an activity first; then you can share it here.',
              icon: WpIcons.activities,
            ),
          );
        }
        final recent = [...items]
          ..sort((a, b) => b.summary.startMs.compareTo(a.summary.startMs));
        return ListView(
          padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
          children: [
            Text(
              club.locked
                  ? 'Locked with the club key: only members can open it. Its words, photos and map go with it, with your privacy zones applied.'
                  : 'This club is open, so the post is not locked: like a post for Anyone, it can be read without a key. Its words, photos and map go with it, with your privacy zones applied.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: Sp.m),
            WpGroup([
              for (final it in recent.take(30))
                WpGroupRow(
                  it.summary.name,
                  subtitle:
                      '${dateTime(it.summary.startMs)} · ${distance(it.summary.distanceM, deps.settings.imperial)}',
                  leading: SportBadge(it.summary.sport),
                  onTap: () async {
                    if (await runAction(
                      context,
                      () => deps.clubs.shareToClub(club, it),
                    )) {
                      if (context.mounted) {
                        _say(context, 'Shared with ${club.name}.');
                        Navigator.of(context).pop(true);
                      }
                    }
                  },
                ),
            ]),
          ],
        );
      },
    ),
  );
}

class _ClubEvents extends StatelessWidget {
  const _ClubEvents({required this.deps, required this.club});
  final AppDeps deps;
  final Club club;

  @override
  Widget build(BuildContext context) => _Loader<List<ClubEvent>>(
    load: () => deps.clubs.events(club),
    builder: (context, events, reload) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (club.isAdmin) ...[
          WpButton.secondaryIcon(
            onPressed: () async {
              final made = await _open<ClubEvent>(
                context,
                EventFormPage(deps: deps, club: club),
              );
              if (made != null) reload();
            },
            icon: const Icon(WpIcons.add),
            label: const Text('Plan an event'),
          ),
          const SizedBox(height: Sp.m),
        ],
        if (events.isEmpty)
          EmptyState(
            club.isAdmin
                ? 'Nothing planned. Plan a run or ride and members can say whether they are going.'
                : 'Nothing planned yet. Events the admins plan appear here.',
            icon: WpIcons.calendar,
          )
        else
          for (final e in events)
            Padding(
              padding: const EdgeInsets.only(bottom: Sp.s),
              child: EventCard(
                event: e,
                onTap: () async {
                  await _open<void>(
                    context,
                    EventPage(deps: deps, event: e, club: club),
                  );
                  reload();
                },
              ),
            ),
      ],
    ),
  );
}

class _ClubMembers extends StatelessWidget {
  const _ClubMembers({
    required this.deps,
    required this.club,
    required this.onChanged,
  });
  final AppDeps deps;
  final Club club;
  final Future<void> Function() onChanged;

  @override
  Widget build(
    BuildContext context,
  ) => _Loader<(List<ClubMember>, List<ClubMember>, List<ClubMember>)>(
    load: () async => (
      await deps.clubs.members(club),
      club.isAdmin
          ? await deps.clubs.members(club, status: ClubStatus.requested)
          : const <ClubMember>[],
      club.isAdmin
          ? await deps.clubs.members(club, status: ClubStatus.invited)
          : const <ClubMember>[],
    ),
    builder: (context, lists, reload) {
      final (active, asked, invited) = lists;
      final me = deps.account.session?.username;
      Future<void> act(String who, String action, String done) async {
        if (await runAction(
          context,
          () => deps.clubs.memberAction(club, who, action),
        )) {
          if (context.mounted) _say(context, done);
          reload();
          unawaited(onChanged());
        }
      }

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (asked.isNotEmpty) ...[
            const WpGroupLabel('Asking to join'),
            WpGroup([
              for (final m in asked)
                WpGroupRow(
                  m.shownName,
                  subtitle: '@${m.username}',
                  leading: WpAvatar(name: m.shownName, size: 40),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      BusyButton(
                        label: 'Let in',
                        compact: true,
                        onPressed: () => act(
                          m.username,
                          'approve',
                          '${m.shownName} joined the club.',
                        ),
                      ),
                      WpIconButton(
                        icon: const Icon(WpIcons.close),
                        tooltip: 'Decline ${m.shownName}',
                        onPressed: () => act(
                          m.username,
                          'decline',
                          'Declined ${m.shownName}.',
                        ),
                      ),
                    ],
                  ),
                ),
            ]),
          ],
          WpGroupLabel(
            '${active.length} ${active.length == 1 ? 'member' : 'members'}',
          ),
          WpGroup([
            for (final m in active)
              WpGroupRow(
                m.username == me ? '${m.shownName} (you)' : m.shownName,
                subtitle: '@${m.username}',
                leading: WpAvatar(name: m.shownName, size: 40),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (m.role != ClubRole.member)
                      Pill(m.role.label, tone: PillTone.accent),
                    if (club.isAdmin &&
                        m.username != me &&
                        m.role != ClubRole.owner &&
                        (club.isOwner || m.role == ClubRole.member))
                      WpMenuButton<String>(
                        tooltip: 'Actions for ${m.shownName}',
                        items: [
                          if (club.isOwner && m.role == ClubRole.member)
                            const WpMenuItem('make_admin', 'Make admin'),
                          if (club.isOwner && m.role == ClubRole.admin)
                            const WpMenuItem('make_member', 'Make a member'),
                          if (club.isOwner)
                            const WpMenuItem('make_owner', 'Make owner'),
                          const WpMenuItem(
                            'remove',
                            'Remove from club',
                            destructive: true,
                            dividerBefore: true,
                          ),
                        ],
                        onSelected: (a) async {
                          if (a == 'remove' || a == 'make_owner') {
                            final ok = await showWpConfirm(
                              context,
                              title: a == 'remove'
                                  ? 'Remove ${m.shownName}?'
                                  : 'Make ${m.shownName} the owner?',
                              message: a == 'remove'
                                  ? 'They stop seeing the club. The club key changes so new posts stay closed to them.'
                                  : 'You become an admin. Only the owner can delete the club or change roles.',
                              confirm: a == 'remove' ? 'Remove' : 'Make owner',
                              destructive: a == 'remove',
                            );
                            if (!ok) return;
                          }
                          await act(m.username, a, switch (a) {
                            'make_admin' => '${m.shownName} is an admin.',
                            'make_member' =>
                              '${m.shownName} is a member again.',
                            'make_owner' => '${m.shownName} owns the club now.',
                            _ => 'Removed ${m.shownName}.',
                          });
                        },
                      ),
                  ],
                ),
              ),
          ]),
          if (invited.isNotEmpty) ...[
            const WpGroupLabel('Invited'),
            WpGroup([
              for (final m in invited)
                WpGroupRow(
                  m.shownName,
                  subtitle: '@${m.username} · has not answered yet',
                  leading: WpAvatar(name: m.shownName, size: 40),
                ),
            ]),
          ],
        ],
      );
    },
  );
}

class _ClubBoard extends StatefulWidget {
  const _ClubBoard({required this.deps, required this.club});
  final AppDeps deps;
  final Club club;

  @override
  State<_ClubBoard> createState() => _ClubBoardState();
}

class _ClubBoardState extends State<_ClubBoard> {
  BoardPeriod _period = BoardPeriod.week;
  BoardMeasure _by = BoardMeasure.distance;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final imp = widget.deps.settings.imperial;
    final me = widget.deps.account.session?.username;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        WpSegmented<BoardPeriod>(
          pill: true,
          segments: [for (final p in BoardPeriod.values) WpSegment(p, p.label)],
          selected: _period,
          onChanged: (p) => setState(() => _period = p),
        ),
        const SizedBox(height: Sp.s),
        WpSegmented<BoardMeasure>(
          pill: true,
          segments: const [
            WpSegment(BoardMeasure.distance, 'Distance'),
            WpSegment(BoardMeasure.time, 'Time'),
            WpSegment(BoardMeasure.climb, 'Climb'),
          ],
          selected: _by,
          onChanged: (b) => setState(() => _by = b),
        ),
        const SizedBox(height: Sp.m),
        _Loader<List<BoardRow>>(
          key: ValueKey('$_period-$_by'),
          load: () => widget.deps.clubs.board(widget.club, _period, _by),
          builder: (context, rows, _) {
            if (rows.isEmpty) {
              return const EmptyState(
                'No activities shared with the club in this period yet.',
                icon: WpIcons.trophy,
              );
            }
            double v(BoardRow r) => switch (_by) {
              BoardMeasure.distance => r.distanceM,
              BoardMeasure.time => r.movingS,
              BoardMeasure.climb => r.climbM,
            };
            String shown(BoardRow r) => switch (_by) {
              BoardMeasure.distance =>
                '${(imp ? r.distanceM / 1609.344 : r.distanceM / 1000).toStringAsFixed(1)} ${distanceUnit(imp)}',
              BoardMeasure.time => clock(r.movingS),
              BoardMeasure.climb => elevation(r.climbM, imp),
            };
            final top = v(rows.first);
            return Column(
              children: [
                for (var i = 0; i < rows.length; i++)
                  WpAppear(
                    index: i,
                    child: RankRow(
                      rank: i + 1,
                      name: rows[i].owner == me ? 'You' : rows[i].owner,
                      face: rows[i].owner,
                      value: shown(rows[i]),
                      share: top <= 0 ? 0 : v(rows[i]) / top,
                      mine: rows[i].owner == me,
                    ),
                  ),
                const SizedBox(height: Sp.s),
                Text(
                  'Totals of the activities each member shared with the club. Routes and start points are not used.',
                  style: t.textTheme.bodySmall,
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

/// A leaderboard row: place (a medal for the first three), face, name, an optional bar, value.
class RankRow extends StatelessWidget {
  const RankRow({
    super.key,
    required this.rank,
    required this.name,
    required this.value,
    this.share,
    this.mine = false,
    this.face,
  });
  final int rank;
  final String name;

  /// Whose initials the face shows, when [name] is "You".
  final String? face;
  final String value;

  /// The bar's length as a share of the leader's, or null for no bar.
  final double? share;
  final bool mine;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final t = Theme.of(context);
    final (curve, duration) = WpMotion.curve(context, WpMotion.spatialSlow);
    return Semantics(
      label: '$rank. $name, $value',
      excludeSemantics: true,
      child: Container(
        margin: const EdgeInsets.only(bottom: Sp.xs),
        padding: const EdgeInsets.symmetric(horizontal: Sp.m, vertical: Sp.s),
        decoration: BoxDecoration(
          color: mine
              ? Color.alphaBlend(c.primary.withValues(alpha: 0.10), c.surface)
              : null,
          borderRadius: BorderRadius.circular(Rad.card),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 28,
              child: rank == 1
                  ? Icon(WpIcons.filled(WpIcons.medal), color: c.primary)
                  : Text(
                      '$rank',
                      textAlign: TextAlign.center,
                      style: t.textTheme.labelLarge?.copyWith(
                        color: c.inkMuted,
                        fontFeatures: wpTabular,
                      ),
                    ),
            ),
            const SizedBox(width: Sp.s),
            WpAvatar(name: face ?? name, size: 32),
            const SizedBox(width: Sp.s),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.textTheme.titleSmall,
                  ),
                  if (share != null) ...[
                    const SizedBox(height: 4),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(99),
                      child: SizedBox(
                        height: 5,
                        child: Stack(
                          children: [
                            Container(color: c.surfaceAlt),
                            TweenAnimationBuilder<double>(
                              tween: Tween(
                                begin: 0,
                                end: share!.clamp(0, 1).toDouble(),
                              ),
                              duration: duration,
                              curve: curve,
                              builder: (_, f, _) => FractionallySizedBox(
                                widthFactor: f,
                                child: Container(color: c.primary),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: Sp.m),
            Text(
              value,
              style: t.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w800,
                fontFeatures: wpTabular,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Starting or editing a club
// ---------------------------------------------------------------------------------------------

class ClubFormPage extends StatefulWidget {
  const ClubFormPage({super.key, required this.deps, this.club});
  final AppDeps deps;

  /// Set when editing; null for a new club.
  final Club? club;

  @override
  State<ClubFormPage> createState() => _ClubFormPageState();
}

class _ClubFormPageState extends State<ClubFormPage> {
  late final _name = TextEditingController(text: widget.club?.name ?? '');
  late final _about = TextEditingController(
    text: widget.club?.description ?? '',
  );
  late bool _public = widget.club?.isPublic ?? false;
  late JoinPolicy _policy = widget.club?.policy ?? JoinPolicy.request;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _about.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    Club? made;
    final ok = await runAction(context, () async {
      final old = widget.club;
      if (old == null) {
        made = await widget.deps.clubs.createClub(
          name: _name.text,
          description: _about.text,
          isPublic: _public,
          policy: _policy,
        );
      } else {
        await widget.deps.clubs.editClub(
          old,
          name: _name.text,
          description: _about.text,
          policy: _policy,
        );
        made = old;
      }
    }, done: WpHaptic.success);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) Navigator.of(context).pop(made);
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.club != null;
    final t = Theme.of(context);
    return WpPage(
      title: editing ? 'Edit club' : 'Start a club',
      body: WpFormBody(
        bottom: [
          WpButton.primary(
            onPressed: _busy || _name.text.trim().isEmpty ? null : _save,
            haptic: null,
            child: _busy
                ? const WpSpinner(size: 20)
                : Text(editing ? 'Save' : 'Start club'),
          ),
        ],
        children: [
          WpTextField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'Name',
              hintText: 'Dawn Runners',
            ),
          ),
          const SizedBox(height: Sp.m),
          WpTextField(
            controller: _about,
            maxLines: 4,
            minLines: 2,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'About (optional)',
              hintText: 'Early runs, every pace welcome. Coffee after.',
            ),
          ),
          const WpGroupLabel('Who can see it'),
          if (editing)
            Text(
              _public
                  ? 'Public: its name, about and events can be found by anyone on this server. This cannot be changed.'
                  : 'Private: its posts and events are locked with the club key. This cannot be changed.',
              style: t.textTheme.bodyMedium,
            )
          else
            WpGroup([
              _Choice(
                icon: WpIcons.lock,
                title: 'Private',
                line: 'Posts and events locked; only members can open them',
                selected: !_public,
                onTap: () => setState(() => _public = false),
              ),
              _Choice(
                icon: WpIcons.public,
                title: 'Public',
                line: 'Anyone on this server can find it and see its events',
                selected: _public,
                onTap: () => setState(() => _public = true),
              ),
            ]),
          const WpGroupLabel('Joining'),
          WpGroup([
            for (final p in JoinPolicy.values)
              _Choice(
                title: p.label,
                line: p.line,
                selected: _policy == p,
                onTap: () => setState(() => _policy = p),
              ),
          ]),
        ],
      ),
    );
  }
}

/// One choice in a group of rows: a check on the chosen one, a spring when it changes.
class _Choice extends StatelessWidget {
  const _Choice({
    required this.title,
    required this.line,
    required this.selected,
    required this.onTap,
    this.icon,
  });
  final IconData? icon;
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
        leading: icon == null
            ? null
            : Icon(icon, color: selected ? c.primary : c.inkMuted),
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

// ---------------------------------------------------------------------------------------------
// Events
// ---------------------------------------------------------------------------------------------

/// The date in a small block, the title, the place, how many are going and your answer.
class EventCard extends StatelessWidget {
  const EventCard({
    super.key,
    required this.event,
    this.onTap,
    this.onLongPress,
  });
  final ClubEvent event;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final e = event;
    return WpPress(
      onTap: onTap,
      onLongPress: onLongPress,
      scale: 0.98,
      child: WpCard(
        padding: const EdgeInsets.all(Sp.m),
        child: Row(
          children: [
            DateBlock(e.startsMs),
            const SizedBox(width: Sp.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    e.title ?? 'Locked event',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.textTheme.titleMedium,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      timeLabel(context, e.startsMs),
                      if (e.place.isNotEmpty) e.place,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.textTheme.bodySmall,
                  ),
                  const SizedBox(height: Sp.xs),
                  Row(
                    children: [
                      Text(
                        '${e.going} going',
                        style: t.textTheme.bodySmall?.copyWith(
                          color: c.inkMuted,
                        ),
                      ),
                      const Spacer(),
                      if (e.rsvp == Rsvp.going)
                        Pill(
                          'Going',
                          icon: WpIcons.check,
                          tone: PillTone.accent,
                        )
                      else if (e.rsvp == Rsvp.maybe)
                        const Pill('Maybe'),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A day of the month over its weekday, in a small tinted block.
class DateBlock extends StatelessWidget {
  const DateBlock(this.ms, {super.key, this.big = false});
  final int ms;
  final bool big;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    const days = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];
    return ExcludeSemantics(
      child: Container(
        width: big ? 60 : 48,
        padding: const EdgeInsets.symmetric(vertical: Sp.s),
        decoration: BoxDecoration(
          color: c.surfaceAlt,
          borderRadius: BorderRadius.circular(Rad.inner),
        ),
        child: Column(
          children: [
            Text(
              '${d.day}',
              style: TextStyle(
                fontSize: big ? 26 : 20,
                height: 1,
                fontWeight: FontWeight.w800,
                color: c.ink,
                fontFeatures: wpTabular,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              days[d.weekday - 1],
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.6,
                color: c.inkMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class EventPage extends StatefulWidget {
  const EventPage({
    super.key,
    required this.deps,
    required this.event,
    this.club,
  });
  final AppDeps deps;
  final ClubEvent event;

  /// The club, when known (to edit the event).
  final Club? club;

  @override
  State<EventPage> createState() => _EventPageState();
}

class _EventPageState extends State<EventPage> {
  late ClubEvent _e = widget.event;
  EventPeople? _people;
  bool _answering = false;

  /// The event's club: given, or looked up when the page was opened from the Feed or the side
  /// column, so admins can edit from anywhere.
  late Club? _club = widget.club;

  ClubService get _c => widget.deps.clubs;

  @override
  void initState() {
    super.initState();
    _loadPeople();
    if (_club == null) unawaited(_loadClub());
  }

  Future<void> _loadClub() async {
    final id = _e.clubId;
    if (id == null) return;
    try {
      final c = await _c.club(id);
      if (mounted) setState(() => _club = c);
    } catch (e) {
      // Not reachable or no longer there: the page still works; only Edit waits for it.
      AppLog.add('event club', e);
    }
  }

  Future<void> _loadPeople() async {
    try {
      final p = await _c.people(_e);
      // The list is fresh; the count the page opened with may be older.
      if (mounted) {
        setState(() {
          _people = p;
          _e = _e.withGoing(p.going.length);
        });
      }
    } on SocialException catch (e) {
      AppLog.add('event people', e);
    }
  }

  Future<void> _answer(Rsvp r) async {
    if (_answering || r == _e.rsvp) return;
    final before = _e;
    // Shown at once; put back if the server says no.
    setState(() {
      _answering = true;
      _e = _e.withRsvp(r);
    });
    final ok = await runAction(context, () async {
      await _c.rsvp(before, r);
    }, done: r == Rsvp.going ? WpHaptic.success : WpHaptic.confirm);
    if (!mounted) return;
    setState(() {
      _answering = false;
      if (!ok) _e = before;
    });
    if (ok) unawaited(_loadPeople());
  }

  Future<void> _edit() async {
    if (_club == null) await _loadClub();
    final club = _club;
    if (!mounted) return;
    if (club == null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text(
              'Could not reach the club. Check your connection and try again.',
            ),
          ),
        );
      return;
    }
    final saved = await _open<ClubEvent>(
      context,
      EventFormPage(deps: widget.deps, club: club, event: _e),
    );
    if (saved != null && mounted) {
      setState(
        () => _e = ClubEvent(
          id: saved.id,
          clubId: saved.clubId,
          owner: _e.owner,
          startsMs: saved.startsMs,
          endsMs: saved.endsMs,
          going: _e.going,
          rsvp: _e.rsvp,
          mine: _e.mine,
          title: saved.title,
          place: saved.place,
          details: saved.details,
        ),
      );
    }
  }

  Future<void> _delete() async {
    final ok = await showWpConfirm(
      context,
      title: 'Cancel this event?',
      message: 'It is removed for everyone, with their answers.',
      confirm: 'Cancel event',
      cancel: 'Keep',
      destructive: true,
    );
    if (!ok || !mounted) return;
    if (await runAction(context, () => _c.deleteEvent(_e))) {
      if (mounted) Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final e = _e;
    final canEdit = e.mine || (_club?.isAdmin ?? false);
    final ended = e.endsMs < DateTime.now().millisecondsSinceEpoch;
    final people = _people;
    return Scaffold(
      body: SafeArea(
        child: ContentColumn(
          child: Column(
            children: [
              WpTopBar(
                title: 'Event',
                trailing: canEdit && !e.locked
                    ? WpMenuButton<int>(
                        items: const [
                          WpMenuItem(0, 'Edit event', icon: WpIcons.edit),
                          WpMenuItem(
                            1,
                            'Cancel event',
                            destructive: true,
                            dividerBefore: true,
                          ),
                        ],
                        onSelected: (i) => i == 0 ? _edit() : _delete(),
                      )
                    : WpMenuButton<int>(
                        items: const [
                          WpMenuItem(2, 'Report event', icon: WpIcons.flag),
                        ],
                        onSelected: (_) => showReport(
                          context,
                          widget.deps,
                          kind: ReportKind.event,
                          id: e.id,
                          owner: e.owner,
                          seen: [
                            ?e.title,
                            if (e.place.isNotEmpty) e.place,
                            if (e.details.isNotEmpty) e.details,
                          ].join('\n'),
                        ),
                      ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, Sp.xl),
                  children: [
                    Row(
                      children: [
                        DateBlock(e.startsMs, big: true),
                        const SizedBox(width: Sp.m),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Semantics(
                                header: true,
                                child: Text(
                                  e.title ?? 'Locked event',
                                  style: t.textTheme.headlineSmall?.copyWith(
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${dayLabel(e.startsMs)}, ${timeLabel(context, e.startsMs)} to ${timeLabel(context, e.endsMs)}',
                                style: t.textTheme.bodyMedium?.copyWith(
                                  color: c.inkMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (e.locked) ...[
                      const SizedBox(height: Sp.m),
                      const NoticeBanner(
                        'The club key has not reached this phone yet, so the details stay locked. It arrives when an admin next opens Waypoint.',
                        icon: WpIcons.lock,
                      ),
                    ],
                    if (e.place.isNotEmpty) ...[
                      const SizedBox(height: Sp.l),
                      Row(
                        children: [
                          Icon(WpIcons.place, size: 20, color: c.inkMuted),
                          const SizedBox(width: Sp.s),
                          Expanded(
                            child: Text(e.place, style: t.textTheme.bodyLarge),
                          ),
                        ],
                      ),
                    ],
                    if (e.pin != null) ...[
                      const SizedBox(height: Sp.m),
                      EventPinMap(deps: widget.deps, pin: e.pin!, height: 180),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: WpButton.text(
                          onPressed: () async {
                            final ok = await openInMapsApp(
                              e.pin!.$1,
                              e.pin!.$2,
                              e.place.isEmpty
                                  ? (e.title ?? 'Meeting point')
                                  : e.place,
                            );
                            if (!ok && context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    'No maps app on this phone could open it.',
                                  ),
                                ),
                              );
                            }
                          },
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(WpIcons.forward, size: 18),
                              SizedBox(width: 6),
                              Text('Directions in your maps app'),
                            ],
                          ),
                        ),
                      ),
                    ],
                    if (e.details.isNotEmpty) ...[
                      const SizedBox(height: Sp.m),
                      Text(e.details, style: t.textTheme.bodyLarge),
                    ],
                    const SizedBox(height: Sp.l),
                    if (ended)
                      const Pill('This event has finished', icon: WpIcons.done)
                    else ...[
                      Text('Are you going?', style: t.textTheme.titleSmall),
                      const SizedBox(height: Sp.s),
                      WpSegmented<Rsvp?>(
                        pill: true,
                        segments: [
                          for (final r in Rsvp.values) WpSegment(r, r.label),
                        ],
                        selected: e.rsvp,
                        onChanged: (r) => _answer(r!),
                      ),
                    ],
                    WpGroupLabel('${e.going} going'),
                    if (people == null)
                      const Center(child: WpSpinner())
                    else if (people.going.isEmpty && people.maybe.isEmpty)
                      Text(
                        'No one has answered yet.',
                        style: t.textTheme.bodyMedium,
                      )
                    else
                      WpGroup([
                        for (final p in people.going)
                          WpGroupRow(
                            '@$p',
                            leading: WpAvatar(name: p, size: 36),
                            trailing: const Pill(
                              'Going',
                              icon: WpIcons.check,
                              tone: PillTone.accent,
                            ),
                          ),
                        for (final p in people.maybe)
                          WpGroupRow(
                            '@$p',
                            leading: WpAvatar(name: p, size: 36),
                            trailing: const Pill('Maybe'),
                          ),
                      ]),
                    const SizedBox(height: Sp.m),
                    Text(
                      'Organised by @${e.owner}. Members of the club see who answered.',
                      style: t.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class EventFormPage extends StatefulWidget {
  const EventFormPage({
    super.key,
    required this.deps,
    required this.club,
    this.event,
  });
  final AppDeps deps;
  final Club club;
  final ClubEvent? event;

  @override
  State<EventFormPage> createState() => _EventFormPageState();
}

class _EventFormPageState extends State<EventFormPage> {
  late final _title = TextEditingController(text: widget.event?.title ?? '');
  late final _place = TextEditingController(text: widget.event?.place ?? '');
  late (double, double)? _pin = widget.event?.pin;

  Future<void> _dropPin() async {
    // Otherwise the meeting point field takes the keyboard back on return, over the new map.
    FocusScope.of(context).unfocus();
    final p = await Navigator.of(context).push<DroppedPin>(
      MaterialPageRoute(
        builder: (_) => PinPickerPage(
          deps: widget.deps,
          title: 'Meeting point',
          initial: _pin,
          hint: 'Move the map to put the pin where everyone meets.',
        ),
      ),
    );
    if (p != null && mounted) setState(() => _pin = (p.lat, p.lon));
  }

  late final _details = TextEditingController(
    text: widget.event?.details ?? '',
  );
  late DateTime _starts = widget.event == null
      ? _nextMorning()
      : DateTime.fromMillisecondsSinceEpoch(widget.event!.startsMs);
  late Duration _length = widget.event == null
      ? const Duration(hours: 1)
      : Duration(milliseconds: widget.event!.endsMs - widget.event!.startsMs);
  bool _busy = false;

  static DateTime _nextMorning() {
    final n = DateTime.now().add(const Duration(days: 1));
    return DateTime(n.year, n.month, n.day, 7);
  }

  @override
  void dispose() {
    _title.dispose();
    _place.dispose();
    _details.dispose();
    super.dispose();
  }

  Future<void> _pickDay() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _starts.isBefore(now) ? now : _starts,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 730)),
    );
    if (d == null) return;
    setState(
      () => _starts = DateTime(
        d.year,
        d.month,
        d.day,
        _starts.hour,
        _starts.minute,
      ),
    );
  }

  Future<void> _pickTime() async {
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: _starts.hour, minute: _starts.minute),
    );
    if (t == null) return;
    setState(
      () => _starts = DateTime(
        _starts.year,
        _starts.month,
        _starts.day,
        t.hour,
        t.minute,
      ),
    );
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    ClubEvent? saved;
    final ok = await runAction(context, () async {
      saved = await widget.deps.clubs.saveEvent(
        widget.club,
        id: widget.event?.id,
        title: _title.text,
        place: _place.text,
        details: _details.text,
        starts: _starts,
        ends: _starts.add(_length),
        pin: _pin,
      );
    }, done: WpHaptic.success);
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) Navigator.of(context).pop(saved);
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.event != null;
    const lengths = [
      Duration(minutes: 30),
      Duration(hours: 1),
      Duration(hours: 2),
      Duration(hours: 3),
    ];
    String lengthLabel(Duration d) =>
        d.inMinutes < 60 ? '${d.inMinutes} min' : '${d.inHours} h';
    return WpPage(
      title: editing ? 'Edit event' : 'Plan an event',
      body: WpFormBody(
        bottom: [
          WpButton.primary(
            onPressed: _busy || _title.text.trim().isEmpty ? null : _save,
            haptic: null,
            child: _busy
                ? const WpSpinner(size: 20)
                : Text(editing ? 'Save' : 'Create event'),
          ),
        ],
        children: [
          WpTextField(
            controller: _title,
            textCapitalization: TextCapitalization.sentences,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'Title',
              hintText: 'Saturday long run',
            ),
          ),
          const WpGroupLabel('When'),
          WpGroup([
            WpGroupRow(
              'Day',
              value: dayLabel(_starts.millisecondsSinceEpoch),
              leading: const Icon(WpIcons.calendar),
              onTap: _pickDay,
            ),
            WpGroupRow(
              'Starts',
              value: timeLabel(context, _starts.millisecondsSinceEpoch),
              leading: const Icon(WpIcons.time),
              onTap: _pickTime,
            ),
          ]),
          const SizedBox(height: Sp.m),
          WpSegmented<Duration>(
            pill: true,
            segments: [
              for (final d in lengths) WpSegment(d, lengthLabel(d)),
              if (!lengths.contains(_length))
                WpSegment(_length, lengthLabel(_length)),
            ],
            selected: _length,
            onChanged: (d) => setState(() => _length = d),
          ),
          const WpGroupLabel('Where and what'),
          WpTextField(
            controller: _place,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Meeting point',
              hintText: 'Riverside bridge, north end',
              prefixIcon: Icon(WpIcons.place),
            ),
          ),
          const SizedBox(height: Sp.s),
          if (_pin == null)
            Align(
              alignment: Alignment.centerLeft,
              child: WpButton.secondary(
                onPressed: _dropPin,
                child: const Text('Drop a pin on the map'),
              ),
            )
          else ...[
            EventPinMap(deps: widget.deps, pin: _pin!, height: 140),
            Row(
              children: [
                WpButton.text(
                  onPressed: _dropPin,
                  child: const Text('Move the pin'),
                ),
                const Spacer(),
                WpButton.text(
                  onPressed: () => setState(() => _pin = null),
                  child: const Text('Remove'),
                ),
              ],
            ),
          ],
          const SizedBox(height: Sp.m),
          WpTextField(
            controller: _details,
            maxLines: 4,
            minLines: 2,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Details (optional)',
              hintText: '16 km easy, coffee after',
            ),
          ),
          const SizedBox(height: Sp.m),
          Text(
            widget.club.locked
                ? 'Locked with the club key: the server only sees when it is, not what or where.'
                : 'Anyone who can see the club can see this event.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

/// An event's meeting point on a small map, with its pin.
class EventPinMap extends StatelessWidget {
  const EventPinMap({
    super.key,
    required this.deps,
    required this.pin,
    this.height = 160,
  });
  final AppDeps deps;
  final (double, double) pin;
  final double height;

  @override
  Widget build(BuildContext context) {
    final region =
        regionFor(deps.maps.regions, [pin]) ??
        (deps.onlineMaps != null ? worldRegion : null);
    if (region == null) {
      return Text(
        'Pinned on the map. Go online or download a map of the area to see it.',
        style: Theme.of(context).textTheme.bodySmall,
      );
    }
    return Semantics(
      label: 'Meeting point on the map',
      child: OfflineMap(
        region: region,
        pins: [pin],
        center: pin,
        height: height,
        interactive: false,
        online: deps.onlineMaps,
        allRegions: deps.maps.regions,
      ),
    );
  }
}
