import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Width the tail sticks out past the bubble body.
const double kTailWidth = 6;

/// iMessage-style bubble with a tail at the bottom right.
class BubblePainter extends CustomPainter {
  const BubblePainter(this.color);
  final Color color;

  static Path path(Size size) {
    final w = size.width - kTailWidth, h = size.height;
    final r = math.min(19.0, math.min(w, h) / 2);
    final radius = Radius.circular(r);
    return Path()
      ..moveTo(r, 0)
      ..lineTo(w - r, 0)
      ..arcToPoint(Offset(w, r), radius: radius)
      ..lineTo(w, h - r)
      ..cubicTo(w, h - 9, w + 1, h - 3, w + kTailWidth, h - .5)
      ..cubicTo(w + 1, h + .8, w - 5, h - .5, w - 9, h - 4)
      ..cubicTo(w - 12, h - 1.2, w - 15, h, w - r, h)
      ..lineTo(r, h)
      ..arcToPoint(Offset(0, h - r), radius: radius)
      ..lineTo(0, r)
      ..arcToPoint(Offset(r, 0), radius: radius)
      ..close();
  }

  @override
  void paint(Canvas canvas, Size size) =>
      canvas.drawPath(path(size), Paint()..color = color);

  @override
  bool shouldRepaint(BubblePainter old) => old.color != color;
}
