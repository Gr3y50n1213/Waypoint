import 'dart:async';

import 'social_service.dart';

import 'package:material_ui/material_ui.dart';

import 'adaptive.dart';
import 'backend.dart';
import 'deps.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_haptics.dart';
import 'design/wp_overlays.dart';
import 'detail.dart';
import 'diagnostics.dart';
import 'finish_view.dart';
import 'live_resume.dart';
import 'format.dart';
import 'manual_entry_page.dart';
import 'models.dart';
import 'route_follow.dart';
import 'route_turns.dart';
import 'record_dock.dart';
import 'record_idle.dart';
import 'record_live.dart';
import 'exercise_picker.dart';
import 'sport_def.dart';
import 'session_plan.dart';
import 'strength_start.dart';
import 'workout.dart';
import 'workout_logger.dart';
import 'theme.dart';
import 'design/wp_icons.dart';
import 'design/wp_shapes.dart';

/// Record. One screen with four states: ready to start, recording, finishing (name it and save
/// it), and an unfinished recording found after the app or phone stopped.
class RecordScreen extends StatefulWidget {
  const RecordScreen({
    super.key,
    required this.deps,
    this.pollEvery = const Duration(seconds: 1),
  });
  final AppDeps deps;
  final Duration pollEvery;

  @override
  State<RecordScreen> createState() => _RecordScreenState();
}

