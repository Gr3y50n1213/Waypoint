import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'design/wp_overlays.dart';
import 'format.dart';
import 'streak.dart';
import 'theme.dart';
import 'design/wp_streak_flame.dart';

/// Picks how many activities make a week count. Rest days are part of training. The one picker
/// for this everywhere (streak sheet, Progress, Settings): each option is its name with the count
/// underneath, so every row is the same height.
Future<void> chooseWeeklyTarget(BuildContext context, Settings settings) async {
  final v = await showWpChoiceSheet<int>(
    context,
    title: 'Weekly target',
    options: [for (final e in streakTargetNames.entries) (e.key, e.value)],
    details: {
      for (final n in streakTargetNames.keys) n: '$n activities a week',
    },
    selected: settings.streakTarget,
  );
  if (v != null) settings.streakTarget = v;
}

/// The streak in a sheet: the flame, how long it has run and why, the next badge, and the weekly
/// target to change. [info] is worked out again whenever the target changes.
Future<void> showStreakSheet(
  BuildContext context, {
  required Settings settings,
  required StreakInfo Function() info,

  /// Hands the finished picture to the phone's share sheet. Without it there is no Share button.
  Future<void> Function(Uint8List png)? onShare,
}) => showWpSheet<void>(
  context,
  tall: true,
  builder: (c) => ListenableBuilder(
    listenable: settings,
    builder: (c, _) {
      final i = info();
      final k = c.wp;
      final weeks = '${i.length} ${i.length == 1 ? 'week' : 'weeks'}';
      final said = i.length > 0
          ? 'You have logged ${i.target} or more activities every week for $weeks in a row.${i.length >= 4 ? ' That is real consistency.' : ''}'
          : i.message;
      final next = i.nextBadge;
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(Sp.l, 0, Sp.l, Sp.l),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: Sp.m),
              Center(child: WpStreakFlame(weeks: i.length, size: 112)),
              const SizedBox(height: Sp.l),
              Semantics(
                header: true,
                child: Text(
                  i.title,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.w800,
                    color: k.ink,
                  ),
                ),
              ),
              const SizedBox(height: Sp.s),
              Text(
                said,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 18, height: 1.35, color: k.inkMuted),
              ),
              const SizedBox(height: Sp.s),
              Text(
                'A week that falls short counts as a rest week (a dot with a dash), at most one in any four, so a holiday or a sick week does not end your streak.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 15, height: 1.35, color: k.inkMuted),
              ),
              if (next != null) ...[
                const SizedBox(height: Sp.m),
                Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: k.flameContainer,
                      borderRadius: BorderRadius.circular(Rad.pill),
                    ),
                    child: Text(
                      'Next badge: $next weeks',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: k.onFlameContainer,
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: Sp.l),
              if (onShare != null) ...[
                WpButton.primaryIcon(
                  onPressed: () => _shareStreak(c, i, onShare),
                  icon: const Icon(WpIcons.share),
                  label: const Text('Share this'),
                ),
                const SizedBox(height: Sp.s),
              ],
              WpButton.tonal(
                onPressed: () => chooseWeeklyTarget(c, settings),
                child: Text('Weekly target: ${i.target} a week'),
              ),
              const SizedBox(height: Sp.s),
              Center(
                child: WpButton.text(
                  onPressed: () => Navigator.of(c).pop(),
                  child: const Text('Keep going'),
                ),
              ),
            ],
          ),
        ),
      );
    },
  ),
);

/// Draws the streak card, makes a picture of it and hands it to the share sheet. Nothing is
/// uploaded by Waypoint; the picture holds only the streak, never a place or a route.
Future<void> _shareStreak(
  BuildContext context,
  StreakInfo info,
  Future<void> Function(Uint8List png) onShare,
) async {
  final png = await renderStreakCard(context, info);
  if (png != null) await onShare(png);
}

/// The streak card as a PNG (1080 by 1350), drawn off screen in the person's own colours.
Future<Uint8List?> renderStreakCard(
  BuildContext context,
  StreakInfo info,
) async {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return null;
  final key = GlobalKey();
  final theme = Theme.of(context);
  final media = MediaQuery.of(context)
      .copyWith(textScaler: TextScaler.noScaling);
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => Positioned(
      left: -6000,
      top: 0,
      child: Theme(
        data: theme,
        child: MediaQuery(
          data: media,
          child: Material(
            type: MaterialType.transparency,
            child: RepaintBoundary(
              key: key,
              child: SizedBox(
                width: 360,
                height: 450,
                child: StreakCardArt(info: info),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  overlay.insert(entry);
  try {
    await WidgetsBinding.instance.endOfFrame;
    final boundary =
        key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) return null;
    final image = await boundary.toImage(pixelRatio: 3);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data?.buffer.asUint8List();
  } finally {
    entry.remove();
  }
}

/// What is drawn on the shared picture: the flame, the length, and the last eight weeks.
class StreakCardArt extends StatelessWidget {
  const StreakCardArt({super.key, required this.info});
  final StreakInfo info;

  @override
  Widget build(BuildContext context) {
    final k = context.wp;
    final on = k.onFlameContainer;
    final weeks = info.length == 1 ? 'week' : 'weeks';
    return Container(
      color: k.flameContainer,
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Spacer(),
          WpStreakFlame(weeks: info.length, size: 104),
          const SizedBox(height: 14),
          Text(
            '${info.length}',
            style: TextStyle(
              fontSize: 72,
              height: 1,
              fontWeight: FontWeight.w800,
              color: on,
            ),
          ),
          Text(
            '$weeks in a row',
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w700,
              color: on,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '${info.target} or more activities a week',
            style: TextStyle(fontSize: 17, color: on),
          ),
          const SizedBox(height: 16),
          WpStreakWeeks(info, color: on, size: 18),
          const Spacer(),
          Text(
            'Waypoint',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.2,
              color: on.withValues(alpha: 0.7),
            ),
          ),
        ],
      ),
    );
  }
}
