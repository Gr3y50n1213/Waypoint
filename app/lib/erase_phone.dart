import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'account_screens.dart';
import 'deps.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_layout.dart';
import 'design/wp_loading.dart';
import 'design/wp_overlays.dart';
import 'diagnostics.dart';
import 'theme.dart';

/// Deleting what Waypoint keeps on this phone (docs/adr/0019-deleting-your-data.md). Two ways in:
/// Settings, Delete data on this phone (the account, if any, stays on the server); and after
/// Delete account, when the person chooses not to keep their activities here.
///
/// The sheet asks (and backs up first when signed in); then a screen shows the real steps:
/// Signing out, Clearing this phone. The phone is cleared the way Android's own Clear storage
/// does it (every file, database, setting and key), and Android closes Waypoint when it is done.
/// Opened again, Waypoint says the phone is cleared ([ClearedWelcomePage]). A step that fails is
/// said on that screen, never swallowed. Workouts saved to Health Connect stay there.

/// What the sheet knows about the backup before deleting.
enum BackupState { none, checking, done, unfinished, off, skipped, healthOff }

/// How long the backup runs before the sheet offers to delete without waiting.
const eraseBackupPatience = Duration(seconds: 20);

/// How long signing out may take before the phone is cleared anyway (the server forgets the
/// sign-in when it expires).
const eraseSignOutPatience = Duration(seconds: 10);

/// Asks, then shows the steps while everything on this phone is deleted.
Future<void> deleteDataOnThisPhone(BuildContext context, AppDeps deps) async {
  final backup = await showWpSheet<BackupState>(
    context,
    tall: true,
    builder: (_) => _EraseSheet(deps: deps),
  );
  if (backup == null || !context.mounted) return;
  await Navigator.of(context).push(ErasingPage.route(deps, backup));
}

/// Straight to the steps, for a choice already confirmed (after Delete account).
Future<void> erasePhoneNow(BuildContext context, AppDeps deps) =>
    Navigator.of(context).push(ErasingPage.route(deps, BackupState.none));

class _EraseSheet extends StatefulWidget {
  const _EraseSheet({required this.deps});
  final AppDeps deps;

  @override
  State<_EraseSheet> createState() => _EraseSheetState();
}

class _EraseSheetState extends State<_EraseSheet> {
  late BackupState _backup;

  /// Ticked by the person when nothing (or not everything) is backed up.
  bool _understood = false;

  /// The backup is taking long: offer to delete without waiting.
  bool _slow = false;
  Timer? _patience;

  AppDeps get _d => widget.deps;

  /// Signed in when the sheet opened. Kept, so the words do not change if the sign-in expires
  /// while the backup runs (the account and its backup still exist).
  late final bool _signedIn = _d.account.session != null;

  @override
  void initState() {
    super.initState();
    if (!_signedIn || !_d.sync.available) {
      _backup = BackupState.none;
    } else if (!_d.account.canSync) {
      _backup = BackupState.off;
    } else {
      _backup = BackupState.checking;
      _patience = Timer(eraseBackupPatience, () {
        if (mounted) setState(() => _slow = true);
      });
      unawaited(_backUpFirst());
    }
  }

  @override
  void dispose() {
    _patience?.cancel();
    super.dispose();
  }

  /// A last backup, so nothing recorded here is lost. It waits for the end of a backup that was
  /// already running and of one more after it (SyncService.syncNow), so "backed up" is true.
  Future<void> _backUpFirst() async {
    try {
      await _d.sync.syncNow();
    } on Object catch (e) {
      AppLog.add('erase backup', e);
    }
    _patience?.cancel();
    if (!mounted || _backup != BackupState.checking) return;
    final s = _d.sync;
    setState(
      () => _backup = s.problem != null || s.skipped != 0
          ? BackupState.unfinished
          // Activities are health data: with health backup off or never answered, the backup
          // leaves them out without counting them as skipped (full review 2026-11-17).
          : _d.settings.healthBackup != true
          ? BackupState.healthOff
          : BackupState.done,
    );
  }

  /// Deleting loses something for good: the person ticks that they understand.
  bool get _needsTick => _backup != BackupState.done;

  bool get _canDelete =>
      _backup != BackupState.checking && (!_needsTick || _understood);

  String get _body => _signedIn
      ? 'Your activities, routes, photos, settings, sensors and offline maps are removed from this phone, and it is signed out. Your account and its backup stay on the server, so signing in again brings everything back.'
      : 'Your activities, routes, photos, settings, sensors and offline maps are removed from this phone. You have no account, so there is no backup: they are gone for good. To keep them, use Export all activities in Settings first.';

