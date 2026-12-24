import 'dart:ui';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// A round frosted-glass button. Drawn without the glass shader: on some phones
/// (Pixel 9 Pro) that shader and its press effect turn small circles into ovals.
class RoundButton extends StatefulWidget {
  const RoundButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.size = 44,
    this.iconSize = 22,
  });
  final Widget icon;
  final String label;
  final VoidCallback? onPressed;
  final double size;
  final double iconSize;

  @override
  State<RoundButton> createState() => _RoundButtonState();
}

class _RoundButtonState extends State<RoundButton> {
  bool _pressed = false;
  bool _focused = false;

  void _press(bool value) => setState(() => _pressed = value);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final onPressed = widget.onPressed;
    // Centred, so that a parent with fixed constraints cannot stretch it.
    return Center(
      widthFactor: 1,
      heightFactor: 1,
      child: Tooltip(
        message: widget.label,
        excludeFromSemantics: true,
        child: Semantics(
          button: true,
          enabled: onPressed != null,
          label: widget.label,
          excludeSemantics: true,
          onTap: onPressed,
          child: FocusableActionDetector(
            enabled: onPressed != null,
            mouseCursor: SystemMouseCursors.click,
            onShowFocusHighlight: (v) => setState(() => _focused = v),
            actions: {
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) => onPressed?.call(),
              ),
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onPressed,
              onTapDown: onPressed == null ? null : (_) => _press(true),
              onTapUp: (_) => _press(false),
              onTapCancel: () => _press(false),
              child: AnimatedScale(
                scale: _pressed ? 1.12 : 1,
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOutBack,
                child: CustomPaint(
                  painter: _ShadowPainter(dark),
                  child: SizedBox.square(
                    dimension: widget.size,
                    child: ClipOval(
                      child: BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: dark
                                ? Color(_pressed ? 0x59707074 : 0x4D48484C)
                                : Color(_pressed ? 0xE6FFFFFF : 0xB3FFFFFF),
                            border: Border.all(
                              color: _focused
                                  ? c.accent
                                  : Color(dark ? 0x40FFFFFF : 0x1F000000),
                              width: _focused ? 2 : .5,
                            ),
                          ),
                          child: Center(
                            child: IconTheme(
                              data: IconThemeData(
                                size: widget.iconSize,
                                color: onPressed == null
                                    ? c.secondaryText
                                    : c.text,
                              ),
                              child: widget.icon,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Only outside the circle, so that it does not darken the glass.
class _ShadowPainter extends CustomPainter {
  const _ShadowPainter(this.dark);
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    if (dark) return;
    final circle = Path()..addOval(Offset.zero & size);
    canvas
      ..save()
      ..clipPath(
        Path.combine(
          PathOperation.difference,
          Path()..addRect((Offset.zero & size).inflate(40)),
          circle,
        ),
      )
      ..drawPath(
        circle.shift(const Offset(0, 3)),
        Paint()
          ..color = const Color(0x1A000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_ShadowPainter old) => old.dark != dark;
}