class _RecordScreenState extends State<RecordScreen>
    with WidgetsBindingObserver {
  PermissionState? _perm;
  GpsState? _gps;
  PendingRecovery? _pending;
  LiveStatus? _status;

  /// The path so far and the current lap, for the recording screen.
  final _trail = LiveTrail();
  HrStatus _hr = HrStatus.none;
  int? _battery;
  bool? _restricted;

  /// The sport being counted down to, and the seconds left; null when no countdown runs.
  (int, int)? _countdown;
  Timer? _countdownTimer;
  bool _busy = false;
  bool _awake = false;
  bool _reviewing = false;

  // ---- live share (docs/adr/0009-live-share.md): only while this recording runs ----
  LiveSession? _live;

  /// The recording's own clock (elapsed ms) at the last update.
  int _liveSentAt = 0;
  bool _liveSending = false;

  /// The share is kept beyond this screen, and picked up once when the screen comes back.
  late final LiveResume _liveKept = LiveResume(
    widget.deps.backend,
    widget.deps.live,
    () => widget.deps.account.session?.accountId,
  );
  bool _livePicked = false;

  /// When the running recording began, by the wall clock (its elapsed time counts pauses).
  static int _startedWall(LiveStatus st) =>
      DateTime.now().millisecondsSinceEpoch - st.elapsedMs;

  /// "Live: jordan, samir" for the screen and the notification.
  static String liveText(List<String> viewers) =>
      'Live: ${viewers.map((v) => v.split('@').first).join(', ')}';

  Future<void> _startLive(int sport) async {
    final o = widget.deps.settings.optionsFor(sport);
    final live = widget.deps.live;
    if (!o.liveOn || o.liveTo.isEmpty || !live.available || _live != null) {
      return;
    }
    // A new share for this recording: nothing kept from before is picked up over it.
    _livePicked = true;
    try {
      final s = await live.start(o.liveTo);
      if (!mounted || _status == null) {
        // The recording ended while the share was starting: end the share too.
        unawaited(
          live.end(s).catchError((Object e) => AppLog.add('live share', e)),
        );
        return;
      }
      setState(() => _live = s);
      unawaited(widget.deps.phone.liveLabel(liveText(s.viewers)));
      final st = _status;
      if (st != null) unawaited(_liveKept.save(s, _startedWall(st)));
    } on SocialException catch (e) {
      if (mounted) {
        setState(() => _message = 'Live share did not start: ${e.message}');
      }
    }
  }

  /// Ends live share at once: for everyone watching, and on the server.
  Future<void> _stopLive() async {
    final s = _live;
    if (s == null) return;
    _live = null;
    if (mounted) setState(() {});
    unawaited(widget.deps.phone.liveLabel(null));
    try {
      await widget.deps.live.end(s);
      await _liveKept.clear();
    } on SocialException catch (e) {
      // Still kept: the next pick-up ends it.
      AppLog.add('live share end', e);
    }
  }

  /// Once per screen: a share kept from before this screen (Android closed it while the
  /// recording went on) carries on for the same recording, or is ended (live_resume.dart).
  Future<void> _pickUpLive(LiveStatus? status) async {
    final LiveSession? s;
    final bool ended;
    try {
      (s, ended) = await _liveKept.pickUp(
        status == null ? null : _startedWall(status),
      );
    } on Object catch (e) {
      // A damaged note of a running share: logged, and the recording goes on without it
      // (review LOW 2026-11-25).
      AppLog.add('live share pick-up', e);
      return;
    }
    if (!mounted) return;
    if (s != null && _live == null) {
      // Sent again at once (_liveSentAt 0); a recording that ended meanwhile stops it.
      _liveSentAt = 0;
      setState(() => _live = s);
      unawaited(widget.deps.phone.liveLabel(liveText(s.viewers)));
    } else if (ended) {
      unawaited(widget.deps.phone.liveLabel(null));
      if (status != null) {
        setState(
          () => _message =
              'Live share ended: Waypoint was closed during the recording.',
        );
      }
    }
  }

  /// Every 30 seconds while moving, every 2 minutes while paused. Inside a privacy zone (unless
  /// that is turned off) and in the first 200 m, the position stays on this phone.
  void _maybeSendLive(LiveStatus st) {
    final s = _live;
    if (s == null || _liveSending) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final paused = st.state != RunState.moving;
    // Timed by the recording's clock, so a busy or sleeping phone keeps the same rhythm.
    if (s.seq > 0 && st.elapsedMs - _liveSentAt < (paused ? 120000 : 30000)) {
      return;
    }
    _liveSentAt = st.elapsedMs;
    _liveSending = true;
    final lat = st.lastLat, lon = st.lastLon;
    final inZone =
        widget.deps.settings.liveHidesZones &&
        lat != null &&
        lon != null &&
        // Inside any place's widest circle: your zones and the areas made for you, so arriving
        // home is hidden (ADR 0032). Until they are read, everywhere counts (fail closed).
        (!widget.deps.privacy.loaded ||
            widget.deps.privacy.liveCircles.any((c) => c.contains(lat, lon)));
    if (!widget.deps.privacy.loaded) unawaited(widget.deps.privacy.ready());
    final u = LiveUpdate(
      timeMs: now,
      distanceM: st.distanceM,
      movingS: st.movingMs ~/ 1000,
      paused: paused,
      lat: lat,
      lon: lon,
      hidden: st.distanceM < 200 || inZone,
    );
    final started = _startedWall(st);
    widget.deps.live
        .send(s, u)
        // Kept only while it is still this screen's share: a send that lands after Stop or the
        // end of the recording must not bring a cleared record back (review A6).
        .then((_) => identical(_live, s) ? _liveKept.save(s, started) : null)
        .catchError((Object e) => AppLog.add('live share', e))
        .whenComplete(() => _liveSending = false);
  }

  void _liveFollows(LiveStatus? status) {
    if (!_livePicked && _live == null) {
      _livePicked = true;
      unawaited(_pickUpLive(status));
    }
    if (status != null) {
      _maybeSendLive(status);
    } else if (_live != null) {
      // Stopped from the notification, or saved: the share ends with the recording.
      unawaited(_stopLive());
    }
  }

  String? _message;
  Timer? _timer;

  Backend get _b => widget.deps.backend;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.deps.finishAsked.addListener(_finishAsked);
    widget.deps.startAsked.addListener(_startAsked);
    widget.deps.settings.addListener(_sportMaybeChanged);
    _refresh();
    _timer = Timer.periodic(widget.pollEvery, (_) => _poll());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.deps.finishAsked.removeListener(_finishAsked);
    widget.deps.startAsked.removeListener(_startAsked);
    widget.deps.settings.removeListener(_sportMaybeChanged);
    _timer?.cancel();
    _countdownTimer?.cancel();
    _pager.dispose();
    widget.deps.immersive.value = false;
    final live = _live;
    if (live != null) {
      unawaited(
        widget.deps.live
            .end(live)
            .then((_) => _liveKept.clear())
            .catchError((Object e) => AppLog.add('live share', e)),
      );
      unawaited(widget.deps.phone.liveLabel(null));
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _timer ??= Timer.periodic(widget.pollEvery, (_) => _poll());
      _refresh();
    } else if (state == AppLifecycleState.paused &&
        _status == null &&
        !_reviewing) {
      // Nothing is recording and nobody is looking: no need to ask every second. While
      // recording the checks go on, because they draw the live trail on the map.
      _timer?.cancel();
      _timer = null;
    }
  }

  static bool _same(LiveStatus? a, LiveStatus? b) =>
      identical(a, b) ||
      (a != null &&
          b != null &&
          a.storageFull == b.storageFull &&
          a.state == b.state &&
          a.distanceM == b.distanceM &&
          a.elapsedMs == b.elapsedMs &&
          a.movingMs == b.movingMs &&
          a.points == b.points &&
          a.laps == b.laps &&
          a.lastHr == b.lastHr &&
          a.lastLat == b.lastLat &&
          a.lastLon == b.lastLon);

  static bool _sameHr(HrStatus? a, HrStatus? b) =>
      identical(a, b) ||
      (a != null &&
          b != null &&
          a.state == b.state &&
          a.name == b.name &&
          a.bpm == b.bpm);

  /// The tab bar and rail are hidden while recording or finishing (a full-screen task).
  void _syncImmersive() {
    final on = _status != null || _reviewing;
    if (widget.deps.immersive.value != on) {
      // After the frame, so the shell never rebuilds in the middle of this build.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.deps.immersive.value = on;
      });
    }
  }

  bool _finishWanted = false;

  /// The sport chosen when Record last looked: a change to one that uses GPS asks for the GPS
  /// tile again (an indoor sport skips it).
  int? _chosenSport;

  void _sportMaybeChanged() {
    final now = recordStartInfo(widget.deps.settings, _perm).sport;
    if (now == _chosenSport) return;
    _chosenSport = now;
    if (_status == null && !_busy) unawaited(_refresh());
  }

  /// The workout a strength recording begins with (a routine's plan), until it has started.
  WorkoutLog? _workoutToBegin;
  bool _workoutResumeTried = false;

  /// Strength: choose a routine or an empty workout first; Back starts nothing.
  Future<void> _startWorkout(int sport) async {
    final plan = await Navigator.of(context).push<WorkoutLog>(
      MaterialPageRoute(builder: (_) => StrengthStartPage(deps: widget.deps)),
    );
    if (plan == null || !mounted) return;
    _workoutToBegin = plan;
    await _start(sport);
  }

  /// Keeps the workout logger in step with the recording: picks a running workout up again when
  /// the app is opened during one, and lets go once the recording is gone.
  void _workoutFollows(LiveStatus? st) {
    final w = widget.deps.workout;
    if (st != null && !w.active && !_workoutResumeTried) {
      _workoutResumeTried = true;
      unawaited(w.resume());
    }
    if (st == null) {
      _workoutResumeTried = false;
      if (w.active && !_reviewing) w.end();
    }
  }

  Future<void> _addExercise() async {
    final picked = await pickExercises(context, widget.deps);
    if (picked.isNotEmpty) await widget.deps.workout.addExercises(picked);
  }

  /// Finish was pressed in the recording notification. Once the screen knows a recording is
  /// running it finishes it, as holding Finish does; with nothing running there is nothing to do.
  /// A widget asked to start: begin now unless something is already under way.
  void _startAsked() {
    final sport = widget.deps.startAsked.value;
    // Still reading the phone's state (a cold start from the widget): _refresh asks again when done.
    if (sport == null || _perm == null) return;
    widget.deps.startAsked.value = null;
    if (_status != null ||
        _countdown != null ||
        _reviewing ||
        _pending != null ||
        _busy) {
      return;
    }
    unawaited(_start(sport));
  }

  void _finishAsked() {
    _finishWanted = true;
    _refresh();
  }

  void _maybeFinish() {
    if (!_finishWanted || !mounted) return;
    _finishWanted = false;
    if (_status != null && !_reviewing && !_busy) _finish();
  }

  // Each refresh takes a number; only the newest one may change the screen. An older one that
  // finishes late (it started before a save) would otherwise show the saved recording as
  // unfinished for a moment.
  int _refreshes = 0;

  Future<void> _refresh() async {
    final mine = ++_refreshes;
    try {
      final perm = await _b.permissions();
      final status = await _b.status();
      final pending = status == null ? await _b.pending() : null;
      final battery = await _b.batteryPercent();
      final hr = await _b.hrStatus();
      final restricted = await _b.batteryRestricted();
      // Only while choosing a sport: a recording has its own GPS.
      // Asking starts a light GPS listener for half a minute: only when the chosen sport will
      // use GPS (an indoor workout never needs your location; found on the A13, 2026-11-13).
      final chosen = recordStartInfo(widget.deps.settings, perm).sport;
      _chosenSport = chosen;
      final wantsGps = !widget.deps.settings.optionsFor(chosen).indoor;
      final gps = status == null && wantsGps ? await _b.gpsState() : null;
      if (!mounted || mine != _refreshes) return;
      _track(status);
      _liveFollows(status);
      _workoutFollows(status);
      setState(() {
        _perm = perm;
        _status = status;
        _pending = pending;
        _battery = battery;
        _hr = hr;
        _restricted = restricted;
        _gps = gps;
      });
      if (!_settled) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _settled = true);
      }
      _syncImmersive();
      _maybeFinish();
      _startAsked();
    } on BackendError catch (e) {
      AppLog.add('record refresh', e);
      if (mounted) setState(() => _message = e.message);
    }
  }

  void _track(LiveStatus? status) {
    if (status == null) {
      _trail.reset();
      _pager.reset();
    } else {
      _trail.add(status);
      final lat = status.lastLat, lon = status.lastLon;
      // The area around you is saved while you record, even with signal.
      if (lat != null && lon != null) {
        widget.deps.autoMaps.recordingAt(lat, lon);
      }
    }
    _followRoute(status);
  }

  /// Off the followed route or back on it, worked out at every reading (not only on the map
  /// page): voice cues say so, and the notification says how far is left.
  bool? _offRoute;
  String? _routeLeftSent;

  /// Turn cues for the followed route (route_turns.dart), rebuilt when the route changes.
  RouteGuide? _guide;
  String? _guideId;

  void _followRoute(LiveStatus? status) {
    final phone = widget.deps.phone;
    final route = widget.deps.followRoute.value;
    final lat = status?.lastLat, lon = status?.lastLon;
    if (status == null || route == null || lat == null || lon == null) {
      if (_routeLeftSent != null) unawaited(phone.routeLeft(null));
      _routeLeftSent = null;
      if (status == null || route == null) {
        _offRoute = null;
        _guide = null;
        _guideId = null;
      }
      widget.deps.routeTurn.value = null;
      return;
    }
    if (route.id != _guideId) {
      _guide = RouteGuide(route.points);
      _guideId = route.id;
    }
    final imperial = widget.deps.settings.imperial;
    final fast =
        sportByCode(recordStartInfo(widget.deps.settings, _perm).sport).main ==
        'speed';
    final cue = turnCueDistances(fast);
    final say = _guide!.update(
      lat,
      lon,
      earlyM: cue.early,
      nowM: cue.now,
      imperial: imperial,
    );
    if (say != null) {
      unawaited(phone.routeTurn(say, now: say.endsWith('now.')));
    }
    widget.deps.routeTurn.value = _guide!.chipText(cue.early * 2, imperial);
    final off = distanceToRoute(route.points, lat, lon);
    if (off != null) {
      final isOff = _offRoute == true
          ? off > onRouteWithinM
          : off > offRouteBeyondM;
      if (_offRoute != null && isOff != _offRoute) {
        unawaited(phone.routeCue(off: isOff));
      }
      _offRoute = isOff;
    }
    final left = routeLeftM(route.points, lat, lon);
    if (left != null) {
      final imp = widget.deps.settings.imperial;
      final text =
          '${(imp ? left / 1609.344 : left / 1000).toStringAsFixed(1)} ${distanceUnit(imp)} to go';
      if (text != _routeLeftSent) {
        _routeLeftSent = text;
        unawaited(phone.routeLeft(text));
      }
    }
  }

  Future<void> _poll() async {
    if (_busy) return;
    try {
      final status = await _b.status();
      final hr = status != null ? await _b.hrStatus() : _hr;
      if (!mounted) return;
      final wasRecording = _status != null;
      _track(status);
      _liveFollows(status);
      _workoutFollows(status);
      // Only redraw when something changed: while idle this runs every second behind every
      // other tab, and a redraw there would cost the screen in front.
      if (!_same(_status, status) || !_sameHr(_hr, hr)) {
        setState(() {
          _status = status;
          _hr = hr;
        });
      }
      _syncImmersive();
      if (wasRecording && status == null && !_reviewing) {
        // Stopped from the notification: the service saved it.
        _setAwake(false);
        widget.deps.logRevision.value++;
        setState(() => _message = 'Activity saved. Find it in the Log tab.');
      }
    } on BackendError catch (e) {
      // Transient; the next tick tries again.
      AppLog.add('record poll', e);
    }
  }

  void _setAwake(bool on) {
    if (_awake == on) return;
    _awake = on;
    _b.keepAwake(on).catchError((Object e) {
      AppLog.add('keep screen on', e);
      if (mounted) {
        setState(
          () => _message = 'Could not keep the screen on. It may switch off while you record.',
        );
      }
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await action();
    } on BackendError catch (e) {
      if (mounted) setState(() => _message = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    await Future<void>.delayed(const Duration(milliseconds: 600));
    await _refresh();
  }

  static const _needsLocation =
      'Waypoint needs location access to record. Turn it on for Waypoint in your phone settings (Apps, Waypoint, Permissions).';
  static const _needsActivity =
      'Recording indoors needs Physical activity access. Turn it on for Waypoint in your phone settings (Apps, Waypoint, Permissions).';

  /// The recording notification (Pause, Finish) needs Android's permission on 13 and newer.
  /// Outdoors it is asked with location; indoors on its own. Asked, never required.
  Future<void> _askNotifications() async {
    try {
      if (!(await _b.permissions()).notifications) {
        await _b.requestNotifications();
      }
    } on BackendError catch (e) {
      AppLog.add('notification permission', e);
    }
  }

  void _say(String message) {
    if (mounted) setState(() => _message = message);
  }

  /// Carries on the found recording. Access may have gone since it began (taking it away closes
  /// the app), so it is asked for again first, and a recording that still does not start is said.
  Future<void> _continue(PendingRecovery p) async {
    if (p.indoor) {
      if (!await _b.indoorPermission() && !await _b.indoorRequestPermission()) {
        _say(_needsActivity);
        return;
      }
    } else {
      var perm = await _b.permissions();
      if (!perm.location) perm = await _b.requestPermissions();
      if (!perm.location) {
        _say(_needsLocation);
        return;
      }
    }
    await _b.recover();
    // The recording service starts a moment later.
    for (var i = 0; i < 20 && await _b.status() == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    if (await _b.status() == null) {
      _say('The recording could not carry on. You can still save what was recorded.');
    }
  }

  Future<void> _start(int sport) async {
    final o = widget.deps.settings.optionsFor(sport);
    if (o.indoor) {
      // No GPS indoors. Android 14 and newer need Physical activity access for a workout
      // recording, step counter or not; it also counts steps when there is one and no
      // treadmill or footpod is connected.
      if (!await _b.indoorPermission() && !await _b.indoorRequestPermission()) {
        _say(_needsActivity);
        return;
      }
      // Before Android 14 the recording needs nothing, but steps (for cadence) still need
      // Physical activity access: asked for, never required (review LOW 2026-11-25).
      if (!await _b.stepsPermission()) await _b.stepsRequestPermission();
      await _askNotifications();
      if (o.countdownS > 0) {
        _startCountdown(sport, o.countdownS);
        return;
      }
      await _go(sport);
      return;
    }
    var perm = _perm;
    if (perm == null || !perm.location) {
      perm = await _b.requestPermissions();
      if (mounted) setState(() => _perm = perm);
    }
    if (!perm.location) {
      _say(_needsLocation);
      return;
    }
    if (o.countdownS > 0) {
      _startCountdown(sport, o.countdownS);
      return;
    }
    await _go(sport);
  }

  /// Starts recording now, with the sport's options.
  Future<void> _go(int sport) async {
    final s = widget.deps.settings;
    final o = s.optionsFor(sport);
    s.useSport(sport);
    await _run(
      () => _b.start(
        sport,
        autoPause: o.autoPause,
        cues: o.cues,
        voice: s.voice.encode(),
        imperial: s.imperial,
        // A session plan (yoga and the like) or an interval workout: the coach follows it.
        intervals:
            (takesSessionPlan(sport)
                    ? widget.deps.strength.plan(s.sessionPlanFor(sport))
                    : null)
                ?.stepsJson() ??
            (o.intervalsOn && !takesSessionPlan(sport)
                ? o.intervals.stepsJson()
                : null),
        indoor: o.indoor,
      ),
    );
    // A share kept from an earlier recording is never carried into this one (review A6): it is
    // retired first, then this recording's share starts (in that order, so the new one is not
    // the one retired), without holding up the start if the network is slow.
    _livePicked = true;
    unawaited(() async {
      await _liveKept.retire();
      // Live share follows you on a map: nothing to share indoors.
      if (mounted && _message == null && !o.indoor) await _startLive(sport);
    }());
    final plan = _workoutToBegin;
    _workoutToBegin = null;
    if (_message == null && loggedAsWorkout(sport)) {
      // Started from a widget too: a strength recording always has its logger.
      final from = widget.deps.strength.routines
          .where((r) => r.id == plan?.routine)
          .firstOrNull;
      unawaited(
        widget.deps.workout.begin(
          plan ?? const WorkoutLog(),
          planned: from?.planned ?? const {},
        ),
      );
    }
  }

  void _startCountdown(int sport, int seconds) {
    _countdownTimer?.cancel();
    setState(() => _countdown = (sport, seconds));
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      final c = _countdown;
      if (!mounted || c == null) {
        t.cancel();
        return;
      }
      if (c.$2 <= 1) {
        t.cancel();
        setState(() => _countdown = null);
        _go(c.$1);
      } else {
        setState(() => _countdown = (c.$1, c.$2 - 1));
      }
    });
  }

  void _cancelCountdown() {
    _workoutToBegin = null;
    _countdownTimer?.cancel();
    setState(() => _countdown = null);
  }

  Future<void> _allowBackground() async {
    try {
      await _b.requestBatteryExemption();
    } on BackendError catch (e) {
      AppLog.add('battery exemption', e);
      if (mounted) {
        setState(
          () => _message = 'Could not open the battery setting. In your phone settings, set Waypoint\'s battery use to Unrestricted.',
        );
      }
    }
    // The answer arrives when the app comes back to the front (see didChangeAppLifecycleState).
  }

  Future<void> _addManually(int sport) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => ManualEntryPage(
          deps: widget.deps,
          initialSport: sport,
          // From Record, a swim to add by hand is a pool swim (open water records live).
          pool: sportByCode(sport).key == 'swim',
        ),
      ),
    );
    if (saved == true && mounted) {
      setState(() => _message = 'Activity added. Find it in the Log tab.');
    }
  }

  /// Finish was held down, so it is deliberate: straight to naming, saving or discarding.
  Future<void> _finish() async {
    final w = widget.deps.workout;
    final open = w.log.setsPlanned - w.log.setsDone;
    if (w.active && open > 0) {
      final ok = await showWpConfirm(
        context,
        title: 'Finish the workout?',
        message:
            '$open ${open == 1 ? 'set is' : 'sets are'} not ticked and will be left out.',
        confirm: 'Finish',
        cancel: 'Keep going',
      );
      if (!ok || !mounted) return;
      await w.dropUnticked();
    }
    WpHaptics.play(WpHaptic.success);
    unawaited(_stopLive());
    setState(() => _reviewing = true);
    _syncImmersive();
    await _run(() async {
      await _b.finishRecording();
      // The recording appears as pending a moment after the service stops.
      for (var i = 0; i < 20 && await _b.pending() == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
    });
    _setAwake(false);
  }

  void _reviewDone(String message) {
    // The recording is over, so the next one starts free unless a route is chosen again.
    widget.deps.followRoute.value = null;
    widget.deps.workout.end();
    setState(() {
      _reviewing = false;
      _message = message;
    });
    _syncImmersive();
    _refresh();
  }

  Widget? get _banner {
    final m = _message;
    if (m == null) return null;
    final good =
        m.startsWith('Activity') ||
        m.startsWith('Saved') ||
        m.startsWith('Recording discarded');
    return NoticeBanner(
      m,
      tone: good ? PillTone.positive : PillTone.warning,
      icon: good ? WpIcons.done : WpIcons.info,
    );
  }

  @override
  Widget build(BuildContext context) {
    final phase = _phase;
    // Ready to start and recording share one frame, so the dock under them stays put and
    // morphs (ADR 0024); the countdown, the Save screen and a found recording fade through.
    final docked = phase == 'idle' || phase == 'live';
    return _fadeThrough(
      context,
      KeyedSubtree(
        key: ValueKey(docked ? 'docked' : phase),
        child: docked ? _docked(context) : _body(context),
      ),
    );
  }

  Widget _fadeThrough(BuildContext context, Widget child) {
    final still = MediaQuery.disableAnimationsOf(context);
    return AnimatedSwitcher(
      duration: still ? Duration.zero : const Duration(milliseconds: 300),
      reverseDuration: still
          ? Duration.zero
          : const Duration(milliseconds: 150),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeIn,
      transitionBuilder: (child, a) => FadeTransition(
        opacity: a,
        child: ScaleTransition(
          scale: Tween(begin: 0.96, end: 1.0).animate(a),
          child: child,
        ),
      ),
      child: child,
    );
  }

  /// The page the phone's recording view is on, shared with the dock's side button.
  final _pager = LivePager();

  /// Whether the last dock built was recording: a new one (back from the Save screen) starts
  /// there and morphs back to Start.
  bool _dockWasLive = false;

  /// False until the first look at the phone's state is on screen: opening Record during a
  /// recording shows the recording controls at once, without the start morph.
  bool _settled = false;

  Widget _framed(Widget child) {
    final banners = [
      // Said for as long as it lasts: nothing more can be written to the recording.
      if (_status?.storageFull ?? false)
        const NoticeBanner(
          'Storage is full, so the recording is not being saved. Free some space on this phone.',
          tone: PillTone.danger,
          icon: WpIcons.error,
        ),
      ?_banner,
    ];
    return Column(
      children: [
        for (final banner in banners)
          Padding(
            padding: const EdgeInsets.fromLTRB(Sp.l, Sp.l, Sp.l, 0),
            child: banner,
          ),
        Expanded(child: child),
      ],
    );
  }

  /// Ready to start or recording, with the Record dock underneath (on a wide window, under the
  /// left pane). Only the content above the dock fades through.
  Widget _docked(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.deps.settings,
      _pager,
      widget.deps.workout,
    ]),
    builder: (context, _) {
      final deps = widget.deps;
      final settings = deps.settings;
      final live = _status;
      final size = MediaQuery.sizeOf(context);
      final wide = size.width >= twoPaneMinWidthDp;
      final fold = foldOf(context);
      final tabletop = wide && live != null && fold != null && !fold.vertical;
      final info = recordStartInfo(settings, _perm);
      final sport = info.sport;
      final dock = RecordDock(
        idle: DockIdle(
          sport: sport,
          gps: info.gps,
          needsLocation: info.needsLocation,
          busy: _busy,
          strap: _hr,
          onStart: () => !info.gps
              ? _addManually(sport)
              : loggedAsWorkout(sport)
              ? _startWorkout(sport)
              : _start(sport),
          onManual: () => _addManually(sport),
          onOptions: () =>
              showSportOptions(context, sport, settings, deps: deps),
          onSensor: () => showSensorsSheet(context, deps.backend),
        ),
        live: live == null ? null : _dockLive(live, phone: !wide),
        glove: settings.gloveMode,
        wasLive: _dockWasLive,
        jump: !_settled,
      );
      _dockWasLive = live != null;
      Widget withDock(Widget content) => Column(
        children: [
          Expanded(child: content),
          WpOverlapTop(overlap: recordDockOverlap, child: dock),
        ],
      );
      Widget fade(Widget child) => _fadeThrough(
        context,
        KeyedSubtree(
          key: ValueKey(live == null ? 'idle' : 'live'),
          child: child,
        ),
      );
      Widget idle(IdlePane pane) => RecordIdle(
        deps: deps,
        permission: _perm,
        gpsFix: _gps,
        strap: _hr,
        battery: _battery,
        message: _banner,
        pane: pane,
        batteryRestricted: _restricted,
        onAllowBackground: _allowBackground,
        onOpenActivity: (it) => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => DetailPage(deps: deps, id: it.id),
          ),
        ),
      );
      // A strength workout: the logger takes the numbers' place (the map's side keeps them).
      Widget liveView(LiveStatus s, LivePane pane) =>
          deps.workout.active && pane != LivePane.right
          ? WorkoutLogger(deps: deps, status: s)
          : RecordLive(
              deps: deps,
              status: s,
              strap: _hr,
              awake: _awake,
              onAwake: (v) => setState(() => _setAwake(v)),
              pane: deps.workout.active ? LivePane.left : pane,
              pager: _pager,
              trail: _trail,
              liveTo: _live?.viewers,
              onStopLive: _stopLive,
            );
      if (tabletop) {
        // The fold runs across the screen: numbers and map above it, the dock below.
        return SafeArea(
          child: withDock(_framed(liveView(live, LivePane.tabletop))),
        );
      }
      if (wide) {
        // On a foldable held open like a book the split sits on the fold (TwoPane).
        return SafeArea(
          bottom: live != null,
          child: TwoPane(
            listWidth: live == null
                ? ((size.width - 100) * 0.46).clamp(420.0, 640.0)
                : size.width * 0.45,
            divider: live == null,
            list: withDock(
              fade(
                live == null
                    ? idle(IdlePane.choose)
                    : _framed(liveView(live, LivePane.left)),
              ),
            ),
            detail: fade(
              live == null
                  ? idle(IdlePane.status)
                  : liveView(live, LivePane.right),
            ),
          ),
        );
      }
      return withDock(
        fade(
          live == null
              ? idle(IdlePane.all)
              : _framed(liveView(live, LivePane.phone)),
        ),
      );
    },
  );

  /// The recording controls: on a phone with the page dots above and the side button for the
  /// next page; on a wide window Finish takes the side button's place.
  DockLive _dockLive(LiveStatus live, {required bool phone}) {
    final workout = widget.deps.workout.active;
    final side = phone && !workout
        ? liveSideFor(indoor: live.indoor, page: _pager.page)
        : null;
    return DockLive(
      status: live,
      busy: _busy,
      onPause: () => _run(() => _b.pause(live.state != RunState.paused)),
      onLap:
          sportByCode(recordStartInfo(widget.deps.settings, _perm).sport)
              .showsDistance
          ? () => _run(_b.lap)
          : null,
      onFinish: _finish,
      side: phone && workout
          ? DockSide(
              icon: WpIcons.add,
              label: 'Add exercise',
              onTap: _addExercise,
            )
          : side == null
          ? null
          : DockSide(
              icon: side.$1,
              label: side.$2,
              onTap: () => _pager.go(side.$3),
            ),
      top: phone && !workout
          ? LiveDockTop(
              status: live,
              page: _pager.page,
              liveTo: _live?.viewers,
              onStopLive: _stopLive,
            )
          : null,
    );
  }

  /// Which of the Record views is showing, so a change between them fades through.
  String get _phase => _reviewing
      ? 'finish'
      : _countdown != null
      ? 'countdown'
      : _status != null
      ? 'live'
      : _pending != null
      ? 'recover'
      : 'idle';

  /// The views without the dock: the Save screen, the countdown and a found recording.
  Widget _body(BuildContext context) {
    if (_reviewing) {
      return FinishView(deps: widget.deps, onDone: _reviewDone);
    }
    final countdown = _countdown;
    if (countdown != null) {
      return CountdownView(
        sport: countdown.$1,
        secondsLeft: countdown.$2,
        onCancel: _cancelCountdown,
      );
    }
    final pending = _pending!;
    return SafeArea(
      child: _framed(
        ContentColumn(
          child: ListView(
            padding: const EdgeInsets.all(Sp.l),
            children: [_recovery(context, pending)],
          ),
        ),
      ),
    );
  }

  // ---- unfinished recording ----

  Widget _recovery(BuildContext context, PendingRecovery p) {
    final theme = Theme.of(context);
    final c = context.wp;
    return WpCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(WpIcons.restore, color: c.warning),
              const SizedBox(width: Sp.s),
              Expanded(
                child: Text(
                  'An unfinished recording was found',
                  style: theme.textTheme.titleMedium,
                ),
              ),
            ],
          ),
          const SizedBox(height: Sp.s),
          Text(
            '${sportLabels[p.sport.clamp(0, sportLabels.length - 1)]} started ${dateTime(p.startMs)}, ${p.points} saved points. '
            'The app or phone stopped while you were recording.',
          ),
          if (p.droppedBytes > 0)
            const Text(
              'The last moment before it stopped could not be read and was skipped.',
            ),
          const SizedBox(height: Sp.l),
          // At least 56 high, and taller when large text wraps a label (never spilling out).
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: WpButton.primary(
              onPressed: _busy ? null : () => _run(() => _continue(p)),
              child: const Text('Continue recording'),
            ),
          ),
          const SizedBox(height: Sp.s),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: WpButton.secondary(
              onPressed: _busy
                  ? null
                  : () => _run(() async {
                      await _b.savePending(null);
                      widget.deps.logRevision.value++;
                    }),
              child: const Text('Save what was recorded'),
            ),
          ),
          const SizedBox(height: Sp.s),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: WpButton.text(
              onPressed: _busy
                  ? null
                  : () async {
                      final sure = await showWpConfirm(
                        context,
                        title: 'Discard this recording?',
                        message: 'The recorded points are deleted. This cannot be undone.',
                        cancel: 'Keep it',
                        confirm: 'Discard',
                        destructive: true,
                      );
                      if (sure) await _run(_b.discardPending);
                    },
              child: const Text('Discard'),
            ),
          ),
        ],
      ),
    );
  }
}

/// The countdown before recording starts (the sport's Countdown option): a big number, the
/// sport, and Cancel. Recording starts by itself at zero.
class CountdownView extends StatelessWidget {
  const CountdownView({
    super.key,
    required this.sport,
    required this.secondsLeft,
    required this.onCancel,
  });
  final int sport;
  final int secondsLeft;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(Sp.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${sportLabels[sport.clamp(0, sportLabels.length - 1)]} starts in',
                style: t.textTheme.titleLarge,
              ),
              const SizedBox(height: Sp.l),
              Semantics(
                liveRegion: true,
                label: '$secondsLeft',
                excludeSemantics: true,
                // Already huge: not scaled again by the text size setting, and made smaller
                // rather than broken over two lines on a narrow screen.
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '$secondsLeft',
                    maxLines: 1,
                    textScaler: TextScaler.noScaling,
                    style: TextStyle(
                      fontSize: 160,
                      height: 1,
                      fontWeight: FontWeight.w800,
                      color: context.wp.ink,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: Sp.xl),
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 240, minHeight: 56),
                child: WpButton.secondary(
                  onPressed: onCancel,
                  child: const Text('Cancel'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
