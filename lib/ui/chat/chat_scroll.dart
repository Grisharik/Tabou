import 'package:flutter/widgets.dart';

/// Keeps the list pinned to the newest message, but only while the user is
/// already there.
class ChatScroll {
  ChatScroll() {
    controller.addListener(update);
  }

  final controller = ScrollController(keepScrollOffset: false);

  /// True when the "down" button should show.
  final away = ValueNotifier(false);
  bool _stick = true;

  /// Called instead of rolling through everything on the way to the end.
  VoidCallback? onFarFromEnd;

  late final ScrollPhysics physics =
      _StickPhysics(() => _stick, parent: const AlwaysScrollableScrollPhysics());

  void update() {
    if (!controller.hasClients) return;
    final p = controller.position;
    _stick = p.extentAfter < 24;
    away.value = p.extentAfter > 120;
  }

  /// Content changed size without a scroll.
  void metricsChanged() {
    if (controller.hasClients) {
      away.value = controller.position.extentAfter > 120;
    }
  }

  void toBottom({bool animate = false}) {
    _stick = true;
    if (!controller.hasClients) return;
    final end = controller.position.maxScrollExtent;
    final p = controller.position;
    if (p.extentAfter > 4 * p.viewportDimension && onFarFromEnd != null) {
      controller.jumpTo(0);
      _stick = true;
      onFarFromEnd!();
      WidgetsBinding.instance.addPostFrameCallback((_) => _jump());
    } else if (animate) {
      controller
          .animateTo(end,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOutCubic)
          .whenComplete(() {
        // The end estimate of a lazy list moves while scrolling towards it.
        // Far from the end means the user interrupted: leave them there.
        if (controller.hasClients && controller.position.extentAfter < 100) {
          toBottom();
        }
      });
    } else {
      controller.jumpTo(end);
    }
  }

  void _jump() {
    if (!controller.hasClients) return;
    _stick = true;
    controller.jumpTo(controller.position.maxScrollExtent);
  }

  void dispose() {
    controller.dispose();
    away.dispose();
  }
}

class _StickPhysics extends ScrollPhysics {
  const _StickPhysics(this.stick, {super.parent});
  final bool Function() stick;

  @override
  _StickPhysics applyTo(ScrollPhysics? ancestor) =>
      _StickPhysics(stick, parent: buildParent(ancestor));

  @override
  double adjustPositionForNewDimensions({
    required ScrollMetrics oldPosition,
    required ScrollMetrics newPosition,
    required bool isScrolling,
    required double velocity,
  }) {
    if (stick() && !isScrolling) return newPosition.maxScrollExtent;
    return super.adjustPositionForNewDimensions(
        oldPosition: oldPosition,
        newPosition: newPosition,
        isScrolling: isScrolling,
        velocity: velocity);
  }
}
