import 'package:material_ui/material_ui.dart';

import '../backend.dart' show BackendError;
import '../share_files.dart';
import '../theme.dart';
import 'wp_controls.dart';
import 'wp_icons.dart';
import 'wp_layout.dart';
import 'wp_overlays.dart';

/// The one sheet for everything that leaves the app as a file or a picture: share to an app,
/// save to Files, copy, open in one app, and (pictures) save to Photos. Only what applies to
/// the [kind] is offered. Screens call [showWpShareSheet], or the short helpers in
/// share_actions.dart that fill in the Backend calls.
///
/// [prepare] makes the file the first time a row is tapped (so opening the sheet costs nothing)
/// and [deliver] hands it on. A finished Save or Copy closes the sheet and says so in a notice;
/// a failure stays in the sheet as a calm line, so the person can try another row.
Future<void> showWpShareSheet(
  BuildContext context, {
  required ShareKind kind,
  required Future<ShareFile> Function() prepare,
  required Future<ShareOutcome> Function(ShareFile file, ShareAction action)
  deliver,
  String? title,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  return showWpSheet<void>(
    context,
    tall: true,
    builder: (c) => WpShareSheet(
      kind: kind,
      title: title ?? 'Share ${kind.noun}',
      prepare: prepare,
      deliver: deliver,
      onNotice: (m) {
        messenger
          ?..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(m)));
      },
    ),
  );
}

/// What each row says and shows. Public so the gallery and tests can read the wording.
class WpShareRow {
  const WpShareRow(this.action, this.label, this.detail, this.icon);
  final ShareAction action;
  final String label;
  final String detail;
  final IconData icon;

  /// What a screen reader says: the label, then what it does.
  String get spoken => '$label. $detail';
}

/// The rows that apply to [kind], in order. Copy is listed apart (it has its own warning).
List<WpShareRow> wpShareRows(ShareKind kind) {
  final picture = kind == ShareKind.picture;
  return [
    const WpShareRow(
      ShareAction.share,
      'Share to an app',
      'Choose an app to send it to',
      WpIcons.share,
    ),
    const WpShareRow(
      ShareAction.save,
      'Save to Files',
      'Choose a folder, an SD card or a cloud drive',
      WpIcons.save,
    ),
    if (picture)
      const WpShareRow(
        ShareAction.photos,
        'Save to Photos',
        'Adds it to a Waypoint album',
        WpIcons.photo,
      ),
    const WpShareRow(
      ShareAction.open,
      'Open in',
      'Open it in one app you choose',
      WpIcons.file,
    ),
  ];
}

/// The Copy row for [kind]; says plainly what is copied.
WpShareRow wpShareCopyRow(ShareKind kind) =>
    WpShareRow(ShareAction.copy, 'Copy', switch (kind) {
      ShareKind.picture => 'Copies the picture',
      ShareKind.fit => 'Copies the file, not text',
      ShareKind.gpx || ShareKind.tcx => 'Copies the track as text',
    }, WpIcons.copy);

/// The warning shown under Copy.
const wpShareCopyWarning = 'Other apps on this phone can read what you copy.';

class WpShareSheet extends StatefulWidget {
  const WpShareSheet({
    super.key,
    required this.kind,
    required this.title,
    required this.prepare,
    required this.deliver,
    required this.onNotice,
  });
  final ShareKind kind;
  final String title;
  final Future<ShareFile> Function() prepare;
  final Future<ShareOutcome> Function(ShareFile file, ShareAction action)
  deliver;
  final void Function(String message) onNotice;

  @override
  State<WpShareSheet> createState() => _WpShareSheetState();
}

class _WpShareSheetState extends State<WpShareSheet> {
  Future<ShareFile>? _file;
  ShareAction? _busy;
  String? _error;

  /// The notice after a finished action, or null when none is needed (the other app opened).
  String? _noticeFor(ShareOutcome o) => switch (o) {
    ShareOutcome.saved => 'Saved',
    ShareOutcome.savedToPhotos => 'Saved to Photos',
    ShareOutcome.copiedPicture || ShareOutcome.copiedText => 'Copied',
    ShareOutcome.copiedFile => 'Copied as a file',
    ShareOutcome.started || ShareOutcome.cancelled => null,
  };

  Future<void> _run(ShareAction action) async {
    if (_busy != null) return;
    setState(() {
      _busy = action;
      _error = null;
    });
    try {
      final file = await (_file ??= widget.prepare());
      final outcome = await widget.deliver(file, action);
      if (!mounted) return;
      if (outcome == ShareOutcome.cancelled) {
        setState(() => _busy = null);
        return;
      }
      final notice = _noticeFor(outcome);
      Navigator.of(context).pop();
      if (notice != null) widget.onNotice(notice);
    } on BackendError catch (e) {
      _failed(e.message);
    } catch (_) {
      _failed('That did not work. Try again.');
    }
  }

  void _failed(String message) {
    _file = null; // make the file again next time
    if (mounted) {
      setState(() {
        _busy = null;
        _error = message;
      });
    }
  }

  Widget _row(WpShareRow r) {
    final working = _busy == r.action;
    return Semantics(
      button: true,
      enabled: _busy == null,
      label: r.action == ShareAction.copy
          ? '${r.spoken}. $wpShareCopyWarning'
          : r.spoken,
      onTap: _busy == null ? () => _run(r.action) : null,
      excludeSemantics: true,
      child: WpGroupRow(
        r.label,
        subtitle: r.detail,
        icon: r.icon,
        dim: _busy != null && !working,
        trailing: working ? const WpSpinner(size: 22) : const SizedBox.shrink(),
        onTap: _busy == null ? () => _run(r.action) : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final w = context.wp;
    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: Sp.xs, bottom: Sp.m),
                child: Semantics(
                  header: true,
                  child: Text(widget.title, style: t.textTheme.titleLarge),
                ),
              ),
              WpGroup([for (final r in wpShareRows(widget.kind)) _row(r)]),
              const SizedBox(height: Sp.m),
              WpGroup([_row(wpShareCopyRow(widget.kind))]),
              Padding(
                padding: const EdgeInsets.fromLTRB(Sp.xs, Sp.s, Sp.xs, 0),
                child: Text(wpShareCopyWarning, style: t.textTheme.bodySmall),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(Sp.xs, Sp.m, Sp.xs, 0),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      _error!,
                      style: t.textTheme.bodyMedium?.copyWith(color: w.danger),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
