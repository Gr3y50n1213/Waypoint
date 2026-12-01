import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

import '../theme.dart';

/// A QR code drawn as dark squares on white, whatever the theme: scanners need dark on light.
/// The code is made on this phone from [data]; nothing is fetched.
class WpQrCode extends StatelessWidget {
  const WpQrCode({
    super.key,
    required this.data,
    this.size = 240,
    this.label = 'Pairing code',
  });
  final String data;
  final double size;

  /// What a screen reader says for the picture.
  final String label;

  @override
  Widget build(BuildContext context) {
    final image = QrImage(
      QrCode(
        payload: QrPayload.fromString(data),
        errorCorrectLevel: QrErrorCorrectLevel.medium,
      ),
    );
    return Semantics(
      label: label,
      image: true,
      child: Container(
        width: size,
        height: size,
        padding: EdgeInsets.all(size * 0.06),
        decoration: BoxDecoration(
          color: const Color(0xFFFFFFFF),
          borderRadius: BorderRadius.circular(Rad.inner),
        ),
        child: CustomPaint(painter: _QrPainter(image)),
      ),
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.image);
  final QrImage image;

  @override
  void paint(Canvas canvas, Size size) {
    final n = image.moduleCount;
    final cell = size.width / n;
    final paint = Paint()..color = const Color(0xFF000000);
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (image.isDark(y, x)) {
          // A hair over the cell size avoids thin gaps between neighbours.
          canvas.drawRect(
            Rect.fromLTWH(x * cell, y * cell, cell + 0.5, cell + 0.5),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.image != image;
}
