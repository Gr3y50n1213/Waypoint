import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'backend.dart';
import 'compose_page.dart' show postingVideoFrames;
import 'deps.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_haptics.dart';
import 'design/wp_icons.dart';
import 'design/wp_overlays.dart';
import 'post_media.dart';
import 'profile_service.dart';
import 'social_service.dart';
import 'theme.dart';

/// What can be reported (the server's kinds).
enum ReportKind {
  profile('profile', 'profile'),
  post('post', 'post'),
  comment('comment', 'comment'),
  message('message', 'message'),
  club('club', 'club'),
  event('event', 'event'),
  segment('segment', 'segment'),
  time('effort', 'time'),
  route('route', 'route'),
  challenge('challenge', 'challenge');

  const ReportKind(this.wire, this.word);
  final String wire;
  final String word;
}

/// Why, in plain words, each with the code the server weighs it by (server/src/moderation.rs).
/// Reports are weighed automatically and nobody reads them (ADR 0029), so there is nothing to
/// type: the reason is the whole report.
const reportReasons = [
  ('Spam or scam', 'Ads, scams, fake accounts or repeated posts', 'spam'),
  ('Harassment or hate', 'Bullying, threats, or attacks on who someone is', 'harassment'),
  ('Danger or violence', 'Encouraging harm, or something unsafe', 'danger'),
  ('Private information', 'Someone\'s address, phone number or private photos', 'private'),
  ('Sexual content', 'Nudity or sexual material', 'sexual'),
  ("A child's safety", 'A child put at risk, or sexual content involving a child', 'child'),
  ('Something else', 'Anything else against the community rules', 'other'),
];

/// Reports [kind] [id]. Reports are weighed automatically by how long members have been here and
/// how often their reports held; nobody reads them (ADR 0029). Something locked ([seen]) is never
/// sent with the report: no person would read it, and a reporter's copy proves nothing. Offers to
/// block [owner] afterwards. True when a report was sent.
/// A post's [media]: for a sexual or violence report, this phone checks the photos it already
/// shows and sends only whether the check agrees (moderation.rs, owner 2026-11-16).
Future<bool> showReport(
  BuildContext context,
  AppDeps deps, {
  required ReportKind kind,
  required String id,
  String? owner,
  String? seen,
  List<PostMediaItem> media = const [],
}) async {
  final sent = await showWpSheet<bool>(
    context,
    tall: true,
    builder: (_) => _ReportSheet(
      deps: deps,
      kind: kind,
      id: id,
      owner: owner,
      seen: seen,
      media: media,
    ),
  );
  if (sent != true || !context.mounted) return false;
  final messenger = ScaffoldMessenger.of(context);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(
          kind == ReportKind.message
              ? 'Reported. Neither of you can message the other now; you can undo it in Settings, Privacy center.'
              : 'Reported. Thank you.',
        ),
        action: owner == null || owner == deps.account.session?.username
            ? null
            : SnackBarAction(
                label: 'Block @$owner',
                onPressed: () => confirmBlock(context, deps, owner),
              ),
      ),
    );
  return true;
}

/// The phone check for a report ([code] "sexual": nudity; "danger": violence and gore) on the
/// photos, map pictures, video stills and video frames of a post (whatever each item says it
/// is: safety review H4): true when any looks so, false when none does, null when the reason is
/// another or nothing could be checked. Only this answer is sent, never a photo.
Future<bool?> reportCheck(AppDeps d, String code, List<PostMediaItem> media) async {
  if (code != 'sexual' && code != 'danger') return null;
  final nudity = code == 'sexual';
  var ran = false;
  Future<File?> fetch(PostMediaItem i) =>
      d.mediaCache.file(i).timeout(const Duration(seconds: 20), onTimeout: () => null);
  for (final m in media) {
    for (final item in [?m.poster, m]) {
      try {
        final f = await fetch(item);
        if (f == null) continue;
        final bool? r;
        if (item.kind == MediaKind.video) {
          r = await d.backend.contentVideo(f.path, frames: postingVideoFrames, nudity: nudity, violence: !nudity) != null;
        } else {
          r = nudity ? await d.backend.contentExplicit(f.path) : await d.backend.contentViolent(f.path);
        }
        if (r == null) continue;
        ran = true;
        if (r) return true;
      } on BackendError {
        continue;
      } on ContentUnreadable {
        // A file that cannot be read says nothing either way.
        continue;
      }
    }
  }
  return ran ? false : null;
}

