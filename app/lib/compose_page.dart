import 'package:material_ui/material_ui.dart';

import 'backend.dart';
import 'deps.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_haptics.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'design/wp_press.dart';
import 'design/wp_profile.dart';
import 'format.dart';
import 'media_widgets.dart';
import 'models.dart';
import 'post_media.dart';
import 'social_service.dart';
import 'theme.dart';

/// Frames of a video checked before it is posted, spread through it (safety review H1).
const postingVideoFrames = 8;

/// The photo check before posting (docs/design-content-check.md): each photo, video still and
/// [postingVideoFrames] frames through each video are checked on this phone, for nudity and for
/// violence or gore. Nothing found: false. Something found: the warning, and true when the
/// person posts it marked sensitive, null when they go back (to choose another photo, or
/// cancel). Nothing is sent anywhere by the check.
Future<bool?> checkBeforePosting(BuildContext context, AppDeps d, List<LocalMedia> media) async {
  const violence = 'graphic violence or a serious injury';
  String? found;
  for (final m in media) {
    final path = m.kind == MediaKind.video ? m.posterPath : m.path;
    if (path != null) {
      found = await _checkOne(path, d.backend.contentExplicit, 'nudity') ??
          await _checkOne(path, d.backend.contentViolent, violence);
    }
    if (found == null && m.kind == MediaKind.video) {
      found = switch (await _videoFrames(d, m.path)) {
        'nudity' => 'nudity',
        'violence' => violence,
        _ => null,
      };
    }
    if (found != null) break;
  }
  if (found == null) return false;
  if (!context.mounted) return null;
  final what = found;
  final choice = await showWpSheet<String>(context, tall: true, builder: (c) => _MaySensitiveSheet(what: what));
  return choice == 'post' ? true : null;
}

/// [what] when [check] finds it in the photo at [path]; null when not, or when the check could
/// not run or read the file (the photo is not held back here: viewers' phones blur a file they
/// cannot check, and members' reports stay the backstop).
Future<String?> _checkOne(String path, Future<bool?> Function(String) check, String what) async {
  try {
    return await check(path) == true ? what : null;
  } on BackendError {
    return null;
  } on ContentUnreadable {
    return null;
  }
}

/// What frames spread through the video at [path] show ("nudity" or "violence"), or null.
Future<String?> _videoFrames(AppDeps d, String path) async {
  try {
    return await d.backend.contentVideo(path, frames: postingVideoFrames, violence: true);
  } on BackendError {
    return null;
  } on ContentUnreadable {
    return null;
  }
}

class _MaySensitiveSheet extends StatelessWidget {
  const _MaySensitiveSheet({required this.what});

  /// What the check found, in words ("nudity").
  final String what;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('This photo may not be for everyone', style: t.textTheme.titleLarge),
            const SizedBox(height: Sp.s),
            Text(
              'This phone found what looks like $what in a photo. It was checked here, on your phone, and nothing was sent.',
              style: t.textTheme.bodyMedium,
            ),
            const SizedBox(height: Sp.s),
            Text(
              'If you post it, it is marked sensitive: people see it blurred until they tap to show it. Posts that break the community rules can still be reported.',
              style: t.textTheme.bodyMedium,
            ),
            const SizedBox(height: Sp.l),
            WpButton.primary(
              onPressed: () => Navigator.of(context).pop('post'),
              child: const Text('Post it marked sensitive'),
            ),
            const SizedBox(height: Sp.s),
            WpButton.secondary(
              onPressed: () => Navigator.of(context).pop('other'),
              child: const Text('Choose another photo'),
            ),
            WpButton.text(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
          ],
        ),
      ),
    );
  }
}

/// New post (from the + at the top of the Feed): words, up to five photos or videos (one video
/// of up to a minute), who sees it, and optionally one of your activities to go with them.
class NewPostPage extends StatefulWidget {
  const NewPostPage({super.key, required this.deps, this.activity});
  final AppDeps deps;

  /// Start with this activity attached (Share from an activity).
  final LogItem? activity;

  @override
  State<NewPostPage> createState() => _NewPostPageState();
}

class _NewPostPageState extends State<NewPostPage> {
  final _text = TextEditingController();
  final _media = <LocalMedia>[];
  int _preparing = 0;
  bool _checking = false;
  Audience _audience = Audience.followers;
  late LogItem? _activity = widget.activity;

  AppDeps get _d => widget.deps;

