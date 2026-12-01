import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import 'content_checks.dart';
import 'deps.dart';
import 'design/components.dart';
import 'design/motion.dart';
import 'design/wp_controls.dart';
import 'design/wp_overlays.dart';
import 'design/wp_haptics.dart';
import 'design/wp_icons.dart';
import 'design/wp_press.dart';
import 'first_frame_image.dart';
import 'format.dart';
import 'post_media.dart';
import 'social_service.dart';
import 'theme.dart';
import 'design/wp_loading.dart';

/// One thing a post's frame can show: a photo, a video, a map picture, or the route alone.
class MediaSlot {
  const MediaSlot._({this.item, this.local, this.route});
  const MediaSlot.item(PostMediaItem i) : this._(item: i);
  const MediaSlot.local(LocalMedia m) : this._(local: m);
  const MediaSlot.route(List<List<(double, double)>> r) : this._(route: r);

  final PostMediaItem? item;
  final LocalMedia? local;
  final List<List<(double, double)>>? route;

  MediaKind get kind => item?.kind ?? local?.kind ?? MediaKind.map;
  bool get isVideo => kind == MediaKind.video;
  bool get isRoute => route != null;

  /// Width over height. Maps and routes are 4:3.
  double get aspect {
    if (isRoute || kind == MediaKind.map) return 4 / 3;
    return item?.aspect ?? local?.aspect ?? 1;
  }

  String get key => item?.id ?? local?.path ?? 'route';
}

/// The frame for a post: the first item's shape, kept between 4:5 (tall) and 16:9 (wide), so
/// every card lines up.
double frameAspect(List<MediaSlot> slots) =>
    slots.isEmpty ? 4 / 3 : slots.first.aspect.clamp(4 / 5, 16 / 9).toDouble();

/// What a shared activity's frame shows, in order: the map (or the route alone) and the photos,
/// with a photo first when so chosen.
List<MediaSlot> activitySlots(SharedActivity a, {required bool dark}) {
  final media = [for (final m in a.media) MediaSlot.item(m)];
  final map = switch (a.show.kind) {
    RouteShowKind.map =>
      a.mapFor(dark: dark) != null
          ? MediaSlot.item(a.mapFor(dark: dark)!)
          : (a.pieces.isNotEmpty ? MediaSlot.route(a.pieces) : null),
    RouteShowKind.route =>
      a.pieces.isNotEmpty ? MediaSlot.route(a.pieces) : null,
    RouteShowKind.none => null,
  };
  if (map == null) return media;
  return a.show.effectivePhotoFirst && media.isNotEmpty
      ? [...media, map]
      : [map, ...media];
}

/// The same for your own activity, from what is on this phone.
List<MediaSlot> ownSlots(
  ActivityExtras x,
  List<List<(double, double)>> route, {
  required bool dark,
}) {
  final media = [for (final m in x.media) MediaSlot.local(m)];
  MediaSlot? map;
  if (x.show.kind == RouteShowKind.map && x.maps.isNotEmpty) {
    map = MediaSlot.local(x.maps.length > 1 && dark ? x.maps[1] : x.maps.first);
  } else if (x.show.kind != RouteShowKind.none && route.isNotEmpty) {
    map = MediaSlot.route(route);
  }
  if (map == null) return media;
  return x.show.effectivePhotoFirst && media.isNotEmpty
      ? [...media, map]
      : [map, ...media];
}

/// A photo opened from a post, shown once the content check has looked at it: blurred with
/// "Tap to show" when it looks explicit, as it is otherwise.
class _Checked extends StatefulWidget {
  const _Checked({required this.deps, required this.id, required this.file, required this.fit, required this.image});
  final AppDeps deps;
  final String id;
  final File file;
  final BoxFit fit;
  final Widget Function(BuildContext) image;

  @override
  State<_Checked> createState() => _CheckedState();
}

class _CheckedState extends State<_Checked> {
  late Future<bool> _explicit = _ask();

  Future<bool> _ask() => widget.deps.contentChecks.explicit(widget.id, widget.file.path);

  @override
  void didUpdateWidget(_Checked old) {
    super.didUpdateWidget(old);
    // The same frame redrawn with another photo (a theme change, a re-shared post) checks that
    // photo; it never reuses the old one's answer (full review 2026-11-17).
    if (old.id != widget.id || old.file.path != widget.file.path) _explicit = _ask();
  }

  @override
  Widget build(BuildContext context) {
    final checks = widget.deps.contentChecks;
    if (checks.shown(widget.id, widget.file.path)) return widget.image(context);
    return FutureBuilder<bool>(
      future: _explicit,
      builder: (context, snap) {
        // A FutureBuilder keeps the last answer while a new one is on its way: wait for this one.
        if (snap.connectionState != ConnectionState.done || !snap.hasData) {
          return ColoredBox(
            color: context.wp.surfaceAlt,
            child: const Center(child: WpLoading(size: 26, label: 'Loading the picture')),
          );
        }
        if (snap.data != true) return widget.image(context);
        return BlurredPhoto(
          file: widget.file,
          fit: widget.fit,
          onShow: () => setState(() => checks.show(widget.id)),
        );
      },
    );
  }
}

/// A video from someone's post: its still is checked first, and a video whose still looks
/// explicit stays blurred (and does not play) until the person taps to show it. Its frames are
/// checked before it plays ([FeedVideo]); a video with no still that can be read has its frames
/// checked before anything of it shows (safety review 2026-11-17, H1 and H4).
class _VideoGate extends StatefulWidget {
  const _VideoGate({super.key, required this.deps, required this.slot, required this.video});
  final AppDeps deps;
  final MediaSlot slot;
  final Widget video;

