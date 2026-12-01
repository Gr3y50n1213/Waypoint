import 'package:material_ui/material_ui.dart';

import 'deps.dart';
import 'design/components.dart';
import 'design/motion.dart';
import 'design/wp_controls.dart';
import 'design/wp_haptics.dart';
import 'design/wp_health.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'design/wp_press.dart';
import 'design/wp_profile.dart';
import 'detail.dart' show DetailPage;
import 'heart_rate_public.dart';
import 'profile_screens.dart' show openPerson;
import 'feed_screen.dart' show CardFacts, FaceWithSport;
import 'format.dart';
import 'media_widgets.dart';
import 'models.dart';
import 'safety_sheets.dart';
import 'sensitive_gate.dart';
import 'profile_service.dart';
import 'hidden_post_page.dart';
import 'social_service.dart';
import 'theme.dart';
import 'adaptive.dart';
import 'club_screens.dart' show openClubById;

// The social screens (wireframes docs/design/wireframes/feed-screens.html): who sees an
// activity, a post with its cheers and comments, and Alerts.

void _say(BuildContext context, String message) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(message)));

IconData audienceIcon(Audience a) => switch (a) {
  Audience.onlyYou => WpIcons.lock,
  Audience.followers => WpIcons.club,
  Audience.anyone => WpIcons.public,
};

String _audienceLine(Audience a) => switch (a) {
  Audience.onlyYou => 'On your phone and in your locked backup',
  Audience.followers => 'Locked; only people you approved can open it',
  Audience.anyone => 'Public, with its route and times',
};

// ---------------------------------------------------------------------------------------------
// Who sees an activity
// ---------------------------------------------------------------------------------------------

/// Asks who can see an activity. Choosing Anyone asks once more, in plain words.
Future<Audience?> pickAudience(BuildContext context, Audience current) async {
  final chosen = await showWpSheet<Audience>(
    context,
    tall: true,
    builder: (c) => SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: Sp.xs, bottom: Sp.m),
                child: Text(
                  'Who can see this',
                  style: Theme.of(c).textTheme.titleLarge,
                ),
              ),
              WpGroup([
                for (final a in Audience.values)
                  Semantics(
                    selected: a == current,
                    child: WpGroupRow(
                      a.label,
                      subtitle: _audienceLine(a),
                      leading: Icon(
                        a == current
                            ? WpIcons.filled(audienceIcon(a))
                            : audienceIcon(a),
                        color: a == current ? c.wp.primary : null,
                      ),
                      trailing: a == current
                          ? Icon(WpIcons.check, color: c.wp.primary)
                          : const SizedBox(width: 24),
                      onTap: () {
                        WpHaptics.play(WpHaptic.select);
                        Navigator.of(c).pop(a);
                      },
                    ),
                  ),
              ]),
              const SizedBox(height: Sp.s),
              Text(
                'Your privacy zones are left out, and where you start and finish is hidden as you set it in Privacy zones. For Anyone it is always hidden, even with that set to Off.',
                style: Theme.of(c).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    ),
  );
  if (chosen == null || chosen == current) return null;
  if (chosen == Audience.anyone && context.mounted) {
    final ok = await showWpConfirm(
      context,
      title: 'Share this publicly?',
      message:
          'Anyone on Waypoint can see it, its route and its times. Your privacy zones are left out, and where you start and finish is always hidden.',
      confirm: 'Share publicly',
      cancel: 'Choose again',
    );
    if (!ok) return null;
  }
  return chosen;
}

/// Asks, then shares or stops sharing [item], and says what happened.
Future<void> changeAudience(
  BuildContext context,
  AppDeps d,
  LogItem item,
) async {
  final now = d.social.audienceOf(item.id);
  final next = await pickAudience(context, now);
  if (next == null || !context.mounted) return;
  // Heart rate in a public activity: asked once (heart_rate_public.dart).
  await askHeartRateOnce(context, d.settings, next, item.summary.avgHr);
  if (!context.mounted) return;
  try {
    await d.social.share(item, next);
    WpHaptics.play(WpHaptic.success);
    if (context.mounted) {
      _say(context, switch (next) {
        Audience.onlyYou => 'Now only you can see it.',
        Audience.followers => 'Shared with your followers.',
        Audience.anyone => 'Shared publicly.',
      });
    }
  } on SocialException catch (e) {
    WpHaptics.play(WpHaptic.reject);
    if (context.mounted) _say(context, e.message);
  }
}

