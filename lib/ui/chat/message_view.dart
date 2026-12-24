import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../common/theme.dart';
import 'bubble.dart';
import 'markdown_view.dart';
import 'sent_files.dart';

bool get isDesktop => switch (defaultTargetPlatform) {
      TargetPlatform.linux ||
      TargetPlatform.macOS ||
      TargetPlatform.windows =>
        true,
      _ => false,
    };

/// The visible body of a message, without captions. Also used by the
/// long-press menu to show the lifted copy.
class MessageBody extends StatelessWidget {
  const MessageBody(this.message, {this.bubble = false, super.key});
  final ChatMessage message;

  /// Puts text of the model into a bubble too, as between people.
  final bool bubble;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    if (message.role == MessageRole.assistant) {
      final text = MarkdownView(message.content);
      return this.bubble ? BotBubble(child: text) : text;
    }
    final bubble = CustomPaint(
      painter: BubblePainter(c.userBubble),
      child: Padding(
        padding:
            const EdgeInsets.fromLTRB(14, 8, 14 + kTailWidth, 9),
        child: Text(message.content,
            style: TextStyle(
                fontSize: 17, height: 1.3, color: c.onUserBubble)),
      ),
    );
    if (message.images.isEmpty && message.files.isEmpty) return bubble;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Padding(
          padding: const EdgeInsets.only(right: kTailWidth),
          child: Attachments([message], alignEnd: true),
        ),
        if (message.content.isNotEmpty) ...[
          const SizedBox(height: 4),
          bubble,
        ],
      ],
    );
  }
}

/// One message with reasoning, status captions and the error row.
class MessageView extends StatelessWidget {
  const MessageView({
    required this.message,
    required this.onMenu,
    required this.onRetry,
    this.onResume,
    this.verifying = false,
    this.tools,
    this.bubble = false,
    super.key,
  });

  final ChatMessage message;

  /// Called with the message body's rectangle on screen.
  final void Function(Rect rect) onMenu;

  /// Null while a reply is being generated.
  final VoidCallback? onRetry;

  /// Set for a reply that broke off and can go on.
  final VoidCallback? onResume;
  final bool verifying;

  /// The cards of the message's tool calls.
  final Widget? tools;
  final bool bubble;

  @override
  Widget build(BuildContext context) {
    final m = message;
    final user = m.role == MessageRole.user;
    final streaming = m.status == MessageStatus.streaming;
    final captions = [
      if (m.status == MessageStatus.stopped) tr('Stopped'),
      // A completed reply only carries an error when it was truncated.
      if (m.status == MessageStatus.complete && m.error != null) m.error!,
      if (m.edited) tr('edited'),
    ];

    final body = _Pressable(
      onMenu: onMenu,
      selectable: !user && isDesktop,
      child: MessageBody(m, bubble: bubble),
    );

    // Steps of one piece of work read as one list.
    final step = tools != null &&
        m.content.isEmpty &&
        captions.isEmpty &&
        m.status != MessageStatus.error;

    return Padding(
      padding: EdgeInsets.only(
          top: step ? 2 : 7, bottom: tools != null ? 2 : 7),
      child: Column(
        crossAxisAlignment:
            user ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          if (m.reasoning.isNotEmpty) _Reasoning(m.reasoning),
          if (user)
            LayoutBuilder(
              builder: (context, box) => ConstrainedBox(
                constraints: BoxConstraints(maxWidth: box.maxWidth * .8),
                child: body,
              ),
            )
          else if (m.content.isNotEmpty)
            bubble
                ? body
                : SizedBox(width: double.infinity, child: body),
          if (m.reaction case final reaction?)
            _Reaction(reaction, user: user),
          if (tools case final cards?) ...[
            if (m.content.isNotEmpty) const SizedBox(height: 8),
            _Pressable(onMenu: onMenu, child: cards),
          ],
          if (streaming && m.content.isEmpty && tools == null)
            // Long press must work before the first token too.
            _Pressable(
              onMenu: onMenu,
              child: TypingIndicator(
                  label: verifying ? tr('Checking the protection…') : null),
            ),
          if (captions.isNotEmpty || m.status == MessageStatus.error)
            // With no text there is nothing else to long-press for the menu.
            m.content.isEmpty && tools == null
                ? _Pressable(onMenu: onMenu, child: _status(context, captions))
                : _status(context, captions),
        ],
      ),
    );
  }

  Widget _status(BuildContext context, List<String> captions) {
    final user = message.role == MessageRole.user;
    return Column(
      crossAxisAlignment:
          user ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        if (captions.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(top: 3, right: user ? kTailWidth : 0),
            child: Text(captions.join(' · '),
                style: TextStyle(
                    fontSize: 12, color: context.colors.secondaryText)),
          ),
        if (message.status == MessageStatus.error)
          _ErrorRow(message.error ?? tr('Could not get a reply.'), onRetry,
              onResume)
        else if (onResume != null)
          _LinkButton(tr('Continue'), onResume!),
      ],
    );
  }
}