  @override
  State<_VideoGate> createState() => _VideoGateState();
}

class _VideoGateState extends State<_VideoGate> {
  PostMediaItem? get _poster => widget.slot.item?.poster;
  PostMediaItem? get _item => widget.slot.item;
  late Future<(File?, bool)> _check = _run();

  @override
  void didUpdateWidget(_VideoGate old) {
    super.didUpdateWidget(old);
    // Another video in the same place is checked itself (full review 2026-11-17).
    if (old.slot.item?.id != _item?.id || old.slot.item?.poster?.id != _poster?.id) {
      _check = _run();
    }
  }

  Future<(File?, bool)> _run() async {
    final checks = widget.deps.contentChecks;
    final p = _poster;
    final still = p == null ? null : await widget.deps.mediaCache.file(p);
    if (p != null && still != null) return (still, await checks.explicit(p.id, still.path));
    // No still, or none that can be fetched: the video itself is checked before it shows. A
    // video that cannot be fetched either has nothing to show.
    final item = _item;
    final video = item == null ? null : await widget.deps.mediaCache.file(item);
    if (item == null || video == null) return (null, false);
    return (null, await checks.video(item.id, video.path));
  }

  /// Your own video, or one the person chose to see.
  bool get _shown {
    final checks = widget.deps.contentChecks;
    final item = _item, p = _poster;
    return item == null || checks.shown(item.id) || (p != null && checks.shown(p.id));
  }

  void _show() {
    final checks = widget.deps.contentChecks;
    final item = _item, p = _poster;
    setState(() {
      if (item != null) checks.show(item.id);
      if (p != null) checks.show(p.id);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_shown) return widget.video;
    return FutureBuilder<(File?, bool)>(
      future: _check,
      builder: (context, snap) {
        final r = snap.connectionState == ConnectionState.done ? snap.data : null;
        if (r == null) {
          return ColoredBox(
            color: context.wp.surfaceAlt,
            child: const Center(child: WpLoading(size: 26, label: 'Loading the video')),
          );
        }
        final (file, blur) = r;
        if (!blur) return widget.video;
        return BlurredPhoto(file: file, onShow: _show);
      },
    );
  }
}

/// A photo, map picture or still: from this phone or opened from the server.
class MediaPicture extends StatelessWidget {
  const MediaPicture({
    super.key,
    required this.deps,
    required this.slot,
    this.fit = BoxFit.cover,
    this.poster = false,
  });
  final AppDeps deps;
  final MediaSlot slot;
  final BoxFit fit;

  /// Show a video's still instead of the video.
  final bool poster;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final route = slot.route;
    if (route != null) {
      return TrackThumb(const [], segments: route, height: null, framed: false);
    }
    final local = slot.local;
    if (local != null) {
      final path = poster || local.kind == MediaKind.video
          ? (local.posterPath ?? local.path)
          : local.path;
      return _image(context, File(path));
    }
    // A video with no still has no picture to show before it plays.
    if (poster && slot.item!.kind == MediaKind.video && slot.item!.poster == null) {
      return ColoredBox(color: c.surfaceAlt);
    }
    final item = poster && slot.item!.poster != null
        ? slot.item!.poster!
        : slot.item!;
    return FutureBuilder<File?>(
      future: deps.mediaCache.file(item),
      builder: (context, snap) {
        final f = snap.data;
        // A picture from someone's post is checked on this phone first (content_checks.dart),
        // whatever the post says it is: a map picture too (safety review 2026-11-17, H4).
        if (f != null) {
          return _Checked(deps: deps, id: item.id, file: f, fit: fit, image: (c) => _image(c, f));
        }
        return ColoredBox(
          color: c.surfaceAlt,
          child: Center(
            child: snap.connectionState == ConnectionState.done
                ? Icon(
                    WpIcons.offline,
                    color: c.inkMuted,
                    semanticLabel: 'Could not load',
                  )
                : const WpLoading(size: 26, label: 'Loading the picture'),
          ),
        );
      },
    );
  }

  /// The picture as checked: its first frame only (an animated file shows the frame the check
  /// saw), decoded no larger than needed (full screen: twice the screen), over a solid ground,
  /// so a picture that hides in its transparency looks the same to everyone (safety review
  /// 2026-11-17, H3, M5 and L8).
  Widget _image(BuildContext context, File f) {
    final screen = MediaQuery.sizeOf(context);
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final w = (screen.width * ratio).round().clamp(320, 2048);
    final ImageProvider image = fit == BoxFit.cover
        ? FirstFrameImage(f, maxWidth: w, maxHeight: w * 4)
        : FirstFrameImage(
            f,
            maxWidth: (screen.width * ratio * 2).round().clamp(640, 8192),
            maxHeight: (screen.height * ratio * 2).round().clamp(640, 8192),
          );
    return ColoredBox(
      color: context.wp.surface,
      child: Image(
        image: image,
        fit: fit,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => ColoredBox(
          color: context.wp.surfaceAlt,
          child: Center(child: Icon(WpIcons.photo, color: context.wp.inkMuted)),
        ),
      ),
    );
  }
}

/// Plays one Feed video at a time: the one most on screen, once at least 60% of it shows.
/// Videos register here; the Feed calls [update] as it scrolls.
class VideoAutoplay extends ChangeNotifier {
  final _videos = <Object, double Function()>{};
  Object? playing;

  /// Off with Reduce motion or when the person chose not to (mobile data).
  bool enabled = true;