  bool get _dirty =>
      _text.text.trim().isNotEmpty || _media.isNotEmpty || _preparing > 0;
  bool get _ready =>
      _preparing == 0 &&
      !_checking &&
      (_text.text.trim().isNotEmpty || _media.isNotEmpty || _activity != null);

  @override
  void initState() {
    super.initState();
    final a = _activity;
    if (a != null) {
      final x = _d.extras.of(a.id);
      _media.addAll(x.media);
      _text.text = x.text;
      final was = _d.social.audienceOf(a.id);
      if (was != Audience.onlyYou) _audience = was;
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _say(String m) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _add() => addPostMedia(
    context,
    _d,
    _media,
    preparing: () => _preparing,
    onPreparing: (d) => setState(() => _preparing += d),
    onChanged: () => setState(() {}),
  );

  Future<void> _attach() async {
    FocusScope.of(context).unfocus();
    WpHaptics.play(WpHaptic.tap);
    List<LogItem> items;
    try {
      items = await _d.backend.list();
    } on BackendError catch (e) {
      _say('Could not read your log: ${e.message}');
      return;
    }
    if (!mounted) return;
    items.sort((a, b) => b.summary.startMs.compareTo(a.summary.startMs));
    final chosen = await showWpSheet<LogItem>(
      context,
      tall: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.s),
              child: Text(
                'Attach an activity',
                style: Theme.of(c).textTheme.titleLarge,
              ),
            ),
            if (items.isEmpty)
              const Padding(
                padding: EdgeInsets.all(Sp.l),
                child: Text('Nothing in your log yet.'),
              ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final it in items.take(30))
                    WpRow(
                      leading: SportBadge(it.summary.sport, size: 36),
                      title: Text(
                        it.summary.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${whenLabel(it.summary.startMs)} · ${distance(it.summary.distanceM, _d.settings.imperial)}',
                      ),
                      onTap: () {
                        WpHaptics.play(WpHaptic.select);
                        Navigator.of(c).pop(it);
                      },
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (chosen != null && mounted) setState(() => _activity = chosen);
  }

  Future<void> _post() async {
    if (!_ready) return;
    setState(() => _checking = true);
    final sensitive = await checkBeforePosting(context, _d, _media);
    if (mounted) setState(() => _checking = false);
    if (sensitive == null || !mounted) return;
    WpHaptics.play(WpHaptic.success);
    await _d.postQueue.add(
      _text.text.trim(),
      [..._media],
      _audience,
      activityId: _activity?.id,
      sensitive: sensitive,
    );
    if (mounted) Navigator.of(context).pop(true);
  }

  Future<void> _leave() async {
    if (!_dirty) {
      Navigator.of(context).pop(false);
      return;
    }
    final drop = await showWpConfirm(
      context,
      title: 'Discard this post?',
      message: 'Your words and the photos you chose here are not posted. Nothing is removed from your phone.',
      confirm: 'Discard',
      cancel: 'Keep editing',
      destructive: true,
    );
    if (drop && mounted) Navigator.of(context).pop(false);
  }

  Future<void> _chooseAudience() async {
    WpHaptics.play(WpHaptic.tap);
    final a = await showWpChoiceSheet<Audience>(
      context,
      title: 'Who sees this',
      options: const [
        (Audience.followers, 'Followers'),
        (Audience.anyone, 'Anyone'),
      ],
      selected: _audience,
    );
    if (a != null && mounted) setState(() => _audience = a);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final t = Theme.of(context);
    final a = _activity;
    final name = _d.profile.mine?.displayName.trim();
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _leave();
      },
      child: Scaffold(
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(Sp.s, Sp.xs, Sp.m, 0),
                    child: SizedBox(
                      height: 52,
                      child: NavigationToolbar(
                        leading: WpIconButton(
                          icon: const Icon(WpIcons.close),
                          tooltip: 'Close',
                          onPressed: _leave,
                        ),
                        middle: Semantics(
                          header: true,
                          child: Text(
                            'New post',
                            style: t.textTheme.titleMedium,
                          ),
                        ),
                        trailing: AnimatedOpacity(
                          opacity: _ready ? 1 : 0.5,
                          duration: const Duration(milliseconds: 150),
                          child: WpButton.primary(
                            compact: true,
                            haptic: null,
                            onPressed: _ready ? _post : null,
                            child: const Text('Post'),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(
                        Sp.l,
                        Sp.s,
                        Sp.l,
                        Sp.l,
                      ),
                      children: [
                        Row(
                          children: [
                            WpAvatar(
                              name: name == null || name.isEmpty ? 'You' : name,
                              size: 32,
                            ),
                            const SizedBox(width: Sp.s),
                            // Its own node, so a screen reader reads the choice apart
                            // from the picture beside it, and can open it.
                            Semantics(
                              container: true,
                              button: true,
                              label: 'Who sees this: ${_audience.label}',
                              excludeSemantics: true,
                              onTap: _chooseAudience,
                              child: WpPress(
                                onTap: _chooseAudience,
                                child: Container(
                                  // 48: Android's touch target (proposal 1).
                                  constraints: const BoxConstraints(
                                    minHeight: 48,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: Sp.m,
                                    vertical: 6,
                                  ),
                                  decoration: c.card(radius: Rad.pill),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        _audience == Audience.anyone
                                            ? WpIcons.public
                                            : WpIcons.lock,
                                        size: 14,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        _audience.label,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                      const SizedBox(width: 2),
                                      const Icon(WpIcons.expand, size: 14),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: Sp.s),
                        WpTextField(
                          controller: _text,
                          maxLines: null,
                          minLines: 3,
                          maxLength: 2000,
                          textCapitalization: TextCapitalization.sentences,
                          onChanged: (_) => setState(() {}),
                          decoration: const InputDecoration(
                            hintText: 'Say something, or add photos or a video',
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            filled: false,
                            counterText: '',
                          ),
                          style: t.textTheme.bodyLarge,
                        ),
                        const SizedBox(height: Sp.s),
                        MediaStrip(
                          items: _media,
                          preparing: _preparing,
                          onAdd: _add,
                          onRemove: (i) => setState(() => _media.removeAt(i)),
                          onReorder: (from, to) => setState(() {
                            final m = _media.removeAt(from);
                            _media.insert(to.clamp(0, _media.length), m);
                          }),
                          onOpen: (i) => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) => MediaViewerPage(
                                deps: _d,
                                slots: [
                                  for (final m in _media) MediaSlot.local(m),
                                ],
                                initial: i,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: Sp.xs),
                        Row(
                          children: [
                            Text(
                              '${_media.length + _preparing} of $maxPostMedia',
                              style: t.textTheme.bodySmall,
                            ),
                            const Spacer(),
                            Flexible(
                              child: Text(
                                _media.length + _preparing >= maxPostMedia
                                    ? 'Remove one to add another'
                                    : _media.length > 1
                                    ? 'Hold and drag to reorder'
                                    : 'Up to one video of a minute',
                                textAlign: TextAlign.end,
                                style: t.textTheme.bodySmall,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: Sp.l),
                        WpCard(
                          onTap: _attach,
                          padding: const EdgeInsets.all(Sp.m),
                          child: Row(
                            children: [
                              a == null
                                  ? Icon(WpIcons.activities, color: c.inkMuted)
                                  : SportBadge(a.summary.sport, size: 32),
                              const SizedBox(width: Sp.m),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      a == null
                                          ? 'Attach an activity'
                                          : a.summary.name,
                                      style: t.textTheme.titleSmall,
                                    ),
                                    Text(
                                      a == null
                                          ? 'Optional: its map and stats go first.'
                                          : '${whenLabel(a.summary.startMs)} · ${distance(a.summary.distanceM, _d.settings.imperial)}',
                                      style: t.textTheme.bodySmall,
                                    ),
                                  ],
                                ),
                              ),
                              if (a != null)
                                WpIconButton(
                                  icon: const Icon(WpIcons.close),
                                  tooltip: 'Remove the activity',
                                  onPressed: () =>
                                      setState(() => _activity = null),
                                )
                              else
                                Icon(WpIcons.chevronRight, color: c.inkMuted),
                            ],
                          ),
                        ),
                        const SizedBox(height: Sp.xl),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(WpIcons.lock, size: 16, color: c.primary),
                            const SizedBox(width: Sp.s),
                            Expanded(
                              child: Text(
                                '${_audience == Audience.anyone ? 'Anyone can see this post. ' : 'Locked on this phone for your followers. '}Location and camera details are removed from every photo and video.',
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
            ),
          ),
        ),
      ),
    );
  }
}

/// Opens the phone's picker for the room left in [media] (five in all, one video) and adds what
/// is chosen: photos at once, a video once cut to a minute and made smaller (asking which
/// minute when it is longer). Problems are said in a message; nothing else changes.
Future<void> addPostMedia(
  BuildContext context,
  AppDeps d,
  List<LocalMedia> media, {
  required int Function() preparing,
  required ValueChanged<int> onPreparing,
  required VoidCallback onChanged,
}) async {
  final room = maxPostMedia - media.length - preparing();
  if (room <= 0) return;
  FocusScope.of(context).unfocus();
  final messenger = ScaffoldMessenger.of(context);
  void say(String m) => messenger.showSnackBar(SnackBar(content: Text(m)));
  final hasVideo =
      media.any((m) => m.kind == MediaKind.video) || preparing() > 0;
  final Picked picked;
  try {
    picked = await d.mediaNative.pick(max: room, photosOnly: hasVideo);
  } on BackendError catch (e) {
    say('Could not open your photos: ${e.message}');
    return;
  }
  if (!context.mounted || picked.isEmpty) return;
  for (final p in picked.problems) {
    say(p);
  }
  media.addAll(picked.photos.take(room));
  onChanged();
  var videos = picked.videos;
  if (videos.isNotEmpty && hasVideo) {
    say('A post has one video. The others were left out.');
    videos = const [];
  } else if (videos.length > 1) {
    say('A post has one video. The first one you chose was kept.');
    videos = videos.take(1).toList();
  }
  for (final v in videos) {
    if (!context.mounted || media.length + preparing() >= maxPostMedia) break;
    var start = 0;
    if (v.durationMs > maxVideoMs + 500) {
      final s = await chooseMinute(context, d, v);
      if (!context.mounted || s == null) continue;
      start = s;
    }
    onPreparing(1);
    try {
      media.add(
        await d.mediaNative.prepareVideo(v.uri, start, start + maxVideoMs),
      );
    } on BackendError catch (e) {
      say('That video could not be made ready: ${e.message}');
    } finally {
      if (context.mounted) onPreparing(-1);
    }
  }
  if (context.mounted) onChanged();
}

/// Photos and video of one of your activities (from its page): add, remove and reorder. When
/// the activity is shared, its post updates in the background.
class ActivityPhotosPage extends StatefulWidget {
  const ActivityPhotosPage({super.key, required this.deps, required this.item});
  final AppDeps deps;
  final LogItem item;

  @override
  State<ActivityPhotosPage> createState() => _ActivityPhotosPageState();
}

class _ActivityPhotosPageState extends State<ActivityPhotosPage> {
  late final _media = [...widget.deps.extras.of(widget.item.id).media];
  int _preparing = 0;
  bool _busy = false;

  Future<void> _save() async {
    setState(() => _busy = true);
    final d = widget.deps;
    final a = d.social.audienceOf(widget.item.id);
    // Photos added to an activity that is shared go out at once: checked first.
    final sensitive = a == Audience.onlyYou ? false : await checkBeforePosting(context, d, _media);
    if (sensitive == null || !mounted) {
      if (mounted) setState(() => _busy = false);
      return;
    }
    final x = d.extras.of(widget.item.id);
    await d.extras.put(widget.item.id, x.copyWith(media: [..._media]));
    if (a != Audience.onlyYou) {
      await d.postQueue.add(x.text, [..._media], a, activityId: widget.item.id, sensitive: sensitive);
    }
    WpHaptics.play(WpHaptic.success);
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final shared =
        widget.deps.social.audienceOf(widget.item.id) != Audience.onlyYou;
    return WpPage(
      title: 'Photos and video',
      bottom: WpButton.primary(
        onPressed: _busy || _preparing > 0 ? null : _save,
        haptic: null,
        child: _busy ? const WpSpinner(size: 20) : const Text('Save'),
      ),
      children: [
        Text(widget.item.summary.name, style: t.textTheme.titleMedium),
        const SizedBox(height: Sp.m),
        MediaStrip(
          items: _media,
          preparing: _preparing,
          onAdd: () => addPostMedia(
            context,
            widget.deps,
            _media,
            preparing: () => _preparing,
            onPreparing: (d) => setState(() => _preparing += d),
            onChanged: () => setState(() {}),
          ),
          onRemove: (i) => setState(() => _media.removeAt(i)),
          onReorder: (a, b) => setState(() {
            final m = _media.removeAt(a);
            _media.insert(b.clamp(0, _media.length), m);
          }),
        ),
        const SizedBox(height: Sp.s),
        Text(
          shared
              ? 'Up to 5, one a video of up to a minute. The shared post updates when you save.'
              : 'Up to 5, one a video of up to a minute. They go with the activity when you share it.',
          style: t.textTheme.bodySmall,
        ),
      ],
    );
  }
}
