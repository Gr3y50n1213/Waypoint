import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import 'backend.dart';
import 'design/wp_controls.dart';
import 'design/wp_icons.dart';
import 'theme.dart';

/// The automatic check for explicit photos (docs/design-content-check.md, approved by the owner
/// 2026-11-16), on this phone: each photo opened from a post is checked once, and one that looks
/// explicit is shown blurred until the person taps to show it. Nothing leaves the phone. If the
/// check cannot run at all (an older phone whose model does not load), the photo shows as
/// before: members' reports stay the backstop. A file the check cannot read or check (damaged,
/// an unusual format, too large) is blurred the same way (safety review 2026-11-17, M4); the
/// unmodified app only ever sends files the check can read.
class ContentChecks extends ChangeNotifier {
  ContentChecks(this._backend);
  final Backend _backend;
  final _results = <String, Future<bool>>{};
  final _flagged = <String>{};
  final _shown = <String>{};

  /// The size of the file each answer was given for. A media id is meant to carry the same bytes
  /// for good (the server refuses new bytes once the post is out), but if a file turns up under
  /// a known id at another size, the earlier answer and "show anyway" were about other bytes and
  /// are forgotten (safety review 2026-11-17, L1). What was found explicit stays known.
  final _sizes = <String, int>{};

  static int _size(String path) {
    try {
      return File(path).lengthSync();
    } on FileSystemException {
      return -1;
    }
  }

  void _sameBytes(String id, String path) {
    final now = _size(path);
    final before = _sizes[id];
    _sizes[id] = now;
    if (before != null && before != now) {
      _results.remove(id);
      _shown.remove(id);
    }
  }

  /// Frames of a video checked before it plays (when posting, more: compose_page.dart).
  static const viewFrames = 4;

  /// Whether the photo [id] (at [path] on this phone) is to be blurred: it looks explicit, or
  /// it could not be checked. A clear answer is kept while the app runs; a failure is tried
  /// again the next time the photo is shown.
  Future<bool> explicit(String id, String path) {
    _sameBytes(id, path);
    return _remember(id, () => _backend.contentExplicit(path));
  }

  /// The same for the video [id] at [path], at [viewFrames] frames spread through it, so a clip
  /// that opens on something harmless is not let through (H1).
  Future<bool> video(String id, String path) {
    _sameBytes(id, path);
    return _remember(
      id,
      () async => await _backend.contentVideo(path, frames: viewFrames) != null,
    );
  }

  Future<bool> _remember(String id, Future<bool?> Function() check) {
    final known = _results[id];
    if (known != null) return known;
    final answer = () async {
      try {
        final v = await check();
        if (v == null) {
          // The check cannot run on this phone: shown as before, and tried again next time.
          _results.remove(id);
          return false;
        }
        if (v) {
          _flagged.add(id);
          notifyListeners();
        }
        return v;
      } on ContentUnreadable {
        _results.remove(id);
        return true;
      } on BackendError {
        _results.remove(id);
        return false;
      }
    }();
    _results[id] = answer;
    return answer;
  }

  /// Whether this phone's check found any of [ids] explicit (not merely unreadable).
  bool anyFlagged(Iterable<String> ids) => ids.any(_flagged.contains);

  /// Whether the person chose to see the photo [id] anyway (it stays shown while the app runs).
  /// With the [path] of the file about to be shown, only if it is the file they chose to see.
  bool shown(String id, [String? path]) {
    if (path != null) _sameBytes(id, path);
    return _shown.contains(id);
  }
  void show(String id) => _shown.add(id);
}

/// A photo the check found explicit: blurred, with what it is and "Tap to show".
/// Nothing in it but its button can be tapped, so a blurred photo or video is never opened full
/// screen or played by a tap beside "Tap to show" (safety review 2026-11-17, M1). With no [file]
/// (a video whose still is missing), the same words show over a plain ground.
class BlurredPhoto extends StatelessWidget {
  const BlurredPhoto({super.key, required this.file, required this.onShow, this.fit = BoxFit.cover});
  final File? file;
  final BoxFit fit;
  final VoidCallback onShow;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final c = context.wp;
    final f = file;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      onDoubleTap: () {},
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (f == null)
            ColoredBox(color: c.surfaceAlt)
          else
            ExcludeSemantics(
              child: ImageFiltered(
                imageFilter: ImageFilter.blur(sigmaX: 32, sigmaY: 32),
                child: Image.file(
                  f,
                  fit: fit,
                  cacheWidth: 160,
                  errorBuilder: (_, _, _) => ColoredBox(color: c.surfaceAlt),
                ),
              ),
            ),
          ColoredBox(
            color: c.ink.withValues(alpha: 0.55),
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(Sp.m),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(WpIcons.eye, color: c.surface, size: 28),
                    const SizedBox(height: Sp.xs),
                    Text(
                      'Sensitive',
                      style: t.textTheme.titleMedium?.copyWith(color: c.surface, fontWeight: FontWeight.w800),
                    ),
                    Text(
                      'This photo may not be for everyone.',
                      textAlign: TextAlign.center,
                      style: t.textTheme.bodySmall?.copyWith(color: c.surface),
                    ),
                    const SizedBox(height: Sp.s),
                    WpButton.secondary(compact: true, onPressed: onShow, child: const Text('Tap to show')),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