  void register(Object id, double Function() visible) {
    _videos[id] = visible;
    _schedule();
  }

  void unregister(Object id) {
    _videos.remove(id);
    if (playing == id) {
      playing = null;
      notifyListeners();
    }
  }

  bool _queued = false;
  void _schedule() {
    if (_queued) return;
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      update();
    });
  }

  void update() {
    Object? best;
    var bestShare = 0.6;
    if (enabled) {
      for (final e in _videos.entries) {
        final v = e.value();
        if (v >= bestShare) {
          best = e.key;
          bestShare = v;
        }
      }
    }
    if (best != playing) {
      playing = best;
      notifyListeners();
    }
  }
}

class VideoAutoplayScope extends InheritedNotifier<VideoAutoplay> {
  const VideoAutoplayScope({
    super.key,
    required VideoAutoplay autoplay,
    required super.child,
  }) : super(notifier: autoplay);
  static VideoAutoplay? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<VideoAutoplayScope>()
      ?.notifier;
}

/// A video in a post's frame: its still until it plays; silent unless you turned the sound on;
/// loops. Waits for a tap when it may not play by itself.
class FeedVideo extends StatefulWidget {
  const FeedVideo({
    super.key,
    required this.deps,
    required this.slot,
    this.onOpen,
  });
  final AppDeps deps;
  final MediaSlot slot;
  final VoidCallback? onOpen;

  @override
  State<FeedVideo> createState() => _FeedVideoState();
}

class _FeedVideoState extends State<FeedVideo> {
  VideoPlayerController? _c;
  VideoAutoplay? _auto;
  bool _tapped = false;
  bool _failed = false;
  bool _checking = false;

  /// Set when the frames of someone's video looked explicit or could not be checked: it stays
  /// blurred and does not play until the person taps to show it ([_still] is shown blurred).
  bool _blocked = false;
  File? _still;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final a = VideoAutoplayScope.of(context);
    if (a != _auto) {
      _auto?.unregister(this);
      _auto = a;
      a?.register(this, _visible);
    }
    _sync();
  }

  double _visible() {
    if (!mounted || !TickerMode.valuesOf(context).enabled) return 0;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return 0;
    final r = box.localToGlobal(Offset.zero) & box.size;
    final screen = Offset.zero & MediaQuery.sizeOf(context);
    final i = r.intersect(screen);
    if (i.width <= 0 || i.height <= 0) return 0;
    return (i.width * i.height) / (r.width * r.height);
  }

  bool get _shouldPlay =>
      (_tapped || (_auto?.playing == this)) &&
      TickerMode.valuesOf(context).enabled;

  Future<void> _ensure() async {
    if (_c != null || _failed || _blocked || _checking) return;
    _checking = true;
    File? f;
    try {
      f = await _checkedFile();
    } finally {
      _checking = false;
    }
    if (!mounted || f == null || _c != null) return;
    final c = VideoPlayerController.file(f);
    _c = c;
    try {
      await c.initialize();
      await c.setLooping(true);
      await c.setVolume(widget.deps.feedSound.value ? 1 : 0);
    } on Object {
      if (mounted) setState(() => _failed = true);
      return;
    }
    if (mounted) setState(() {});
    _sync();
  }

  /// The video's file once it may play; null when it could not be fetched ([_failed]) or must
  /// stay blurred ([_blocked]). Someone's video plays only once frames through it were checked
  /// (safety review 2026-11-17, H1); your own is not checked.
  Future<File?> _checkedFile() async {
    final local = widget.slot.local;
    if (local != null) return File(local.path);
    final item = widget.slot.item!;
    final f = await widget.deps.mediaCache.file(item);
    if (!mounted) return null;
    if (f == null) {
      setState(() => _failed = true);
      return null;
    }
    final checks = widget.deps.contentChecks;
    if (!checks.shown(item.id, f.path) && await checks.video(item.id, f.path)) {
      final p = item.poster;
      final still = p == null ? null : await widget.deps.mediaCache.file(p);
      if (mounted) {
        setState(() {
          _blocked = true;
          _still = still;
        });
      }
      return null;
    }
    return f;
  }

  void _sync() {
    if (!mounted) return;
    if (_shouldPlay) {
      unawaited(_ensure());
      final c = _c;
      if (c != null && c.value.isInitialized && !c.value.isPlaying) {
        unawaited(c.play());
      }
    } else {
      final c = _c;
      if (c != null && c.value.isPlaying) unawaited(c.pause());
    }
  }

  void _sound() {
    _c?.setVolume(widget.deps.feedSound.value ? 1 : 0);
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    widget.deps.feedSound.addListener(_sound);
  }

  @override
  void dispose() {
    widget.deps.feedSound.removeListener(_sound);
    _auto?.unregister(this);
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _auto = VideoAutoplayScope.of(context);
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
    if (_blocked) {
      return BlurredPhoto(
        file: _still,
        onShow: () {
          final item = widget.slot.item;
          if (item != null) widget.deps.contentChecks.show(item.id);
          setState(() {
            _blocked = false;
            _tapped = true;
          });
        },
      );
    }
    final c = _c;
    final ready = c != null && c.value.isInitialized;
    final playing = ready && c.value.isPlaying;
    final left = ready
        ? c.value.duration - c.value.position
        : Duration(
            milliseconds:
                widget.slot.item?.durationMs ??
                widget.slot.local?.durationMs ??
                0,
          );
    return Stack(
      fit: StackFit.expand,
      children: [
        MediaPicture(deps: widget.deps, slot: widget.slot, poster: true),
        if (ready)
          FittedBox(
            fit: BoxFit.cover,
            clipBehavior: Clip.hardEdge,
            child: SizedBox(
              width: c.value.size.width,
              height: c.value.size.height,
              child: VideoPlayer(c),
            ),
          ),
        if (!playing)
          Center(
            child: WpPress(
              onTap: () {
                WpHaptics.play(WpHaptic.tap);
                setState(() => _tapped = true);
                _sync();
              },
              child: Semantics(
                button: true,
                label: 'Play video',
                child: Container(
                  width: 56,
                  height: 56,
                  decoration: const BoxDecoration(
                    color: Color(0x80000000),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    _failed ? WpIcons.offline : WpIcons.filled(WpIcons.play),
                    color: Colors.white,
                    size: 26,
                  ),
                ),
              ),
            ),
          ),
        Positioned(
          left: Sp.s,
          bottom: Sp.s + 3,
          child: _Chip(text: clock(left.inMilliseconds / 1000)),
        ),
        Positioned(
          right: Sp.xs,
          bottom: Sp.xs,
          child: WpPlainIconButton(
            tooltip: widget.deps.feedSound.value ? 'Sound off' : 'Sound on',
            onPressed: () {
              WpHaptics.play(
                widget.deps.feedSound.value
                    ? WpHaptic.toggleOff
                    : WpHaptic.toggleOn,
              );
              widget.deps.feedSound.value = !widget.deps.feedSound.value;
            },
            icon: Container(
              width: 30,
              height: 30,
              decoration: const BoxDecoration(
                color: Color(0x80000000),
                shape: BoxShape.circle,
              ),
              child: Icon(
                WpIcons.filled(
                  widget.deps.feedSound.value
                      ? WpIcons.soundOn
                      : WpIcons.soundOff,
                ),
                size: 15,
                color: Colors.white,
              ),
            ),
          ),
        ),
        if (ready)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 3,
            child: ValueListenableBuilder<VideoPlayerValue>(
              valueListenable: c,
              builder: (_, v, _) => LinearProgressIndicator(
                value: v.duration.inMilliseconds == 0
                    ? 0
                    : v.position.inMilliseconds / v.duration.inMilliseconds,
                backgroundColor: const Color(0x59FFFFFF),
                color: Colors.white,
                minHeight: 3,
              ),
            ),
          ),
      ],
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.text});
  final String text;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
      color: const Color(0x80000000),
      borderRadius: BorderRadius.circular(Rad.pill),
    ),
    child: Text(
      text,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 11,
        fontWeight: FontWeight.w800,
        fontFeatures: wpTabular,
      ),
    ),
  );
}

