import 'dart:async';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'live_share_screens.dart';

import 'log_weeks.dart' show weekStart;
import 'design/wp_stats.dart';
import 'design/wp_shapes.dart';
import 'design/wp_controls.dart';
import 'design/wp_health.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_tab_frame.dart';
import 'design/wp_profile.dart';

import 'adaptive.dart';
import 'backend.dart';
import 'challenge_screens.dart';
import 'compose_page.dart';
import 'feed_media.dart';
import 'media_widgets.dart';
import 'club_screens.dart';
import 'club_badge.dart';
import 'deps.dart';
import 'feed_side.dart';
import 'design/wp_appear.dart';
import 'design/wp_haptics.dart';
import 'design/wp_overlays.dart';
import 'design/components.dart';
import 'diagnostics.dart';
import 'detail.dart';
import 'format.dart';
import 'models.dart';
import 'profile_screens.dart';
import 'profile_service.dart' show PhotoKind;
import 'messages_screens.dart';
import 'social_screens.dart';
import 'sensitive_gate.dart';
import 'social_service.dart';
import 'safety_sheets.dart';
import 'share_card.dart';
import 'theme.dart';
import 'week_view.dart';
import 'personal_bests.dart';
import 'your_week.dart' show YourWeekPage, weekRingHero, weekRingShuttle;
import 'design/wp_loading.dart';
import 'device_locked.dart';
import 'workout.dart';
import 'post_queue.dart';

/// Feed. Before people share with you it shows your own activities, so it is useful on day one:
/// your week as a ring toward your usual week, then your activities as cards. Following, Clubs
/// and Challenges say honestly what they need.
class FeedScreen extends StatefulWidget {
  const FeedScreen({super.key, required this.deps, this.onRecord, this.now});
  final AppDeps deps;

  /// Opens the Record tab (used by the empty state).
  final VoidCallback? onRecord;

  /// The clock, for tests.
  final DateTime Function()? now;

  @override
  State<FeedScreen> createState() => _FeedScreenState();
}

class _FeedScreenState extends State<FeedScreen> {
  int _view = 0;
  List<LogItem>? _items;
  String? _error;

  /// Posts from the server: yours and people you follow. Empty when signed out.
  List<FeedPost> _posts = const [];

  /// How many cards show; Show older adds more, fetching older posts when they run out.
  int _shown = 30;

  /// Where the posts older than those loaded start on the server; null when it has none.
  int? _olderPosts;
  bool _loadingOlder = false;

  Future<void> _older() async {
    setState(() => _shown += 30);
    final from = _olderPosts;
    if (from == null || _loadingOlder) return;
    setState(() => _loadingOlder = true);
    try {
      final page = await _d.social.feed(before: from);
      if (!mounted) return;
      final have = {for (final p in _posts) p.id};
      setState(() {
        _posts = [
          ..._posts,
          for (final p in page.posts)
            if (!have.contains(p.id)) p,
        ];
        _olderPosts = page.older;
      });
    } on SocialException catch (e) {
      if (mounted) setState(() => _socialError = e.message);
    } finally {
      if (mounted) setState(() => _loadingOlder = false);
    }
  }

  String? _socialError;

  /// The last load failed only because there is no connection.
  bool _offline = false;

  AppDeps get _d => widget.deps;
  bool get _signedIn => _d.profile.available && _d.account.session != null;
  bool get _social => _d.social.available;

  /// Plays one Feed video at a time, the one most on screen.
  final _autoplay = VideoAutoplay();

  @override
  void initState() {
    super.initState();
    _d.logRevision.addListener(_load);
    _d.feedOpened.addListener(_load);
    _d.social.addListener(_socialChanged);
    _d.postQueue.addListener(_queueChanged);
    _d.extras.addListener(_queueChanged);
    _load();
  }

  @override
  void dispose() {
    _d.logRevision.removeListener(_load);
    _d.feedOpened.removeListener(_load);
    _d.social.removeListener(_socialChanged);
    _d.postQueue.removeListener(_queueChanged);
    _d.extras.removeListener(_queueChanged);
    _autoplay.dispose();
    super.dispose();
  }

