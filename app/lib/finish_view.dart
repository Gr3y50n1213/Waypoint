import 'package:material_ui/material_ui.dart';

import 'adaptive.dart';
import 'backend.dart';
import 'deps.dart';
import 'design/components.dart';
import 'design/wp_stats.dart';
import 'design/wp_controls.dart';
import 'design/wp_layout.dart';
import 'design/wp_overlays.dart';
import 'diagnostics.dart';
import 'format.dart';
import 'heart_rate_public.dart';
import 'models.dart';
import 'training_load.dart' show effortWords;
import 'effort_sheet.dart';
import 'theme.dart';
import 'design/wp_icons.dart';
import 'design/wp_haptics.dart';
import 'compose_page.dart';
import 'media_widgets.dart';
import 'post_media.dart';
import 'route_show_page.dart';
import 'social_screens.dart';
import 'social_service.dart';
import 'design/wp_loading.dart';
import 'sport_picker.dart';
import 'sport_def.dart';
import 'sport_kind.dart';
import 'sports_data.dart';
import 'workout.dart';
import 'workout_controller.dart';

/// "Finish and save": shown after Finish. The recording is still unsaved here. Name it, change
/// the sport, then Save, or Discard. If the app closes first, nothing is lost: the recording comes
/// back as an unfinished recording.
class FinishView extends StatefulWidget {
  const FinishView({super.key, required this.deps, required this.onDone});
  final AppDeps deps;

  /// Called after saving or discarding, with a short message to show on Record.
  final void Function(String message) onDone;

  @override
  State<FinishView> createState() => _FinishViewState();
}

class _FinishViewState extends State<FinishView> {
  /// The post this activity is shared as, kept while the screen is open: a share tried again
  /// after its reply was lost updates it rather than making a second.
  final _postId = newItemId();
  ActivitySummary? _summary;
  final _name = TextEditingController();
  int _sport = 0;

  /// The kind of the sport that sets its calories (VR workout: the kind of game); '' for the
  /// sport's default.
  String _variant = '';

  /// How hard it felt, 1 to 10 (Borg CR-10), if said; for training load without heart rate.
  int? _effort;
  String? _nameError;
  String? _error;
  bool _busy = false;

  /// The activity's id once it is in the Log. A second Save goes on from it: the recording it
  /// came from is gone by then, so it is never saved twice (full review 2026-11-17).
  String? _savedId;
  bool _routineSaved = false;
  bool _loadFailed = false;

  /// A strength workout: keep it as a routine (or update the one it started from).
  bool _asRoutine = false;

  Routine? _startedFrom(WorkoutLog w) {
    for (final r in widget.deps.strength.routines) {
      if (r.id == w.routine) return r;
    }
    return null;
  }

