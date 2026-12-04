import 'package:material_ui/material_ui.dart';

import 'adaptive.dart';
import 'club_screens.dart' show BusyButton, RankRow, TextSheet, runAction;
import 'deps.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_haptics.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'diagnostics.dart';
import 'format.dart';
import 'models.dart';
import 'privacy_zones.dart' show placeItem;
import 'public_routes.dart' show publicEndsM, segmentMinM, trimForPublic;
import 'safety_sheets.dart';
import 'social_service.dart';
import 'theme.dart';

// Segments (wireframes docs/design/wireframes/clubs-screens.html, section 6): the segments an
// activity matched, with Publish for each, and a segment's leaderboard. Matching happens on the
// phone; only the time, the day and your name are ever published.

Future<T?> _open<T>(BuildContext context, Widget page) =>
    Navigator.of(context).push<T>(MaterialPageRoute<T>(builder: (_) => page));

/// "6:41" or "1:02:15" for an effort.
String effortTime(int ms) => clock((ms / 1000).round());

/// On an activity: the segments it matched. Shows nothing when there are none or you are not
/// signed in.
class SegmentsSection extends StatefulWidget {
  const SegmentsSection({
    super.key,
    required this.deps,
    required this.activityId,
  });
  final AppDeps deps;
  final String activityId;

  @override
  State<SegmentsSection> createState() => _SegmentsSectionState();
}

class _SegmentsSectionState extends State<SegmentsSection> {
  List<SegmentEffort>? _found;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!widget.deps.clubs.available) return;
    try {
      final f = await widget.deps.clubs.segmentsOn(widget.activityId);
      if (mounted) setState(() => _found = f);
    } on SocialException catch (e) {
      AppLog.add('segments on activity', e);
    }
  }

  Future<void> _toggle(SegmentEffort e) async {
    SegmentEffort? after;
    final ok = await runAction(context, () async {
      after = e.published
          ? await widget.deps.clubs.withdrawEffort(e)
          : await widget.deps.clubs.publishEffort(e);
    }, done: e.published ? WpHaptic.toggleOff : WpHaptic.success);
    if (!ok || !mounted) return;
    setState(() {
      _found = [
        for (final x in _found ?? const <SegmentEffort>[])
          x.segment.id == e.segment.id ? after! : x,
      ];
    });
  }

  @override
  Widget build(BuildContext context) {
    final found = _found;
    if (found == null || found.isEmpty) return const SizedBox.shrink();
    final t = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionHeader('Segments'),
        WpGroup([
          for (final e in found)
            WpGroupRow(
              e.segment.name,
              subtitle:
                  '${effortTime(e.elapsedMs)} · ${distance(e.segment.distanceM, widget.deps.settings.imperial)}${e.published ? ' · on the leaderboard' : ''}',
              leading: Icon(
                e.published ? WpIcons.filled(WpIcons.medal) : WpIcons.medal,
                color: e.published ? context.wp.primary : context.wp.inkMuted,
              ),
              onTap: () => _open<void>(
                context,
                SegmentPage(deps: widget.deps, segment: e.segment),
              ),
              trailing: BusyButton(
                label: e.published ? 'Withdraw' : 'Publish',
                primary: !e.published,
                compact: true,
                onPressed: () => _toggle(e),
              ),
            ),
        ]),
        const SizedBox(height: Sp.s),
        Text(
          'Only the time, the day and your name are published, never your route or where you started.',
          style: t.textTheme.bodySmall,
        ),
      ],
    );
  }
}

class SegmentPage extends StatefulWidget {
  const SegmentPage({super.key, required this.deps, required this.segment});
  final AppDeps deps;
  final Segment segment;

  @override
  State<SegmentPage> createState() => _SegmentPageState();
}