  void _queueChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _newPost() async {
    WpHaptics.play(WpHaptic.tap);
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => NewPostPage(deps: _d),
      ),
    );
  }

  /// A double tap on a post's photos cheers it (never takes a cheer back).
  Future<void> _quickCheer(FeedPost p) async {
    if (p.cheered || p.lock != PostLock.open) return;
    try {
      final after = await _d.social.cheer(p, true);
      if (mounted) _replace(after);
    } on SocialException catch (e) {
      WpHaptics.play(WpHaptic.reject);
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  Future<void> _deletePost(FeedPost p) async {
    final yes = await showWpConfirm(
      context,
      title: 'Delete this post?',
      message: 'It and its photos and videos are removed for everyone. Nothing is removed from your phone.',
      confirm: 'Delete',
      cancel: 'Keep',
      destructive: true,
    );
    if (!yes || !mounted) return;
    try {
      await _d.social.deletePost(p);
      WpHaptics.play(WpHaptic.heavy);
      if (mounted) {
        setState(
          () => _posts = [
            for (final x in _posts)
              if (x.id != p.id) x,
          ],
        );
      }
    } on SocialException catch (e) {
      WpHaptics.play(WpHaptic.reject);
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  bool _wasSocial = false;

  // Signing in or out, or sharing an activity, reloads the posts.
  void _socialChanged() {
    if (_social != _wasSocial) {
      _wasSocial = _social;
      _loadPosts();
    } else if (mounted) {
      setState(() {});
    }
  }

  Future<void> _load() async {
    // Pulling down also brings your profile and follower key up to date, and retries posts
    // that are waiting to be sent.
    _d.refreshSocial();
    _d.postQueue.run();
    unawaited(_loadMyPhoto());
    try {
      final items = await _d.logItems();
      if (!mounted) return;
      setState(() {
        _items = items;
        _error = null;
      });
      // Photos of your activities and posts waiting to be sent, after the list itself.
      await _d.extras.load();
      await _d.postQueue.load();
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
    await _loadPosts();
  }

  /// Your posts of activities shared from another phone, which keeps the link to them: each is
  /// matched to the activity here with the same start, so it shows once, as your activity, and
  /// a change made here updates that post rather than making another.
  Future<void> _adoptOwn(List<FeedPost> posts) async {
    final items = _items ?? const <LogItem>[];
    for (final p in posts) {
      final a = p.activity;
      if (!p.mine || p.clubId != null || a == null) continue;
      if (_d.social.activityOf(p.id) != null) continue;
      final same = [
        for (final it in items)
          if (it.summary.startMs == a.startMs &&
              _d.social.postOf(it.id) == null)
            it,
      ];
      if (same.length == 1) {
        await _d.social.adopt(same.single.id, p.id, p.audience);
      }
    }
  }

  /// Your own profile picture, for your cards (the same one You shows).
  Uint8List? _myPhoto;

  Future<void> _loadMyPhoto() async {
    try {
      final p = await _d.profile.myPhoto(PhotoKind.avatar);
      if (mounted && p != _myPhoto) setState(() => _myPhoto = p);
    } catch (e) {
      AppLog.add('own picture', e);
    }
  }

  /// Display names and pictures of the people in the Feed, kept for this screen.
  final _faces = <String, (String, Uint8List?, String?)>{};

  /// Looks up the names and pictures not known yet, one at a time, at most 30 a load.
  Future<void> _loadFaces() async {
    final want = {
      for (final p in _posts)
        if (!p.mine && !_faces.containsKey(p.owner)) p.owner,
    }.take(30).toList();
    for (final u in want) {
      final f = await _d.profile.face(u);
      if (!mounted) return;
      if (f != null) setState(() => _faces[u] = f);
    }
  }

  Future<void> _loadPosts() async {
    _wasSocial = _social;
    if (!_social) {
      if (mounted && (_posts.isNotEmpty || _olderPosts != null)) {
        setState(() {
          _posts = const [];
          _olderPosts = null;
        });
      }
      return;
    }
    try {
      final page = await _d.social.feed();
      if (!mounted) return;
      await _adoptOwn(page.posts);
      if (!mounted) return;
      setState(() {
        _posts = page.posts;
        _olderPosts = page.older;
        _socialError = null;
        _offline = false;
      });
      unawaited(_loadFaces());
    } on SocialException catch (e) {
      if (mounted) {
        setState(() {
          _offline = e.offline;
          _socialError = e.offline ? null : e.message;
        });
      }
    } catch (e) {
      // Anything unexpected is logged and shown plainly; the counts below still update.
      AppLog.add('feed posts', e);
      if (mounted) setState(() => _socialError = 'Something went wrong.');
    }
    await _refreshCounts();
  }

  /// The numbers on the bell and the paper plane. Each is asked for on its own and a failure
  /// is only logged, so neither waits for the posts and one never hides the other.
  Future<void> _refreshCounts() async {
    for (final ask in [_d.social.alerts, _d.social.chats]) {
      try {
        await ask();
      } on SocialException catch (e) {
        AppLog.add('feed counts', e);
      }
    }
  }

  /// Opens a post; back on the Feed, the posts are asked for again, so a post deleted there is
  /// gone and new cheers and comments show.
  Future<void> _openPost(FeedPost p) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PostPage(deps: _d, post: p),
      ),
    );
    if (mounted) await _loadPosts();
  }

  Future<void> _postActions(FeedPost p) async {
    final a = await showWpActions<int>(
      context,
      title: p.activity?.name ?? (p.note != null ? 'Post' : 'Post'),
      subtitle: '@${p.owner}',
      actions: [
        if (p.lock == PostLock.open && !p.mine)
          WpAction(
            0,
            p.cheered ? 'Take back your cheer' : 'Cheer',
            p.cheered ? WpIcons.filled(WpIcons.cheer) : WpIcons.cheer,
          ),
        const WpAction(1, 'Comment', WpIcons.comment),
        if (p.mine)
          const WpAction(2, 'Delete post', WpIcons.delete, destructive: true),
        if (!p.mine) const WpAction(3, 'Report post', WpIcons.flag),
        if (!p.mine)
          WpAction(
            4,
            'Block @${p.owner}',
            WpIcons.personOff,
            destructive: true,
          ),
      ],
    );
    if (!mounted || a == null) return;
    if (a == 1) return _openPost(p);
    if (a == 2) return _deletePost(p);
    if (a == 3) {
      await showReport(
        context,
        _d,
        kind: ReportKind.post,
        id: p.id,
        owner: p.owner,
        seen: postWords(p),
        media: p.media,
      );
      return;
    }
    if (a == 4) {
      if (await confirmBlock(context, _d, p.owner) && mounted) {
        setState(
          () => _posts = [
            for (final x in _posts)
              if (x.owner != p.owner) x,
          ],
        );
      }
      return;
    }
    try {
      final after = await _d.social.cheer(p, !p.cheered);
      WpHaptics.play(after.cheered ? WpHaptic.confirm : WpHaptic.toggleOff);
      if (mounted) _replace(after);
    } on SocialException catch (e) {
      WpHaptics.play(WpHaptic.reject);
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  Future<void> _ownActions(LogItem it) async {
    final a = await showWpActions<int>(
      context,
      title: it.summary.name,
      actions: [
        const WpAction(0, 'Open', WpIcons.chevronRight),
        if (_social) const WpAction(1, 'Who can see it', WpIcons.lock),
      ],
    );
    if (!mounted || a == null) return;
    if (a == 0) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DetailPage(deps: _d, id: it.id),
        ),
      );
    } else {
      await changeAudience(context, _d, it);
    }
  }

  void _replace(FeedPost p) =>
      setState(() => _posts = [for (final x in _posts) x.id == p.id ? p : x]);

  void _findPeople() => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => FindPeoplePage(deps: _d)));

  @override
  Widget build(BuildContext context) {
    // The title and the switcher slide away as you scroll down and come back as you scroll up.
    return WpTabFrame(
      header: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          WpLargeTitle(
            'Feed',
            trailing: _signedIn
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      WpIconButton(
                        icon: const Icon(WpIcons.search),
                        tooltip: 'Search people',
                        onPressed: _findPeople,
                        size: 28,
                      ),
                      if (_social) ...[
                        const SizedBox(width: Sp.s),
                        WpIconButton(
                          icon: Icon(WpIcons.add, color: context.wp.ink),
                          tooltip: 'New post',
                          onPressed: _newPost,
                          size: 28,
                        ),
                        const SizedBox(width: Sp.xs),
                        AlertsButton(deps: _d),
                        const SizedBox(width: Sp.xs),
                        MessagesButton(deps: _d),
                      ],
                    ],
                  )
                : null,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.s),
            child: WpSegmented<int>(
              pill: true,
              segments: const [
                WpSegment(0, 'Following'),
                WpSegment(1, 'Clubs'),
                WpSegment(2, 'Challenges'),
              ],
              selected: _view,
              onChanged: (v) => setState(() => _view = v),
            ),
          ),
        ],
      ),
      body: switch (_view) {
        1 => ContentColumn(maxWidth: 1060, child: ClubsView(deps: _d)),
        2 => ContentColumn(child: ChallengesView(deps: _d)),
        // A readable column on tablets, not cards stretched across the screen; on a
        // wide tablet your week, events and challenges sit beside it (option B).
        _ =>
          MediaQuery.sizeOf(context).width >= twoPaneMinWidthDp
              ? ContentColumn(
                  maxWidth: 1060,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: _following(context, side: true)),
                      SizedBox(
                        width: MediaQuery.sizeOf(context).width >= 1000
                            ? 340
                            : 300,
                        child: FeedSide(deps: _d, week: _weekCard()),
                      ),
                    ],
                  ),
                )
              : ContentColumn(child: _following(context)),
      },
    );
  }

  /// Your week in full, the ring growing into place (ADR 0022).
  void _openWeek() => Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => YourWeekPage(deps: _d, now: widget.now),
    ),
  );

  /// Your week, for the side column on a tablet.
  Widget? _weekCard() {
    final items = _items;
    if (items == null) return null;
    final week = weekView(
      items,
      widget.now?.call() ?? DateTime.now(),
      target: _d.settings.streakTarget,
    );
    return WeekCard(week, imperial: _d.settings.imperial, onTap: _openWeek);
  }

  /// [side]: the week is in the side column, so not repeated here.
  Widget _following(BuildContext context, {bool side = false}) {
    final t = Theme.of(context);
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.all(Sp.l),
        child: NoticeBanner(
          'Could not load your activities: $_error',
          tone: PillTone.danger,
          icon: WpIcons.error,
        ),
      );
    }
    final items = _items;
    if (items == null) return const Center(child: WpLoading());
    final now = widget.now?.call() ?? DateTime.now();
    final week = weekView(items, now, target: _d.settings.streakTarget);
    final name = _d.profile.mine?.displayName.trim();
    final me = (name == null || name.isEmpty) ? 'You' : name;
    // Your activities and the posts, newest first. Your own shared activity appears once, as
    // your activity, with who can see it.
    final ownPosts = {
      for (final p in _posts)
        if (p.mine) p.id: p,
    };
    final mineAt = {for (final it in items) it.summary.startMs};
    final own = items.take(30).toList();
    final ownIds = {for (final it in own) it.id};
    // A post on its way of an activity shown here shows how it goes on that activity's card:
    // the activity is in the Feed once, never again as a waiting post (the newest per activity).
    final sending = {
      for (final w in _d.postQueue.mine.reversed)
        if (w.activityId != null) w.activityId!: w,
    };
    final entries = <(int, Widget Function(bool imp))>[
      for (final it in own)
        (
          it.summary.startMs,
          (imp) => _ownCard(
            it,
            imp,
            me,
            now,
            ownPosts[_d.social.postOf(it.id)],
            sending: sending[it.id],
          ),
        ),
      for (final p in _posts.where(
        (p) =>
            !_d.blockedNow.value.contains(p.owner) &&
            // Posts marked sensitive are left out for someone who chose never to see them.
            !(p.sensitive && !p.mine && _d.settings.hideSensitive) &&
            // Your own club share of an activity already in your Feed shows once, as yours.
            !(p.mine &&
                p.clubId != null &&
                p.activity != null &&
                mineAt.contains(p.activity!.startMs)),
      ))
        if (p.note != null || (p.activity == null && p.kind == 'note'))
          (
            p.createdMs,
            (imp) => PostGate(
              deps: _d,
              post: p,
              child: FeedNoteCard(
              deps: _d,
              post: p,
              who: p.mine ? me : p.owner,
              whoName: p.mine ? null : _faces[p.owner]?.$1,
              whoPhoto: p.mine ? _myPhoto : _faces[p.owner]?.$2,
              whoClub: p.mine ? _d.profile.mine?.badge?.name : _faces[p.owner]?.$3,
              now: now,
              onTap: () => _openPost(p),
              onLongPress: () => _postActions(p),
              onDoubleTap: p.mine ? null : () => _quickCheer(p),
              footer: PostActions(
                deps: _d,
                post: p,
                onChanged: _replace,
                onComments: () => _openPost(p),
              ),
            ),
            ),
          )
        // Your own post shows here only when its activity's card is not shown already (an
        // older one, or one no longer on this phone), so it is never in the Feed twice.
        else if (!p.mine || !ownIds.contains(_d.social.activityOf(p.id)))
          (
            p.activity?.startMs ?? p.createdMs,
            (imp) => PostGate(
              deps: _d,
              post: p,
              child: FeedActivityCard(
              facts: postFacts(p),
              text: p.activity?.text ?? '',
              media: _postMedia(p),
              imperial: imp,
              who: p.mine ? me : p.owner,
              whoName: p.mine ? null : _faces[p.owner]?.$1,
              whoPhoto: p.mine ? _myPhoto : _faces[p.owner]?.$2,
              whoClub: p.mine ? _d.profile.mine?.badge?.name : _faces[p.owner]?.$3,
              onPerson: p.mine ? null : () => openPerson(context, _d, p.owner),
              now: now,
              audience: p.clubId != null ? 'Club' : p.audience.label,
              audienceIcon: p.clubId != null
                  ? WpIcons.club
                  : audienceIcon(p.audience),
              onTap: () => _openPost(p),
              onLongPress: () => _postActions(p),
              footer: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (p.lock != PostLock.open) LockedPostNote(p.lock),
                  PostActions(
                    deps: _d,
                    post: p,
                    onChanged: _replace,
                    onComments: () => _openPost(p),
                  ),
                ],
              ),
            ),
            ),
          ),
    ]..sort((a, b) => b.$1.compareTo(a.$1));
    return ListenableBuilder(
      listenable: _d.settings,
      builder: (context, _) {
        final imp = _d.settings.imperial;
        _autoplay.enabled = !MediaQuery.disableAnimationsOf(context);
        final waiting = [
          for (final w in _d.postQueue.mine)
            if (!ownIds.contains(w.activityId)) w,
        ];
        return RefreshIndicator(
          edgeOffset: wpListTop(context),
          onRefresh: _load,
          child: VideoAutoplayScope(
            autoplay: _autoplay,
            child: NotificationListener<ScrollNotification>(
              onNotification: (_) {
                _autoplay.update();
                return false;
              },
              child: ListView(
                padding: wpListPadding(
                  context,
                  const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, Sp.l),
                ),
                children: [
                  // Private posts stay locked on a device without the account's key.
                  DeviceLockedBanner(deps: _d, onOpened: _load),
                  for (final w in waiting) ...[
                    PendingPostCard(deps: _d, post: w),
                    const SizedBox(height: Sp.m),
                  ],
                  if (_signedIn) ...[
                    WpGroup([
                      WpGroupRow(
                        'Find people',
                        subtitle: 'Search by username, or scan a code',
                        leading: const Icon(WpIcons.findPeople),
                        onTap: _findPeople,
                      ),
                    ]),
                    const SizedBox(height: Sp.m),
                  ],
                  ..._friendsStrip(now, week.distanceM, me, imp),
                  if (!side && (items.isNotEmpty || week.count > 0)) ...[
                    WeekCard(week, imperial: imp, onTap: _openWeek),
                    const SizedBox(height: Sp.m),
                  ],
                  if (_offline) ...[
                    NoticeBanner(
                      'You are offline. Showing what is saved on this phone; posts from people you follow load when you are back online.',
                      icon: WpIcons.noConnection,
                      tone: PillTone.warning,
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: WpButton.text(
                        onPressed: _load,
                        child: const Text('Try now'),
                      ),
                    ),
                    const SizedBox(height: Sp.s),
                  ],
                  // People sharing their recording with you right now.
                  LiveNowCards(deps: _d),
                  if (_socialError != null) ...[
                    NoticeBanner(
                      'Could not load posts: $_socialError',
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
                  if (!_social || _posts.every((p) => p.mine)) ...[
                    Text(
                      _signedIn
                          ? 'Activities people share with you will appear here. Until then this shows your own.'
                          : 'Sign in under You to follow people. Until then this shows your own activities.',
                      style: t.textTheme.bodySmall,
                    ),
                    const SizedBox(height: Sp.m),
                  ],
                  if (items.isEmpty)
                    EmptyState(
                      'Nothing to show yet. Record your first activity and it appears here.',
                      icon: WpIcons.activities,
                      actionLabel: widget.onRecord == null
                          ? null
                          : 'Start recording',
                      onAction: widget.onRecord,
                    ),
                  for (final (i, e) in entries.take(_shown).indexed)
                    WpAppear(
                      index: i % 30,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: Sp.m),
                        child: e.$2(imp),
                      ),
                    ),
                  if (entries.length > _shown || _olderPosts != null)
                    Center(
                      child: WpButton.tonal(
                        onPressed: _loadingOlder ? null : _older,
                        child: Text(_loadingOlder ? 'Loading' : 'Show older'),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// This week with friends: the distance each person you follow shared this week, with yours,
  /// biggest first. Worked out here from the posts already on this phone; nothing is asked of the
  /// server, and only what people chose to share counts.
  List<Widget> _friendsStrip(DateTime now, double mine, String me, bool imp) {
    if (!_signedIn || !_social) return const [];
    final start = weekStart(now).millisecondsSinceEpoch;
    final totals = <String, double>{};
    for (final p in _posts) {
      final a = p.activity;
      if (p.mine || a == null || a.startMs < start) continue;
      if (_d.blockedNow.value.contains(p.owner)) continue;
      totals[p.owner] = (totals[p.owner] ?? 0) + a.distanceM;
    }
    if (totals.isEmpty) return const [];
    final rows = [...totals.entries.map((e) => (e.key, e.value)), (me, mine)]
      ..sort((a, b) => b.$2.compareTo(a.$2));
    return [
      const WpGroupLabel('This week with friends'),
      SizedBox(
        height: 132,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: rows.length > 10 ? 10 : rows.length,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (_, i) => FriendWeekTile(
            rank: i + 1,
            name: rows[i].$1,
            distance: '${_oneDecimal(rows[i].$2, imp)} ${distanceUnit(imp)}',
          ),
        ),
      ),
      const SizedBox(height: Sp.m),
    ];
  }

  /// The frame of photos, videos and map for a shared activity, or null to draw the route as
  /// before (nothing but a route, or nothing at all).
  Widget? _postMedia(FeedPost p) {
    final a = p.activity;
    if (a == null) return null;
    final dark = Theme.of(context).brightness == Brightness.dark;
    // Nothing but a route: the compact route drawing, as before.
    if (a.media.isEmpty && a.mapFor(dark: dark) == null) return null;
    final slots = activitySlots(a, dark: dark);
    if (slots.isEmpty) return null;
    return PostMediaFrame(
      key: ValueKey('${p.id}|$dark'),
      deps: _d,
      slots: slots,
      label: p.owner,
      onDoubleTap: p.mine ? null : () => _quickCheer(p),
    );
  }

  /// Your own activity's photos and map from this phone.
  Widget? _ownMedia(LogItem it) {
    final x = _d.extras.of(it.id);
    if (x.media.isEmpty && x.maps.isEmpty) return null;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final t = it.summary.track;
    final slots = ownSlots(x, t.length > 1 ? [t] : const [], dark: dark);
    if (slots.isEmpty) return const SizedBox.shrink();
    return PostMediaFrame(
      key: ValueKey('${it.id}|$dark|${slots.length}'),
      deps: _d,
      slots: slots,
      label: 'You',
    );
  }

  /// Your own activity: who can see it, and its cheers and comments once shared.
  Widget _ownCard(
    LogItem it,
    bool imp,
    String me,
    DateTime now,
    FeedPost? post, {
    PendingPost? sending,
  }) {
    final a = _d.social.audienceOf(it.id);
    return FeedActivityCard(
      facts: CardFacts.of(it.summary, id: it.id),
      text: _d.extras.of(it.id).text,
      media: _ownMedia(it),
      imperial: imp,
      who: me,
      whoPhoto: _myPhoto,
      now: now,
      audience: a.label,
      audienceIcon: audienceIcon(a),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DetailPage(deps: _d, id: it.id),
        ),
      ),
      onLongPress: () => _ownActions(it),
      // Always the same row: Cheer and Comment once shared (greyed while the post has not
      // loaded), and Share, which works offline.
      footer: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (sending != null) PendingPostLine(deps: _d, post: sending),
          PostActions(
            deps: _d,
            post: post,
            shareOnly: _d.social.postOf(it.id) == null,
            onChanged: _replace,
            onComments: post == null ? null : () => _openPost(post),
            onShare: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) =>
                    ShareCardPage(deps: _d, summary: it.summary, id: it.id),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _oneDecimal(double m, bool imperial) =>
    (imperial ? m / 1609.344 : m / 1000).toStringAsFixed(1);

/// "3 h 12 m" or "48 m".
String hoursMinutes(double seconds) {
  final m = (seconds / 60).round();
  return m >= 60 ? '${m ~/ 60} h ${m % 60} m' : '$m m';
}

/// This week as a ring toward your usual week, three numbers beside it, a bar per day, and your
/// streak. Everything is worked out on the phone from your own log.
class WeekCard extends StatelessWidget {
  const WeekCard(this.week, {super.key, required this.imperial, this.onTap});
  final WeekView week;
  final bool imperial;

  /// Opens Your week.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final unit = distanceUnit(imperial);
    final usual = week.usualM;
    final value = _oneDecimal(week.distanceM, imperial);
    Widget line(WpMetric m, String v) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Semantics(
        label: '${m.label} $v',
        excludeSemantics: true,
        child: Row(
          children: [
            WpMetricChip(m),
            const SizedBox(width: Sp.s),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    v,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      height: 1.15,
                    ),
                  ),
                  Text(
                    m.label,
                    style: TextStyle(fontSize: 11, color: c.inkMuted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    return WpCard(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text('This week', style: t.textTheme.titleSmall)),
              if (week.streak > 1) WpStreak(week.streak),
              if (onTap != null) ...[
                const SizedBox(width: Sp.xs),
                Icon(WpIcons.chevronRight, color: c.inkMuted),
              ],
            ],
          ),
          const SizedBox(height: Sp.m),
          Row(
            children: [
              Semantics(
                label: usual == null
                    ? '$value $unit this week'
                    : '$value $unit this week, of your usual ${_oneDecimal(usual, imperial)} $unit',
                excludeSemantics: true,
                child: Hero(
                  tag: weekRingHero,
                  flightShuttleBuilder: weekRingShuttle,
                  child: WpRing(
                    progress: week.progress,
                    hue: WpMetric.distance.hue,
                    size: 100,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          value,
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            height: 1.1,
                            color: c.ink,
                            fontFeatures: wpTabular,
                          ),
                        ),
                        Text(
                          usual == null
                              ? unit
                              : 'of ${_oneDecimal(usual, imperial)} $unit',
                          style: TextStyle(fontSize: 11, color: c.inkMuted),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: Sp.l),
              Expanded(
                child: Column(
                  children: [
                    line(WpMetric.activeTime, hoursMinutes(week.movingS)),
                    line(WpMetric.climb, elevation(week.ascentM, imperial)),
                    line(WpMetric.activities, '${week.count}'),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: Sp.m),
          WpWeekBars(
            values: week.days,
            today: week.today,
            hue: WpMetric.distance.hue,
          ),
          if (usual != null) ...[
            const SizedBox(height: Sp.xs),
            Text(
              'Your usual week is the average of the four before it.',
              style: t.textTheme.bodySmall,
            ),
          ],
        ],
      ),
    );
  }
}

/// What a Feed card shows, from your own activity or from a post someone shared.
class CardFacts {
  const CardFacts({
    required this.name,
    required this.sport,
    required this.startMs,
    required this.distanceM,
    required this.movingS,
    required this.elapsedS,
    required this.track,
    this.manual = false,
    this.efforts = 0,
    this.bests = const [],
    this.dataWarning = false,
    this.routeHidden = false,
    this.segments = const [],
    this.strength,
  });

  /// Your own activity [s]; [id] finds the personal bests it holds.
  factory CardFacts.of(ActivitySummary s, {String? id}) => CardFacts(
    name: s.name,
    sport: s.sport,
    startMs: s.startMs,
    distanceM: s.distanceM,
    movingS: s.movingS,
    elapsedS: s.elapsedS,
    track: s.track,
    manual: s.manual,
    bests: id == null ? const [] : PersonalBests.of(id),
    efforts: id == null ? 0 : PersonalBests.of(id).length,
    dataWarning: s.quality.isNotEmpty,
    strength: SharedStrength.of(s),
  );

  factory CardFacts.shared(SharedActivity a) => CardFacts(
    name: a.name,
    sport: a.sport,
    startMs: a.startMs,
    distanceM: a.distanceM,
    movingS: a.movingS,
    elapsedS: a.elapsedS,
    track: a.track,
    manual: a.manual,
    efforts: a.efforts,
    routeHidden: a.routeHidden,
    segments: a.segments,
    strength: a.strength,
  );

  final String name;
  final String sport;
  final int startMs;
  final double distanceM;
  final double movingS;
  final double elapsedS;
  final List<(double, double)> track;
  final bool manual;

  /// Personal bests the activity holds (for someone else's post, only how many).
  final int efforts;

  /// Which distances, for your own activity.
  final List<String> bests;
  final bool dataWarning;

  /// A route exists but was too short to share privately.
  final bool routeHidden;

  /// The shared route in pieces (privacy zones hide the parts between).
  final List<List<(double, double)>> segments;

  /// A strength workout's exercises, sets and volume.
  final SharedStrength? strength;

  bool get usesPace => const {'run', 'walk', 'hike', 'swim'}.contains(sport);
}

/// A face or a name that opens the person's profile when [onTap] is given.
class _PersonTap extends StatelessWidget {
  const _PersonTap({
    required this.who,
    required this.onTap,
    required this.child,
  });
  final String who;
  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => onTap == null
      ? child
      : Semantics(
          button: true,
          label: 'Open the profile of $who',
          excludeSemantics: true,
          onTap: onTap,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: child,
          ),
        );
}

/// One activity in the Feed: who, when and who can see it, the name, three health-style
/// numbers, the route and any best efforts; [footer] holds the cheer and comment bar.
class FeedActivityCard extends StatelessWidget {
  const FeedActivityCard({
    super.key,
    required this.facts,
    required this.imperial,
    required this.who,
    this.onTap,
    this.onLongPress,
    this.now,
    this.audience = 'Only you',
    this.audienceIcon = WpIcons.lock,
    this.footer,
    this.media,
    this.text = '',
    this.onPerson,
    this.whoName,
    this.whoPhoto,
    this.whoClub,
  });
  final CardFacts facts;

  /// The club [who] shows beside their name, if any.
  final String? whoClub;

  /// Opens the person's profile from their face or name; null for your own.
  final VoidCallback? onPerson;

  /// Photos, videos and the map, full card width; null draws the route as a thumbnail.
  final Widget? media;

  /// What the person wrote about it.
  final String text;
  final bool imperial;
  final String who;

  /// [who]'s display name and picture, when known (else the username and initials).
  final String? whoName;
  final Uint8List? whoPhoto;
  final VoidCallback? onTap;

  /// Quick actions when held down.
  final VoidCallback? onLongPress;
  final DateTime? now;
  final String audience;
  final IconData audienceIcon;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final s = facts;
    // No distance (strength, yoga, a workout without GPS): time first, never 0.00.
    final hasDistance = s.distanceM > 0;
    final unit = distanceUnit(imperial);
    final pad = media == null ? Sp.m : 0.0;
    Widget inset(Widget w) => media == null
        ? w
        : Padding(
            padding: const EdgeInsets.symmetric(horizontal: Sp.m),
            child: w,
          );
    final stats = <Widget>[
      if (hasDistance)
        WpStat(
          'Distance',
          distance(s.distanceM, imperial).split(' ').first,
          unit: unit,
          size: WpStatSize.medium,
        ),
      WpStat.duration(
        'Time',
        s.manual || s.movingS <= 0 ? s.elapsedS : s.movingS,
        size: WpStatSize.medium,
      ),
      if (hasDistance && (s.manual ? s.elapsedS : s.movingS) > 0)
        s.usesPace
            ? WpStat(
                'Pace',
                shortPace(
                  pace(
                    s.distanceM,
                    s.manual ? s.elapsedS : s.movingS,
                    imperial,
                  ).split(' ').first,
                ),
                unit: '/$unit',
                size: WpStatSize.medium,
              )
            : WpStat(
                'Speed',
                speed(
                  s.distanceM,
                  s.manual ? s.elapsedS : s.movingS,
                  imperial,
                ).split(' ').first,
                unit: imperial ? 'mph' : 'km/h',
                size: WpStatSize.medium,
              ),
      // A strength workout: its sets and volume (Stage 5).
      if (s.strength != null) ...[
        WpStat('Sets', '${s.strength!.sets}', size: WpStatSize.medium),
        if (s.strength!.volumeKg > 0)
          WpStat(
            'Volume',
            weightNumber(s.strength!.volumeKg, imperial),
            unit: weightUnit(imperial),
            size: WpStatSize.medium,
          ),
      ],
    ];
    final lifts = s.strength?.exercises ?? const <SharedExercise>[];
    return WpCard(
      onTap: onTap,
      onLongPress: onLongPress,
      padding: EdgeInsets.all(pad),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (media != null) const SizedBox(height: Sp.m),
          inset(
            Row(
              children: [
                _PersonTap(
                  who: whoName ?? who,
                  onTap: onPerson,
                  child: WpAvatar(
                    name: whoName ?? who,
                    photo: whoPhoto,
                    size: 48,
                  ),
                ),
                const SizedBox(width: Sp.m),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      NameWithClub(
                        club: whoClub,
                        name: _PersonTap(
                          who: whoName ?? who,
                          onTap: onPerson,
                          child: Text(
                            whoName ?? who,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: c.ink,
                            ),
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              whenLabel(s.startMs, now: now),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.textTheme.bodySmall,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Icon(audienceIcon, size: 14, color: c.inkMuted),
                          const SizedBox(width: 3),
                          Flexible(
                            child: Text(
                              audience,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.textTheme.bodySmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: Sp.m),
          inset(
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                WpIconTile(
                  icon: WpIcons.sport(s.sport),
                  size: 56,
                  radius: 20,
                  iconSize: 28,
                ),
                const SizedBox(width: Sp.m),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.name,
                        style: TextStyle(
                          fontSize: 22,
                          height: 1.15,
                          fontWeight: FontWeight.w800,
                          color: c.ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        sportLabelForKey(s.sport),
                        style: t.textTheme.bodyMedium?.copyWith(
                          color: c.inkMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (text.isNotEmpty) ...[
            const SizedBox(height: Sp.s),
            inset(Text(text, style: t.textTheme.bodyMedium)),
          ],
          // A locked post has no numbers yet; the note under it says why.
          if (s.sport != 'locked') ...[
            const SizedBox(height: Sp.m),
            inset(
              Container(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                decoration: BoxDecoration(
                  color: c.surfaceAlt,
                  borderRadius: BorderRadius.circular(Rad.field + 4),
                ),
                child: WpStatRow(stats),
              ),
            ),
          ],
          if (media != null) ...[
            const SizedBox(height: Sp.m),
            // Inset a little, with corners that follow the card's (Rad.media).
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Sp.s),
              child: media!,
            ),
          ] else if (s.track.length > 1) ...[
            const SizedBox(height: Sp.m),
            TrackThumb(s.track, height: 120, segments: s.segments),
          ],
          if (lifts.isNotEmpty) ...[
            const SizedBox(height: Sp.s),
            inset(
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final e in lifts.take(4))
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: e.name,
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: c.ink,
                              ),
                            ),
                            TextSpan(
                              text: '  ${e.line(imperial)}',
                              style: TextStyle(
                                color: c.inkMuted,
                                fontFeatures: wpTabular,
                              ),
                            ),
                          ],
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  if (lifts.length > 4)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        'and ${lifts.length - 4} more',
                        style: TextStyle(color: c.inkMuted),
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (s.routeHidden && s.track.length < 2) ...[
            const SizedBox(height: Sp.s),
            const Pill(
              'Route hidden: too short to share privately',
              icon: WpIcons.lock,
            ),
          ],
          if (s.efforts > 0 || s.manual || s.dataWarning) ...[
            const SizedBox(height: Sp.s),
            inset(
              Wrap(
                spacing: Sp.s,
                runSpacing: Sp.s,
                children: [
                  // A trophy only for a real personal best, never for an activity's own splits.
                  if (s.efforts > 0)
                    WpAchievement(
                      s.bests.isNotEmpty
                          ? personalBestWords(s.bests)
                          : s.efforts == 1
                          ? 'Personal best'
                          : '${s.efforts} personal bests',
                    ),
                  if (s.manual)
                    const Pill('Entered by hand', icon: WpIcons.edit),
                  if (s.dataWarning)
                    const Pill(
                      'Data warning',
                      icon: WpIcons.warning,
                      tone: PillTone.warning,
                    ),
                ],
              ),
            ),
          ],
          if (footer != null) inset(footer!),
          if (media != null) const SizedBox(height: Sp.s),
        ],
      ),
    );
  }
}

/// A face with the sport's badge on its corner.
class FaceWithSport extends StatelessWidget {
  const FaceWithSport({super.key, required this.who, required this.sport});
  final String who;
  final String sport;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 44,
    height: 44,
    child: Stack(
      clipBehavior: Clip.none,
      children: [
        WpAvatar(name: who, size: 40),
        Positioned(
          right: -2,
          bottom: -2,
          child: Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: context.wp.surface,
              border: Border.all(color: context.wp.surface, width: 2),
            ),
            child: SportBadge(sport, size: 20),
          ),
        ),
      ],
    ),
  );
}

/// One person on the This week with friends strip: their place, picture, name and distance.
class FriendWeekTile extends StatelessWidget {
  const FriendWeekTile({
    super.key,
    required this.rank,
    required this.name,
    required this.distance,
  });
  final int rank;
  final String name;
  final String distance;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Semantics(
      label: 'Number $rank, $name, $distance',
      excludeSemantics: true,
      child: Container(
        width: 104,
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
        decoration: BoxDecoration(
          color: rank == 1 ? c.selected : c.surface,
          borderRadius: BorderRadius.circular(Rad.field + 6),
        ),
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '$rank',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: c.inkMuted,
                ),
              ),
            ),
            WpAvatar(name: name, size: 52),
            const SizedBox(height: 6),
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: c.ink,
              ),
            ),
            Text(
              distance,
              maxLines: 1,
              style: TextStyle(fontSize: 15, color: c.inkMuted),
            ),
          ],
        ),
      ),
    );
  }
}
