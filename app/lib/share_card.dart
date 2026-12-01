import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'design/wp_controls.dart';
import 'design/wp_layout.dart';
import 'design/wp_palette.dart';

import 'package:flutter/rendering.dart';

import 'backend.dart';
import 'deps.dart';
import 'design/components.dart';
import 'format.dart';
import 'models.dart';
import 'post_media.dart';
import 'privacy_zones.dart';
import 'social_service.dart' show SharedActivity;
import 'share_actions.dart';
import 'share_layouts.dart';
import 'design/motion.dart';
import 'design/wp_press.dart';
import 'theme.dart';
import 'design/wp_icons.dart';
import 'sport_def.dart';
import 'workout.dart';

/// Make a picture of an activity to share. Everything on it is chosen here and nothing leaves
/// the phone until you pick an app in the system share sheet.
class ShareCardPage extends StatefulWidget {
  const ShareCardPage({
    super.key,
    required this.deps,
    required this.summary,
    this.id,
  });
  final AppDeps deps;
  final ActivitySummary summary;

  /// The saved activity, for exporting files. Without it the File choice explains why.
  final String? id;

  /// The big picture (the one shared), apart from the small layout drawings.
  static const previewKey = Key('share-preview');

  @override
  State<ShareCardPage> createState() => _ShareCardPageState();
}

class _ShareCardPageState extends State<ShareCardPage> {
  final _boundary = GlobalKey();
  bool _story = false;
  bool _dark = false;
  bool _showRoute = true;
  bool _hideEnds = true;

  /// The places could not be brought up to date for this picture: the route stays off it.
  bool _routeOff = false;

  /// The circles the picture is drawn with once it is shared: the public size, since a picture
  /// can go anywhere (second review: as for a post for Anyone).
  PlaceCircles? _shareCircles;
  bool _showPace = true;
  // Off by default: three numbers fit the picture; climb is there if you want it.
  bool _showElevation = false;
  bool _busy = false;
  String? _error;
  _Mode _mode = _Mode.picture;

  /// Behind the card: its own colour, a photo, or nothing (a see-through sticker to lay over a
  /// photo in another app).
  CardBackground _background = CardBackground.plain;
  String? _photo;
  ShareLayout _layout = ShareLayout.classic;

  ActivitySummary get _s => widget.summary;

  /// What names this activity for its places; without an id nothing of the route is drawn.
  String get _item => widget.id ?? '';
  bool get _known => _item.isNotEmpty && widget.deps.privacy.isReadyFor(_item, _s.track);

  @override
  void initState() {
    super.initState();
    // The route is drawn only once your privacy zones and its start and end moves are known
    // (fail closed).
    if (_item.isNotEmpty && !_known) {
      widget.deps.privacy.readyFor(_item, _s.track).then((_) {
        if (mounted) setState(() {});
      });
    }
  }

  /// This activity's own photos, kept on this phone.
  List<LocalMedia> get _ownPhotos {
    final id = widget.id;
    if (id == null) return const [];
    return [
      for (final m in widget.deps.extras.of(id).media)
        if (m.kind == MediaKind.photo) m,
    ];
  }

  Future<void> _usePhoto(String path) async {
    // Loaded before it is drawn, so the shared picture never has an empty background.
    await precacheImage(FileImage(File(path)), context);
    if (mounted) {
      setState(() {
        _photo = path;
        _background = CardBackground.photo;
      });
    }
  }