  Backend get _b => widget.deps.backend;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final s = await _b.analyzePending();
      if (!mounted) return;
      if (s == null) {
        widget.onDone('There was nothing to save.');
        return;
      }
      final idx = sportKeys.indexOf(s.sport);
      setState(() {
        _summary = s;
        // A sport this version does not know stays Other, never Run.
        _sport = idx < 0 ? sportKeys.indexOf('other') : idx;
        _variant = s.variant;
        _name.text = defaultActivityName(s.startMs, sportLabels[_sport]);
      });
    } on BackendError catch (e) {
      AppLog.add('finish analyze', e);
      if (mounted) setState(() => _loadFailed = true);
    }
  }

  /// Who will see it once saved. Only you unless chosen.
  Audience _audience = Audience.onlyYou;

  /// Photos and videos to go with it, and the Route and map choice.
  final _media = <LocalMedia>[];
  int _preparing = 0;
  ActivityExtras? _extras;

  RouteShow get _show =>
      _extras?.show ?? widget.deps.extras.defaultShow(_summary?.sport ?? 'run');

  String get _showLabel => switch (_show.kind) {
    RouteShowKind.map => 'With map · ${_show.style.label}',
    RouteShowKind.route => 'Route only',
    RouteShowKind.none => 'No route',
  };

  Future<void> _routeAndMap() async {
    final s = _summary;
    if (s == null) return;
    FocusScope.of(context).unfocus();
    WpHaptics.play(WpHaptic.tap);
    final x = await Navigator.of(context).push<ActivityExtras>(
      MaterialPageRoute(
        builder: (_) => RouteAndMapPage(
          deps: widget.deps,
          item: LogItem('', s),
          name: _name.text,
          unsaved: (_extras ?? ActivityExtras(show: _show)).copyWith(
            media: [..._media],
          ),
        ),
      ),
    );
    if (x != null && mounted) setState(() => _extras = x);
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _nameError = 'Give it a name.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    // The same photo check as any other post, before anything is saved: going back from its
    // warning leaves the recording here, to choose other photos (safety review 2026-11-17, M3).
    var sensitive = false;
    if (_audience != Audience.onlyYou && _media.isNotEmpty) {
      final checked = await checkBeforePosting(context, widget.deps, [
        ..._media,
      ]);
      if (checked == null || !mounted) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      sensitive = checked;
    }
    // Heart rate in a public activity: asked once (heart_rate_public.dart).
    await askHeartRateOnce(
      context,
      widget.deps.settings,
      _audience,
      _summary?.avgHr,
    );
    if (!mounted) return;
    try {
      final id = _savedId ?? await _b.savePending(name);
      _savedId = id;
      final workout = _summary!.workout;
      if (id != null && workout != null && _asRoutine && !_routineSaved) {
        final from = _startedFrom(workout);
        await widget.deps.strength.saveRoutine(
          Routine.fromWorkout(
            from?.id ?? 'r${DateTime.now().microsecondsSinceEpoch}',
            from?.name ?? name,
            workout,
            DateTime.now().millisecondsSinceEpoch,
          ),
        );
        _routineSaved = true;
      }
      final known = sportKeys.indexOf(_summary!.sport);
      final original = known < 0 ? sportKeys.indexOf('other') : known;
      final kinds = calorieKinds(sportDefs[_sport]);
      final variant = kinds.isEmpty
          ? null
          : kindOrDefault(sportDefs[_sport], _variant);
      if (id != null &&
          (_sport != original || _effort != null || variant != null)) {
        await _b.editActivity(
          id,
          name: name,
          sport: _sport != original ? _sport : null,
          effort: _effort,
          variant: variant,
        );
      }
      // Its photos, videos and Route and map choice stay with it on this phone.
      if (id != null && (_media.isNotEmpty || _extras != null)) {
        final x = (_extras ?? ActivityExtras(show: _show)).copyWith(
          media: [..._media],
          sensitive: sensitive,
        );
        await widget.deps.extras.put(id, x, sport: sportKeys[_sport]);
      }
      widget.deps.logRevision.value++;
      var done = 'Saved. Find it in the Log tab.';
      if (id != null && _audience != Audience.onlyYou && _media.isNotEmpty) {
        // Photos and video can take a while: they go in the background, shown in the Feed.
        await widget.deps.postQueue.add(
          '',
          [..._media],
          _audience,
          activityId: id,
          sensitive: sensitive,
        );
        done = 'Saved. Sharing with your photos in the background; the Feed shows how it goes.';
      } else if (id != null && _audience != Audience.onlyYou) {
        // Saved first, then shared: a failed share never loses the activity.
        try {
          await widget.deps.social.share(
            LogItem(id, await _b.get(id)),
            _audience,
            postId: _postId,
          );
          done = _audience == Audience.anyone
              ? 'Saved and shared publicly.'
              : 'Saved and shared with your followers.';
        } on SocialException catch (e) {
          AppLog.add('share at save', e);
          // The post may have arrived with its reply lost: it waits under the same id and goes
          // when it can, so it is never posted twice (review LOW 2026-11-25).
          await widget.deps.postQueue.add(
            '',
            const [],
            _audience,
            activityId: id,
            sensitive: sensitive,
            postId: _postId,
          );
          done = e.offline
              ? 'Saved. It will be shared when the connection is back; the Feed shows how it goes.'
              : 'Saved, but not shared yet: ${e.message} It tries again by itself; the Feed shows how it goes.';
        }
      }
      if (id != null && workout != null) {
        // New bests, measured against every workout before this one.
        try {
          final recs = await _b.workoutRecords(id);
          if (recs.isNotEmpty) {
            done = '$done ${recordsText(recs, widget.deps.settings.imperial)}';
          }
        } on BackendError catch (e) {
          AppLog.add('workout records', e);
        }
      }
      WpHaptics.play(WpHaptic.success);
      widget.onDone(done);
    } on BackendError catch (e) {
      AppLog.add('finish save', e);
      if (mounted) {
        setState(
          () => _error = _savedId != null
              ? 'Saved in your Log, but the rest did not finish. Press Save to finish it.'
              : 'Could not save. Try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _discard() async {
    final ok = await showWpConfirm(
      context,
      title: 'Discard this recording?',
      message: 'The recorded points are deleted. This cannot be undone.',
      cancel: 'Keep it',
      confirm: 'Discard',
      destructive: true,
    );
    if (!ok) return;
    setState(() => _busy = true);
    try {
      await _b.discardPending();
      widget.onDone('Recording discarded.');
    } on BackendError catch (e) {
      AppLog.add('finish discard', e);
      if (mounted) setState(() => _error = 'Could not discard: ${e.message}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    if (_loadFailed) {
      return ListView(
        padding: const EdgeInsets.all(Sp.l),
        children: [
          const NoticeBanner(
            'Could not read the recording. It is still safe on this phone and will be offered again next time you open Record.',
            tone: PillTone.danger,
            icon: WpIcons.error,
          ),
          const SizedBox(height: Sp.l),
          WpButton.secondary(onPressed: _load, child: const Text('Try again')),
        ],
      );
    }
    final s = _summary;
    if (s == null) return const Center(child: WpLoading());
    return ListenableBuilder(
      listenable: widget.deps.settings,
      builder: (context, _) {
        final imp = widget.deps.settings.imperial;
        return SafeArea(
          child: ContentColumn(
            maxWidth: 640,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const WpLargeTitle('Save activity'),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
                    children: [
                      if (s.track.length > 1) ...[
                        TrackThumb(s.track, height: 110, radius: Rad.card),
                        const SizedBox(height: Sp.m),
                      ],
                      // A sport that measures no distance shows its time and heart rate only.
                      if (s.workout != null) ...[
                        WpStatRow(equal: true, [
                          WpStat(
                            'Exercises',
                            '${s.workout!.exercises.where((e) => e.sets.any((x) => x.done)).length}',
                          ),
                          WpStat('Sets', '${s.setsDone}'),
                          WpStat(
                            'Volume',
                            weightNumber(s.volumeKg, imp),
                            unit: weightUnit(imp),
                          ),
                        ]),
                        const SizedBox(height: Sp.s),
                      ],
                      if (!sportByKey(s.sport).showsDistance)
                        WpStatRow(equal: true, [
                          WpStat('Time', clock(s.movingS)),
                          WpStat(
                            'Avg HR',
                            s.avgHr == null ? '--' : '${s.avgHr!.round()}',
                            unit: s.avgHr == null ? null : 'bpm',
                          ),
                          WpStat(
                            'Max HR',
                            s.maxHr == null ? '--' : '${s.maxHr}',
                            unit: s.maxHr == null ? null : 'bpm',
                          ),
                        ])
                      else ...[
                        WpStatRow(equal: true, [
                          WpStat(
                            'Distance',
                            distance(s.distanceM, imp).split(' ').first,
                            unit: distanceUnit(imp),
                          ),
                          WpStat('Time', clock(s.movingS)),
                          WpStat(
                            'Pace',
                            shortPace(
                              pace(
                                s.distanceM,
                                s.movingS,
                                imp,
                              ).replaceAll(RegExp(r' /.*'), ''),
                            ),
                            unit: '/${distanceUnit(imp)}',
                          ),
                        ]),
                        WpStatRow(rule: true, equal: true, [
                          WpStat(
                            'Elev gain',
                            elevation(s.elevationGainM, imp).split(' ').first,
                            unit: imp ? 'ft' : 'm',
                          ),
                          WpStat(
                            'Avg HR',
                            s.avgHr == null ? '--' : '${s.avgHr!.round()}',
                            unit: s.avgHr == null ? null : 'bpm',
                          ),
                          const SizedBox.shrink(),
                        ]),
                      ],
                      const SizedBox(height: Sp.l),
                      WpTextField(
                        controller: _name,
                        decoration: InputDecoration(
                          labelText: 'Name',
                          errorText: _nameError,
                        ),
                        textInputAction: TextInputAction.done,
                        onChanged: (_) {
                          if (_nameError != null) {
                            setState(() => _nameError = null);
                          }
                        },
                      ),
                      const SizedBox(height: Sp.m),
                      WpFieldBox(
                        label: 'Sport',
                        value: sportLabels[_sport],
                        onTap: _busy
                            ? null
                            : () async {
                                final v = await pickSport(
                                  context,
                                  widget.deps.settings,
                                  title: 'Sport',
                                  selected: _sport,
                                );
                                if (v != null && v != _sport) {
                                  setState(() {
                                    _sport = v;
                                    _variant = '';
                                  });
                                }
                              },
                      ),
                      if (calorieKinds(sportDefs[_sport]).isNotEmpty) ...[
                        SportKindChoice(
                          sport: sportDefs[_sport],
                          selected: _variant,
                          onChanged: _busy
                              ? null
                              : (v) => setState(() => _variant = v),
                        ),
                        const SizedBox(height: Sp.s),
                      ],
                      if (s.workout != null && s.setsDone > 0)
                        WpCheckRow(
                          label: _startedFrom(s.workout!) == null
                              ? 'Save as a routine, to start it again'
                              : "Update the routine ${_startedFrom(s.workout!)!.name} with today's sets",
                          value: _asRoutine,
                          onChanged: _busy
                              ? null
                              : (v) => setState(() => _asRoutine = v),
                        ),
                      const SizedBox(height: Sp.m),
                      WpFieldBox(
                        label: 'How hard was it? (optional)',
                        value: _effort == null
                            ? 'Not set'
                            : '${_effort!} of 10 \u00b7 ${effortWords(_effort!)}',
                        onTap: _busy
                            ? null
                            : () async {
                                final v = await pickEffort(context, _effort);
                                if (v != null && mounted) {
                                  setState(() => _effort = v == 0 ? null : v);
                                }
                              },
                      ),
                      const SizedBox(height: Sp.m),
                      WpFieldBox(
                        label: 'Who can see it',
                        value: _audience.label,
                        onTap: _busy || !widget.deps.social.available
                            ? null
                            : () async {
                                final v = await pickAudience(
                                  context,
                                  _audience,
                                );
                                if (v != null) setState(() => _audience = v);
                              },
                      ),
                      const SizedBox(height: Sp.xs),
                      Padding(
                        padding: const EdgeInsets.only(left: Sp.xs),
                        child: Text(
                          widget.deps.social.available
                              ? 'Only you unless you choose. Shared copies leave out your privacy zones and the start and end.'
                              : 'Sign in under You to share with followers. Until then it stays on this phone.',
                          style: t.textTheme.bodySmall,
                        ),
                      ),
                      if (widget.deps.social.available) ...[
                        const WpGroupLabel('Photos and video'),
                        MediaStrip(
                          items: _media,
                          preparing: _preparing,
                          onAdd: _busy
                              ? null
                              : () => addPostMedia(
                                  context,
                                  widget.deps,
                                  _media,
                                  preparing: () => _preparing,
                                  onPreparing: (d) =>
                                      setState(() => _preparing += d),
                                  onChanged: () => setState(() {}),
                                ),
                          onRemove: (i) => setState(() => _media.removeAt(i)),
                          onReorder: (a, b) => setState(() {
                            final m = _media.removeAt(a);
                            _media.insert(b.clamp(0, _media.length), m);
                          }),
                        ),
                        const SizedBox(height: Sp.xs),
                        Text(
                          'Up to 5, one of them a video of up to a minute.',
                          style: t.textTheme.bodySmall,
                        ),
                        const SizedBox(height: Sp.m),
                        WpFieldBox(
                          label: 'Route and map',
                          value: _showLabel,
                          onTap: _busy ? null : _routeAndMap,
                        ),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: Sp.m),
                        NoticeBanner(
                          _error!,
                          tone: PillTone.danger,
                          icon: WpIcons.error,
                        ),
                      ],
                    ],
                  ),
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: context.wp.surface,
                    border: Border(top: BorderSide(color: context.wp.contour)),
                  ),
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, Sp.m, 20, Sp.xs),
                        child: SizedBox(
                          height: 62,
                          width: double.infinity,
                          child: WpButton.primary(
                            onPressed: _busy || _preparing > 0 ? null : _save,
                            child: const Text(
                              'Save',
                              style: TextStyle(fontSize: 20),
                            ),
                          ),
                        ),
                      ),
                      Center(
                        child: WpButton.text(
                          destructive: true,
                          onPressed: _busy ? null : _discard,
                          child: const Text('Discard'),
                        ),
                      ),
                      const SizedBox(height: Sp.s),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
