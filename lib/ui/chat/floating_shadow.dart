import 'package:material_ui/material_ui.dart';

/// Glass on a plain background is nearly invisible without a soft shadow.
class FloatingShadow extends StatelessWidget {
  const FloatingShadow({required this.child, this.radius = 22, super.key});
  final Widget child;
  final double radius;

  @override
  Widget build(BuildContext context) => CustomPaint(
        painter: _ShadowPainter(
            radius, Theme.of(context).brightness == Brightness.dark),
        child: child,
      );
}

/// Paints only outside the shape, so it never darkens the glass itself.
class _ShadowPainter extends CustomPainter {
  const _ShadowPainter(this.radius, this.dark);
  final double radius;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final shape =
        RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius));
    canvas.save();
    canvas.clipPath(Path.combine(
      PathOperation.difference,
      Path()..addRect((Offset.zero & size).inflate(40)),
      Path()..addRRect(shape),
    ));
    canvas.drawRRect(
      shape.shift(const Offset(0, 3)),
      Paint()
        ..color = Color(dark ? 0x00000000 : 0x1A000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9),
    );
    canvas.restore();
    // A hairline rim keeps the edge visible on pure black or white.
    canvas.drawRRect(
      shape.deflate(.25),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = .5
        ..color = Color(dark ? 0x33FFFFFF : 0x14000000),
    );
  }

  @override
  bool shouldRepaint(_ShadowPainter old) =>
      old.radius != radius || old.dark != dark;
}