class _SegmentPageState extends State<SegmentPage> {
  String _period = 'all';
  List<SegmentRow>? _rows;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _rows = null);
    try {
      final r = await widget.deps.clubs.leaderboard(widget.segment, _period);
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

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final s = widget.segment;
    final rows = _rows;
    return Scaffold(
      body: SafeArea(
        child: ContentColumn(
          child: Column(
            children: [
              WpTopBar(
                title: s.name,
                trailing: s.createdBy == widget.deps.account.session?.username
                    ? null
                    : WpMenuButton<int>(
                        items: const [
                          WpMenuItem(0, 'Report segment', icon: WpIcons.flag),
                        ],
                        onSelected: (_) => showReport(
                          context,
                          widget.deps,
                          kind: ReportKind.segment,
                          id: s.id,
                          owner: s.createdBy,
                        ),
                      ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(Sp.l, Sp.s, Sp.l, Sp.xl),
                  children: [
                    if (s.points.length > 1) TrackThumb(s.points, height: 160),
                    const SizedBox(height: Sp.m),
                    Text(
                      '${distance(s.distanceM, widget.deps.settings.imperial)} · ${sportLabelForKey(s.sport)}${s.createdBy == null ? '' : ' · made by @${s.createdBy}'}',
                      style: t.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: Sp.m),
                    WpSegmented<String>(
                      pill: true,
                      segments: const [
                        WpSegment('all', 'All time'),
                        WpSegment('year', 'This year'),
                        WpSegment('month', 'This month'),
                      ],
                      selected: _period,
                      onChanged: (p) {
                        setState(() => _period = p);
                        _load();
                      },
                    ),
                    const WpGroupLabel('Leaderboard'),
                    if (_error != null)
                      NoticeBanner(_error!, icon: WpIcons.offline)
                    else if (rows == null)
                      const Center(child: WpSpinner())
                    else if (rows.isEmpty)
                      Text(
                        'No one has published a time here yet.',
                        style: t.textTheme.bodyMedium,
                      )
                    else
                      for (final r in rows)
                        Row(
                          children: [
                            Expanded(
                              child: RankRow(
                                rank: r.rank,
                                name: r.mine ? 'You' : r.name,
                                face: r.name,
                                value: effortTime(r.elapsedMs),
                                mine: r.mine,
                              ),
                            ),
                            // The same width on every row, so the times line up.
                            SizedBox(
                              width: 48,
                              child: r.mine
                                  ? null
                                  : WpMenuButton<int>(
                                      tooltip: 'Actions for the time by ${r.name}',
                                      items: const [
                                        WpMenuItem(
                                          0,
                                          'Report this time',
                                          icon: WpIcons.flag,
                                        ),
                                      ],
                                      onSelected: (_) => showReport(
                                        context,
                                        widget.deps,
                                        kind: ReportKind.time,
                                        id: r.effortId,
                                      ),
                                    ),
                            ),
                          ],
                        ),
                    const SizedBox(height: Sp.m),
                    Text(
                      'Each person\'s best published time. Times faster than is believable for the sport are refused, and the community can flag others.',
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

/// Asks for a name and makes a public segment from [points] (a route of yours).
Future<void> makeSegment(
  BuildContext context,
  AppDeps deps, {
  required String suggested,
  required String sport,
  required List<(double, double)> points,
}) async {
  final n = await showWpSheet<String>(
    context,
    tall: true,
    builder: (c) => TextSheet(
      title: 'Make a segment',
      line: 'A segment is public: its line and name can be seen by everyone on your server, and anyone can publish a time on it. Your privacy zones and at least the first and last 300 m are left out.',
      label: 'Name',
      initial: suggested,
      action: 'Make it public',
    ),
  );
  if (n == null || n.trim().isEmpty || !context.mounted) return;
  Segment? made;
  if (await runAction(context, () async {
    // A segment is public, so it gets the same cuts as a shared route: your privacy zones and
    // the start and end are left out, and nothing goes before the zones are known (fail closed).
    final seed = placeItem('segment:${n.trim()}');
    final circles = await deps.privacy.circlesToShare(
      seed,
      points,
      use: 'public',
      minM: publicEndsM,
    );
    if (circles == null) {
      throw SocialException(deps.privacy.sharePaused('the segment was not made'));
    }
    final trim = trimForPublic(points, circles: circles, minM: segmentMinM);
    if (!trim.ok) throw SocialException(trim.problem!);
    made = await deps.clubs.createSegment(
      name: n,
      sport: sport,
      points: trim.points,
    );
  }, done: WpHaptic.success)) {
    if (context.mounted) {
      await _open<void>(context, SegmentPage(deps: deps, segment: made!));
    }
  }
}