/// Who can see this activity, as a chip you can tap to change it (when signed in).
class AudienceChip extends StatelessWidget {
  const AudienceChip({super.key, required this.deps, required this.item});
  final AppDeps deps;
  final LogItem item;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: deps.social,
    builder: (context, _) {
      final a = deps.social.audienceOf(item.id);
      if (!deps.social.available) {
        return const Pill('Only you', icon: WpIcons.lock);
      }
      final c = context.wp;
      final shared = a != Audience.onlyYou;
      return Semantics(
        button: true,
        label: 'Who can see this: ${a.label}. Change',
        excludeSemantics: true,
        onTap: () => changeAudience(context, deps, item),
        child: WpPress(
          haptic: null,
          onTap: () => changeAudience(context, deps, item),
          child: Container(
            // 48: Android's touch target (accessibility proposal 1).
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: Sp.m),
            decoration: BoxDecoration(
              color: shared ? c.primary.withValues(alpha: 0.12) : c.surface,
              borderRadius: BorderRadius.circular(99),
              border: Border.all(color: shared ? c.primary : c.contour),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  shared ? WpIcons.filled(audienceIcon(a)) : audienceIcon(a),
                  size: 16,
                  color: shared ? c.primary : c.inkMuted,
                ),
                const SizedBox(width: 6),
                Text(
                  a.label,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                    color: shared ? c.primary : c.ink,
                  ),
                ),
                const SizedBox(width: 2),
                Icon(WpIcons.expand, size: 14, color: c.inkMuted),
              ],
            ),
          ),
        ),
      );
    },
  );
}

// ---------------------------------------------------------------------------------------------
// Cheer and comment bar
// ---------------------------------------------------------------------------------------------

/// The clap: filled in the accent colour once you have cheered, with a springy pop and a
/// confirm haptic. Optimistic: it changes at once and goes back if the server says no.
class CheerButton extends StatefulWidget {
  const CheerButton({
    super.key,
    required this.cheered,
    required this.count,
    required this.onChanged,
    this.onCount,
  });
  final bool cheered;
  final int count;

  /// Tapping the number opens who cheered; the heart alone cheers or takes it back.
  final VoidCallback? onCount;

  /// Sends the change; throws [SocialException] to undo it.
  final Future<void> Function(bool on) onChanged;

  @override
  State<CheerButton> createState() => _CheerButtonState();
}

class _CheerButtonState extends State<CheerButton>
    with SingleTickerProviderStateMixin {
  late bool _on = widget.cheered;
  late int _n = widget.count;
  late final _pop = AnimationController.unbounded(vsync: this, value: 1);
  bool _busy = false;

  @override
  void didUpdateWidget(CheerButton old) {
    super.didUpdateWidget(old);
    if (!_busy) {
      _on = widget.cheered;
      _n = widget.count;
    }
  }

  @override
  void dispose() {
    _pop.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_busy) return;
    final next = !_on;
    WpHaptics.play(WpHaptic.confirm);
    setState(() {
      _on = next;
      _n += next ? 1 : -1;
      _busy = true;
    });
    if (next && !MediaQuery.disableAnimationsOf(context)) {
      _pop.value = 1.35;
      _pop.animateWith(WpMotion.spatialFast.simulation(1.35, 1));
    }
    try {
      await widget.onChanged(next);
    } on SocialException catch (e) {
      if (!mounted) return;
      setState(() {
        _on = !next;
        _n += next ? -1 : 1;
      });
      _say(context, e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final color = _on ? c.primary : c.inkMuted;
    final heart = Semantics(
      button: true,
      toggled: _on,
      label: _on
          ? 'Cheered, ${_cheers(_n)}. Take back'
          : 'Cheer, ${_cheers(_n)}',
      excludeSemantics: true,
      onTap: _toggle,
      child: WpPress(
        haptic: null,
        scale: 0.88,
        onTap: _toggle,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44, minWidth: 32),
          child: AnimatedBuilder(
            animation: _pop,
            builder: (_, child) =>
                Transform.scale(scale: _pop.value, child: child),
            child: Icon(
              _on ? WpIcons.filled(WpIcons.cheer) : WpIcons.cheer,
              size: 28,
              color: color,
            ),
          ),
        ),
      ),
    );
    final number = Text(
      _n > 0 ? '$_n' : 'Cheer',
      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: color),
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        heart,
        const SizedBox(width: 5),
        if (widget.onCount != null && _n > 0)
          Semantics(
            button: true,
            label: 'Who cheered. Open',
            excludeSemantics: true,
            onTap: widget.onCount,
            child: WpPress(
              scale: 0.92,
              onTap: widget.onCount,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44, minWidth: 28),
                child: Center(child: number),
              ),
            ),
          )
        else
          number,
      ],
    );
  }
}

