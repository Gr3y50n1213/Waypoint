import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'club_badge.dart';
import 'deps.dart';
import 'design/wp_wave.dart';
import 'design/components.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_profile.dart';
import 'media_widgets.dart';
import 'post_media.dart';
import 'post_queue.dart';
import 'social_service.dart';
import 'theme.dart';

/// A post of words with photos or a video: who, when and who sees it, the words, the frame.
class FeedNoteCard extends StatelessWidget {
  const FeedNoteCard({
    super.key,
    required this.deps,
    required this.post,
    required this.who,
    this.now,
    this.onTap,
    this.onLongPress,
    this.onDoubleTap,
    this.footer,
    this.whoName,
    this.whoPhoto,
    this.whoClub,
  });
  final AppDeps deps;

  /// The club [who] shows beside their name, if any.
  final String? whoClub;
  final FeedPost post;
  final String who;

  /// [who]'s display name and picture, when known (else the username and initials).
  final String? whoName;
  final Uint8List? whoPhoto;
  final DateTime? now;
  final VoidCallback? onTap, onLongPress, onDoubleTap;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final note = post.note;
    final dark = t.brightness == Brightness.dark;
    final slots = [for (final m in post.media) MediaSlot.item(m)];
    final words = note?.text ?? '';
    return WpCard(
      onTap: onTap,
      onLongPress: onLongPress,
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Sp.m, Sp.m, Sp.m, 0),
            child: Row(
              children: [
                WpAvatar(name: whoName ?? who, photo: whoPhoto, size: 40),
                const SizedBox(width: Sp.s),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      NameWithClub(
                        club: whoClub,
                        name: Text(
                          whoName ?? who,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              whenLabel(post.createdMs, now: now),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.textTheme.bodySmall,
                            ),
                          ),
                          Text(' · ', style: t.textTheme.bodySmall),
                          Icon(
                            post.audience == Audience.anyone
                                ? WpIcons.public
                                : WpIcons.lock,
                            size: 12,
                            color: c.inkMuted,
                            semanticLabel: post.audience.label,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (words.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(Sp.m, Sp.s, Sp.m, 0),
              child: Text(words, style: t.textTheme.bodyLarge),
            ),
          if (post.lock != PostLock.open && note == null)
            const Padding(
              padding: EdgeInsets.fromLTRB(Sp.m, Sp.s, Sp.m, 0),
              child: Text('Locked post'),
            ),
          if (slots.isNotEmpty) ...[
            const SizedBox(height: Sp.m),
            // Inset a little, with corners that follow the card's (Rad.media).
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Sp.s),
              child: PostMediaFrame(
                key: ValueKey('${post.id}|$dark'),
                deps: deps,
                slots: slots,
                label: who,
                onDoubleTap: onDoubleTap,
              ),
            ),
          ],
          if (footer != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(Sp.m, 0, Sp.m, Sp.s),
              child: footer,
            )
          else
            const SizedBox(height: Sp.m),
        ],
      ),
    );
  }
}

/// What a waiting post says: whether the last try failed, a title, a line, and how much is sent.
/// A post of an activity that is shared already is an update of that post.
({bool failed, String title, String line, double? share}) _pendingWords(
  AppDeps deps,
  PendingPost p,
) {
  final failed = p.error != null && !p.sending;
  final (sent, total) = p.progress ?? (0, 0);
  final share = total == 0 ? null : (sent / total).clamp(0.0, 1.0);
  final items = p.media.length;
  final done = p.media.where((m) => m.sent != null).length;
  final update =
      p.activityId != null && deps.social.postOf(p.activityId!) != null;
  final line = failed
      ? (p.offline ? 'It uploads when you are back online.' : p.error!)
      : items == 0
      ? 'Sending'
      : 'Sending ${p.media[done.clamp(0, items - 1)].kind == MediaKind.video ? 'the video' : 'photo ${(done + 1).clamp(1, items)} of $items'}';
  final title = failed
      ? (p.offline
            ? 'Waiting for a connection'
            : (update ? 'Your post is not updated yet' : 'Not posted yet'))
      : (update ? 'Updating your post' : 'Posting');
  return (failed: failed, title: title, line: line, share: share);
}

