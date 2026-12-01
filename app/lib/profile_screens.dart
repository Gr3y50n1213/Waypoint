import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import 'backend.dart';
import 'deps.dart';
import 'sensitive_gate.dart';
import 'safety_sheets.dart';
import 'design/wp_loading.dart';
import 'social_screens.dart' show PostPage, audienceIcon, postFacts;
import 'social_service.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'design/wp_profile.dart';
import 'design/wp_qr.dart';
import 'device_screens.dart';
import 'diagnostics.dart';
import 'feed_screen.dart' show FeedActivityCard;
import 'format.dart';
import 'models.dart';
import 'photo_crop_page.dart';
import 'medals_screens.dart';
import 'profile_service.dart';
import 'record_cards.dart' show StreakCard;
import 'share_actions.dart';
import 'streak.dart';
import 'streak_sheet.dart';
import 'design/wp_press.dart';
import 'theme.dart';
import 'design/wp_icons.dart';
import 'sport_def.dart';

void _message(BuildContext context, String m) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(m)));

void _open(BuildContext context, Widget page) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

Pill _visibilityPill(bool isPublic) => isPublic
    ? const Pill('Public', icon: WpIcons.public)
    : const Pill('Private', icon: WpIcons.lock);

/// Loads a photo for [person] once and shows it through [builder].
class _PhotoLoad extends StatefulWidget {
  const _PhotoLoad({required this.future, required this.builder});
  final Future<Uint8List?> Function() future;
  final Widget Function(Uint8List? photo) builder;

  @override
  State<_PhotoLoad> createState() => _PhotoLoadState();
}

class _PhotoLoadState extends State<_PhotoLoad> {
  Uint8List? _photo;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final p = await widget.future();
      if (mounted) setState(() => _photo = p);
    } on ProfileException catch (e) {
      // A picture that will not load leaves the initials and the pattern, which is complete.
      AppLog.add('profile photo', e);
    }
  }

  @override
  Widget build(BuildContext context) => widget.builder(_photo);
}

// ---------------------------------------------------------------------------------------------
// Your profile: the top of the You tab
// ---------------------------------------------------------------------------------------------

/// The signed-in person's profile at the top of the You tab, as on the approved screen: picture,
/// name and handle, bio, the sports they do, tonal counts, Edit profile and Share, and the streak.
/// Shows nothing until the profile has been read.
class ProfileSection extends StatefulWidget {
  const ProfileSection({super.key, required this.deps, this.items});
  final AppDeps deps;

  /// Your activities, for the Activities count, your sports and the streak.
  final List<LogItem>? items;

  @override
  State<ProfileSection> createState() => _ProfileSectionState();
}

/// The gap between the tiles of the You header (sports and counts), one grid for both rows.
const double _gap = 6;

class _ProfileSectionState extends State<ProfileSection> {
  Uint8List? _avatar;
  Uint8List? _cover;
  String? _error;

  ProfileService get _p => widget.deps.profile;