/// A post's photos, videos and map in one frame: full card width, swipe between them, with the
/// count and page dots. Tap opens full screen; a double tap cheers.
class PostMediaFrame extends StatefulWidget {
  const PostMediaFrame({
    super.key,
    required this.deps,
    required this.slots,
    this.onDoubleTap,
    this.label = '',
    this.radius = Rad.media,
  });
  final AppDeps deps;
  final List<MediaSlot> slots;

  /// The corners of the pictures.
  final double radius;
  final VoidCallback? onDoubleTap;

  /// Who posted it, for the screen reader and the viewer.
  final String label;

  @override
  State<PostMediaFrame> createState() => _PostMediaFrameState();
}

class _PostMediaFrameState extends State<PostMediaFrame> {
  final _page = PageController();
  int _on = 0;
  bool _clap = false;

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  void _open(int i) {
    WpHaptics.play(WpHaptic.tap);
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        opaque: false,
        transitionDuration: WpMotion.of(
          context,
          const Duration(milliseconds: 260),
        ),
        reverseTransitionDuration: WpMotion.of(
          context,
          const Duration(milliseconds: 200),
        ),
        pageBuilder: (_, _, _) => MediaViewerPage(
          deps: widget.deps,
          slots: widget.slots,
          initial: i,
          label: widget.label,
        ),
        transitionsBuilder: (context, a, _, child) => FadeTransition(
          opacity: a,
          child: MediaQuery.disableAnimationsOf(context)
              ? child
              : ScaleTransition(
                  scale: Tween(begin: 0.94, end: 1.0).animate(
                    CurvedAnimation(parent: a, curve: Curves.easeOutCubic),
                  ),
                  child: child,
                ),
        ),
      ),
    );
  }

  void _cheer() {
    final f = widget.onDoubleTap;
    if (f == null) return;
    WpHaptics.play(WpHaptic.success);
    f();
    setState(() => _clap = true);
    Future.delayed(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _clap = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final slots = widget.slots;
    final n = slots.length;
    final videos = slots.where((s) => s.isVideo).length;
    final photos =
        n -
        videos -
        slots.where((s) => s.isRoute || s.kind == MediaKind.map).length;
    final what = [
      if (slots.any((s) => s.isRoute || s.kind == MediaKind.map)) 'the route',
      if (photos > 0) '$photos ${photos == 1 ? 'photo' : 'photos'}',
      if (videos > 0) 'a video',
    ].join(', ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          label: '$what${n > 1 ? ', ${_on + 1} of $n' : ''}',
          hint: 'Double tap to open full screen',
          child: AspectRatio(
            aspectRatio: frameAspect(slots),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(widget.radius),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  PageView.builder(
                    controller: _page,
                    itemCount: n,
                    onPageChanged: (i) {
                      WpHaptics.play(WpHaptic.select);
                      setState(() => _on = i);
                    },
                    itemBuilder: (context, i) => GestureDetector(
                      onTap: () => _open(i),
                      onDoubleTap: widget.onDoubleTap == null ? null : _cheer,
                      child: slots[i].isVideo
                          ? _VideoGate(
                              key: ValueKey(slots[i].key),
                              deps: widget.deps,
                              slot: slots[i],
                              video: FeedVideo(
                                deps: widget.deps,
                                slot: slots[i],
                                onOpen: () => _open(i),
                              ),
                            )
                          : MediaPicture(deps: widget.deps, slot: slots[i]),
                    ),
                  ),
                  if (n > 1)
                    Positioned(
                      top: Sp.s,
                      right: Sp.s,
                      child: _Chip(text: '${_on + 1} / $n'),
                    ),
                  IgnorePointer(
                    child: Center(
                      child: AnimatedScale(
                        scale: _clap ? 1 : 0.4,
                        duration: WpMotion.of(
                          context,
                          const Duration(milliseconds: 260),
                        ),
                        curve: Curves.easeOutBack,
                        child: AnimatedOpacity(
                          opacity: _clap ? 1 : 0,
                          duration: WpMotion.of(
                            context,
                            const Duration(milliseconds: 200),
                          ),
                          child: Icon(
                            WpIcons.filled(WpIcons.cheer),
                            size: 72,
                            color: Colors.white,
                            shadows: const [
                              Shadow(blurRadius: 12, color: Color(0x66000000)),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (n > 1) ...[
          const SizedBox(height: Sp.s),
          PageDots(count: n, on: _on, color: c.primary, off: c.outline),
        ],
      ],
    );
  }
}

class PageDots extends StatelessWidget {
  const PageDots({
    super.key,
    required this.count,
    required this.on,
    required this.color,
    required this.off,
  });
  final int count, on;
  final Color color, off;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < count; i++)
          AnimatedContainer(
            duration: WpMotion.of(context, const Duration(milliseconds: 200)),
            margin: const EdgeInsets.symmetric(horizontal: 2.5),
            width: i == on ? 14 : 6,
            height: 6,
            decoration: BoxDecoration(
              color: i == on ? color : off,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
      ],
    ),
  );
}

/// Full screen: swipe between items, pinch to zoom a photo, swipe down to close; videos have
/// pause, a scrubber, time and sound.
class MediaViewerPage extends StatefulWidget {
  const MediaViewerPage({
    super.key,
    required this.deps,
    required this.slots,
    this.initial = 0,
    this.label = '',
  });
  final AppDeps deps;
  final List<MediaSlot> slots;
  final int initial;
  final String label;

  @override
  State<MediaViewerPage> createState() => _MediaViewerPageState();
}

class _MediaViewerPageState extends State<MediaViewerPage> {
  late final _page = PageController(initialPage: widget.initial);
  late int _on = widget.initial;
  double _drag = 0;
  bool _zoomed = false;

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  void _close() {
    WpHaptics.play(WpHaptic.tap);
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.slots.length;
    final fade = (1 - (_drag.abs() / 400)).clamp(0.2, 1.0);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: systemBars(Brightness.dark),
      child: Scaffold(
        backgroundColor: Colors.black.withValues(alpha: fade),
        body: GestureDetector(
          onVerticalDragUpdate: _zoomed
              ? null
              : (d) => setState(() => _drag += d.delta.dy),
          onVerticalDragEnd: _zoomed
              ? null
              : (d) {
                  if (_drag.abs() > 120 ||
                      (d.primaryVelocity ?? 0).abs() > 900) {
                    _close();
                  } else {
                    setState(() => _drag = 0);
                  }
                },
          child: Stack(
            children: [
              Transform.translate(
                offset: Offset(0, _drag),
                child: PageView.builder(
                  controller: _page,
                  physics: _zoomed
                      ? const NeverScrollableScrollPhysics()
                      : null,
                  itemCount: n,
                  onPageChanged: (i) {
                    WpHaptics.play(WpHaptic.select);
                    setState(() => _on = i);
                  },
                  itemBuilder: (context, i) {
                    final s = widget.slots[i];
                    if (s.isVideo) {
                      return _ViewerVideo(deps: widget.deps, slot: s);
                    }
                    return _Zoomable(
                      onZoom: (z) => setState(() => _zoomed = z),
                      child: s.isRoute
                          ? Padding(
                              padding: const EdgeInsets.all(Sp.l),
                              child: AspectRatio(
                                aspectRatio: 4 / 3,
                                child: MediaPicture(deps: widget.deps, slot: s),
                              ),
                            )
                          : MediaPicture(
                              deps: widget.deps,
                              slot: s,
                              fit: BoxFit.contain,
                            ),
                    );
                  },
                ),
              ),
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: Sp.m,
                    vertical: Sp.s,
                  ),
                  child: Row(
                    children: [
                      _RoundDark(
                        icon: WpIcons.close,
                        label: 'Close',
                        onTap: _close,
                      ),
                      const Spacer(),
                      if (n > 1)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: Sp.m,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0x80000000),
                            borderRadius: BorderRadius.circular(Rad.pill),
                          ),
                          child: Text(
                            '${_on + 1} of $n',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                              fontFeatures: wpTabular,
                            ),
                          ),
                        ),
                      const Spacer(),
                      const SizedBox(width: 44),
                    ],
                  ),
                ),
              ),
              if (n > 1 && !widget.slots[_on].isVideo)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: MediaQuery.paddingOf(context).bottom + Sp.l,
                  child: Column(
                    children: [
                      PageDots(
                        count: n,
                        on: _on,
                        color: Colors.white,
                        off: const Color(0x59FFFFFF),
                      ),
                      if (widget.label.isNotEmpty) ...[
                        const SizedBox(height: Sp.s),
                        Text(
                          widget.label,
                          style: const TextStyle(
                            color: Color(0xCCFFFFFF),
                            fontSize: 12,
                          ),
                        ),
                      ],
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

class _RoundDark extends StatelessWidget {
  const _RoundDark({
    required this.icon,
    required this.label,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    child: WpPress(
      onTap: onTap,
      child: Container(
        width: 44,
        height: 44,
        decoration: const BoxDecoration(
          color: Color(0x80000000),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: Colors.white, size: 20),
      ),
    ),
  );
}

/// Pinch to zoom; tells the viewer while zoomed so swiping pans instead of changing photo.
class _Zoomable extends StatefulWidget {
  const _Zoomable({required this.child, required this.onZoom});
  final Widget child;
  final ValueChanged<bool> onZoom;
  @override
  State<_Zoomable> createState() => _ZoomableState();
}

class _ZoomableState extends State<_Zoomable> {
  final _t = TransformationController();
  bool _z = false;

  @override
  void initState() {
    super.initState();
    _t.addListener(() {
      final z = _t.value.getMaxScaleOnAxis() > 1.02;
      if (z != _z) {
        _z = z;
        widget.onZoom(z);
      }
    });
  }

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => InteractiveViewer(
    transformationController: _t,
    maxScale: 4,
    child: Center(child: widget.child),
  );
}

class _ViewerVideo extends StatefulWidget {
  const _ViewerVideo({required this.deps, required this.slot});
  final AppDeps deps;
  final MediaSlot slot;
  @override
  State<_ViewerVideo> createState() => _ViewerVideoState();
}

class _ViewerVideoState extends State<_ViewerVideo> {
  VideoPlayerController? _c;
  bool _failed = false;

  /// Someone's video whose still or frames looked explicit, or could not be checked: blurred
  /// and not played until the person taps to show it, as in the Feed (safety review M1).
  bool _blocked = false;
  File? _still;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// Whether someone's [video] (with its still) must stay blurred: checked as in the Feed.
  Future<bool> _blur(PostMediaItem item, File video) async {
    final checks = widget.deps.contentChecks;
    if (checks.shown(item.id, video.path)) return false;
    final p = item.poster;
    final still = p == null ? null : await widget.deps.mediaCache.file(p);
    _still = still;
    if (p != null && still != null && !checks.shown(p.id, still.path) && await checks.explicit(p.id, still.path)) {
      return true;
    }
    return checks.video(item.id, video.path);
  }

  Future<void> _load() async {
    final local = widget.slot.local;
    final item = widget.slot.item;
    final f = local != null
        ? File(local.path)
        : await widget.deps.mediaCache.file(item!);
    if (!mounted) return;
    if (f == null) return setState(() => _failed = true);
    if (local == null && item != null && await _blur(item, f)) {
      if (mounted) setState(() => _blocked = true);
      return;
    }
    if (!mounted) return;
    final c = VideoPlayerController.file(f);
    try {
      await c.initialize();
      await c.setLooping(true);
      await c.setVolume(widget.deps.feedSound.value ? 1 : 0);
      if (mounted) {
        setState(() => _c = c);
        await c.play();
      } else {
        await c.dispose();
      }
    } on Object {
      await c.dispose();
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    if (_blocked) {
      return BlurredPhoto(
        file: _still,
        fit: BoxFit.contain,
        onShow: () {
          final item = widget.slot.item!;
          widget.deps.contentChecks.show(item.id);
          final p = item.poster;
          if (p != null) widget.deps.contentChecks.show(p.id);
          setState(() => _blocked = false);
          _load();
        },
      );
    }
    if (c == null) {
      return Stack(
        fit: StackFit.expand,
        children: [
          MediaPicture(
            deps: widget.deps,
            slot: widget.slot,
            poster: true,
            fit: BoxFit.contain,
          ),
          Center(
            child: _failed
                ? const Icon(
                    WpIcons.offline,
                    color: Colors.white,
                    size: 32,
                    semanticLabel: 'Could not load the video',
                  )
                : const WpLoading(color: Colors.white),
          ),
        ],
      );
    }
    return GestureDetector(
      onTap: () {
        WpHaptics.play(WpHaptic.tap);
        c.value.isPlaying ? c.pause() : c.play();
        setState(() {});
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: AspectRatio(
              aspectRatio: c.value.aspectRatio,
              child: VideoPlayer(c),
            ),
          ),
          Positioned(
            left: Sp.m,
            right: Sp.m,
            bottom: MediaQuery.paddingOf(context).bottom + Sp.l,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: Sp.s,
                vertical: 2,
              ),
              decoration: BoxDecoration(
                color: const Color(0x80000000),
                borderRadius: BorderRadius.circular(Rad.pill),
              ),
              child: ValueListenableBuilder<VideoPlayerValue>(
                valueListenable: c,
                builder: (context, v, _) => Row(
                  children: [
                    WpPlainIconButton(
                      tooltip: v.isPlaying ? 'Pause' : 'Play',
                      onPressed: () {
                        WpHaptics.play(WpHaptic.tap);
                        v.isPlaying ? c.pause() : c.play();
                      },
                      icon: Icon(
                        WpIcons.filled(
                          v.isPlaying ? WpIcons.pause : WpIcons.play,
                        ),
                        color: Colors.white,
                      ),
                    ),
                    Expanded(
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          activeTrackColor: Colors.white,
                          inactiveTrackColor: const Color(0x4DFFFFFF),
                          thumbColor: Colors.white,
                          trackHeight: 3,
                          overlayShape: SliderComponentShape.noOverlay,
                        ),
                        child: WpSlider(
                          value: v.duration.inMilliseconds == 0
                              ? 0
                              : (v.position.inMilliseconds /
                                        v.duration.inMilliseconds)
                                    .clamp(0.0, 1.0),
                          semanticFormatterCallback: (x) =>
                              '${clock(v.position.inSeconds.toDouble())} of ${clock(v.duration.inSeconds.toDouble())}',
                          onChanged: (x) => c.seekTo(v.duration * x),
                        ),
                      ),
                    ),
                    const SizedBox(width: Sp.s),
                    Text(
                      '${clock(v.position.inSeconds.toDouble())} / ${clock(v.duration.inSeconds.toDouble())}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11.5,
                        fontFeatures: wpTabular,
                      ),
                    ),
                    WpPlainIconButton(
                      tooltip: widget.deps.feedSound.value
                          ? 'Sound off'
                          : 'Sound on',
                      onPressed: () {
                        final on = !widget.deps.feedSound.value;
                        WpHaptics.play(
                          on ? WpHaptic.toggleOn : WpHaptic.toggleOff,
                        );
                        widget.deps.feedSound.value = on;
                        c.setVolume(on ? 1 : 0);
                        setState(() {});
                      },
                      icon: Icon(
                        WpIcons.filled(
                          widget.deps.feedSound.value
                              ? WpIcons.soundOn
                              : WpIcons.soundOff,
                        ),
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The photos and videos chosen for a post: five places in a row, each removable, reordered by
/// holding and dragging, with Add while there is room.
class MediaStrip extends StatelessWidget {
  const MediaStrip({
    super.key,
    required this.items,
    required this.onRemove,
    required this.onReorder,
    required this.onAdd,
    this.onOpen,
    this.preparing = 0,
  });

  final List<LocalMedia> items;
  final ValueChanged<int> onRemove;
  final void Function(int from, int to) onReorder;
  final VoidCallback? onAdd;
  final ValueChanged<int>? onOpen;

  /// Videos still being made smaller, shown as places with a spinner.
  final int preparing;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final full = items.length + preparing >= maxPostMedia;
    return LayoutBuilder(
      builder: (context, box) {
        // Five places in a row, never larger than a thumbnail on a tablet.
        final side = math.min(
          96.0,
          (box.maxWidth - Sp.s * (maxPostMedia - 1)) / maxPostMedia,
        );
        Widget tile(int i) {
          final m = items[i];
          return Padding(
            key: ValueKey(m.path),
            padding: EdgeInsets.only(right: i == maxPostMedia - 1 ? 0 : Sp.s),
            child: SizedBox(
              width: side,
              height: side,
              child: Semantics(
                container: true,
                label:
                    '${m.kind == MediaKind.video ? 'Video, ${clock(m.durationMs / 1000)}' : 'Photo'} ${i + 1} of ${items.length}',
                hint: 'Hold and drag to move',
                child: GestureDetector(
                  onTap: onOpen == null ? null : () => onOpen!(i),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(Rad.inner),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Image.file(
                          File(m.posterPath ?? m.path),
                          fit: BoxFit.cover,
                          cacheWidth: 256,
                          errorBuilder: (_, _, _) =>
                              ColoredBox(color: c.surfaceAlt),
                        ),
                        if (m.kind == MediaKind.video)
                          Positioned(
                            left: 4,
                            bottom: 4,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0x8C000000),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    WpIcons.filled(WpIcons.video),
                                    size: 10,
                                    color: Colors.white,
                                  ),
                                  const SizedBox(width: 2),
                                  Text(
                                    clock(m.durationMs / 1000),
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w800,
                                      fontFeatures: wpTabular,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        Positioned(
                          top: 0,
                          right: 0,
                          child: WpPlainIconButton(
                            tooltip: 'Remove',
                            visualDensity: VisualDensity.compact,
                            onPressed: () {
                              WpHaptics.play(WpHaptic.tap);
                              onRemove(i);
                            },
                            icon: Container(
                              width: 20,
                              height: 20,
                              decoration: const BoxDecoration(
                                color: Color(0x99000000),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(
                                WpIcons.close,
                                size: 11,
                                color: Colors.white,
                              ),
                            ),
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

        return SizedBox(
          height: side,
          child: Row(
            children: [
              SizedBox(
                width: items.isEmpty
                    ? 0
                    : items.length * (side + Sp.s) -
                          (items.length == maxPostMedia ? Sp.s : 0),
                child: ReorderableListView.builder(
                  scrollDirection: Axis.horizontal,
                  buildDefaultDragHandles: false,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: items.length,
                  onReorderStart: (_) => WpHaptics.play(WpHaptic.longPress),
                  onReorderItem: (from, to) {
                    WpHaptics.play(WpHaptic.select);
                    onReorder(from, to);
                  },
                  proxyDecorator: (child, _, a) => AnimatedBuilder(
                    animation: a,
                    builder: (_, ch) => Transform.scale(
                      scale: 1 + 0.08 * a.value,
                      child: Material(
                        color: Colors.transparent,
                        elevation: 6 * a.value,
                        child: ch,
                      ),
                    ),
                    child: child,
                  ),
                  itemBuilder: (context, i) =>
                      ReorderableDelayedDragStartListener(
                        key: ValueKey(items[i].path),
                        index: i,
                        child: tile(i),
                      ),
                ),
              ),
              for (var k = 0; k < preparing; k++)
                Padding(
                  padding: const EdgeInsets.only(right: Sp.s),
                  child: Container(
                    width: side,
                    height: side,
                    decoration: BoxDecoration(
                      color: c.surfaceAlt,
                      borderRadius: BorderRadius.circular(Rad.inner),
                    ),
                    child: Semantics(
                      label: 'Preparing video',
                      child: const Center(child: WpLoading(size: 26)),
                    ),
                  ),
                ),
              if (!full)
                SizedBox(
                  width: side,
                  height: side,
                  child: Semantics(
                    container: true,
                    button: true,
                    enabled: !full && onAdd != null,
                    label: full ? 'Full: five items' : 'Add photos or a video',
                    excludeSemantics: true,
                    onTap: full ? null : onAdd,
                    child: WpPress(
                      onTap: full ? null : onAdd,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(Rad.inner),
                          border: Border.all(
                            color: full ? c.contour : c.primary,
                            width: 1.5,
                          ),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              WpIcons.add,
                              size: 18,
                              color: full ? c.inkMuted : c.primary,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              full ? 'Full' : 'Add',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                color: full ? c.inkMuted : c.primary,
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
}

/// Choose one minute of a longer video: drag the window along the strip of pictures. Returns
/// the start in milliseconds, or null.
Future<int?> chooseMinute(BuildContext context, AppDeps deps, PickedVideo v) =>
    showWpSheet<int>(
      context,
      tall: true,
      builder: (_) => _MinuteSheet(deps: deps, video: v),
    );

class _MinuteSheet extends StatefulWidget {
  const _MinuteSheet({required this.deps, required this.video});
  final AppDeps deps;
  final PickedVideo video;
  @override
  State<_MinuteSheet> createState() => _MinuteSheetState();
}

class _MinuteSheetState extends State<_MinuteSheet> {
  List<Uint8List> _frames = const [];
  int _start = 0;
  static const _count = 10;

  int get _len => widget.video.durationMs;
  int get _window => math.min(maxVideoMs, _len);

  @override
  void initState() {
    super.initState();
    widget.deps.mediaNative
        .frames(widget.video.uri, 0, _len, count: _count, height: 120)
        .then((f) {
          if (mounted) setState(() => _frames = f);
        }, onError: (Object _) {});
  }

  Uint8List? get _preview {
    if (_frames.isEmpty) return null;
    final i = ((_start / _len) * (_frames.length - 1)).round().clamp(
      0,
      _frames.length - 1,
    );
    return _frames[i];
  }

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final t = Theme.of(context);
    final frac = _window / _len;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Choose one minute', style: t.textTheme.titleLarge),
            const SizedBox(height: Sp.m),
            AspectRatio(
              aspectRatio: 16 / 9,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(Rad.inner),
                child: _preview == null
                    ? ColoredBox(color: c.surfaceAlt)
                    : Image.memory(
                        _preview!,
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                      ),
              ),
            ),
            const SizedBox(height: Sp.m),
            LayoutBuilder(
              builder: (context, box) {
                final w = box.maxWidth;
                final winW = w * frac;
                final left =
                    (w - winW) *
                    (_len == _window ? 0 : _start / (_len - _window));
                return GestureDetector(
                  onHorizontalDragUpdate: (d) {
                    final max = _len - _window;
                    if (max <= 0) return;
                    final before = _start ~/ 10000;
                    setState(() {
                      _start = (_start + d.delta.dx / (w - winW) * max)
                          .round()
                          .clamp(0, max);
                    });
                    if (_start ~/ 10000 != before) {
                      WpHaptics.play(WpHaptic.select);
                    }
                  },
                  child: SizedBox(
                    height: 48,
                    child: Stack(
                      children: [
                        Positioned.fill(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Row(
                              children: [
                                for (final f in _frames)
                                  Expanded(
                                    child: Opacity(
                                      opacity: 0.55,
                                      child: Image.memory(
                                        f,
                                        fit: BoxFit.cover,
                                        height: 48,
                                      ),
                                    ),
                                  ),
                                if (_frames.isEmpty)
                                  Expanded(
                                    child: ColoredBox(color: c.surfaceAlt),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        Positioned(
                          left: left,
                          width: winW,
                          top: 0,
                          bottom: 0,
                          child: Semantics(
                            slider: true,
                            label: 'The minute to keep',
                            value:
                                '${clock(_start / 1000)} to ${clock((_start + _window) / 1000)}',
                            increasedValue: clock(
                              math.min(_len - _window, _start + 5000) / 1000,
                            ),
                            decreasedValue: clock(
                              math.max(0, _start - 5000) / 1000,
                            ),
                            onIncrease: () => setState(
                              () => _start = math.min(
                                _len - _window,
                                _start + 5000,
                              ),
                            ),
                            onDecrease: () => setState(
                              () => _start = math.max(0, _start - 5000),
                            ),
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                border: Border.all(color: c.primary, width: 3),
                                borderRadius: BorderRadius.circular(8),
                                color: const Color(0x1FFFFFFF),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
            const SizedBox(height: Sp.m),
            Text(
              '${clock(_start / 1000)} to ${clock((_start + _window) / 1000)}',
              textAlign: TextAlign.center,
              style: t.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w900,
              ),
            ),
            Text(
              'of ${clock(_len / 1000)}. Videos in posts are up to one minute; your video stays whole on your phone.',
              textAlign: TextAlign.center,
              style: t.textTheme.bodySmall,
            ),
            const SizedBox(height: Sp.l),
            WpButton.primary(
              haptic: WpHaptic.confirm,
              onPressed: () => Navigator.of(context).pop(_start),
              child: const Text('Use this minute'),
            ),
          ],
        ),
      ),
    );
  }
}