/// A waiting post of an activity shown in the Feed, as a line on that activity's own card (so
/// the activity is never shown twice): how it goes, and Retry, Discard or Cancel.
class PendingPostLine extends StatelessWidget {
  const PendingPostLine({super.key, required this.deps, required this.post});
  final AppDeps deps;
  final PendingPost post;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final p = post;
    final (:failed, :title, :line, :share) = _pendingWords(deps, p);
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(bottom: Sp.s),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: t.textTheme.titleSmall),
                      Text(
                        line,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: t.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                if (failed) ...[
                  WpButton.text(
                    onPressed: () => deps.postQueue.retry(p),
                    child: Text(p.offline ? 'Try now' : 'Retry'),
                  ),
                  WpButton.text(
                    destructive: true,
                    onPressed: () => deps.postQueue.cancel(p),
                    child: const Text('Discard'),
                  ),
                ] else
                  WpButton.text(
                    onPressed: () => deps.postQueue.cancel(p),
                    child: const Text('Cancel'),
                  ),
              ],
            ),
            if (!failed)
              SizedBox(
                height: WpWaveBar.height,
                child: WpWaveBar(
                  fraction: share ?? 0.1,
                  live: true,
                  semanticsLabel: 'Uploading',
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A post on its way: its first picture, what is happening and Cancel; or, when it could not be
/// sent, why, that it will try again by itself, and Retry.
class PendingPostCard extends StatelessWidget {
  const PendingPostCard({super.key, required this.deps, required this.post});
  final AppDeps deps;
  final PendingPost post;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final p = post;
    final first = p.media.isEmpty ? null : p.media.first;
    final (:failed, :title, :line, :share) = _pendingWords(deps, p);
    return Semantics(
      liveRegion: true,
      child: Container(
        padding: const EdgeInsets.all(Sp.s),
        decoration: BoxDecoration(
          color: failed
              ? Color.alphaBlend(c.warning.withValues(alpha: 0.16), c.surface)
              : c.surface,
          borderRadius: BorderRadius.circular(Rad.card),
        ),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(Rad.inner),
              child: SizedBox(
                width: 48,
                height: 48,
                child: first == null
                    ? ColoredBox(
                        color: c.surfaceAlt,
                        child: Icon(WpIcons.comment, color: c.inkMuted),
                      )
                    : Image.file(
                        File(first.posterPath ?? first.path),
                        fit: BoxFit.cover,
                        cacheWidth: 144,
                        errorBuilder: (_, _, _) =>
                            ColoredBox(color: c.surfaceAlt),
                      ),
              ),
            ),
            const SizedBox(width: Sp.m),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: t.textTheme.titleSmall),
                  Text(
                    line,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.textTheme.bodySmall,
                  ),
                  if (!failed) ...[
                    const SizedBox(height: 4),
                    // Uploads are one of the two places the wave appears (ADR 0007).
                    SizedBox(
                      height: WpWaveBar.height,
                      child: WpWaveBar(
                        fraction: share ?? 0.1,
                        live: true,
                        semanticsLabel: 'Uploading',
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: Sp.s),
            // A post that keeps failing can also be given up, not only tried again.
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                WpButton.text(
                  onPressed: () => failed
                      ? deps.postQueue.retry(p)
                      : deps.postQueue.cancel(p),
                  child: Text(
                    failed ? (p.offline ? 'Try now' : 'Retry') : 'Cancel',
                  ),
                ),
                if (failed)
                  WpButton.text(
                    destructive: true,
                    onPressed: () => deps.postQueue.cancel(p),
                    child: const Text('Discard'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