class _ReportSheet extends StatefulWidget {
  const _ReportSheet({
    required this.deps,
    required this.kind,
    required this.id,
    this.owner,
    this.seen,
    this.media = const [],
  });
  final AppDeps deps;
  final ReportKind kind;
  final String id;
  final String? owner;
  final String? seen;
  final List<PostMediaItem> media;

  @override
  State<_ReportSheet> createState() => _ReportSheetState();
}

class _ReportSheetState extends State<_ReportSheet> {
  int? _reason;
  bool _busy = false;
  String? _error;

  Future<void> _send() async {
    final i = _reason;
    if (i == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    // The reason's name only: the server keeps the code and drops any words.
    final reason = reportReasons[i].$1;
    try {
      final check = await reportCheck(widget.deps, reportReasons[i].$3, widget.media);
      await widget.deps.social.report(
        widget.kind.wire,
        widget.id,
        reason,
        code: reportReasons[i].$3,
        check: check,
      );
      WpHaptics.play(WpHaptic.success);
      if (mounted) Navigator.of(context).pop(true);
    } on SocialException catch (e) {
      WpHaptics.play(WpHaptic.reject);
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          Sp.l,
          0,
          Sp.l,
          Sp.l + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Report this ${widget.kind.word}',
              style: t.textTheme.titleLarge,
            ),
            const SizedBox(height: Sp.xs),
            Text(
              'Reports are weighed automatically and nobody reads them. ${widget.owner == null ? 'They' : '@${widget.owner}'} will not be told who reported it.',
              style: t.textTheme.bodySmall,
            ),
            const SizedBox(height: Sp.m),
            for (final (i, (label, sub, _)) in reportReasons.indexed)
              WpRow(
                contentPadding: EdgeInsets.zero,
                selected: _reason == i,
                leading: Icon(
                  _reason == i ? WpIcons.filled(WpIcons.done) : WpIcons.dot,
                  color: _reason == i ? c.primary : c.inkMuted,
                ),
                title: Text(label),
                subtitle: Text(sub),
                onTap: _busy
                    ? null
                    : () {
                        WpHaptics.play(WpHaptic.select);
                        setState(() => _reason = i);
                      },
              ),
            if (_reason != null && reportReasons[_reason!].$3 == 'child') ...[
              const SizedBox(height: Sp.s),
              WpCard(
                child: Text(
                  "The server keeps it safely, without anyone opening it, and reports it to the authorities when the law asks it. You do not have to do anything else.",
                  style: t.textTheme.bodySmall,
                ),
              ),
            ],
            if (widget.kind == ReportKind.message) ...[
              const SizedBox(height: Sp.s),
              WpCard(
                child: Text(
                  'Once you send it, neither of you can message the other. Only you can undo that, in Settings, Privacy center.',
                  style: t.textTheme.bodySmall,
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: Sp.s),
              Text(
                _error!,
                style: t.textTheme.bodySmall?.copyWith(color: c.danger),
              ),
            ],
            const SizedBox(height: Sp.l),
            WpButton.primary(
              haptic: null,
              onPressed: _busy || _reason == null ? null : _send,
              child: _busy
                  ? const WpSpinner(size: 20)
                  : const Text('Send report'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Asks, then blocks [username]: you stop following each other, and neither of you can see,
/// find, cheer, comment on or message the other. True when blocked.
Future<bool> confirmBlock(
  BuildContext context,
  AppDeps deps,
  String username,
) async {
  final yes = await showWpConfirm(
    context,
    title: 'Block @$username?',
    message: 'You stop following each other, and neither of you can see, find, cheer, comment on or message the other. They are not told. You can unblock in Settings, Privacy center, Blocked people.',
    confirm: 'Block',
    cancel: 'Cancel',
    destructive: true,
  );
  if (!yes || !context.mounted) return false;
  try {
    await deps.profile.block(username);
    deps.blockedNow.value = {...deps.blockedNow.value, username};
    WpHaptics.play(WpHaptic.heavy);
    deps.logRevision.value++;
    if (context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('@$username is blocked.')));
    }
    return true;
  } on ProfileException catch (e) {
    WpHaptics.play(WpHaptic.reject);
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    }
    return false;
  }
}