/// The bubble of the orchestrator.
class BotBubble extends StatelessWidget {
  const BotBubble({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(right: 36),
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 9),
        decoration: BoxDecoration(
            color: context.colors.neutralBubble,
            borderRadius: BorderRadius.circular(20)),
        child: child,
      );
}

/// An emoji that hangs on the lower edge of a message.
class _Reaction extends StatelessWidget {
  const _Reaction(this.emoji, {required this.user});
  final String emoji;

  /// Whether the message is the user's.
  final bool user;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Transform.translate(
      offset: Offset(user ? -8 : 10, -7),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
            color: c.surface,
            border: Border.all(color: c.background, width: 2),
            borderRadius: BorderRadius.circular(16)),
        child: Text(emoji,
            semanticsLabel: tr('Reaction {0}', [emoji]),
            textScaler: TextScaler.noScaling,
            style: const TextStyle(fontSize: 16, height: 1.15)),
      ),
    );
  }
}

class _Pressable extends StatelessWidget {
  const _Pressable(
      {required this.onMenu, required this.child, this.selectable = false});
  final void Function(Rect rect) onMenu;
  final Widget child;
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    void open() {
      final box = context.findRenderObject()! as RenderBox;
      HapticFeedback.mediumImpact();
      onMenu(box.localToGlobal(Offset.zero) & box.size);
    }

    final detector = GestureDetector(
      behavior: HitTestBehavior.translucent,
      onLongPress: open,
      onSecondaryTap: open,
      child: Semantics(onLongPressHint: tr('message actions'), child: child),
    );
    // Mouse selection on desktop; the message menu keeps the secondary click.
    return selectable
        ? SelectionArea(
            contextMenuBuilder: (_, _) => const SizedBox.shrink(),
            child: detector)
        : detector;
  }
}

class _Reasoning extends StatefulWidget {
  const _Reasoning(this.text);
  final String text;
  @override
  State<_Reasoning> createState() => _ReasoningState();
}

class _ReasoningState extends State<_Reasoning> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CupertinoButton(
          padding: EdgeInsets.zero,
          minimumSize: const Size(44, 44),
          onPressed: () => setState(() => _open = !_open),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(tr('Reasoning'),
                  style: TextStyle(fontSize: 15, color: c.secondaryText)),
              const SizedBox(width: 4),
              Icon(
                  _open
                      ? CupertinoIcons.chevron_down
                      : CupertinoIcons.chevron_right,
                  size: 13,
                  color: c.secondaryText),
            ],
          ),
        ),
        if (_open)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.only(left: 12),
            decoration: BoxDecoration(
                border:
                    Border(left: BorderSide(color: c.separator, width: 3))),
            child: Text(widget.text,
                style: TextStyle(
                    fontSize: 15, height: 1.35, color: c.secondaryText)),
          ),
      ],
    );
  }
}

class _ErrorRow extends StatelessWidget {
  const _ErrorRow(this.text, this.onRetry, this.onResume);
  final String text;
  final VoidCallback? onRetry, onResume;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(CupertinoIcons.exclamationmark_circle,
                  size: 16, color: c.danger),
              const SizedBox(width: 6),
              Flexible(
                child: Text(text,
                    style: TextStyle(fontSize: 14, color: c.danger)),
              ),
            ],
          ),
          if (onResume != null) _LinkButton(tr('Continue'), onResume!),
          // Once there is something to keep, starting over is in the menu.
          if (onRetry != null && onResume == null)
            _LinkButton(tr('Retry'), onRetry!),
        ],
      ),
    );
  }
}

class _LinkButton extends StatelessWidget {
  const _LinkButton(this.label, this.onPressed);
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => CupertinoButton(
        padding: EdgeInsets.zero,
        minimumSize: const Size(44, 44),
        onPressed: onPressed,
        child: Text(label,
            style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: context.colors.accent)),
      );
}

class TypingIndicator extends StatefulWidget {
  const TypingIndicator({this.label, super.key});
  final String? label;
  @override
  State<TypingIndicator> createState() => _TypingIndicatorState();
}

class _TypingIndicatorState extends State<TypingIndicator>
    with SingleTickerProviderStateMixin {
  late final _anim = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 1200))
    ..repeat();

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = context.colors.secondaryText;
    return Semantics(
      label: widget.label ?? tr('The reply is being prepared'),
      child: SizedBox(
        height: 28,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < 3; i++)
              FadeTransition(
                opacity: _anim.drive(TweenSequence([
                  TweenSequenceItem(
                      tween: Tween(begin: .25, end: .9), weight: 1),
                  TweenSequenceItem(
                      tween: Tween(begin: .9, end: .25), weight: 1),
                ]).chain(CurveTween(curve: Interval(i * .15, .7 + i * .15)))),
                child: Container(
                  width: 8,
                  height: 8,
                  margin: const EdgeInsets.only(right: 4),
                  decoration:
                      BoxDecoration(color: color, shape: BoxShape.circle),
                ),
              ),
            if (widget.label != null) ...[
              const SizedBox(width: 6),
              Flexible(
                child: Text(widget.label!,
                    style: TextStyle(fontSize: 14, color: color)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
