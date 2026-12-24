import 'dart:math' as math;
import 'dart:ui';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../common/theme.dart';
import 'message_view.dart';

class MenuAction {
  const MenuAction(this.label, this.icon, this.onSelected,
      {this.destructive = false});
  final String label;
  final IconData icon;
  final VoidCallback onSelected;
  final bool destructive;
}

/// Blurs the screen, lifts the message and lists [actions] below it.
Future<void> showMessageMenu(
  BuildContext context, {
  required ChatMessage message,
  required Rect rect,
  required List<MenuAction> actions,
  ValueChanged<String>? onReaction,
}) async {
  final chosen = await Navigator.of(context).push<Object>(
    PageRouteBuilder<Object>(
      opaque: false,
      barrierDismissible: true,
      barrierLabel: tr('Close the menu'),
      transitionDuration: const Duration(milliseconds: 220),
      reverseTransitionDuration: const Duration(milliseconds: 160),
      pageBuilder: (_, animation, _) =>
          _MessageMenu(
              message, rect, actions, animation, onReaction != null),
    ),
  );
  if (chosen is MenuAction) chosen.onSelected();
  if (chosen is String) onReaction?.call(chosen);
}

class _MessageMenu extends StatelessWidget {
  const _MessageMenu(this.message, this.rect, this.actions, this.animation,
      this.reactions);
  final ChatMessage message;
  final Rect rect;
  final List<MenuAction> actions;
  final Animation<double> animation;

  /// Offer emoji above the message.
  final bool reactions;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final media = MediaQuery.of(context);
    final size = media.size;
    final rowHeight = math.max(48.0, media.textScaler.scale(17) * 1.3 + 22);
    final top = media.padding.top + 8 + (reactions ? 56 : 0);
    final bottom = size.height - media.padding.bottom - 8;
    final menuHeight =
        math.min(actions.length * rowHeight, (bottom - top) * .7);
    const gap = 10.0;
    final user = message.role == MessageRole.user;
    // Tool cards are not lifted: a message that is only calls has no body.
    final hasBody = message.content.isNotEmpty ||
        message.images.isNotEmpty ||
        message.role == MessageRole.user && message.files.isNotEmpty;
    final bodyHeight = hasBody
        ? math.min(rect.height, bottom - top - menuHeight - gap)
        : 0.0;
    final bodyTop = math.max(
        top, math.min(rect.top, bottom - menuHeight - gap - bodyHeight));
    final menuWidth = math.min(260.0, size.width - 32);
    final menuLeft = (user ? rect.right - menuWidth : rect.left)
        .clamp(12.0, size.width - menuWidth - 12);
    final curved =
        CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);

    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              onTap: () => Navigator.of(context).pop(),
              child: AnimatedBuilder(
                animation: curved,
                builder: (context, _) => BackdropFilter(
                  filter: ImageFilter.blur(
                      sigmaX: 18 * curved.value + .01,
                      sigmaY: 18 * curved.value + .01),
                  child: ColoredBox(
                    // Dims like the system menu, so the lifted message stands out.
                    color: Colors.black.withValues(
                        alpha: (Theme.of(context).brightness == Brightness.dark
                                ? .35
                                : .14) *
                            curved.value),
                  ),
                ),
              ),
            ),
          ),
          if (hasBody)
            Positioned(
              top: bodyTop,
              left: rect.left,
              width: rect.width,
              height: bodyHeight,
              child: ScaleTransition(
                scale: Tween(begin: 1.0, end: 1.02).animate(curved),
                alignment: user ? Alignment.centerRight : Alignment.centerLeft,
                child: message.role == MessageRole.assistant
                    // Plain text needs a platter to read over the blur.
                    ? OverflowBox(
                        minWidth: rect.width + 20,
                        maxWidth: rect.width + 20,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: BoxDecoration(
                              color: c.background,
                              borderRadius: BorderRadius.circular(18)),
                          child: SingleChildScrollView(
                              child: MessageBody(message)),
                        ),
                      )
                    : SingleChildScrollView(
                        clipBehavior: rect.height > bodyHeight
                            ? Clip.hardEdge
                            : Clip.none,
                        child: MessageBody(message)),
              ),
            ),
          if (reactions)
            Positioned(
              top: bodyTop - 56,
              left: 12,
              right: 12,
              child: FadeTransition(
                opacity: curved,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: _Reactions(message.reaction),
                ),
              ),
            ),
          Positioned(
            top: bodyTop + bodyHeight + gap,
            left: menuLeft,
            width: menuWidth,
            child: FadeTransition(
              opacity: curved,
              child: ScaleTransition(
                scale: Tween(begin: .85, end: 1.0).animate(curved),
                alignment: user ? Alignment.topRight : Alignment.topLeft,
                child: GlassContainer(
                  useOwnLayer: true,
                  shape: const LiquidRoundedSuperellipse(borderRadius: 24),
                  clipBehavior: Clip.antiAlias,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: menuHeight),
                    child: ColoredBox(
                      // Keeps labels readable whatever is behind.
                      color: c.surface.withValues(alpha: .82),
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (final (i, a) in actions.indexed) ...[
                              if (i > 0)
                                Divider(
                                    height: 0,
                                    thickness: .5,
                                    color: c.separator),
                              _Row(a, rowHeight),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

const _emoji = ['👍', '❤️', '😂', '🔥', '😮', '😢', '👎'];

class _Reactions extends StatelessWidget {
  const _Reactions(this.chosen);
  final String? chosen;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
          color: c.surface, borderRadius: BorderRadius.circular(24)),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final e in _emoji)
              CupertinoButton(
                padding: EdgeInsets.zero,
                minimumSize: const Size(44, 46),
                onPressed: () => Navigator.of(context).pop(e),
                child: Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: e == chosen ? c.accent : null),
                  child: Text(e,
                      semanticsLabel: tr('Reaction {0}', [e]),
                      textScaler: TextScaler.noScaling,
                      style: const TextStyle(fontSize: 25, height: 1.1)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row(this.action, this.height);
  final MenuAction action;
  final double height;

  @override
  Widget build(BuildContext context) {
    final color =
        action.destructive ? context.colors.danger : context.colors.text;
    return CupertinoButton(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      minimumSize: Size.fromHeight(height - .5),
      borderRadius: BorderRadius.zero,
      onPressed: () => Navigator.of(context).pop(action),
      child: Row(
        children: [
          Expanded(
            child: Text(action.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 17, color: color)),
          ),
          const SizedBox(width: 8),
          Icon(action.icon, size: 20, color: color),
        ],
      ),
    );
  }
}