  Future<void> _choosePhoto() async {
    try {
      final picked = await widget.deps.mediaNative.pick(
        max: 1,
        photosOnly: true,
      );
      if (picked.photos.isNotEmpty) await _usePhoto(picked.photos.first.path);
      if (picked.problems.isNotEmpty && mounted) {
        setState(() => _error = picked.problems.first);
      }
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<Uint8List> _render() async {
    final b =
        _boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await b.toImage(pixelRatio: 3);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw BackendError('Could not make the picture');
    return data.buffer.asUint8List();
  }

  Future<void> _export(String format) async {
    final id = widget.id;
    if (id == null) return;
    try {
      await showShareActivityFile(context, widget.deps.backend, id, format);
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _share() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    if (_hideEnds && _s.track.length >= 2) {
      // The route is drawn only once the places are up to date and its circles are backed up,
      // as for a post (review M6); asked for again after that run, which reloads them. If that
      // cannot be done, the route stays off.
      final c = _item.isEmpty
          ? null
          : await widget.deps.privacy.circlesToShare(
              _item,
              _s.track,
              use: 'public',
              minM: SharedActivity.hiddenEnds,
            );
      final ok = c != null;
      if (!mounted) return;
      setState(() {
        _shareCircles = c;
        _routeOff = !ok;
        if (!ok) {
          _error = widget.deps.privacy.sharePaused('the route is left off this picture');
        }
      });
      await WidgetsBinding.instance.endOfFrame;
    }
    try {
      final png = await _render();
      if (!mounted) return;
      await showSharePicture(context, widget.deps.backend, png, _s.name);
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final s = _s;
    // Hidden: your privacy zones and the start and end, as in posts.
    final pieces = _hideEnds
        ? (_routeOff
              ? const <List<(double, double)>>[]
              : _shareCircles != null
              ? privateRoute(s.track, circles: _shareCircles)
              : _known
              ? widget.deps.privacy.apply(s.track, _item)
              : const <List<(double, double)>>[])
        : (s.track.length > 1 ? [s.track] : const <List<(double, double)>>[]);
    final track = [for (final p in pieces) ...p];
    final routeAvailable = s.track.length >= 2;
    return ListenableBuilder(
      listenable: widget.deps.settings,
      builder: (context, _) => WpPage(
        title: 'Share',
        bottom: _mode == _Mode.picture
            ? SizedBox(
                width: double.infinity,
                height: 56,
                child: WpButton.primary(
                  onPressed: _busy ? null : _share,
                  child: Text(_busy ? 'Preparing...' : 'Share'),
                ),
              )
            : null,
        children: [
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: _story ? 220 : 340),
              child: AspectRatio(
                aspectRatio: _story ? 9 / 16 : 1,
                child: Container(
                  // Drawn on top, so the picture does not hide its own outline.
                  foregroundDecoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(Rad.card),
                    border: Border.all(color: context.wp.contour),
                  ),
                  // A see-through sticker is previewed on a dark ground, as it will often be used.
                  decoration: BoxDecoration(
                    color: _background == CardBackground.clear
                        ? const Color(0xFF3A403C)
                        : null,
                    borderRadius: BorderRadius.circular(Rad.card),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(Rad.card),
                    child: FittedBox(
                      fit: BoxFit.contain,
                      child: RepaintBoundary(
                        key: _boundary,
                        child: SizedBox(
                          width: 360,
                          height: _story ? 640 : 360,
                          child: _CardArt(
                            key: ShareCardPage.previewKey,
                            layout: _layout,
                            summary: s,
                            accent: widget.deps.settings.accent,
                            imperial: widget.deps.settings.imperial,
                            dark: _dark,
                            track: _showRoute ? track : const [],
                            pieces: _showRoute ? pieces : const [],
                            showPace: _showPace,
                            showElevation: _showElevation,
                            background:
                                _photo == null &&
                                    _background == CardBackground.photo
                                ? CardBackground.plain
                                : _background,
                            photo: _photo,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (_showRoute &&
              _hideEnds &&
              routeAvailable &&
              track.length < 2) ...[
            const SizedBox(height: Sp.s),
            Text(
              'Nothing of this route is left once your privacy zones and its start and end are hidden.',
              textAlign: TextAlign.center,
              style: t.textTheme.bodySmall,
            ),
          ],
          const SizedBox(height: Sp.l),
          WpSegmented<_Mode>(
            segments: const [
              WpSegment(_Mode.picture, 'Picture'),
              WpSegment(_Mode.link, 'Link'),
              WpSegment(_Mode.file, 'File'),
            ],
            selected: _mode,
            onChanged: (v) => setState(() {
              _mode = v;
              _error = null;
            }),
          ),
          const SizedBox(height: Sp.l),
          ...switch (_mode) {
            _Mode.picture => [
              _LayoutStrip(
                selected: _layout,
                onChanged: (l) => setState(() => _layout = l),
                draw: (l) => _CardArt(
                  layout: l,
                  summary: s,
                  accent: widget.deps.settings.accent,
                  imperial: widget.deps.settings.imperial,
                  dark: _dark,
                  track: _showRoute ? track : const [],
                  pieces: _showRoute ? pieces : const [],
                  showPace: _showPace,
                  showElevation: _showElevation,
                  background:
                      _photo == null && _background == CardBackground.photo
                      ? CardBackground.plain
                      : _background,
                  photo: _photo,
                ),
              ),
              const SizedBox(height: Sp.m),
              WpSegmented<CardBackground>(
                segments: const [
                  WpSegment(CardBackground.plain, 'Plain'),
                  WpSegment(CardBackground.photo, 'Photo'),
                  WpSegment(CardBackground.clear, 'Clear'),
                ],
                selected: _background,
                onChanged: (v) {
                  setState(() {
                    _background = v;
                    _error = null;
                  });
                  final own = _ownPhotos;
                  if (v == CardBackground.photo && _photo == null) {
                    if (own.isNotEmpty) {
                      _usePhoto(own.first.path);
                    } else {
                      _choosePhoto();
                    }
                  }
                },
              ),
              const SizedBox(height: Sp.s),
              if (_background == CardBackground.photo) ...[
                SizedBox(
                  height: 64,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      for (final m in _ownPhotos)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: Semantics(
                            button: true,
                            selected: _photo == m.path,
                            label: 'Use this photo',
                            child: GestureDetector(
                              onTap: () => _usePhoto(m.path),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(Rad.inner),
                                child: Container(
                                  foregroundDecoration: _photo == m.path
                                      ? BoxDecoration(
                                          borderRadius: BorderRadius.circular(
                                            Rad.inner,
                                          ),
                                          border: Border.all(
                                            color: context.wp.primary,
                                            width: 3,
                                          ),
                                        )
                                      : null,
                                  child: Image.file(
                                    File(m.path),
                                    width: 64,
                                    height: 64,
                                    fit: BoxFit.cover,
                                    cacheWidth: 192,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      Center(
                        child: WpButton.secondaryIcon(
                          onPressed: _choosePhoto,
                          icon: const Icon(WpIcons.photo),
                          label: Text(
                            _ownPhotos.isEmpty ? 'Choose a photo' : 'Another',
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: Sp.s),
              ],
              if (_background == CardBackground.clear) ...[
                Text(
                  'A see-through picture of the route and numbers, to lay over your own photo or video in another app.',
                  style: t.textTheme.bodySmall,
                ),
                const SizedBox(height: Sp.s),
              ],
              const SizedBox(height: Sp.s),
              WpGroup([
                WpGroupSwitch(
                  'Show route',
                  value: _showRoute && routeAvailable,
                  onChanged: routeAvailable
                      ? (v) => setState(() => _showRoute = v)
                      : null,
                ),
                WpGroupSwitch(
                  'Hide privacy zones, start and end',
                  subtitle: 'Keeps places like your home off the picture',
                  value: _hideEnds,
                  onChanged: (_showRoute && routeAvailable)
                      ? (v) => setState(() => _hideEnds = v)
                      : null,
                ),
                if (!s.manual)
                  WpGroupSwitch(
                    s.usesPace ? 'Show pace' : 'Show speed',
                    value: _showPace,
                    onChanged: (v) => setState(() => _showPace = v),
                  ),
                WpGroupSwitch(
                  'Story size',
                  value: _story,
                  onChanged: (v) => setState(() => _story = v),
                ),
              ]),
              const SizedBox(height: Sp.m),
              WpGroup([
                if (!s.manual)
                  WpGroupSwitch(
                    'Show climb',
                    value: _showElevation,
                    onChanged: (v) => setState(() => _showElevation = v),
                  ),
                if (_background == CardBackground.plain)
                  WpGroupSwitch(
                    'Dark picture',
                    value: _dark,
                    onChanged: (v) => setState(() => _dark = v),
                  ),
              ]),
              const SizedBox(height: Sp.m),
              Text(
                'Anyone you send the picture to can see what is on it. Nothing is uploaded by Waypoint.',
                style: t.textTheme.bodySmall,
              ),
            ],
            _Mode.link => [
              const EmptyState(
                'Waypoint has no public links to activities: a link would need a copy anyone can open, and your activities stay locked. Send a picture or a file instead, or share it to your followers from the activity.',
                icon: WpIcons.unlink,
              ),
            ],
            _Mode.file => [
              if (widget.id == null)
                const EmptyState(
                  'Save the activity first, then you can export it as a file.',
                )
              else ...[
                WpGroup([
                  WpGroupRow(
                    'GPX file',
                    value: 'Most apps',
                    onTap: () => _export('gpx'),
                  ),
                  WpGroupRow(
                    'TCX file',
                    value: 'Garmin, older apps',
                    onTap: () => _export('tcx'),
                  ),
                  WpGroupRow(
                    'FIT file',
                    value: 'Watches',
                    onTap: () => _export('fit'),
                  ),
                ]),
                const SizedBox(height: Sp.m),
                Text(
                  'Files are not encrypted. Anyone you send them to can read them, including the full route.',
                  style: t.textTheme.bodySmall,
                ),
              ],
            ],
          },
          if (_error != null) ...[
            const SizedBox(height: Sp.s),
            Text(_error!, style: TextStyle(color: context.wp.danger)),
          ],
        ],
      ),
    );
  }
}

/// The card itself, drawn at 360 logical pixels wide so it looks the same at any phone size.
class _CardArt extends StatelessWidget {
  const _CardArt({
    super.key,
    this.layout = ShareLayout.classic,
    required this.summary,
    this.accent = WpAccent.moss,
    required this.imperial,
    required this.dark,
    required this.track,
    this.pieces = const [],
    required this.showPace,
    required this.showElevation,
    this.background = CardBackground.plain,
    this.photo,
  });
  final ShareLayout layout;
  final ActivitySummary summary;

  /// The colour the person chose (Appearance), for the plain card and its route.
  final WpAccent accent;
  final bool imperial;
  final bool dark;
  final List<(double, double)> track;
  final List<List<(double, double)>> pieces;
  final bool showPace;
  final bool showElevation;
  final CardBackground background;
  final String? photo;

  /// The numbers shown, as (label, value, unit).
  List<(String, String, String?)> _numbers() {
    final s = summary;
    // Distance only where the sport measures it (not a gym or a court).
    final hasDistance =
        sportByKey(s.sport).showsDistance && (!s.manual || s.distanceM > 0);
    return [
      if (hasDistance)
        (
          'Distance',
          distance(s.distanceM, imperial).split(' ').first,
          distanceUnit(imperial),
        ),
      ('Time', clock(s.movingS > 0 ? s.movingS : s.elapsedS), null),
      if (hasDistance && !s.manual && showPace)
        s.usesPace
            ? (
                'Pace',
                pace(
                  s.distanceM,
                  s.movingS,
                  imperial,
                ).replaceAll(RegExp(r' /.*'), ''),
                '/${distanceUnit(imperial)}',
              )
            : (
                'Speed',
                speed(s.distanceM, s.movingS, imperial).split(' ').first,
                imperial ? 'mph' : 'km/h',
              ),
      if (!s.manual && showElevation && sportByKey(s.sport).climb)
        (
          'Climb',
          elevation(s.elevationGainM, imperial).split(' ').first,
          imperial ? 'ft' : 'm',
        ),
      if (s.workout != null && s.setsDone > 0) ...[
        ('Sets', '${s.setsDone}', null),
        if (s.volumeKg > 0)
          ('Volume', weightNumber(s.volumeKg, imperial), weightUnit(imperial)),
      ],
      if (!hasDistance && s.avgHr != null)
        ('Avg heart rate', '${s.avgHr!.round()}', 'bpm'),
    ];
  }

  /// [items] two at a time (the last pair may hold one).
  static List<List<Widget>> _pairs(List<Widget> items) => [
    for (var i = 0; i < items.length; i += 2)
      items.sublist(i, math.min(i + 2, items.length)),
  ];

  /// Over a photo or on nothing: white words and a white route, each with a soft shadow so they
  /// read on light and dark photos alike.
  Widget _overPhoto(BuildContext context) {
    final s = summary;
    final d = DateTime.fromMillisecondsSinceEpoch(s.startMs);
    const white = Color(0xFFFFFFFF);
    const shade = [Shadow(color: Color(0x99000000), blurRadius: 6)];
    final hasPhoto = background == CardBackground.photo && photo != null;
    final content = Padding(
      padding: const EdgeInsets.all(Sp.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // The sport, in the icon style the person chose (Appearance).
              Icon(
                sportIcon(s.sport),
                color: white,
                size: 26,
                shadows: shade,
                semanticLabel: sportLabelForKey(s.sport),
              ),
              const SizedBox(width: Sp.s),
              Expanded(
                child: Text(
                  s.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: white,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    shadows: shade,
                  ),
                ),
              ),
            ],
          ),
          Text(
            '${sportLabelForKey(s.sport)}   ${monthName(d.month)} ${d.day}, ${d.year}',
            style: const TextStyle(color: white, fontSize: 13, shadows: shade),
          ),
          const SizedBox(height: Sp.l),
          Expanded(
            child: track.length >= 2
                ? CustomPaint(
                    painter: RouteOutlinePainter(
                      pieces.isEmpty ? [track] : pieces,
                    ),
                    size: Size.infinite,
                  )
                : const SizedBox.shrink(),
          ),
          const SizedBox(height: Sp.l),
          // On a photo, the numbers sit on a dark band so they read on any picture.
          Container(
            padding: hasPhoto
                ? const EdgeInsets.symmetric(horizontal: 12, vertical: 10)
                : EdgeInsets.zero,
            decoration: hasPhoto
                ? BoxDecoration(
                    color: const Color(0x8C000000),
                    borderRadius: BorderRadius.circular(16),
                  )
                : null,
            child: Row(
              children: [
                for (final (label, value, unit) in _numbers())
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          label,
                          style: const TextStyle(
                            color: white,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            shadows: shade,
                          ),
                        ),
                        Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(text: value),
                              if (unit != null)
                                TextSpan(
                                  text: ' $unit',
                                  style: const TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                            ],
                          ),
                          maxLines: 1,
                          style: const TextStyle(
                            color: white,
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            fontFeatures: [ui.FontFeature.tabularFigures()],
                            shadows: shade,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: Sp.m),
          const Text(
            'Waypoint',
            style: TextStyle(
              color: white,
              fontSize: 13,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.6,
              shadows: shade,
            ),
          ),
        ],
      ),
    );
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.noScaling),
      child: hasPhoto
          ? Stack(
              fit: StackFit.expand,
              children: [
                Image.file(File(photo!), fit: BoxFit.cover, cacheWidth: 1080),
                content,
              ],
            )
          : content,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (layout != ShareLayout.classic) {
      return ShareLayoutArt(
        layout: layout,
        summary: summary,
        numbers: _numbers(),
        accent: accent,
        dark: dark,
        track: track,
        pieces: pieces,
        background: background.name,
        photo: photo,
        route: () => CustomPaint(
          painter: RouteOutlinePainter(pieces.isEmpty ? [track] : pieces),
          size: Size.infinite,
        ),
      );
    }
    if (background != CardBackground.plain) return _overPhoto(context);
    final colors = WaypointColors.of(
      accent,
      dark ? Brightness.dark : Brightness.light,
    );
    final theme = buildTheme(colors, dark ? Brightness.dark : Brightness.light);
    final s = summary;
    final hasDistance =
        sportByKey(s.sport).showsDistance && (!s.manual || s.distanceM > 0);
    final d = DateTime.fromMillisecondsSinceEpoch(s.startMs);
    // The card is a picture: it must look the same whatever text size the phone uses.
    return MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.noScaling),
      child: Theme(
        data: theme,
        child: Builder(
          builder: (context) {
            final c = context.wp;
            List<Widget> tiles(double valueSize) => [
              if (hasDistance)
                Expanded(
                  child: StatTile(
                    'Distance',
                    distance(s.distanceM, imperial).split(' ').first,
                    unit: distanceUnit(imperial),
                    valueSize: valueSize,
                  ),
                ),
              Expanded(
                child: StatTile(
                  'Time',
                  clock(s.movingS > 0 ? s.movingS : s.elapsedS),
                  valueSize: valueSize,
                ),
              ),
              if (hasDistance && !s.manual && showPace)
                Expanded(
                  child: s.usesPace
                      ? StatTile(
                          'Pace',
                          pace(
                            s.distanceM,
                            s.movingS,
                            imperial,
                          ).replaceAll(RegExp(r' /.*'), ''),
                          unit: '/${distanceUnit(imperial)}',
                          valueSize: valueSize,
                        )
                      : StatTile(
                          'Speed',
                          speed(
                            s.distanceM,
                            s.movingS,
                            imperial,
                          ).split(' ').first,
                          unit: imperial ? 'mph' : 'km/h',
                          valueSize: valueSize,
                        ),
                ),
              if (!s.manual && showElevation && sportByKey(s.sport).climb)
                Expanded(
                  child: StatTile(
                    'Climb',
                    elevation(s.elevationGainM, imperial).split(' ').first,
                    unit: imperial ? 'ft' : 'm',
                    valueSize: valueSize,
                  ),
                ),
              if (s.workout != null && s.setsDone > 0) ...[
                Expanded(
                  child: StatTile(
                    'Sets',
                    '${s.setsDone}',
                    valueSize: valueSize,
                  ),
                ),
                if (s.volumeKg > 0)
                  Expanded(
                    child: StatTile(
                      'Volume',
                      weightNumber(s.volumeKg, imperial),
                      unit: weightUnit(imperial),
                      valueSize: valueSize,
                    ),
                  ),
              ],
              if (!hasDistance && s.avgHr != null)
                Expanded(
                  child: StatTile(
                    'Avg heart rate',
                    '${s.avgHr!.round()}',
                    unit: 'bpm',
                    valueSize: valueSize,
                  ),
                ),
            ];
            // A strength workout shows its exercises where a route would be (plan section 5).
            final lines = s.workout == null
                ? const <(String, String)>[]
                : workoutLines(s.workout!, imperial);
            return Container(
              color: c.surface,
              padding: const EdgeInsets.all(Sp.xl),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      SportBadge(s.sport, size: 44),
                      const SizedBox(width: Sp.m),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              s.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: c.ink,
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              '${sportLabelForKey(s.sport)}   ${monthName(d.month)} ${d.day}, ${d.year}',
                              style: TextStyle(color: c.inkMuted, fontSize: 13),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: Sp.l),
                  if (track.length >= 2) ...[
                    Expanded(
                      child: TrackThumb(
                        track,
                        height: double.infinity,
                        segments: pieces,
                      ),
                    ),
                    const SizedBox(height: Sp.l),
                    Row(children: tiles(22)),
                  ] else if (lines.isNotEmpty) ...[
                    // Four at most, so every layout (square and story) has room for them and
                    // the numbers below.
                    for (final (name, detail) in lines.take(4))
                      Padding(
                        padding: const EdgeInsets.only(bottom: Sp.s),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: c.ink,
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              detail,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: c.inkMuted,
                                fontSize: 14,
                                fontFeatures: wpTabular,
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (lines.length > 4)
                      Text(
                        'and ${lines.length - 4} more',
                        style: TextStyle(color: c.inkMuted, fontSize: 15),
                      ),
                    const Spacer(),
                    Row(children: tiles(22)),
                  ] else ...[
                    // No route on the card: the numbers fill the middle, two to a row, rather
                    // than leaving an empty space where the route would be.
                    const Spacer(),
                    for (final pair in _pairs(tiles(40)))
                      Padding(
                        padding: const EdgeInsets.only(bottom: Sp.l),
                        child: Row(
                          children: [
                            ...pair,
                            if (pair.length == 1) const Spacer(),
                          ],
                        ),
                      ),
                    const Spacer(),
                  ],
                  const SizedBox(height: Sp.m),
                  Text(
                    'Waypoint',
                    style: TextStyle(
                      color: c.ink,
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.6,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

enum _Mode { picture, link, file }

/// The layouts side by side, each a small live drawing of this activity, the chosen one ringed.
class _LayoutStrip extends StatelessWidget {
  const _LayoutStrip({
    required this.selected,
    required this.onChanged,
    required this.draw,
  });
  final ShareLayout selected;
  final ValueChanged<ShareLayout> onChanged;
  final Widget Function(ShareLayout) draw;

  static const _size = 76.0;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final l in ShareLayout.values)
            Padding(
              padding: const EdgeInsets.only(right: Sp.s),
              child: Semantics(
                button: true,
                selected: l == selected,
                label: '${l.label} layout',
                excludeSemantics: true,
                onTap: l == selected ? null : () => onChanged(l),
                child: WpPress(
                  scale: 0.94,
                  onTap: () {
                    if (l != selected) onChanged(l);
                  },
                  child: Column(
                    children: [
                      AnimatedContainer(
                        duration: WpMotion.of(
                          context,
                          const Duration(milliseconds: 180),
                        ),
                        width: _size,
                        height: _size,
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(Rad.inner + 3),
                          border: Border.all(
                            color: l == selected ? c.primary : c.contour,
                            width: l == selected ? 3 : 1,
                          ),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(Rad.inner - 2),
                          child: ColoredBox(
                            // A see-through layout is shown on a dark ground, as in the preview.
                            color: const Color(0xFF3A403C),
                            child: FittedBox(
                              child: SizedBox(
                                width: 360,
                                height: 360,
                                child: IgnorePointer(child: draw(l)),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        l.label,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: l == selected
                              ? FontWeight.w800
                              : FontWeight.w600,
                          color: l == selected ? c.ink : c.inkMuted,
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

/// What is behind a share picture.
enum CardBackground { plain, photo, clear }

/// A route drawn as a white line with a dark edge, fitted into the space it is given, north up.
class RouteOutlinePainter extends CustomPainter {
  RouteOutlinePainter(this.pieces);
  final List<List<(double, double)>> pieces;

  @override
  void paint(Canvas canvas, Size size) {
    final all = [for (final p in pieces) ...p];
    if (all.length < 2 || size.isEmpty) return;
    var minLat = all.first.$1, maxLat = minLat;
    var minLon = all.first.$2, maxLon = minLon;
    for (final (la, lo) in all) {
      minLat = math.min(minLat, la);
      maxLat = math.max(maxLat, la);
      minLon = math.min(minLon, lo);
      maxLon = math.max(maxLon, lo);
    }
    // Longitude shrinks away from the equator: scale it so the shape is true.
    final k = math.cos((minLat + maxLat) / 2 * math.pi / 180);
    final w = math.max((maxLon - minLon) * k, 1e-9);
    final h = math.max(maxLat - minLat, 1e-9);
    const pad = 10.0;
    final scale = math.min(
      (size.width - 2 * pad) / w,
      (size.height - 2 * pad) / h,
    );
    final ox = (size.width - w * scale) / 2;
    final oy = (size.height - h * scale) / 2;
    Offset at((double, double) p) =>
        Offset(ox + (p.$2 - minLon) * k * scale, oy + (maxLat - p.$1) * scale);
    final casing = Paint()
      ..color = const Color(0x8C000000)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final line = Paint()
      ..color = const Color(0xFFFFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (final piece in pieces) {
      if (piece.length < 2) continue;
      final path = Path()..moveTo(at(piece.first).dx, at(piece.first).dy);
      for (final p in piece.skip(1)) {
        final o = at(p);
        path.lineTo(o.dx, o.dy);
      }
      canvas.drawPath(path, casing);
      canvas.drawPath(path, line);
    }
  }

  @override
  bool shouldRepaint(RouteOutlinePainter old) => !identical(old.pieces, pieces);
}
