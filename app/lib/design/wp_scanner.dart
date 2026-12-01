import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme.dart';

/// Builds the camera view that reads QR codes and calls [onCode] with each new code's text.
/// Screens take this as a parameter so tests can use a stand-in with no camera.
typedef ScannerBuilder = Widget Function(
  BuildContext context,
  ValueChanged<String> onCode,
);

/// The camera view on Android: a native CameraX preview that decodes QR codes with the open-source
/// ZXing reader, on this phone. The camera runs only while this widget is on screen; no picture is
/// saved or sent.
class WpScannerView extends StatefulWidget {
  const WpScannerView({super.key, required this.onCode});
  final ValueChanged<String> onCode;

  static const viewType = 'org.waypoint/scanner';
  static const eventChannel = EventChannel('org.waypoint/scanner_events');

  /// The default for [ScannerBuilder].
  static Widget build(BuildContext context, ValueChanged<String> onCode) =>
      WpScannerView(onCode: onCode);

  @override
  State<WpScannerView> createState() => _WpScannerViewState();
}

class _WpScannerViewState extends State<WpScannerView> {
  StreamSubscription<dynamic>? _codes;

  @override
  void initState() {
    super.initState();
    _codes = WpScannerView.eventChannel.receiveBroadcastStream().listen((v) {
      if (v is String) widget.onCode(v);
    });
  }

  @override
  void dispose() {
    _codes?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(Rad.card),
    child: ColoredBox(
      color: const Color(0xFF0B0D0B),
      child: Stack(
        fit: StackFit.expand,
        children: [
          const AndroidView(viewType: WpScannerView.viewType),
          const _ViewfinderCorners(),
        ],
      ),
    ),
  );
}

/// The four corners that show where to hold the code.
class _ViewfinderCorners extends StatelessWidget {
  const _ViewfinderCorners();

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Center(
      child: FractionallySizedBox(
        widthFactor: 0.62,
        child: AspectRatio(
          aspectRatio: 1,
          child: CustomPaint(painter: _CornerPainter(context.wp.paper)),
        ),
      ),
    ),
  );
}

class _CornerPainter extends CustomPainter {
  _CornerPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    const len = 26.0;
    for (final (dx, dy) in [(0.0, 0.0), (1.0, 0.0), (0.0, 1.0), (1.0, 1.0)]) {
      final x = dx * size.width;
      final y = dy * size.height;
      final sx = dx == 0 ? 1.0 : -1.0;
      final sy = dy == 0 ? 1.0 : -1.0;
      canvas.drawLine(Offset(x, y), Offset(x + sx * len, y), p);
      canvas.drawLine(Offset(x, y), Offset(x, y + sy * len), p);
    }
  }

  @override
  bool shouldRepaint(_CornerPainter old) => old.color != color;
}
