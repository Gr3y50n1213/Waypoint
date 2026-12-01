import 'interval_live.dart';

import 'package:material_ui/material_ui.dart';

import 'adaptive.dart';
import 'deps.dart';
import 'design/wp_controls.dart';
import 'design/motion.dart';
import 'design/wp_haptics.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'format.dart';
import 'live_trail.dart';
import 'models.dart';
import 'record_dock.dart' show recordDockOverlap;
import 'record_live_pages.dart';
import 'sport_def.dart';
import 'theme.dart';

export 'live_trail.dart' show LiveTrail;

/// Which part of the recording screen a [RecordLive] draws. The controls are not part of it:
/// they are the Record dock (record_dock.dart, ADR 0024), which stays in place underneath while
/// the screen above changes from choosing a sport to recording.
enum LivePane {
  /// A phone: the numbers, map and laps pages.
  phone,

  /// A wide window: the numbers, left of the map, above the dock.
  left,

  /// A wide window: the map (the laps indoors).
  right,

  /// A tabletop fold: numbers and map side by side above the crease, the dock below it.
  tabletop,
}

/// The page the phone's recording view shows, and a way to turn to another: shared by the pages
/// and the dock's side button (Map, Laps, Data).
class LivePager extends ChangeNotifier {
  int _page = 0;
  int get page => _page;
  void Function(int page)? _turn;

  /// Turns to [page], as a swipe would.
  void go(int page) => _turn?.call(page);

  void _shown(int page) {
    if (page == _page) return;
    _page = page;
    notifyListeners();
  }

  /// A new recording starts on the numbers.
  void reset() => _shown(0);
}

/// The side button beside Pause on [page]: its icon, its label and the page it opens.
(IconData, String, int) liveSideFor({
  required bool indoor,
  required int page,
}) => indoor
    ? switch (page) {
        0 => (WpIcons.timer, 'Laps', 1),
        _ => (WpIcons.list, 'Data', 0),
      }
    : switch (page) {
        0 => (WpIcons.map, 'Map', 1),
        1 => (WpIcons.timer, 'Laps', 2),
        _ => (WpIcons.list, 'Data', 0),
      };

/// The recording screen (ADR 0007): the numbers page, the map page and the laps page, above the
/// Record dock (Lap, Pause and Map on one centre line; paused, Finish (hold), Resume and Lap).
/// Solid and high contrast; numbers never animate. On a landscape tablet the map sits beside the
/// numbers; on a foldable the screen splits at the fold.
class RecordLive extends StatelessWidget {
  const RecordLive({
    super.key,
    required this.deps,
    required this.status,
    required this.strap,
    required this.awake,
    required this.onAwake,
    this.pane = LivePane.phone,
    this.pager,
    this.trail,
    this.liveTo,
    this.onStopLive,
  });

  /// Live share is on, to these people (usernames); one tap stops it.
  final List<String>? liveTo;
  final VoidCallback? onStopLive;

  final AppDeps deps;
  final LiveStatus status;
  final HrStatus strap;
  final bool awake;
  final ValueChanged<bool> onAwake;
  final LivePane pane;

  /// The phone's pages report to it and turn when it asks.
  final LivePager? pager;
  final LiveTrail? trail;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: deps.settings,
      builder: (context, _) {
        final imp = deps.settings.imperial;
        final path = trail ?? (LiveTrail()..add(status));
        if (pane == LivePane.phone) {
          return _LivePages(
            deps: deps,
            pager: pager,
            status: status,
            imperial: imp,
            trail: path,
            strap: strap,
            awake: awake,
            onAwake: onAwake,
          );
        }
        final liveNumbers = LiveNumbersBound(
          deps: deps,
          status: status,
          strap: strap,
          imperial: imp,
          trail: path,
          awake: awake,
          onAwake: onAwake,
        );
        final step = status.interval;
        final sharing = liveTo;
        final numbers = step == null && sharing == null
            ? liveNumbers
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (sharing != null)
                    LiveShareLine(viewers: sharing, onStop: onStopLive),
                  if (step != null) IntervalLine(step: step),
                  const SizedBox(height: Sp.m),
                  Expanded(child: liveNumbers),
                ],
              );
        // Indoors there is no route: on a wide screen the laps take the map's place.
        // A sport without distance (yoga, a gym, a court) has no laps to show either.
        final measures = sportByCode(deps.settings.recentSports.first)
            .showsDistance;
        final Widget map = !status.indoor
            ? LiveMap(deps: deps, trail: path, rounded: true)
            : measures
            ? LiveLaps(status: status, trail: path, imperial: imp)
            : const _TimeOnlyNote();
        const pad = EdgeInsets.all(Sp.l);
        switch (pane) {
          case LivePane.tabletop:
            final fold = foldOf(context);
            return Column(
              children: [
                Expanded(
                  child: Padding(
                    padding: pad,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: numbers),
                        const SizedBox(width: Sp.l),
                        Expanded(child: map),
                      ],
                    ),
                  ),
                ),
                // Keep clear of the crease itself; the dock rises over the rest.
                SizedBox(
                  height:
                      (fold?.bounds.height ?? 0).clamp(0, 48).toDouble() +
                      recordDockOverlap,
                ),
              ],
            );
          case LivePane.left:
            return Padding(
              padding: const EdgeInsets.fromLTRB(
                Sp.l,
                Sp.l,
                Sp.l,
                recordDockOverlap + Sp.l,
              ),
              child: numbers,
            );
          case LivePane.right:
            return Padding(padding: pad, child: map);
          case LivePane.phone:
            throw StateError('handled above');
        }
      },
    );
  }
}