  @override
  void initState() {
    super.initState();
    _p.addListener(_photos);
    widget.deps.settings.addListener(_settingsChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    _p.removeListener(_photos);
    widget.deps.settings.removeListener(_settingsChanged);
    super.dispose();
  }

  void _settingsChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    try {
      await _p.refresh();
      if (mounted) setState(() => _error = null);
    } on ProfileException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _photos() async {
    final avatar = await _p.myPhoto(PhotoKind.avatar);
    final cover = await _p.myPhoto(PhotoKind.cover);
    if (!mounted) return;
    setState(() {
      _avatar = avatar;
      _cover = cover;
    });
  }

  /// Your picture and name; with a cover, the cover as a slim band above them and the picture
  /// over its lower edge, as others see your profile (ADR 0014, decision 46).
  Widget _top(MyProfile me, Widget name) {
    const size = 88.0;
    final cover = _cover;
    final avatar = WpAvatar(
      name: me.shownName,
      photo: _avatar,
      size: size,
      own: true,
      ring: cover != null,
    );
    if (cover == null) {
      return Row(
        children: [
          avatar,
          const SizedBox(width: Sp.l),
          Expanded(child: name),
        ],
      );
    }
    return LayoutBuilder(
      builder: (context, box) {
        // A slim band: a quarter as tall as it is wide, but never taller than 140.
        final band = (box.maxWidth / 4).clamp(72.0, 140.0);
        const over = size * 0.45;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: band,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(
                      WpProfileHeader.coverRadius,
                    ),
                    child: WpCover(photo: cover, aspect: box.maxWidth / band),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(
                    left: Sp.m + size + Sp.m,
                    top: Sp.s,
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: size - over),
                    child: name,
                  ),
                ),
              ],
            ),
            Positioned(left: Sp.m, top: band - over, child: avatar),
          ],
        );
      },
    );
  }

  /// The sports you chose in Edit profile, else the three done most, by number of activities.
  List<String> _sports(List<LogItem> items) {
    final chosen = widget.deps.settings.profileSports;
    if (chosen != null && chosen.isNotEmpty) return chosen;
    return topSports(items);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final me = _p.mine;
    if (me == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: Sp.l),
        child: _error != null
            ? NoticeBanner(_error!)
            : const Center(child: WpSpinner()),
      );
    }
    final items = widget.items ?? const <LogItem>[];
    final sports = _sports(items);
    Widget tile(
      String value,
      String label,
      VoidCallback onTap, {
      bool on = false,
    }) => Expanded(
      child: Semantics(
        button: true,
        label: '$value $label',
        excludeSemantics: true,
        onTap: onTap,
        child: WpPress(
          scale: 0.96,
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
            decoration: BoxDecoration(
              color: on ? c.selected : c.surface,
              borderRadius: BorderRadius.circular(Rad.field + 6),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 28,
                    fontWeight: FontWeight.w800,
                    color: on ? c.onSelected : c.ink,
                  ),
                ),
                const SizedBox(height: 2),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 15,
                      color: on ? c.onSelected : c.inkMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _top(
          me,
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                me.shownName,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 30,
                  height: 1.1,
                  fontWeight: FontWeight.w800,
                  color: c.ink,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '@${me.username}',
                style: t.textTheme.bodyLarge?.copyWith(color: c.inkMuted),
              ),
            ],
          ),
        ),
        if (me.bio.isNotEmpty) ...[
          const SizedBox(height: Sp.m),
          Text(me.bio, style: t.textTheme.bodyLarge?.copyWith(fontSize: 18)),
        ],
        const SizedBox(height: Sp.m),
        Row(
          children: [
            _visibilityPill(me.isPublic),
            const SizedBox(width: Sp.s),
            Flexible(
              child: Text(
                me.findable ? 'Findable by name' : 'Not findable by name',
                style: t.textTheme.bodySmall,
              ),
            ),
          ],
        ),
        if (sports.isNotEmpty) ...[
          const SizedBox(height: Sp.m),
          // The same three columns and gap as the tiles below, so each sport sits right above
          // one (more than three wrap onto another row of the same grid).
          for (var row = 0; row < sports.length; row += 3) ...[
            if (row > 0) const SizedBox(height: _gap),
            Row(
              children: [
                for (var i = row; i < row + 3; i++) ...[
                  if (i > row) const SizedBox(width: _gap),
                  Expanded(
                    child: i < sports.length
                        ? Container(
                            height: 46,
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            decoration: BoxDecoration(
                              color: c.selected,
                              borderRadius: BorderRadius.circular(Rad.pill),
                            ),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    sportIcon(sports[i]),
                                    size: 22,
                                    color: c.onSelected,
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    sportLabelForKey(sports[i]),
                                    maxLines: 1,
                                    style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w700,
                                      color: c.onSelected,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : const SizedBox(),
                  ),
                ],
              ],
            ),
          ],
        ],
        const SizedBox(height: Sp.m),
        Row(
          children: [
            tile(
              '${me.followers}',
              'Followers',
              () => _open(
                context,
                PeoplePage(deps: widget.deps, kind: PeopleKind.followers),
              ),
            ),
            const SizedBox(width: _gap),
            tile(
              '${me.following}',
              'Following',
              () => _open(
                context,
                PeoplePage(deps: widget.deps, kind: PeopleKind.following),
              ),
            ),
            const SizedBox(width: _gap),
            if (me.requests > 0)
              tile(
                '${me.requests}',
                'Requests',
                () => _open(
                  context,
                  PeoplePage(deps: widget.deps, kind: PeopleKind.requests),
                ),
                on: true,
              )
            else
              tile(
                '${items.length}',
                'Activities',
                () => widget.deps.openTab?.call('log'),
              ),
          ],
        ),
        const SizedBox(height: Sp.m),
        Row(
          children: [
            Expanded(
              child: WpButton.secondary(
                onPressed: () =>
                    _open(context, EditProfilePage(deps: widget.deps)),
                child: Text(
                  'Edit profile',
                  style: TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                    color: c.primary,
                  ),
                ),
              ),
            ),
            const SizedBox(width: Sp.s),
            Expanded(
              child: WpButton.secondaryIcon(
                onPressed: () =>
                    _open(context, ShareProfilePage(deps: widget.deps)),
                icon: Icon(WpIcons.share, color: c.primary),
                label: Text(
                  'Share',
                  style: TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                    color: c.primary,
                  ),
                ),
              ),
            ),
          ],
        ),
        if (items.isNotEmpty) ...[
          const SizedBox(height: Sp.m),
          ListenableBuilder(
            listenable: widget.deps.settings,
            builder: (context, _) => StreakCard(
              info: StreakInfo.of(
                items,
                DateTime.now(),
                widget.deps.settings.streakTarget,
              ),
              seen: widget.deps.settings.streakSeen,
              onShown: (n) => widget.deps.settings.streakSeen = n,
              onTap: () => showStreakSheet(
                context,
                settings: widget.deps.settings,
                info: () => StreakInfo.of(
                  items,
                  DateTime.now(),
                  widget.deps.settings.streakTarget,
                ),
                onShare: (png) => showSharePicture(
                  context,
                  widget.deps.backend,
                  png,
                  'Streak',
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Stats: computed here, from your own log
// ---------------------------------------------------------------------------------------------

/// Pure numbers behind the Stats tab, so they can be tested without a screen.
class OwnStatsData {
  OwnStatsData({
    required this.days,
    required this.weekDistanceM,
    required this.weekCount,
    required this.split,
  });

  /// Distance in metres for each of the last seven days, oldest first, and the weekday of each
  /// (1 = Monday .. 7 = Sunday).
  final List<({int weekday, double metres})> days;
  final double weekDistanceM;
  final int weekCount;

  /// Share of activities per sport this year, most first.
  final List<({String sport, double share})> split;

  /// The sport with the most activities (for records), or null with none.
  String? get mostDone => split.isEmpty ? null : split.first.sport;

  static OwnStatsData from(List<LogItem> items, DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    final days = <({int weekday, double metres})>[];
    var weekCount = 0;
    var weekDistance = 0.0;
    for (var back = 6; back >= 0; back--) {
      final day = DateTime(today.year, today.month, today.day - back);
      final next = DateTime(day.year, day.month, day.day + 1);
      var m = 0.0;
      for (final i in items) {
        final at = DateTime.fromMillisecondsSinceEpoch(i.summary.startMs);
        if (!at.isBefore(day) && at.isBefore(next)) {
          m += i.summary.distanceM;
          weekCount++;
        }
      }
      weekDistance += m;
      days.add((weekday: day.weekday, metres: m));
    }
    final thisYear = items
        .where(
          (i) =>
              DateTime.fromMillisecondsSinceEpoch(i.summary.startMs).year ==
              now.year,
        )
        .toList();
    final counts = <String, int>{};
    for (final i in thisYear) {
      counts[i.summary.sport] = (counts[i.summary.sport] ?? 0) + 1;
    }
    final split = [
      for (final e in counts.entries)
        (sport: e.key, share: e.value / thisYear.length),
    ]..sort((a, b) => b.share.compareTo(a.share));
    return OwnStatsData(
      days: days,
      weekDistanceM: weekDistance,
      weekCount: weekCount,
      split: split,
    );
  }
}

class OwnStats extends StatefulWidget {
  const OwnStats({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<OwnStats> createState() => _OwnStatsState();
}

class _OwnStatsState extends State<OwnStats> {
  OwnStatsData? _data;
  List<PersonalRecord> _records = const [];
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final items = await widget.deps.backend.list();
      final data = OwnStatsData.from(items, DateTime.now());
      var records = <PersonalRecord>[];
      final sport = data.mostDone;
      if (sport != null) {
        records = await widget.deps.backend.logRecords(
          sportKeys.indexOf(sport),
        );
      }
      if (mounted) {
        setState(() {
          _data = data;
          _records = records;
        });
      }
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  String _value(PersonalRecord r, bool imperial) => switch (r.kind) {
    'time' => clock(r.value),
    'distance' => '${distance(r.value, imperial)} ${distanceUnit(imperial)}',
    _ => elevation(r.value, imperial),
  };

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final d = _data;
    if (_error != null) return NoticeBanner(_error!);
    if (d == null) return const Center(child: WpSpinner());
    if (d.split.isEmpty && d.weekCount == 0) {
      return const EmptyState(
        'No activities yet. Your week, records and sports appear here once you record or add one.',
        icon: WpIcons.bars,
      );
    }
    final imp = widget.deps.settings.imperial;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const WpGroupLabel('This week'),
        WpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(height: 96, child: _WeekBars(d.days)),
              const SizedBox(height: Sp.s),
              Text(
                '${distance(d.weekDistanceM, imp)} ${distanceUnit(imp)} in ${d.weekCount} ${d.weekCount == 1 ? 'activity' : 'activities'}',
                style: t.textTheme.titleSmall,
              ),
            ],
          ),
        ),
        if (_records.isNotEmpty) ...[
          WpGroupLabel('Records, ${sportLabelForKey(d.mostDone!)}'),
          WpGroup([
            for (final r in _records.take(5))
              WpGroupRow(
                r.label,
                subtitle: dateOnly(r.startMs),
                value: _value(r, imp),
              ),
          ]),
        ],
        const WpGroupLabel('Sports this year'),
        WpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SplitBar(d.split),
              const SizedBox(height: Sp.m),
              Wrap(
                spacing: Sp.l,
                runSpacing: Sp.s,
                children: [
                  for (final (i, s) in d.split.indexed)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          sportIcon(s.sport),
                          size: 18,
                          color: shareColor(context, i),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          '${sportLabelForKey(s.sport)} ${(s.share * 100).round()}%',
                          style: t.textTheme.bodyMedium,
                        ),
                      ],
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _WeekBars extends StatelessWidget {
  const _WeekBars(this.days);
  final List<({int weekday, double metres})> days;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final most = days.fold<double>(0, (a, d) => d.metres > a ? d.metres : a);
    const letters = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (var i = 0; i < days.length; i++)
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: FractionallySizedBox(
                      widthFactor: 0.55,
                      heightFactor: most == 0
                          ? 0.03
                          : (days[i].metres / most).clamp(0.03, 1.0),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: i == days.length - 1 ? c.primary : c.contour,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  letters[days[i].weekday - 1],
                  style: TextStyle(color: c.inkMuted, fontSize: 12),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _SplitBar extends StatelessWidget {
  const _SplitBar(this.split);
  final List<({String sport, double share})> split;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(999),
    child: SizedBox(
      height: 10,
      child: Row(
        children: [
          for (final (i, s) in split.indexed)
            Expanded(
              flex: (s.share * 1000).round().clamp(1, 1000),
              child: Container(
                margin: const EdgeInsets.only(right: 2),
                color: shareColor(context, i),
              ),
            ),
        ],
      ),
    ),
  );
}

// ---------------------------------------------------------------------------------------------
// Edit profile
// ---------------------------------------------------------------------------------------------

class EditProfilePage extends StatefulWidget {
  const EditProfilePage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<EditProfilePage> createState() => _EditProfilePageState();
}

class _EditProfilePageState extends State<EditProfilePage> {
  late final TextEditingController _name;
  late final TextEditingController _bio;
  late bool _public;
  late bool _findable;
  Uint8List? _cover;
  Uint8List? _avatar;
  bool _busy = false;
  String? _error;

  /// The sports for your profile in your order, or null for automatic (the three you do most).
  List<String>? _sports;

  /// What the page opened with, to ask before leaving with changes not saved.
  late final (String, String, bool, bool, String) _start;
  bool _saved = false;

  ProfileService get _p => widget.deps.profile;

  String get _sportsKey => _sports == null ? 'auto' : _sports!.join(',');

  bool get _dirty =>
      !_saved &&
      (_name.text, _bio.text, _public, _findable, _sportsKey) != _start;

  @override
  void initState() {
    super.initState();
    final me = _p.mine;
    _name = TextEditingController(text: me?.displayName ?? '');
    _bio = TextEditingController(text: me?.bio ?? '');
    _public = me?.isPublic ?? false;
    _findable = me?.findable ?? false;
    final chosen = widget.deps.settings.profileSports;
    _sports = chosen == null ? null : List.of(chosen);
    _start = (_name.text, _bio.text, _public, _findable, _sportsKey);
    unawaited(_loadPhotos());
  }

  /// Back with changes not saved: ask first. Photos are saved as soon as they are chosen.
  Future<void> _leave() async {
    final drop = await showWpConfirm(
      context,
      title: 'Discard your changes?',
      message: 'Your name, bio, sports and choices here go back to how they were. Photos you changed are already saved.',
      confirm: 'Discard',
      cancel: 'Keep editing',
      destructive: true,
    );
    if (drop && mounted) {
      setState(() => _saved = true);
      Navigator.of(context).pop();
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _bio.dispose();
    super.dispose();
  }

  Future<void> _loadPhotos() async {
    final cover = await _p.myPhoto(PhotoKind.cover);
    final avatar = await _p.myPhoto(PhotoKind.avatar);
    if (mounted) {
      setState(() {
        _cover = cover;
        _avatar = avatar;
      });
    }
  }

  Future<void> _choose(PhotoKind kind) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // Picked, then placed on the crop screen (zoom, move, turn), then cut on the phone.
      await _p.choosePhoto(
        kind,
        crop: (preview) =>
            PhotoCropPage.show(context, preview, kind, name: _name.text),
      );
      await _loadPhotos();
    } on ProfileException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(PhotoKind kind) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _p.removePhoto(kind);
      await _loadPhotos();
    } on ProfileException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() async {
    final navigator = Navigator.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    // Kept on this phone only, so it is stored even when the server cannot be reached.
    widget.deps.settings.profileSports = _sports;
    try {
      await _p.save(
        displayName: _name.text,
        bio: _bio.text,
        isPublic: _public,
        findable: _findable,
      );
      if (mounted) setState(() => _saved = true);
      navigator.pop();
    } on ProfileException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Sports on your profile: automatic, or the ones you tick, in the order you tick them.
  List<Widget> _sportsSection(ThemeData t, WaypointColors c) {
    final chosen = _sports;
    final full = chosen != null && chosen.length >= maxProfileSports;
    return [
      const WpGroupLabel('Sports on your profile'),
      WpSegmented<bool>(
        pill: true,
        segments: const [
          WpSegment(false, 'Automatic'),
          WpSegment(true, 'Choose'),
        ],
        selected: chosen != null,
        onChanged: (v) => setState(
          () => _sports = v
              ? (widget.deps.settings.profileSports?.toList() ?? [])
              : null,
        ),
      ),
      const SizedBox(height: Sp.s),
      Text(
        chosen == null
            ? 'The three sports you do most, worked out from your log.'
            : 'Up to $maxProfileSports, shown in the order you tick them. None ticked shows the three you do most.',
        style: t.textTheme.bodyMedium,
      ),
      if (chosen != null) ...[
        const SizedBox(height: Sp.s),
        // By group, as in the sports sheet, so 39 sports stay easy to scan.
        for (final (group, sports) in sportGroups) ...[
          WpGroupLabel(group),
          for (final key in [for (final d in sports) d.key])
            WpCheckRow(
              label: chosen.contains(key)
                  ? '${sportLabelForKey(key)} (${chosen.indexOf(key) + 1})'
                  : sportLabelForKey(key),
              value: chosen.contains(key),
              onChanged: !chosen.contains(key) && full
                  ? null
                  : (on) => setState(() {
                      final next = List.of(chosen)..remove(key);
                      if (on) next.add(key);
                      _sports = next;
                    }),
            ),
        ],
      ],
      const SizedBox(height: Sp.s),
      Text(
        'Shown on your You tab. Kept on this phone only.',
        style: t.textTheme.bodySmall?.copyWith(color: c.inkMuted),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final me = _p.mine;
    final name = _name.text.trim().isEmpty
        ? (me?.username ?? '')
        : _name.text.trim();
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _leave();
      },
      child: WpPage(
        title: 'Edit profile',
        bottom: SizedBox(
          width: double.infinity,
          child: WpButton.primary(
            onPressed: _busy ? null : _save,
            child: Text(_busy ? 'Saving' : 'Save'),
          ),
        ),
        children: [
          if (_error != null) ...[
            NoticeBanner(_error!),
            const SizedBox(height: Sp.m),
          ],
          ClipRRect(
            borderRadius: BorderRadius.circular(WpProfileHeader.coverRadius),
            child: WpCover(photo: _cover),
          ),
          const SizedBox(height: Sp.s),
          Wrap(
            spacing: Sp.s,
            runSpacing: Sp.s,
            children: [
              WpButton.secondary(
                compact: true,
                onPressed: _busy ? null : () => _choose(PhotoKind.cover),
                child: const Text('Change cover'),
              ),
              if (_cover != null)
                WpButton.text(
                  onPressed: _busy ? null : () => _remove(PhotoKind.cover),
                  child: const Text('Remove cover'),
                ),
            ],
          ),
          const SizedBox(height: Sp.l),
          Row(
            children: [
              WpAvatar(name: name, photo: _avatar, size: 72),
              const SizedBox(width: Sp.l),
              Expanded(
                child: Wrap(
                  spacing: Sp.s,
                  runSpacing: Sp.s,
                  children: [
                    WpButton.secondary(
                      compact: true,
                      onPressed: _busy ? null : () => _choose(PhotoKind.avatar),
                      child: const Text('Change photo'),
                    ),
                    if (_avatar != null)
                      WpButton.text(
                        onPressed: _busy
                            ? null
                            : () => _remove(PhotoKind.avatar),
                        child: const Text('Remove'),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: Sp.s),
          Text(
            _public
                ? 'Each picture is made smaller and saved again as a plain image, so the camera, time and place it was taken are not kept or sent.'
                : 'Your profile is private, so your photo and cover are locked on this phone for your approved followers. The server keeps them locked and cannot see them. Everyone else sees the plain figure.',
            style: t.textTheme.bodySmall?.copyWith(color: c.inkMuted),
          ),
          const SizedBox(height: Sp.l),
          WpTextField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            maxLines: 1,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Display name'),
          ),
          const SizedBox(height: Sp.m),
          WpTextField(
            controller: _bio,
            maxLines: 3,
            minLines: 2,
            // The limit holds while typing, with a count, not only when saving.
            maxLength: 200,
            onChanged: (_) => setState(() {}),
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Bio'),
          ),
          const WpGroupLabel('Who can see your profile'),
          WpSegmented<bool>(
            pill: true,
            segments: const [
              WpSegment(false, 'Private'),
              WpSegment(true, 'Public'),
            ],
            selected: _public,
            onChanged: (v) => setState(() => _public = v),
          ),
          const SizedBox(height: Sp.s),
          Text(
            _public
                ? 'Anyone can see your bio, counts and pictures, and follow you straight away.'
                : 'Others see your name only. They can ask to follow, and you approve each request. Approved followers also see your photo, cover and bio.',
            style: t.textTheme.bodyMedium,
          ),
          const SizedBox(height: Sp.m),
          WpGroup([
            WpGroupSwitch(
              'Findable by name',
              subtitle: 'People can find you by searching your username',
              value: _findable,
              onChanged: (v) => setState(() => _findable = v),
            ),
          ]),
          const SizedBox(height: Sp.s),
          Text(
            'Someone you give your code to can always open your profile, findable or not.',
            style: t.textTheme.bodySmall?.copyWith(color: c.inkMuted),
          ),
          ..._sportsSection(t, c),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Share your profile
// ---------------------------------------------------------------------------------------------

class ShareProfilePage extends StatefulWidget {
  const ShareProfilePage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<ShareProfilePage> createState() => _ShareProfilePageState();
}

class _ShareProfilePageState extends State<ShareProfilePage> {
  final _card = GlobalKey();
  Uint8List? _cover;
  Uint8List? _avatar;
  String? _error;

  ProfileService get _p => widget.deps.profile;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final cover = await _p.myPhoto(PhotoKind.cover);
    final avatar = await _p.myPhoto(PhotoKind.avatar);
    if (mounted) {
      setState(() {
        _cover = cover;
        _avatar = avatar;
      });
    }
  }

  Future<void> _share() async {
    try {
      final boundary =
          _card.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) return;
      final image = await boundary.toImage(pixelRatio: 3);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) return;
      if (!mounted) return;
      await showSharePicture(
        context,
        widget.deps.backend,
        data.buffer.asUint8List(),
        'waypoint-profile',
      );
    } on BackendError catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _copy(String code) async {
    await Clipboard.setData(ClipboardData(text: code));
    if (mounted) _message(context, 'Copied the code as text.');
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final me = _p.mine;
    final code = _p.myCode;
    if (me == null || code == null) {
      return const WpPage(
        title: 'Share profile',
        children: [EmptyState('Sign in to share your profile.')],
      );
    }
    return WpPage(
      title: 'Share profile',
      bottom: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          WpButton.primary(onPressed: _share, child: const Text('Share card')),
          const SizedBox(height: Sp.s),
          WpButton.secondary(
            onPressed: () => _copy(code),
            child: const Text('Copy the code as text'),
          ),
        ],
      ),
      children: [
        if (_error != null) ...[
          NoticeBanner(_error!),
          const SizedBox(height: Sp.m),
        ],
        RepaintBoundary(
          key: _card,
          child: DecoratedBox(
            decoration: c.card(),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(Rad.card),
              child: Column(
                children: [
                  WpCover(photo: _cover, aspect: 3.4),
                  Transform.translate(
                    offset: const Offset(0, -36),
                    child: WpAvatar(
                      name: me.shownName,
                      photo: _avatar,
                      size: 76,
                      ring: true,
                    ),
                  ),
                  Transform.translate(
                    offset: const Offset(0, -28),
                    child: Column(
                      children: [
                        Text(me.shownName, style: t.textTheme.titleLarge),
                        Text('@${me.username}', style: t.textTheme.bodyMedium),
                        const SizedBox(height: Sp.m),
                        WpQrCode(
                          data: code,
                          size: 210,
                          label: 'Profile code for ${me.username}',
                        ),
                        const SizedBox(height: Sp.l),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: Sp.m),
        Text(
          me.isPublic
              ? 'Your profile is public. Anyone who scans this can follow you straight away.'
              : 'Your profile is private. Anyone who scans this sees your name and can ask to follow; you decide who to approve.',
          textAlign: TextAlign.center,
          style: t.textTheme.bodyMedium,
        ),
        const SizedBox(height: Sp.s),
        Text(
          'Friends open Waypoint, choose Find people, then Scan a code.',
          textAlign: TextAlign.center,
          style: t.textTheme.bodySmall?.copyWith(color: c.inkMuted),
        ),
        if (_p.mySafetyWords != null) ...[
          const SizedBox(height: Sp.l),
          _SafetyCode(
            words: _p.mySafetyWords!,
            note: 'The code holds this too, so a friend who scans it knows the profile is really yours.',
          ),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Find people
// ---------------------------------------------------------------------------------------------

class FindPeoplePage extends StatefulWidget {
  const FindPeoplePage({super.key, required this.deps});
  final AppDeps deps;

  @override
  State<FindPeoplePage> createState() => _FindPeoplePageState();
}

class _FindPeoplePageState extends State<FindPeoplePage> {
  final _query = TextEditingController();
  Timer? _wait;
  List<PersonEntry>? _results;
  String _searched = '';
  bool _busy = false;
  String? _error;

  ProfileService get _p => widget.deps.profile;

  @override
  void dispose() {
    _wait?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _typed(String text) {
    _wait?.cancel();
    final q = text.trim();
    if (q.length < 3) {
      setState(() {
        _results = null;
        _error = null;
        _searched = '';
      });
      return;
    }
    _wait = Timer(const Duration(milliseconds: 450), () => _search(q));
  }

  Future<void> _search(String q) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final r = await _p.search(q);
      if (mounted && _query.text.trim() == q) {
        setState(() {
          _results = r;
          _searched = q;
        });
      }
    } on ProfileException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final r = _results;
    return WpPage(
      title: 'Find people',
      children: [
        WpTextField(
          controller: _query,
          autocorrect: false,
          enableSuggestions: false,
          onChanged: _typed,
          decoration: const InputDecoration(
            labelText: 'Search by username',
            prefixIcon: Icon(WpIcons.search),
          ),
        ),
        const SizedBox(height: Sp.m),
        WpButton.secondaryIcon(
          onPressed: () => _open(
            context,
            ScanPage(deps: widget.deps, mode: ScanMode.profile),
          ),
          icon: const Icon(WpIcons.scan),
          label: const Text('Scan a code'),
        ),
        if (_error != null) ...[
          const SizedBox(height: Sp.m),
          NoticeBanner(_error!),
        ],
        const WpGroupLabel('Results'),
        if (_busy && r == null)
          const Center(child: WpSpinner())
        else if (r == null)
          Text(
            'Type at least 3 letters of a username.',
            style: t.textTheme.bodyMedium,
          )
        else if (r.isEmpty)
          Text(
            'No one is findable under "$_searched". Ask them for their code, or scan it.',
            style: t.textTheme.bodyMedium,
          )
        else
          WpGroup([
            for (final p in r)
              WpGroupRow(
                p.shownName,
                subtitle: '@${p.username}',
                leading: ListAvatar(profile: _p, person: p),
                trailing: _visibilityPill(p.isPublic),
                onTap: () => _open(
                  context,
                  PersonPage(deps: widget.deps, username: p.username),
                ),
              ),
          ]),
        const SizedBox(height: Sp.m),
        Text(
          'Only people who turned on "Findable by name" appear here.',
          style: t.textTheme.bodySmall?.copyWith(color: c.inkMuted),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Someone else's profile
// ---------------------------------------------------------------------------------------------

enum _PersonMenu { report, block }

/// Opens [username]'s profile over [context] (from a face or a name anywhere in the app).
Future<void> openPerson(BuildContext context, AppDeps deps, String username) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PersonPage(deps: deps, username: username),
      ),
    );

class PersonPage extends StatefulWidget {
  const PersonPage({
    super.key,
    required this.deps,
    required this.username,
    this.expectedFingerprint,
  });
  final AppDeps deps;
  final String username;

  /// The fingerprint from a scanned code: the keys shown must be these.
  final String? expectedFingerprint;

  @override
  State<PersonPage> createState() => _PersonPageState();
}

class _PersonPageState extends State<PersonPage> {
  PersonView? _person;
  String? _error;
  bool _gone = false;
  bool _busy = false;

  ProfileService get _p => widget.deps.profile;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final p = await _p.person(
        widget.username,
        expectedFingerprint: widget.expectedFingerprint,
      );
      if (mounted) {
        setState(() {
          _person = p;
          _error = null;
        });
      }
    } on ProfileException catch (e) {
      if (!mounted) return;
      setState(() {
        _gone = e.problem == ProfileProblem.notFound;
        _error = e.message;
      });
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      await _load();
    } on ProfileException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _tapRelation(PersonView p) async {
    switch (p.relation) {
      case Relation.self:
        _open(context, EditProfilePage(deps: widget.deps));
      case Relation.none:
        await _run(() => _p.follow(p.username));
      case Relation.requested:
        final ok = await showWpConfirm(
          context,
          title: 'Cancel your request?',
          message: '${p.shownName} will not be told.',
          confirm: 'Cancel request',
          cancel: 'Keep it',
        );
        if (ok) await _run(() => _p.unfollow(p.username));
      case Relation.following:
        final ok = await showWpConfirm(
          context,
          title: 'Stop following ${p.shownName}?',
          confirm: 'Unfollow',
        );
        if (ok) await _run(() => _p.unfollow(p.username));
    }
  }

  Future<void> _block(PersonView p) async {
    final navigator = Navigator.of(context);
    final ok = await showWpConfirm(
      context,
      title: 'Block ${p.shownName}?',
      message: 'You stop following each other, and neither of you can see or find the other. You can unblock in Settings, Privacy center, Blocked people.',
      confirm: 'Block',
      destructive: true,
    );
    if (!ok) return;
    try {
      await _p.block(p.username);
      navigator.pop();
    } on ProfileException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  String _buttonText(PersonView p) => switch (p.relation) {
    Relation.self => 'Edit profile',
    Relation.none => p.isPublic ? 'Follow' : 'Request to follow',
    Relation.requested => 'Requested',
    Relation.following => 'Following',
  };

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final p = _person;
    if (p == null) {
      return WpPage(
        title: 'Profile',
        children: [
          if (_error != null)
            _gone
                ? const EmptyState(
                    'This profile is not available. The account may have been deleted, or it is not open to you.',
                    icon: WpIcons.personOff,
                  )
                : NoticeBanner(_error!)
          else
            const Center(child: WpSpinner()),
        ],
      );
    }
    final primary = p.relation == Relation.none;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView(
              padding: const EdgeInsets.only(bottom: Sp.xl),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, Sp.s),
                  child: Row(
                    children: [
                      FloatingAction(
                        label: 'Back',
                        icon: WpIcons.back,
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                      const Spacer(),
                      if (p.relation != Relation.self)
                        WpMenuButton<_PersonMenu>(
                          items: const [
                            WpMenuItem(
                              _PersonMenu.report,
                              'Report',
                              icon: WpIcons.flag,
                            ),
                            WpMenuItem(
                              _PersonMenu.block,
                              'Block',
                              destructive: true,
                            ),
                          ],
                          onSelected: (m) => m == _PersonMenu.report
                              ? showReport(
                                  context,
                                  widget.deps,
                                  kind: ReportKind.profile,
                                  id: p.username,
                                  owner: p.username,
                                  seen: [
                                    p.shownName,
                                    if ((p.bio ?? '').isNotEmpty) p.bio!,
                                  ].join('\n'),
                                )
                              : _block(p),
                        ),
                    ],
                  ),
                ),
                _PhotoLoad(
                  future: () => _p.photoOf(p, PhotoKind.cover),
                  builder: (cover) => _PhotoLoad(
                    future: () => _p.photoOf(p, PhotoKind.avatar),
                    builder: (avatar) => WpProfileHeader(
                      name: p.shownName,
                      cover: cover,
                      avatar: avatar,
                      actions: [
                        // While the keys look wrong, no new follow or request is offered.
                        // Unfollowing and cancelling a request stay possible.
                        if (!(p.keysWarn && primary))
                          primary
                              ? WpButton.primary(
                                  compact: true,
                                  onPressed: _busy
                                      ? null
                                      : () => _tapRelation(p),
                                  child: Text(_buttonText(p)),
                                )
                              : WpButton.secondary(
                                  compact: true,
                                  onPressed: _busy
                                      ? null
                                      : () => _tapRelation(p),
                                  child: Text(_buttonText(p)),
                                ),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Sp.l),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(p.shownName, style: t.textTheme.headlineSmall),
                      Text('@${p.username}', style: t.textTheme.bodyMedium),
                      const SizedBox(height: Sp.s),
                      Wrap(
                        spacing: Sp.s,
                        runSpacing: Sp.s,
                        children: [
                          _visibilityPill(p.isPublic),
                          if (p.followsYou)
                            const Pill('Follows you', icon: WpIcons.person),
                        ],
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: Sp.m),
                        NoticeBanner(_error!),
                      ],
                      if (p.keysWarn) ...[
                        const SizedBox(height: Sp.m),
                        _KeysWarning(
                          person: p,
                          onTrust:
                              p.keyCheck == KeyCheck.changed &&
                                  p.fingerprint != null
                              ? () => _run(
                                  () =>
                                      _p.trustKeys(p.username, p.fingerprint!),
                                )
                              : null,
                        ),
                      ],
                      if (p.safetyWords != null && !p.keysWarn) ...[
                        const SizedBox(height: Sp.m),
                        _SafetyCode(
                          words: p.safetyWords!,
                          note: p.keyCheck == KeyCheck.matchesCode
                              ? 'Matches the code you scanned.'
                              : 'To be sure this is them, compare it with the code on their Share screen.',
                        ),
                      ],
                      if (p.locked) ...[
                        const SizedBox(height: Sp.l),
                        WpCard(
                          child: Row(
                            children: [
                              const Icon(WpIcons.lock),
                              const SizedBox(width: Sp.m),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'This profile is private.',
                                      style: t.textTheme.titleSmall,
                                    ),
                                    Text(
                                      'Follow to see photos, bio and posts. ${p.shownName} approves each request.',
                                      style: t.textTheme.bodyMedium,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ] else ...[
                        if ((p.bio ?? '').isNotEmpty) ...[
                          const SizedBox(height: Sp.m),
                          Text(p.bio!, style: t.textTheme.bodyLarge),
                        ],
                        if ((p.medals ?? const []).isNotEmpty) ...[
                          const SizedBox(height: Sp.m),
                          ShownMedals(
                            p.medals!,
                            name: p.relation == Relation.self ? null : p.shownName,
                          ),
                        ],
                        const SizedBox(height: Sp.m),
                        Wrap(
                          spacing: Sp.l,
                          children: [
                            Text(
                              (p.followers ?? 0) == 1
                                  ? '1 follower'
                                  : '${p.followers ?? 0} followers',
                              style: t.textTheme.bodyMedium,
                            ),
                            Text(
                              '${p.following ?? 0} following',
                              style: t.textTheme.bodyMedium,
                            ),
                          ],
                        ),
                        const SizedBox(height: Sp.xl),
                        // What they shared that you may see (not always nothing).
                        _PersonPosts(deps: widget.deps, username: p.username),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A person's shared activities on their profile, newest first, with More for older ones.
class _PersonPosts extends StatefulWidget {
  const _PersonPosts({required this.deps, required this.username});
  final AppDeps deps;
  final String username;

  @override
  State<_PersonPosts> createState() => _PersonPostsState();
}

class _PersonPostsState extends State<_PersonPosts> {
  final _posts = <FeedPost>[];
  bool _loading = true;

  /// Where what they shared before the posts shown starts; null when there is no more.
  int? _older;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({int? before}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await widget.deps.social.postsOf(
        widget.username,
        before: before,
      );
      if (!mounted) return;
      setState(() {
        _posts.addAll(page.posts);
        _older = page.older;
        _loading = false;
      });
    } on SocialException catch (e) {
      if (mounted) {
        setState(() {
          _error = e.message;
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final imp = widget.deps.settings.imperial;
    if (_error != null && _posts.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          NoticeBanner(
            'Could not load what they shared: $_error',
            icon: WpIcons.error,
          ),
          const SizedBox(height: Sp.s),
          WpButton.tonal(onPressed: _load, child: const Text('Try again')),
        ],
      );
    }
    if (_loading && _posts.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(Sp.l),
        child: Center(child: WpLoading()),
      );
    }
    if (_posts.isEmpty && _older == null) {
      return const EmptyState(
        'No activities shared with you yet.',
        icon: WpIcons.activities,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final p in _posts)
          PostGate(
            deps: widget.deps,
            post: p,
            child: Padding(
              padding: const EdgeInsets.only(bottom: Sp.m),
              child: FeedActivityCard(
                facts: postFacts(p),
                text: p.activity?.text ?? '',
                imperial: imp,
                who: p.owner,
                audience: p.audience.label,
                audienceIcon: audienceIcon(p.audience),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => PostPage(deps: widget.deps, post: p),
                  ),
                ),
              ),
            ),
          ),
        if (_older != null)
          Center(
            child: WpButton.tonal(
              onPressed: _loading ? null : () => _load(before: _older),
              child: const Text('Show older'),
            ),
          ),
      ],
    );
  }
}

String _twoLines(String words) {
  final g = words.split(' ');
  if (g.length != 8) return words;
  return '${g.take(4).join(' ')}\n${g.skip(4).join(' ')}';
}

/// A person's safety code: a short form of their key fingerprint, to compare in person.
class _SafetyCode extends StatelessWidget {
  const _SafetyCode({required this.words, required this.note});
  final String words;
  final String note;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return WpCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Safety code', style: t.textTheme.titleSmall),
          const SizedBox(height: Sp.xs),
          SelectableText(
            // Two lines of four groups, so the code reads the same on every screen.
            _twoLines(words),
            style: const TextStyle(
              fontFamily: 'monospace',
              fontSize: 15,
              letterSpacing: 1,
              height: 1.5,
            ),
          ),
          const SizedBox(height: Sp.xs),
          Text(note, style: t.textTheme.bodySmall),
        ],
      ),
    );
  }
}

/// Shown instead of Follow when someone's keys do not match what was expected.
class _KeysWarning extends StatelessWidget {
  const _KeysWarning({required this.person, this.onTrust});
  final PersonView person;
  final VoidCallback? onTrust;

  @override
  Widget build(BuildContext context) {
    final text = switch (person.keyCheck) {
      KeyCheck.codeMismatch => "This profile's keys do not match the code you scanned. It may not be them. Do not follow; check with them first.",
      KeyCheck.invalid => "This profile's keys could not be checked. It may not be them. Do not follow for now.",
      _ => "This profile's keys have changed since you last saw it. That happens when someone deletes their account and the name is taken again, or if the server swapped them. Check with them before trusting it.",
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NoticeBanner(text, tone: PillTone.danger, icon: WpIcons.shieldWarning),
        if (person.safetyWords != null) ...[
          const SizedBox(height: Sp.s),
          _SafetyCode(
            words: person.safetyWords!,
            note: 'Ask them to read out the safety code on their Share screen. Trust the new keys only if it matches.',
          ),
        ],
        if (onTrust != null) ...[
          const SizedBox(height: Sp.s),
          WpButton.secondary(
            onPressed: onTrust,
            child: const Text('The codes match; trust the new keys'),
          ),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Followers, following, requests, blocked
// ---------------------------------------------------------------------------------------------

enum PeopleKind { followers, following, requests, blocked }

/// A request to follow: who asked, with Approve and Decline under the name so they fit on a
/// narrow phone at any text size.
class _RequestRow extends StatelessWidget {
  const _RequestRow({
    required this.profile,
    required this.person,
    required this.onOpen,
    required this.onApprove,
    required this.onDecline,
  });
  final ProfileService profile;
  final PersonEntry person;
  final VoidCallback onOpen;
  final VoidCallback onApprove;
  final VoidCallback onDecline;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Sp.l, vertical: Sp.m),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onOpen,
            child: Row(
              children: [
                ListAvatar(profile: profile, person: person),
                const SizedBox(width: Sp.m),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(person.shownName, style: t.textTheme.titleSmall),
                      Text('@${person.username}', style: t.textTheme.bodySmall),
                    ],
                  ),
                ),
                _visibilityPill(person.isPublic),
              ],
            ),
          ),
          const SizedBox(height: Sp.m),
          Row(
            children: [
              Expanded(
                child: WpButton.primary(
                  onPressed: onApprove,
                  child: const Text('Approve'),
                ),
              ),
              const SizedBox(width: Sp.s),
              Expanded(
                child: WpButton.secondary(
                  onPressed: onDecline,
                  child: const Text('Decline'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class PeoplePage extends StatefulWidget {
  const PeoplePage({super.key, required this.deps, required this.kind});
  final AppDeps deps;
  final PeopleKind kind;

  @override
  State<PeoplePage> createState() => _PeoplePageState();
}

class _PeoplePageState extends State<PeoplePage> {
  List<PersonEntry>? _people;
  String? _error;

  /// Who you follow or asked to, for the Follow back buttons (followers and requests only).
  Map<String, Relation> _mine = const {};

  /// The person just approved, offered a Follow back until they are followed or it is closed.
  PersonEntry? _approved;

  ProfileService get _p => widget.deps.profile;

  String get _title => switch (widget.kind) {
    PeopleKind.followers => 'Followers',
    PeopleKind.following => 'Following',
    PeopleKind.requests => 'Requests',
    PeopleKind.blocked => 'Blocked',
  };

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final r = await switch (widget.kind) {
        PeopleKind.followers => _p.followers(),
        PeopleKind.following => _p.following(),
        PeopleKind.requests => _p.requests(),
        PeopleKind.blocked => _p.blocked(),
      };
      var mine = _mine;
      if (widget.kind == PeopleKind.followers || widget.kind == PeopleKind.requests) {
        try {
          mine = await _p.myFollows();
        } on ProfileException {
          // Without it the list still works; Follow back simply is not offered.
        }
      }
      if (mounted) {
        setState(() {
          _people = r;
          _mine = mine;
          _error = null;
        });
      }
    } on ProfileException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _followBack(PersonEntry p) => _act(() async {
    await _p.follow(p.username);
    if (_approved?.username == p.username) _approved = null;
  });

  /// Follow back, Following or Requested for a follower, by where you stand with them.
  Widget? _backFor(PersonEntry p) => switch (_mine[p.username]) {
    Relation.following => const Pill('Following'),
    Relation.requested => const Pill('Requested'),
    _ => WpButton.primary(
      compact: true,
      onPressed: () => _followBack(p),
      child: const Text('Follow back'),
    ),
  };

  Future<void> _act(Future<void> Function() action) async {
    try {
      await action();
      await _load();
    } on ProfileException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Widget _trailing(PersonEntry p) {
    switch (widget.kind) {
      case PeopleKind.requests:
        // Requests get their own row, with the buttons under the name (see [_RequestRow]).
        return const SizedBox.shrink();
      case PeopleKind.blocked:
        return WpButton.secondary(
          compact: true,
          onPressed: () => _act(() => _p.unblock(p.username)),
          child: const Text('Unblock'),
        );
      case PeopleKind.followers:
        final menu = WpMenuButton<String>(
          items: const [
            WpMenuItem('remove', 'Remove follower', destructive: true),
          ],
          onSelected: (_) async {
            final ok = await showWpConfirm(
              context,
              title: 'Remove ${p.shownName}?',
              message: 'They stop following you. They can ask again.',
              confirm: 'Remove',
              destructive: true,
            );
            if (ok) await _act(() => _p.removeFollower(p.username));
          },
        );
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [?_backFor(p), menu],
        );
      case PeopleKind.following:
        return _visibilityPill(p.isPublic);
    }
  }

  String get _empty => switch (widget.kind) {
    PeopleKind.followers =>
      'No followers yet. Share your code to invite friends.',
    PeopleKind.following =>
      'You are not following anyone yet. Use Find people on the Feed tab.',
    PeopleKind.requests => 'No requests waiting.',
    PeopleKind.blocked => 'You have not blocked anyone.',
  };

  @override
  Widget build(BuildContext context) {
    final r = _people;
    return WpPage(
      title: _title,
      children: [
        if (_error != null) ...[
          NoticeBanner(_error!),
          const SizedBox(height: Sp.m),
        ],
        if (_approved case final a?) ...[
          NoticeBanner(
            'You approved ${a.shownName}. Follow back to see their posts too.',
            tone: PillTone.positive,
            icon: WpIcons.check,
            action: WpButton.primary(
              compact: true,
              onPressed: () => _followBack(a),
              child: const Text('Follow back'),
            ),
          ),
          const SizedBox(height: Sp.m),
        ],
        if (r == null && _error == null)
          const Center(child: WpSpinner())
        else if (r != null && r.isEmpty)
          EmptyState(_empty)
        else if (r != null)
          WpGroup([
            for (final p in r)
              if (widget.kind == PeopleKind.requests)
                _RequestRow(
                  profile: _p,
                  person: p,
                  onOpen: () => _open(
                    context,
                    PersonPage(deps: widget.deps, username: p.username),
                  ),
                  onApprove: () => _act(() async {
                    await _p.approve(p.username);
                    if (_mine[p.username] == null) _approved = p;
                  }),
                  onDecline: () => _act(() => _p.decline(p.username)),
                )
              else
                WpGroupRow(
                  p.shownName,
                  subtitle: '@${p.username}',
                  leading: ListAvatar(profile: _p, person: p),
                  trailing: _trailing(p),
                  onTap: widget.kind == PeopleKind.blocked
                      ? null
                      : () => _open(
                          context,
                          PersonPage(deps: widget.deps, username: p.username),
                        ),
                ),
          ]),
        if (widget.kind == PeopleKind.followers) ...[
          const SizedBox(height: Sp.l),
          WpButton.text(
            onPressed: () => _open(
              context,
              PeoplePage(deps: widget.deps, kind: PeopleKind.blocked),
            ),
            child: const Text('Blocked people'),
          ),
        ],
      ],
    );
  }
}

/// Your own numbers on a page of their own: the week, your records and your sports.
class OwnStatsPage extends StatelessWidget {
  const OwnStatsPage({super.key, required this.deps});
  final AppDeps deps;

  @override
  Widget build(BuildContext context) => WpPage(
    title: 'Your stats',
    children: [OwnStats(deps: deps)],
  );
}

/// A person's picture in a list: their public photo when they have one, their initials until it
/// arrives and otherwise. A new photo (a new version) is fetched once.
class ListAvatar extends StatefulWidget {
  const ListAvatar({super.key, required this.profile, required this.person});
  final ProfileService profile;
  final PersonEntry person;

  @override
  State<ListAvatar> createState() => _ListAvatarState();
}

class _ListAvatarState extends State<ListAvatar> {
  Uint8List? _photo;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(ListAvatar old) {
    super.didUpdateWidget(old);
    if (old.person.username != widget.person.username ||
        old.person.photoRev != widget.person.photoRev ||
        old.person.hasAvatar != widget.person.hasAvatar) {
      _photo = null;
      _load();
    }
  }

  Future<void> _load() async {
    final p = widget.person;
    if (!p.hasAvatar) return;
    try {
      final b = await widget.profile.avatarOf(p);
      if (mounted && widget.person.photoRev == p.photoRev) {
        setState(() => _photo = b);
      }
    } on Object catch (e) {
      // The initials stay; a list is still usable without the photo.
      AppLog.add('list photo', e);
    }
  }

  @override
  Widget build(BuildContext context) =>
      WpAvatar(name: widget.person.shownName, photo: _photo, size: 40);
}

/// The three sports done most, by number of activities (the automatic profile sports).
List<String> topSports(List<LogItem> items) {
  final n = <String, int>{};
  for (final i in items) {
    n[i.summary.sport] = (n[i.summary.sport] ?? 0) + 1;
  }
  final order = n.keys.toList()..sort((a, b) => n[b]!.compareTo(n[a]!));
  return order.take(3).toList();
}
