import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../common/theme.dart';

/// A panel that slides in from the right edge: swipe left anywhere over
/// [child] to open it. The panel is built only while some of it shows.
class SideDrawer extends StatefulWidget {
  const SideDrawer({required this.panel, required this.child, super.key});
  final WidgetBuilder panel;
  final Widget child;

  static SideDrawerState of(BuildContext context) =>
      context.findAncestorStateOfType<SideDrawerState>()!;

  static double panelWidth(double screen) => math.min(screen * .86, 400);

  @override
  State<SideDrawer> createState() => SideDrawerState();
}

class SideDrawerState extends State<SideDrawer>
    with SingleTickerProviderStateMixin {
  late final _anim = AnimationController(vsync: this);
  final _shown = ValueNotifier(false);
  double _width = 1;

  static const _spring =
      SpringDescription(mass: 1, stiffness: 520, damping: 45.6);

  @override
  void initState() {
    super.initState();
    _anim.addListener(() => _shown.value = _anim.value > 0);
  }

  @override
  void dispose() {
    _anim.dispose();
    _shown.dispose();
    super.dispose();
  }

  bool get isOpen => _shown.value;

  void open() => _settle(1);
  void close() => _settle(0);

  /// [velocity] is in panel widths per second, positive when opening.
  void _settle(double target, [double velocity = 0]) {
    FocusManager.instance.primaryFocus?.unfocus();
    if (MediaQuery.disableAnimationsOf(context)) {
      _anim.value = target;
    } else {
      _anim.animateWith(SpringSimulation(_spring, _anim.value, target, velocity,
          snapToEnd: true));
    }
  }

  void _dragStart(DragStartDetails _) {
    _anim.stop();
    FocusManager.instance.primaryFocus?.unfocus();
  }

  void _dragUpdate(DragUpdateDetails d) =>
      _anim.value -= d.primaryDelta! / _width;

  void _dragEnd(DragEndDetails d) {
    final v = d.primaryVelocity ?? 0;
    final open = v.abs() > 365 ? v < 0 : _anim.value > .5;
    _settle(open ? 1 : 0, -v / _width);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      _width = SideDrawer.panelWidth(box.maxWidth);
      final gestureSettings = MediaQuery.gestureSettingsOf(context);
      return ValueListenableBuilder(
        valueListenable: _shown,
        builder: (context, shown, stack) => PopScope(
          canPop: !shown,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) close();
          },
          child: stack!,
        ),
        child: RawGestureDetector(
          behavior: HitTestBehavior.translucent,
          gestures: {
            _SideDrag: GestureRecognizerFactoryWithHandlers<_SideDrag>(
              // A mouse drag selects text; desktop has the button.
              () => _SideDrag(supportedDevices: const {
                PointerDeviceKind.touch,
                PointerDeviceKind.stylus,
                PointerDeviceKind.trackpad,
              }),
              (drag) => drag
                ..canOpen = (() => _anim.value < 1)
                ..canClose = (() => _anim.value > 0)
                ..gestureSettings = gestureSettings
                ..onStart = _dragStart
                ..onUpdate = _dragUpdate
                ..onEnd = _dragEnd
                ..onCancel = () {
                  if (_anim.value > 0 && _anim.value < 1) {
                    _settle(_anim.value > .5 ? 1 : 0);
                  }
                },
            ),
          },
          child: AnimatedBuilder(
            animation: _anim,
            child: widget.child,
            builder: (context, child) {
              final t = _anim.value;
              return Stack(
                fit: StackFit.expand,
                children: [
                  ExcludeFocus(
                    excluding: t > 0,
                    child: ExcludeSemantics(excluding: t > 0, child: child),
                  ),
                  if (t > 0) ...[
                    Semantics(
                      button: true,
                      label: tr('Close the chat list'),
                      onTap: close,
                      child: GestureDetector(
                        key: const ValueKey('drawer-scrim'),
                        behavior: HitTestBehavior.opaque,
                        excludeFromSemantics: true,
                        onTap: close,
                        child: ColoredBox(
                            color:
                                Colors.black.withValues(alpha: .35 * t)),
                      ),
                    ),
                    Positioned(
                      key: const ValueKey('drawer-panel'),
                      top: 0,
                      bottom: 0,
                      right: (t - 1) * _width,
                      width: _width,
                      child: _Panel(width: _width, builder: widget.panel),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      );
    });
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.width, required this.builder});
  final double width;
  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // The panel lays out as a narrow screen of its own.
    return MediaQuery(
      data: media.copyWith(
        size: Size(width, media.size.height),
        padding: media.padding.copyWith(left: 0),
        viewPadding: media.viewPadding.copyWith(left: 0),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: context.colors.background,
          border: Border(
              left: BorderSide(color: context.colors.separator, width: .5)),
          boxShadow: const [
            BoxShadow(color: Color(0x33000000), blurRadius: 24),
          ],
        ),
        child: Material(
          type: MaterialType.transparency,
          child: ClipRect(child: Builder(builder: builder)),
        ),
      ),
    );
  }
}

/// Takes a horizontal drag only in a direction that moves the panel, so that
/// rows and other scrollers keep the opposite one.
class _SideDrag extends HorizontalDragGestureRecognizer {
  _SideDrag({super.supportedDevices});

  late bool Function() canOpen, canClose;
  final _starts = <int, double>{};
  final _accepted = <int>{};

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _starts[event.pointer] = event.position.dx;
    super.addAllowedPointer(event);
  }

  @override
  void addAllowedPointerPanZoom(PointerPanZoomStartEvent event) {
    _starts[event.pointer] = 0;
    super.addAllowedPointerPanZoom(event);
  }

  @override
  void acceptGesture(int pointer) {
    _accepted.add(pointer);
    super.acceptGesture(pointer);
  }

  @override
  void handleEvent(PointerEvent event) {
    final start = _starts[event.pointer];
    if (start != null && !_accepted.contains(event.pointer)) {
      final dx = switch (event) {
        PointerMoveEvent() => event.position.dx - start,
        PointerPanZoomUpdateEvent() => event.pan.dx,
        _ => 0.0,
      };
      if (dx.abs() > computeHitSlop(event.kind, gestureSettings) &&
          !(dx < 0 ? canOpen() : canClose())) {
        resolvePointer(event.pointer, GestureDisposition.rejected);
        return;
      }
    }
    super.handleEvent(event);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _starts.clear();
    _accepted.clear();
    super.didStopTrackingLastPointer(pointer);
  }
}