/// On a phone, what sits in the dock above the buttons while recording: the page dots, the live
/// share line, and the interval step or, paused, how to finish.
class LiveDockTop extends StatelessWidget {
  const LiveDockTop({
    super.key,
    required this.status,
    required this.page,
    this.liveTo,
    this.onStopLive,
  });
  final LiveStatus status;
  final int page;
  final List<String>? liveTo;
  final VoidCallback? onStopLive;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final s = status;
    final paused = s.state == RunState.paused;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        WpPageDots(count: s.indoor ? 2 : 3, index: page),
        if (liveTo != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 2, 10, 2),
            child: LiveShareLine(viewers: liveTo!, onStop: onStopLive),
          ),
        if (s.interval != null && !paused)
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
            child: IntervalLine(step: s.interval!),
          )
        else
          // At least 36 high, and taller when large text wraps the hint, so it is never cut off.
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36),
            child: paused
                ? Center(
                    child: Text(
                      'Hold Finish to end the recording.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: c.ink,
                      ),
                    ),
                  )
                : null,
          ),
      ],
    );
  }
}

/// The recording view on a phone: numbers, map and laps pages (swipe, or press the dock's side
/// button), with the dock under all three, in the same place.
class _LivePages extends StatefulWidget {
  const _LivePages({
    required this.deps,
    required this.pager,
    required this.status,
    required this.imperial,
    required this.trail,
    required this.strap,
    required this.awake,
    required this.onAwake,
  });
  final AppDeps deps;
  final LivePager? pager;
  final LiveStatus status;
  final bool imperial;
  final LiveTrail trail;
  final HrStatus strap;
  final bool awake;
  final ValueChanged<bool> onAwake;

  @override
  State<_LivePages> createState() => _LivePagesState();
}

class _LivePagesState extends State<_LivePages> {
  late final _controller = PageController(initialPage: widget.pager?.page ?? 0);

  @override
  void initState() {
    super.initState();
    widget.pager?._turn = _go;
  }

  @override
  void didUpdateWidget(_LivePages old) {
    super.didUpdateWidget(old);
    if (old.pager != widget.pager) {
      if (old.pager?._turn == _go) old.pager?._turn = null;
      widget.pager?._turn = _go;
    }
  }

  @override
  void dispose() {
    if (widget.pager?._turn == _go) widget.pager?._turn = null;
    _controller.dispose();
    super.dispose();
  }

  void _go(int page) {
    if (!_controller.hasClients) return;
    final (curve, duration) = WpMotion.curve(context, WpMotion.spatialSlow);
    if (duration == Duration.zero) {
      _controller.jumpToPage(page);
    } else {
      _controller.animateToPage(page, duration: duration, curve: curve);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.status;
    final imp = widget.imperial;
    final pad = MediaQuery.paddingOf(context);
    // The dock rises over the bottom of the pages by this much.
    const overlap = recordDockOverlap;
    // Indoors there is no map page: numbers and laps.
    final indoor = s.indoor;
    final numbersPage = Padding(
      padding: EdgeInsets.fromLTRB(20, pad.top + 8, 20, overlap + 8),
      child: LiveNumbersBound(
        deps: widget.deps,
        status: s,
        strap: widget.strap,
        imperial: imp,
        trail: widget.trail,
        awake: widget.awake,
        onAwake: widget.onAwake,
      ),
    );
    final mapPage = Stack(
      children: [
        Positioned.fill(
          child: LiveMap(
            deps: widget.deps,
            trail: widget.trail,
            topInset: pad.top,
            bottomInset: overlap + 92,
          ),
        ),
        Positioned(
          left: 16,
          right: 16,
          bottom: overlap + 16,
          child: LiveMapCard(
            status: s,
            imperial: imp,
            paceFor: shortPace(
              pace(
                s.distanceM,
                s.movingMs / 1000,
                imp,
              ).replaceAll(RegExp(r' /.*'), ''),
            ),
          ),
        ),
      ],
    );
    final lapsPage = Padding(
      padding: EdgeInsets.fromLTRB(20, pad.top + 8, 20, overlap + 8),
      child: LiveLaps(status: s, trail: widget.trail, imperial: imp),
    );
    return PageView(
      controller: _controller,
      onPageChanged: (i) {
        WpHaptics.play(WpHaptic.select);
        widget.pager?._shown(i);
      },
      children: indoor
          ? [numbersPage, lapsPage]
          : [numbersPage, mapPage, lapsPage],
    );
  }
}

/// Live share is on: who sees you, and one tap to stop it. Always shown while it runs, so a
/// share never happens without you knowing (docs/adr/0009-live-share.md).
class LiveShareLine extends StatelessWidget {
  const LiveShareLine({super.key, required this.viewers, this.onStop});
  final List<String> viewers;
  final VoidCallback? onStop;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final names = viewers.map((v) => v.split('@').first).join(', ');
    return Semantics(
      container: true,
      label: 'Live share on, with $names',
      child: Row(
        children: [
          Icon(WpIcons.filled(WpIcons.record), size: 20, color: c.danger),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Live: $names',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: c.ink,
              ),
            ),
          ),
          if (onStop != null)
            WpButton.text(onPressed: onStop, child: const Text('Stop sharing')),
        ],
      ),
    );
  }
}

/// The wide layout's second pane for a sport without distance: nothing to map or lap, said
/// plainly rather than offering a Lap that is not there.
class _TimeOnlyNote extends StatelessWidget {
  const _TimeOnlyNote();

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(Sp.l),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(WpIcons.time, size: 40, color: c.inkMuted),
            const SizedBox(height: Sp.m),
            Text(
              'Time and heart rate only: this sport has no distance, so no laps or map.',
              textAlign: TextAlign.center,
              style: TextStyle(color: c.inkMuted),
            ),
          ],
        ),
      ),
    );
  }
}