  Widget _backupLine(BuildContext context) {
    final t = Theme.of(context);
    return switch (_backup) {
      BackupState.none => const SizedBox.shrink(),
      BackupState.checking => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const WpLoading(size: 20),
              const SizedBox(width: Sp.m),
              Expanded(
                child: Text(
                  'Backing up first. Delete waits for it to finish.',
                  style: t.textTheme.bodyMedium,
                ),
              ),
            ],
          ),
          if (_slow)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: WpButton.text(
                onPressed: () => setState(() => _backup = BackupState.skipped),
                child: const Text('Delete without waiting'),
              ),
            ),
        ],
      ),
      BackupState.done => const NoticeBanner(
        'Everything is backed up.',
        icon: WpIcons.check,
        tone: PillTone.positive,
      ),
      BackupState.unfinished => NoticeBanner(
        'The backup did not finish${_d.sync.problem == null ? '' : ': ${_d.sync.problem}'}. Activities recorded since the last backup would be lost.',
        icon: WpIcons.warning,
        tone: PillTone.warning,
      ),
      BackupState.skipped => const NoticeBanner(
        'Not waiting for the backup. Activities recorded since the last backup would be lost.',
        icon: WpIcons.warning,
        tone: PillTone.warning,
      ),
      BackupState.healthOff => const NoticeBanner(
        'Health backup is off, so your activities are not on the server and would be lost. To keep them, turn on health backup in Account first.',
        icon: WpIcons.warning,
        tone: PillTone.warning,
      ),
      BackupState.off => const NoticeBanner(
        'Backup is off on this phone, so activities recorded here may not be on the server. Turn it on in Account first to be sure.',
        icon: WpIcons.warning,
        tone: PillTone.warning,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(Sp.xl, 0, Sp.xl, Sp.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Delete data on this phone?', style: t.textTheme.titleLarge),
            const SizedBox(height: Sp.s),
            Text(_body, style: t.textTheme.bodyLarge),
            const SizedBox(height: Sp.m),
            _backupLine(context),
            if (_backup != BackupState.none) const SizedBox(height: Sp.m),
            Text(
              'Workouts saved to Health Connect stay there. Waypoint closes when it is done.',
              style: t.textTheme.bodyMedium,
            ),
            if (_needsTick && _backup != BackupState.checking) ...[
              const SizedBox(height: Sp.m),
              WpGroup([
                WpGroupSwitch(
                  _signedIn
                      ? 'I understand recent activities may be lost'
                      : 'I understand they are gone for good',
                  value: _understood,
                  onChanged: (v) => setState(() => _understood = v),
                ),
              ]),
            ],
            const SizedBox(height: Sp.l),
            WpButton.primary(
              destructive: true,
              onPressed: _canDelete
                  ? () => Navigator.of(context).pop(_backup)
                  : null,
              child: const Text('Delete data on this phone'),
            ),
            const SizedBox(height: Sp.s),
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

enum _Step { signOut, clear }

/// The steps, one after the other, on a screen that cannot be left until they end or one fails:
/// signing out (when signed in), then clearing the phone. Android closes Waypoint when the phone
/// is cleared; a failure is said here with what to do.
class ErasingPage extends StatefulWidget {
  const ErasingPage({super.key, required this.deps, required this.backup});
  final AppDeps deps;

  /// What the sheet found about the backup, shown as the first, finished step.
  final BackupState backup;

  static Route<void> route(AppDeps deps, BackupState backup) =>
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => ErasingPage(deps: deps, backup: backup),
      );

  @override
  State<ErasingPage> createState() => _ErasingPageState();
}

class _ErasingPageState extends State<ErasingPage> {
  AppDeps get _d => widget.deps;

  late final bool _signedIn = _d.account.session != null;
  _Step _step = _Step.signOut;
  String? _error;

  /// Only in tests (or if Android does not close the app): the phone is cleared.
  bool _done = false;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    if (_signedIn) {
      try {
        await _d.account.signOut().timeout(eraseSignOutPatience);
      } on Object catch (e) {
        // Cleared either way; the server forgets the session when it expires.
        AppLog.add('erase sign out', e);
      }
    }
    await _clear();
  }

  Future<void> _clear() async {
    if (!mounted) return;
    setState(() {
      _step = _Step.clear;
      _error = null;
    });
    try {
      await _d.backend.erasePhone();
      if (mounted) setState(() => _done = true);
    } on Object catch (e) {
      AppLog.add('erase phone', e);
      if (mounted) {
        setState(
          () => _error =
              'This phone could not be cleared. ${_signedIn ? 'It is signed out, but your' : 'Your'} data is still here. Try again, or clear it in Android Settings: Apps, Waypoint, Storage, Clear storage.',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final steps = <(String, _StepState)>[
      if (widget.backup == BackupState.done)
        ('Backed up', _StepState.done)
      else if (widget.backup != BackupState.none)
        ('Not everything is backed up', _StepState.warning),
      if (_signedIn)
        (
          _step == _Step.signOut ? 'Signing out' : 'Signed out',
          _step == _Step.signOut ? _StepState.busy : _StepState.done,
        ),
      (
        _done ? 'This phone is cleared' : 'Clearing this phone',
        _error != null
            ? _StepState.failed
            : _done
            ? _StepState.done
            : _step == _Step.clear
            ? _StepState.busy
            : _StepState.waiting,
      ),
    ];
    return PopScope(
      canPop: _error != null || _done,
      child: Scaffold(
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(Sp.xl, Sp.xxl, Sp.xl, Sp.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    'Deleting data on this phone',
                    style: t.textTheme.headlineSmall,
                  ),
                ),
                const SizedBox(height: Sp.xl),
                for (final (label, state) in steps) _StepRow(label, state),
                const SizedBox(height: Sp.l),
                if (_error == null)
                  Text(
                    _done ? 'Waypoint closes now.' : 'Keep the app open. This takes a few seconds, then Waypoint closes.',
                    style: t.textTheme.bodyMedium,
                  )
                else ...[
                  NoticeBanner(
                    _error!,
                    icon: WpIcons.error,
                    tone: PillTone.danger,
                  ),
                  const SizedBox(height: Sp.l),
                  WpButton.primary(
                    destructive: true,
                    onPressed: _clear,
                    child: const Text('Try again'),
                  ),
                  const SizedBox(height: Sp.s),
                  WpButton.text(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Close'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum _StepState { waiting, busy, done, warning, failed }

class _StepRow extends StatelessWidget {
  const _StepRow(this.label, this.state);
  final String label;
  final _StepState state;

  @override
  Widget build(BuildContext context) {
    final c = context.wp;
    final lead = switch (state) {
      _StepState.busy => const WpLoading(size: 24),
      _StepState.done => Icon(WpIcons.check, color: c.positive, size: 24),
      _StepState.warning => Icon(WpIcons.warning, color: c.warning, size: 24),
      _StepState.failed => Icon(WpIcons.error, color: c.danger, size: 24),
      _StepState.waiting => Container(
        width: 20,
        height: 20,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: c.inkMuted, width: 2),
        ),
      ),
    };
    final status = switch (state) {
      _StepState.busy => 'in progress',
      _StepState.done => 'done',
      _StepState.warning => 'warning',
      _StepState.failed => 'failed',
      _StepState.waiting => 'waiting',
    };
    return Semantics(
      label: '$label, $status',
      excludeSemantics: true,
      liveRegion: state == _StepState.busy || state == _StepState.failed,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Sp.s),
        child: Row(
          children: [
            SizedBox(width: 28, child: Center(child: lead)),
            const SizedBox(width: Sp.m),
            Expanded(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: state == _StepState.busy
                      ? FontWeight.w700
                      : FontWeight.w600,
                  color: state == _StepState.waiting ? c.inkMuted : c.ink,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// What Waypoint opens on after its data was cleared (Delete data on this phone, or Android's
/// Clear storage): the phone is empty, and signing in brings the backup back.
class ClearedWelcomePage extends StatelessWidget {
  const ClearedWelcomePage({super.key, required this.deps});
  final AppDeps deps;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final canSignIn = deps.account.available;
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            padding: const EdgeInsets.all(Sp.xl),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: (box.maxHeight - Sp.xl * 2).clamp(
                  0,
                  double.infinity,
                ),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: WpBrandMark(),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: Sp.xxl),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Semantics(
                          header: true,
                          child: Text(
                            'This phone is cleared',
                            style: t.textTheme.headlineMedium,
                          ),
                        ),
                        const SizedBox(height: Sp.m),
                        Text(
                          canSignIn
                              ? 'Everything Waypoint kept on this phone is deleted. If you have an account, your backup is safe on the server: sign in to bring your activities, routes and settings back.'
                              : 'Everything Waypoint kept on this phone is deleted.',
                          style: t.textTheme.bodyLarge,
                        ),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (canSignIn) ...[
                        WpButton.primary(
                          onPressed: () => Navigator.of(context)
                              .pushReplacement(
                                MaterialPageRoute<void>(
                                  builder: (_) => SignInPage(deps: deps),
                                ),
                              ),
                          child: const Text('Sign in'),
                        ),
                        const SizedBox(height: Sp.s),
                      ],
                      WpButton.text(
                        onPressed: () => Navigator.of(context).pop(),
                        child: Text(
                          canSignIn ? 'Start without an account' : 'Start',
                        ),
                      ),
                    ],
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