/// Cheer, comment and (on your own activity) Share under a post.
///
/// The row is always there on a shared activity. While the post has not loaded (offline, or
/// the server is out of reach), [post] is null: Cheer and Comment show greyed and say why
/// when tapped, and Share still works, since it is made on the phone. With [shareOnly] (an
/// activity only you can see) the row holds Share alone.
class PostActions extends StatelessWidget {
  const PostActions({
    super.key,
    required this.deps,
    required this.post,
    required this.onChanged,
    this.onComments,
    this.onShare,
    this.shareOnly = false,
  });
  final AppDeps deps;
  final FeedPost? post;
  final ValueChanged<FeedPost> onChanged;
  final VoidCallback? onComments;
  final VoidCallback? onShare;
  final bool shareOnly;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final p = post;
    void notYet() => ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text(
            'Cheers and comments show once this phone is back online.',
          ),
        ),
      );
    Widget item({
      required String label,
      required IconData icon,
      required String text,
      required VoidCallback? onTap,
      bool dim = false,
    }) => Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: WpPress(
        scale: 0.88,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
          child: Opacity(
            opacity: dim ? 0.45 : 1,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 24, color: c.inkMuted),
                if (text.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Text(
                    text,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 14,
                      color: c.inkMuted,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(top: Sp.s),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: c.contour)),
        ),
        child: Padding(
          padding: const EdgeInsets.only(top: Sp.xs),
          child: Row(
            children: [
              if (shareOnly)
                const SizedBox.shrink()
              else if (p != null) ...[
                CheerButton(
                  cheered: p.cheered,
                  count: p.cheers,
                  onChanged: (on) async =>
                      onChanged(await deps.social.cheer(p, on)),
                  onCount: () => showCheersSheet(context, deps, p),
                ),
                const SizedBox(width: Sp.l),
                item(
                  label:
                      '${p.comments} ${p.comments == 1 ? 'comment' : 'comments'}. Open',
                  icon: WpIcons.comment,
                  text: p.comments > 0 ? '${p.comments}' : 'Comment',
                  onTap: onComments,
                ),
              ] else ...[
                item(
                  label: 'Cheers, not loaded while offline',
                  icon: WpIcons.cheer,
                  text: 'Cheer',
                  onTap: notYet,
                  dim: true,
                ),
                const SizedBox(width: Sp.l),
                item(
                  label: 'Comments, not loaded while offline',
                  icon: WpIcons.comment,
                  text: 'Comment',
                  onTap: notYet,
                  dim: true,
                ),
              ],
              const Spacer(),
              if (onShare != null)
                item(
                  label: 'Share',
                  icon: WpIcons.share,
                  text: 'Share',
                  onTap: onShare,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A post that cannot be shown in full yet, saying why in plain words.
class LockedPostNote extends StatelessWidget {
  const LockedPostNote(this.lock, {super.key});
  final PostLock lock;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: Sp.s),
    child: NoticeBanner(
      lock == PostLock.keysChanged
          ? 'Their keys changed since this phone last saw them. Check their safety code on their profile before this opens.'
          : 'Waiting for the key. It arrives once they have approved you and their phone has been online.',
      icon: WpIcons.lock,
      tone: lock == PostLock.keysChanged ? PillTone.warning : PillTone.neutral,
    ),
  );
}

// ---------------------------------------------------------------------------------------------
// A post
// ---------------------------------------------------------------------------------------------

class PostPage extends StatefulWidget {
  const PostPage({super.key, required this.deps, required this.post});
  final AppDeps deps;
  final FeedPost post;

  @override
  State<PostPage> createState() => _PostPageState();
}

class _PostPageState extends State<PostPage> {
  late FeedPost _post = widget.post;
  List<PostComment>? _comments;
  String? _error;
  PostComment? _replyTo;

  /// Who you are answering: the comment's author, or the person in its thread you tapped Reply
  /// on (replies stay one level deep, under the comment they belong to).
  String? _replyName;
  bool _sending = false;
  final _text = TextEditingController();
  final _focus = FocusNode();

  AppDeps get _d => widget.deps;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final list = await _d.social.comments(_post);
      if (mounted) setState(() => _comments = list);
    } on SocialException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _send() async {
    if (_sending || _text.text.trim().isEmpty) return;
    setState(() => _sending = true);
    try {
      final c = await _d.social.comment(
        _post,
        _text.text,
        replyTo: _replyTo?.id,
      );
      WpHaptics.play(WpHaptic.confirm);
      if (!mounted) return;
      setState(() {
        _comments = [...?_comments, c];
        _post = _post.withComments(_post.comments + 1);
        _text.clear();
        _replyTo = null;
      });
    } on SocialException catch (e) {
      WpHaptics.play(WpHaptic.reject);
      if (mounted) _say(context, e.message);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _delete(PostComment c) async {
    final ok = await showWpConfirm(
      context,
      title: 'Delete this comment?',
      confirm: 'Delete',
      destructive: true,
    );
    if (!ok) return;
    try {
      await _d.social.deleteComment(_post, c);
      if (!mounted) return;
      setState(() {
        _comments = [
          for (final x in _comments ?? <PostComment>[])
            if (x.id != c.id) x,
        ];
        _post = _post.withComments((_post.comments - 1).clamp(0, 1 << 30));
      });
    } on SocialException catch (e) {
      if (mounted) _say(context, e.message);
    }
  }

  Future<bool> _block(String who) => confirmBlock(context, _d, who);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final a = _post.activity;
    final imp = _d.settings.imperial;
    final comments = _comments;
    // Replies sit under the comment they answer.
    final top = [
      for (final x in comments ?? <PostComment>[])
        if (x.replyTo == null ||
            !(comments ?? []).any((p) => p.id == x.replyTo))
          x,
    ];
    final repliesTo = <String, List<PostComment>>{};
    for (final x in comments ?? <PostComment>[]) {
      if (x.replyTo != null && !top.contains(x)) {
        (repliesTo[x.replyTo!] ??= []).add(x);
      }
    }
    return Scaffold(
      body: SafeArea(
        child: ContentColumn(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(Sp.s, Sp.xs, Sp.l, 0),
                child: Row(
                  children: [
                    WpIconButton(
                      icon: const Icon(WpIcons.back),
                      tooltip: 'Back',
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                    const SizedBox(width: Sp.xs),
                    Expanded(
                      child: Text(
                        a?.name ?? (_post.note != null ? 'Post' : 'Activity'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.textTheme.titleMedium,
                      ),
                    ),
                    WpMenuButton<String>(
                      tooltip: 'More for this post',
                      items: [
                        if (!_post.mine)
                          const WpMenuItem('report', 'Report post'),
                        if (!_post.mine)
                          WpMenuItem(
                            'block',
                            'Block @${_post.owner}',
                            destructive: true,
                          ),
                        if (_post.mine)
                          const WpMenuItem(
                            'delete',
                            'Delete post',
                            destructive: true,
                          ),
                      ],
                      onSelected: (v) async {
                        switch (v) {
                          case 'report':
                            await showReport(
                              context,
                              _d,
                              kind: ReportKind.post,
                              id: _post.id,
                              owner: _post.owner,
                              seen: postWords(_post),
                              media: _post.media,
                            );
                          case 'block':
                            if (await _block(_post.owner) && context.mounted) {
                              Navigator.of(context).maybePop();
                            }
                          case 'delete':
                            final yes = await showWpConfirm(
                              context,
                              title: 'Delete this post?',
                              message: 'It and its photos and videos are removed for everyone. Nothing is removed from your phone.',
                              confirm: 'Delete',
                              cancel: 'Keep',
                              destructive: true,
                            );
                            if (!yes) return;
                            try {
                              await _d.social.deletePost(_post);
                              if (context.mounted) {
                                Navigator.of(context).maybePop();
                              }
                            } on SocialException catch (e) {
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text(e.message)),
                                );
                              }
                            }
                        }
                      },
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, Sp.l),
                  children: [
                    if (_post.media.isNotEmpty ||
                        (a != null &&
                            a.mapFor(dark: t.brightness == Brightness.dark) !=
                                null)) ...[
                      // Marked sensitive: blurred, or left out, as on the Feed.
                      PostGate(
                        deps: _d,
                        post: _post,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(Rad.card),
                          child: PostMediaFrame(
                            deps: _d,
                            slots: a != null
                                ? activitySlots(
                                    a,
                                    dark: t.brightness == Brightness.dark,
                                  )
                                : [
                                    for (final m in _post.media)
                                      MediaSlot.item(m),
                                  ],
                            label: _post.owner,
                          ),
                        ),
                      ),
                      const SizedBox(height: Sp.m),
                    ] else if (a != null && a.track.length > 1) ...[
                      TrackThumb(a.track, height: 200, segments: a.segments),
                      const SizedBox(height: Sp.m),
                    ] else if (a != null && a.routeHidden) ...[
                      const Pill(
                        'Route hidden: too short to share privately',
                        icon: WpIcons.lock,
                      ),
                      const SizedBox(height: Sp.m),
                    ],
                    Row(
                      children: [
                        FaceWithSport(
                          who: _post.owner,
                          sport: a?.sport ?? 'run',
                        ),
                        const SizedBox(width: Sp.s),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _post.owner,
                                style: t.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                '${whenLabel(a?.startMs ?? _post.createdMs)} · ${_post.clubId != null ? 'Club' : _post.audience.label}',
                                style: t.textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (_post.lock != PostLock.open) LockedPostNote(_post.lock),
                    if ((_post.note?.text ?? a?.text ?? '').isNotEmpty) ...[
                      const SizedBox(height: Sp.m),
                      Text(
                        _post.note?.text ?? a!.text,
                        style: t.textTheme.bodyLarge,
                      ),
                    ],
                    if (a != null) ...[
                      const SizedBox(height: Sp.m),
                      Text(
                        a.name,
                        style: t.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: Sp.m),
                      WpMetricGrid([
                        if (!a.manual || a.distanceM > 0)
                          WpMetricTile(
                            WpMetric.distance,
                            distance(a.distanceM, imp).split(' ').first,
                            unit: distanceUnit(imp),
                          ),
                        WpMetricTile(
                          WpMetric.time,
                          clock(a.manual ? a.elapsedS : a.movingS),
                        ),
                        if (a.distanceM > 0 && !a.manual)
                          a.usesPace
                              ? WpMetricTile(
                                  WpMetric.pace,
                                  pace(
                                    a.distanceM,
                                    a.movingS,
                                    imp,
                                  ).split(' ').first,
                                  unit: '/${distanceUnit(imp)}',
                                )
                              : WpMetricTile(
                                  WpMetric.speed,
                                  speed(
                                    a.distanceM,
                                    a.movingS,
                                    imp,
                                  ).split(' ').first,
                                  unit: imp ? 'mph' : 'km/h',
                                ),
                        if (a.ascentM > 0)
                          WpMetricTile(
                            WpMetric.climb,
                            elevation(a.ascentM, imp).split(' ').first,
                            unit: imp ? 'ft' : 'm',
                          ),
                        if (a.avgHr != null)
                          WpMetricTile(
                            WpMetric.heartRate,
                            '${a.avgHr}',
                            unit: a.maxHr == null
                                ? 'bpm avg'
                                : 'avg, ${a.maxHr} max',
                          ),
                      ]),
                      if (a.efforts > 0) ...[
                        const SizedBox(height: Sp.m),
                        WpAchievement(
                          '${a.efforts} best ${a.efforts == 1 ? 'effort' : 'efforts'}',
                        ),
                      ],
                    ],
                    PostActions(
                      deps: _d,
                      post: _post,
                      onChanged: (p) => setState(() => _post = p),
                      onComments: () => _focus.requestFocus(),
                    ),
                    const SizedBox(height: Sp.m),
                    Semantics(
                      header: true,
                      child: Text(
                        comments == null
                            ? 'Comments'
                            : '${comments.length} ${comments.length == 1 ? 'comment' : 'comments'}',
                        style: t.textTheme.titleSmall,
                      ),
                    ),
                    const SizedBox(height: Sp.s),
                    if (_error != null)
                      NoticeBanner(
                        _error!,
                        icon: WpIcons.error,
                        tone: PillTone.danger,
                      )
                    else if (comments == null)
                      const Center(child: WpSpinner(size: 24))
                    else if (comments.isEmpty)
                      Text(
                        'No comments yet. Say something kind.',
                        style: t.textTheme.bodySmall,
                      ),
                    for (final x in top) ...[
                      _CommentRow(
                        comment: x,
                        onAuthor: x.mine
                            ? null
                            : () => openPerson(context, widget.deps, x.author),
                        canDelete: x.mine || _post.mine,
                        onReply: () {
                          setState(() {
                            _replyTo = x;
                            _replyName = x.author;
                          });
                          _focus.requestFocus();
                        },
                        onDelete: () => _delete(x),
                        onReport: () => showReport(
                          context,
                          _d,
                          kind: ReportKind.comment,
                          id: x.id,
                          owner: x.author,
                          seen: x.text,
                        ),
                        onBlock: () => _block(x.author),
                      ),
                      for (final r in repliesTo[x.id] ?? const <PostComment>[])
                        Padding(
                          padding: const EdgeInsets.only(left: 40),
                          child: _CommentRow(
                            comment: r,
                            onAuthor: r.mine
                                ? null
                                : () => openPerson(
                                    context,
                                    widget.deps,
                                    r.author,
                                  ),
                            canDelete: r.mine || _post.mine,
                            onReply: () {
                              setState(() {
                                _replyTo = x;
                                _replyName = r.author;
                              });
                              // Under the same comment, so say who it is for.
                              if (_text.text.trim().isEmpty && !r.mine) {
                                _text.text = '@${r.author} ';
                                _text.selection = TextSelection.collapsed(
                                  offset: _text.text.length,
                                );
                              }
                              _focus.requestFocus();
                            },
                            onDelete: () => _delete(r),
                            onReport: () => showReport(
                              context,
                              _d,
                              kind: ReportKind.comment,
                              id: r.id,
                              owner: r.author,
                              seen: r.text,
                            ),
                            onBlock: () => _block(r.author),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              if (_post.lock == PostLock.open)
                Padding(
                  padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.s),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_replyTo != null)
                        Row(
                          children: [
                            Icon(WpIcons.comment, size: 14, color: c.inkMuted),
                            const SizedBox(width: Sp.xs),
                            Expanded(
                              child: Text(
                                'Replying to ${_replyName ?? _replyTo!.author}',
                                style: t.textTheme.bodySmall,
                              ),
                            ),
                            WpButton.text(
                              onPressed: () => setState(() => _replyTo = null),
                              child: const Text('Cancel'),
                            ),
                          ],
                        ),
                      Row(
                        children: [
                          Expanded(
                            child: WpTextField(
                              controller: _text,
                              focusNode: _focus,
                              maxLines: 4,
                              minLines: 1,
                              textCapitalization: TextCapitalization.sentences,
                              decoration: InputDecoration(
                                hintText: _replyTo == null
                                    ? 'Add a comment'
                                    : 'Reply to ${_replyName ?? _replyTo!.author}',
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(Rad.card),
                                ),
                              ),
                              onSubmitted: (_) => _send(),
                            ),
                          ),
                          const SizedBox(width: Sp.s),
                          WpIconButton(
                            icon: Icon(
                              WpIcons.filled(WpIcons.send),
                              color: c.primary,
                            ),
                            tooltip: 'Send',
                            onPressed: _sending ? null : _send,
                          ),
                        ],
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

class _CommentRow extends StatelessWidget {
  const _CommentRow({
    required this.comment,
    required this.canDelete,
    required this.onReply,
    required this.onDelete,
    this.onReport,
    this.onBlock,
    this.onAuthor,
  });
  final PostComment comment;

  /// Opens the writer's profile from their face or name.
  final VoidCallback? onAuthor;
  final bool canDelete;
  final VoidCallback onReply;
  final VoidCallback onDelete;
  final VoidCallback? onReport, onBlock;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    return Padding(
      padding: const EdgeInsets.only(bottom: Sp.s),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            onTap: onAuthor,
            child: WpAvatar(name: comment.author, size: 32),
          ),
          const SizedBox(width: Sp.s),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: GestureDetector(
                        onTap: onAuthor,
                        child: Text(
                          comment.author,
                          overflow: TextOverflow.ellipsis,
                          style: t.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: Sp.xs),
                    Flexible(
                      child: Text(
                        whenLabel(comment.createdMs),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
                Text(
                  comment.text ??
                      'This comment could not be opened or checked.',
                  style: comment.text == null
                      ? t.textTheme.bodySmall?.copyWith(
                          fontStyle: FontStyle.italic,
                        )
                      : t.textTheme.bodyMedium,
                ),
                Row(
                  children: [
                    WpButton.text(
                      onPressed: onReply,
                      child: Text(
                        'Reply',
                        style: TextStyle(
                          color: c.inkMuted,
                          decoration: TextDecoration.none,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (canDelete || !comment.mine)
            WpMenuButton<String>(
              tooltip: 'More for this comment',
              items: [
                if (!comment.mine) const WpMenuItem('report', 'Report'),
                if (!comment.mine)
                  WpMenuItem(
                    'block',
                    'Block @${comment.author}',
                    destructive: true,
                  ),
                if (canDelete)
                  const WpMenuItem('delete', 'Delete', destructive: true),
              ],
              onSelected: (v) => switch (v) {
                'report' => onReport?.call(),
                'block' => onBlock?.call(),
                _ => onDelete(),
              },
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Alerts
// ---------------------------------------------------------------------------------------------

/// The bell in the Feed's top bar, with the number of new alerts.
class AlertsButton extends StatelessWidget {
  const AlertsButton({super.key, required this.deps});
  final AppDeps deps;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: deps.social,
    builder: (context, _) {
      final n = deps.social.unreadAlerts;
      final c = context.wp;
      return Stack(
        clipBehavior: Clip.none,
        children: [
          WpIconButton(
            icon: Icon(n > 0 ? WpIcons.filled(WpIcons.alerts) : WpIcons.alerts),
            tooltip: n > 0 ? 'Notifications, $n new' : 'Notifications',
            size: 28,
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => AlertsPage(deps: deps)),
            ),
          ),
          if (n > 0)
            Positioned(
              right: 8,
              top: 8,
              child: IgnorePointer(
                child: Container(
                  key: const ValueKey('alerts-dot'),
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: c.primary,
                    shape: BoxShape.circle,
                    border: Border.all(color: c.paper, width: 2),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}

IconData _alertIcon(String kind) => switch (kind) {
  'cheer' => WpIcons.cheer,
  'comment' => WpIcons.comment,
  'moderation' ||
  'moderation_profile' ||
  'moderation_club' ||
  'moderation_event' ||
  'moderation_messages' ||
  'hold_lapsed' ||
  'photo_match' => WpIcons.eye,
  'report_upheld' || 'report_no_action' => WpIcons.info,
  'follow' || 'follow_request' || 'follow_approved' => WpIcons.person,
  'conversation' => WpIcons.send,
  'rsvp' => WpIcons.calendar,
  _ => WpIcons.club,
};

class AlertsPage extends StatefulWidget {
  const AlertsPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<AlertsPage> createState() => _AlertsPageState();
}

class _AlertsPageState extends State<AlertsPage> {
  List<Alert>? _alerts;
  Map<String, String> _names = const {};
  String? _error;
  final _answered = <String>{};

  AppDeps get _d => widget.deps;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final list = await _d.social.alerts();
      // Your own activities' names, so "cheered Morning run" can say which.
      final names = <String, String>{};
      if (list.any((a) => a.kind == 'cheer' || a.kind == 'comment')) {
        for (final it in await _d.backend.list()) {
          final post = _d.social.postOf(it.id);
          if (post != null) names[post] = it.summary.name;
        }
      }
      if (!mounted) return;
      setState(() {
        _alerts = list;
        _names = names;
      });
      await _d.social.markAlertsRead();
    } on SocialException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _answer(String who, bool approve) async {
    try {
      if (approve) {
        await _d.profile.approve(who);
      } else {
        await _d.profile.decline(who);
      }
      WpHaptics.play(approve ? WpHaptic.confirm : WpHaptic.tap);
      if (mounted) setState(() => _answered.add(who));
    } on ProfileException catch (e) {
      if (mounted) _say(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final list = _alerts;
    final fresh = [
      for (final a in list ?? <Alert>[])
        if (!a.read) a,
    ];
    final earlier = [
      for (final a in list ?? <Alert>[])
        if (a.read) a,
    ];
    return WpPage(
      title: 'Notifications',
      body: _error != null
          ? Padding(
              padding: const EdgeInsets.all(Sp.l),
              child: NoticeBanner(
                _error!,
                icon: WpIcons.error,
                tone: PillTone.danger,
              ),
            )
          : list == null
          ? const Center(child: WpSpinner(size: 28))
          : list.isEmpty
          ? ListView(
              padding: const EdgeInsets.all(Sp.l),
              children: const [
                EmptyState(
                  'You are all caught up. Cheers, comments, follows and invitations appear here.',
                  icon: WpIcons.alerts,
                ),
              ],
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
              children: [
                if (fresh.isNotEmpty) ...[
                  const WpGroupLabel('New'),
                  for (final a in fresh) _row(context, a, true),
                ],
                if (earlier.isNotEmpty) ...[
                  const WpGroupLabel('Earlier'),
                  for (final a in earlier) _row(context, a, false),
                ],
                const SizedBox(height: Sp.m),
                Text(
                  'The server knows who did what to which item, never the words.',
                  style: t.textTheme.bodySmall,
                ),
              ],
            ),
    );
  }

  Widget _row(BuildContext context, Alert a, bool fresh) {
    final who = a.actor ?? 'Someone';
    final request = a.kind == 'follow_request' && a.actor != null;
    // `moderation_club` is about your club being hidden, not an invitation.
    final club = a.kind.startsWith('club_');
    final d = widget.deps;
    // Every alert goes somewhere: a club, the person, or your activity they cheered.
    final activity = a.kind == 'cheer' || a.kind == 'comment'
        ? d.social.activityOf(a.target)
        : a.kind == 'photo_match' && a.target.startsWith('post:')
        // Your post blurred for a photo match: its activity, where you can change the photo.
        ? d.social.activityOf(a.target.substring(5))
        : null;
    final VoidCallback? open = a.aboutYourItem
        ? () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => HiddenPostPage(deps: d, target: a.target),
            ),
          )
        : club
        ? () => openClubById(context, d, a.target)
        : a.kind.startsWith('follow') && a.actor != null
        ? () => openPerson(context, d, a.actor!)
        : activity != null
        ? () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => DetailPage(deps: d, id: activity),
            ),
          )
        : null;
    return WpPress(
      enabled: open != null,
      scale: 0.98,
      onTap: open,
      child: _rowBody(context, a, fresh, who, request),
    );
  }

  Widget _rowBody(
    BuildContext context,
    Alert a,
    bool fresh,
    String who,
    bool request,
  ) {
    final t = Theme.of(context);
    final c = context.wp;
    return Container(
      margin: const EdgeInsets.only(bottom: Sp.xs),
      padding: const EdgeInsets.all(Sp.s),
      decoration: BoxDecoration(
        color: fresh ? c.primary.withValues(alpha: 0.07) : Colors.transparent,
        borderRadius: BorderRadius.circular(Rad.card),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 44,
            height: 44,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                WpAvatar(name: who, size: 40),
                Positioned(
                  right: -3,
                  bottom: -3,
                  child: Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: c.primary,
                      shape: BoxShape.circle,
                      border: Border.all(color: c.paper, width: 2),
                    ),
                    child: Icon(
                      WpIcons.filled(_alertIcon(a.kind)),
                      size: 11,
                      color: c.onPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: Sp.m),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  a.sentence(what: _names[a.target]),
                  style: t.textTheme.bodyMedium,
                ),
                Text(whenLabel(a.createdMs), style: t.textTheme.bodySmall),
                if (request && !_answered.contains(a.actor)) ...[
                  const SizedBox(height: Sp.s),
                  Wrap(
                    spacing: Sp.s,
                    children: [
                      WpButton.primary(
                        compact: true,
                        haptic: null,
                        onPressed: () => _answer(a.actor!, true),
                        child: const Text('Approve'),
                      ),
                      WpButton.secondary(
                        compact: true,
                        onPressed: () => _answer(a.actor!, false),
                        child: const Text('Decline'),
                      ),
                    ],
                  ),
                ] else if (request)
                  Text('Answered', style: t.textTheme.bodySmall),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Facts for a post's card (shared activity, or a placeholder while it is locked).
CardFacts postFacts(FeedPost p) => p.activity != null
    ? CardFacts.shared(p.activity!)
    : CardFacts(
        name: p.lock == PostLock.keysChanged
            ? 'Keys changed'
            : 'Locked activity',
        // A padlock, not a sport, and not "Entered by hand": nothing is known until it opens.
        sport: 'locked',
        startMs: p.createdMs,
        distanceM: 0,
        movingS: 0,
        elapsedS: 0,
        track: const [],
      );

/// What a post says, for a report about it (the server cannot read a locked post).
String postWords(FeedPost p) {
  final a = p.activity;
  final parts = [
    if (a != null) a.name,
    if (a != null && a.text.isNotEmpty) a.text,
    if (p.note != null && p.note!.text.isNotEmpty) p.note!.text,
    if (p.media.isNotEmpty) '(${p.media.length} photos or videos)',
  ];
  return parts.join('\n');
}

String _cheers(int n) => n == 1 ? '1 cheer' : '$n cheers';

// ---------------------------------------------------------------------------------------------
// Who cheered
// ---------------------------------------------------------------------------------------------

/// The Cheers sheet: who cheered a post, with a Follow button for anyone you do not follow yet.
Future<void> showCheersSheet(
  BuildContext context,
  AppDeps deps,
  FeedPost post,
) => showWpSheet<void>(
  context,
  tall: true,
  builder: (c) => _CheersSheet(deps: deps, post: post),
);

class _CheersSheet extends StatefulWidget {
  const _CheersSheet({required this.deps, required this.post});
  final AppDeps deps;
  final FeedPost post;

  @override
  State<_CheersSheet> createState() => _CheersSheetState();
}

class _CheersSheetState extends State<_CheersSheet> {
  List<String>? _people;
  Set<String> _following = {};
  final Map<String, Relation> _sent = {};
  String? _error;

  AppDeps get _d => widget.deps;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final people = await _d.social.cheerers(widget.post);
      var following = <String>{};
      if (_d.profile.available) {
        try {
          following = {
            for (final p in await _d.profile.following()) p.username,
          };
        } on ProfileException {
          // Without the list every row simply offers Follow; the server decides.
        }
      }
      if (!mounted) return;
      setState(() {
        _people = people;
        _following = following;
      });
    } on SocialException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _follow(String who) async {
    try {
      final r = await _d.profile.follow(who);
      if (mounted) setState(() => _sent[who] = r);
    } on ProfileException catch (e) {
      if (mounted) _say(context, e.message);
    }
  }

  String _what() {
    final a = widget.post.activity;
    return a == null ? 'post' : sportLabelForKey(a.sport).toLowerCase();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final t = Theme.of(context);
    final people = _people;
    final me = _d.account.session?.username;
    final owner = widget.post.mine ? 'your' : "${widget.post.owner}'s";
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: Sp.xs, bottom: Sp.xs),
              child: Semantics(
                header: true,
                child: Text(
                  'Cheers',
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w800,
                    color: c.ink,
                  ),
                ),
              ),
            ),
            if (_error != null)
              NoticeBanner(_error!, icon: WpIcons.error, tone: PillTone.danger)
            else if (people == null)
              const Padding(
                padding: EdgeInsets.all(Sp.xl),
                child: Center(child: WpSpinner(size: 28)),
              )
            else ...[
              Padding(
                padding: const EdgeInsets.only(left: Sp.xs, bottom: Sp.m),
                child: Text(
                  people.isEmpty
                      ? 'No one has cheered this yet.'
                      : '${people.length} ${people.length == 1 ? 'person' : 'people'} cheered $owner ${_what()}.',
                  style: t.textTheme.bodyLarge?.copyWith(color: c.inkMuted),
                ),
              ),
              for (final who in people)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      WpAvatar(name: who, size: 52),
                      const SizedBox(width: Sp.m),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              who,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 19,
                                fontWeight: FontWeight.w800,
                                color: c.ink,
                              ),
                            ),
                            Row(
                              children: [
                                Icon(
                                  WpIcons.filled(WpIcons.cheer),
                                  size: 16,
                                  color: c.inkMuted,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  'Cheer',
                                  style: TextStyle(
                                    fontSize: 16,
                                    color: c.inkMuted,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (who != me) _trailing(who, c),
                    ],
                  ),
                ),
              if (people.length >= 500)
                Padding(
                  padding: const EdgeInsets.only(top: Sp.s),
                  child: Text(
                    'Showing the first 500.',
                    textAlign: TextAlign.center,
                    style: t.textTheme.bodySmall,
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _trailing(String who, WaypointColors c) {
    final sent = _sent[who];
    final text = sent == Relation.requested
        ? 'Requested'
        : (sent == Relation.following || _following.contains(who))
        ? 'Following'
        : null;
    if (text != null) {
      return Text(
        text,
        style: TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w600,
          color: c.inkMuted,
        ),
      );
    }
    if (!_d.profile.available) return const SizedBox.shrink();
    return WpButton.primary(
      compact: true,
      onPressed: () => _follow(who),
      child: const Text('Follow'),
    );
  }
}
