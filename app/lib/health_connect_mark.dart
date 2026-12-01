import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'backend.dart';
import 'design/wp_icons.dart';
import 'diagnostics.dart';

/// The Health Connect logo, as the Health Connect app on this phone draws it (so it is always the
/// real, current one), at the size of a row icon. A plain heart where there is none.
class HealthConnectMark extends StatefulWidget {
  const HealthConnectMark({super.key, required this.backend, this.size = 28});
  final Backend backend;
  final double size;

  /// Read once per run: the icon does not change while the app is open.
  static Future<Uint8List?>? _icon;

  @visibleForTesting
  static void forget() => _icon = null;

  @override
  State<HealthConnectMark> createState() => _HealthConnectMarkState();
}

class _HealthConnectMarkState extends State<HealthConnectMark> {
  Uint8List? _png;

  @override
  void initState() {
    super.initState();
    HealthConnectMark._icon ??= widget.backend.healthConnectIcon().catchError((
      Object e,
    ) {
      AppLog.add('Health Connect icon', e);
      return null;
    });
    HealthConnectMark._icon!.then((png) {
      if (mounted && png != null) setState(() => _png = png);
    });
  }

  @override
  Widget build(BuildContext context) {
    final png = _png;
    if (png == null) return Icon(WpIcons.heart, size: widget.size);
    // Decorative: the row it sits in already says Health Connect.
    return ExcludeSemantics(
      child: Image.memory(
        png,
        width: widget.size,
        height: widget.size,
        filterQuality: FilterQuality.medium,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => Icon(WpIcons.heart, size: widget.size),
      ),
    );
  }
}
