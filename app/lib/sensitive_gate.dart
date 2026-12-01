import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import 'deps.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'social_service.dart';
import 'theme.dart';

/// A post as the person chose to see sensitive posts (Settings, "Posts marked sensitive"), on
/// every page that lists or opens posts (safety review 2026-11-17, M2 and L7): left out with
/// "Never show" when it is marked sensitive (by members' reports or by its poster) or when this
/// phone's photo check found one of its pictures explicit; otherwise behind [SensitiveGate]
/// when marked. Your own posts always show.
class PostGate extends StatelessWidget {
  const PostGate({
    super.key,
    required this.deps,
    required this.post,
    required this.child,
  });
  final AppDeps deps;
  final FeedPost post;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = post;
    if (p.mine) return child;
    final ids = [
      for (final m in [...p.media, ...?p.activity?.maps]) ...[
        m.id,
        ?m.poster?.id,
      ],
    ];
    return ListenableBuilder(
      listenable: Listenable.merge([deps.settings, deps.contentChecks]),
      builder: (context, _) =>
          deps.settings.hideSensitive &&
              (p.sensitive || deps.contentChecks.anyFlagged(ids))
          ? const SizedBox.shrink()
          // Keyed by the post, and the choice kept by post id: in a list without keys, "Tap to
          // show" stays with the post that was shown and never passes to whichever post lands
          // in its place after a refresh (full review 2026-11-17).
          : SensitiveGate(
              key: ValueKey(p.id),
              sensitive: p.sensitive,
              shownBefore: deps.contentChecks.shown('post:${p.id}'),
              onShow: () => deps.contentChecks.show('post:${p.id}'),
              child: child,
            ),
    );
  }
}

/// A post members marked sensitive (mock-up approved 2026-11-16): blurred, with what it is and
/// "Tap to show", until the person chooses to see it. Nothing in it can be tapped while it is
/// blurred, so it cannot be opened, cheered or played by accident.
class SensitiveGate extends StatefulWidget {
  const SensitiveGate({
    super.key,
    required this.sensitive,
    required this.child,
    this.settings,
    this.hidden,
    this.shownBefore = false,
    this.onShow,
  });
  final bool sensitive;
  final Widget child;

  /// The person already chose to see this post; [onShow] remembers the choice.
  final bool shownBefore;
  final VoidCallback? onShow;

  /// When [hidden] says so (the person chose never to see such posts), nothing is shown;
  /// [settings] tells when that choice changes.
  final Listenable? settings;
  final bool Function()? hidden;

  @override
  State<SensitiveGate> createState() => _SensitiveGateState();
}

class _SensitiveGateState extends State<SensitiveGate> {
  late bool _shown = widget.shownBefore;

  @override
  Widget build(BuildContext context) {
    final s = widget.settings;
    if (s == null || !widget.sensitive) return _gate(context);
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) => (widget.hidden?.call() ?? false)
          ? const SizedBox.shrink()
          : _gate(context),
    );
  }

  Widget _gate(BuildContext context) {
    if (!widget.sensitive || _shown) return widget.child;
    final t = Theme.of(context);
    final c = context.wp;
    return ClipRRect(
      borderRadius: BorderRadius.circular(Rad.card),
      // Tall enough for what it says, however short the post is.
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 240),
        child: Stack(
          children: [
            ExcludeSemantics(
              child: IgnorePointer(
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                  child: widget.child,
                ),
              ),
            ),
            Positioned.fill(
              child: ColoredBox(
                color: c.ink.withValues(alpha: 0.62),
                child: Padding(
                  padding: const EdgeInsets.all(Sp.l),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(WpIcons.eye, color: c.surface, size: 32),
                      const SizedBox(height: Sp.s),
                      Text(
                        'Sensitive',
                        style: t.textTheme.titleMedium?.copyWith(
                          color: c.surface,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: Sp.xs),
                      Text(
                        'Members reported this post. It may not be for everyone.',
                        textAlign: TextAlign.center,
                        style: t.textTheme.bodyMedium?.copyWith(
                          color: c.surface,
                        ),
                      ),
                      const SizedBox(height: Sp.m),
                      WpButton.secondary(
                        compact: true,
                        onPressed: () {
                          widget.onShow?.call();
                          setState(() => _shown = true);
                        },
                        child: const Text('Tap to show'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
