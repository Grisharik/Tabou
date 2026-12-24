import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';
import '../../agent/orchestrator_tools.dart' show sayTool;
import 'arrival.dart';
import 'bot_rows.dart';
import 'chat_scroll.dart';
import 'common.dart';
import 'message_view.dart';
import 'sent_files.dart';
import 'tool_cards.dart';

typedef MessageMenuHandler = void Function(ChatMessage message, Rect rect);

/// The scrolling conversation. It rebuilds only when messages are added or
/// removed; each row watches its own message.
///
/// The list is made of two parts that meet at offset 0: the newest messages
/// grow downwards and everything before them upwards. So a chat of any length
/// opens at its end without laying out the rest, and earlier pages come in
/// without moving what is on the screen.
class MessageList extends ConsumerStatefulWidget {
  const MessageList({
    required this.conversationId,
    required this.scroll,
    required this.padding,
    required this.onMenu,
    required this.onRetry,
    required this.onResume,
    super.key,
  });

  final String conversationId;
  final ChatScroll scroll;

  /// Space covered by the header and the composer.
  final EdgeInsets padding;
  final MessageMenuHandler onMenu;
  final void Function(ChatMessage message) onRetry;
  final void Function(ChatMessage message) onResume;

  @override
  ConsumerState<MessageList> createState() => _MessageListState();
}

/// What the list shows, equal while no row is added or removed.
class _Rows {
  const _Rows(this.ids, this.hasEarlier);
  static _Rows? of(ChatState? s) => s == null
      ? null
      : _Rows([
          // Results of tool calls are shown inside the message that made the
          // calls.
          for (final m in s.messages)
            if (m.role != MessageRole.tool) m.id,
        ], s.hasEarlier);
  final List<String> ids;
  final bool hasEarlier;

  @override
  bool operator ==(Object other) =>
      other is _Rows &&
      other.hasEarlier == hasEarlier &&
      listEquals(other.ids, ids);
  @override
  int get hashCode => Object.hash(ids.length, hasEarlier);
}

class _MessageListState extends ConsumerState<MessageList> {
  static const _tail = 30;

  /// The first message of the lower part and its place in the list.
  String? _splitId;
  int _split = 0;

  /// Counts jumps to the end. A new key each time starts both parts anew;
  /// otherwise they would build everything between here and there.
  int _jumps = 0;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    widget.scroll.onFarFromEnd = _splitAtEnd;
  }

  @override
  void dispose() {
    widget.scroll.onFarFromEnd = null;
    super.dispose();
  }

  _Rows? _rows;

  /// Forgets where the user was: the end is shown next.
  void _splitAtEnd() => setState(() {
        _splitId = null;
        _jumps++;
      });

  void _findSplit(_Rows rows) {
    final ids = rows.ids;
    if (_splitId case final id?) {
      final i = ids.indexOf(id);
      // Without the message itself, its place is the best there is.
      _split = i >= 0 ? i : math.min(_split, math.max(0, ids.length - 1));
    } else {
      _split = math.max(0, ids.length - _tail);
    }
    _splitId = ids[_split];
  }

  /// Loads the page before when the user gets near the top.
  void _check() {
    if (_checking) return;
    _checking = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checking = false;
      final controller = widget.scroll.controller;
      if (!mounted || !controller.hasClients) return;
      widget.scroll.metricsChanged();
      final p = controller.position;
      final rows = _rows;
      if (rows == null || rows.ids.isEmpty) return;
      final short = p.maxScrollExtent <= 0;
      if (short && _split > 0) {
        // The lower part does not fill the screen.
        setState(() {
          _split = math.max(0, _split - _tail);
          _splitId = rows.ids[_split];
        });
        widget.scroll.toBottom();
      } else if (rows.hasEarlier &&
          (short || p.extentBefore < 2 * p.viewportDimension)) {
        ref
            .read(chatProvider(widget.conversationId).notifier)
            .loadEarlier()
            // Without a page the user can still read and write.
            .onError((_, _) {});
      }
    });
  }

  /// The run goes on, but neither a reply nor a tool card shows it: the gap
  /// between a step and the next one.
  static bool _working(ChatState? s) {
    if (s == null || !s.isStreaming || s.approval != null) return false;
    if (s.isCompacting) return true;
    var results = 0;
    for (final m in s.messages.reversed) {
      if (m.role == MessageRole.tool) {
        results++;
        continue;
      }
      if (m.status == MessageStatus.streaming) return false;
      if (m.role == MessageRole.user) {
        // Sent into a reply that is still being written.
        if (s.messages.any((x) => x.status == MessageStatus.streaming)) {
          return false;
        }
        return true;
      }
      // With calls still open, a card is running.
      return m.toolCalls.isNotEmpty && results >= m.toolCalls.length;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final MessageList(:conversationId, :scroll, :padding) = widget;
    final provider = chatProvider(conversationId);
    final rows = ref.watch(provider.select((s) => _Rows.of(s.value)));
    final working = ref.watch(provider.select((s) => _working(s.value)));
    final compacting = ref.watch(
        provider.select((s) => s.value?.isCompacting ?? false));
    _rows = rows;
    if (rows == null) return const SizedBox.expand();
    final ids = rows.ids;
    if (ids.isEmpty) {
      _splitId = null;
      return _EmptyState(padding, bot: isBotId(conversationId));
    }
    _findSplit(rows);
    _check();
    final split = _split;
    final upper = split > 0 || rows.hasEarlier;
    final center = ValueKey(('newest', _jumps));

    Widget item(String id) => _MessageItem(
          key: ValueKey(id),
          conversationId: conversationId,
          messageId: id,
          onMenu: widget.onMenu,
          onRetry: widget.onRetry,
          onResume: widget.onResume,
        );

    return LayoutBuilder(
      builder: (context, box) {
        final side = math.max(16.0, (box.maxWidth - kChatMaxWidth) / 2 + 16);
        final sides = EdgeInsets.only(
            left: padding.left + side, right: padding.right + side);
        final top = EdgeInsets.only(top: padding.top);
        return NotificationListener<ScrollNotification>(
          onNotification: (_) {
            _check();
            return false;
          },
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: (_) {
              _check();
              return false;
            },
            child: CustomScrollView(
              controller: scroll.controller,
              physics: scroll.physics,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              center: center,
              slivers: [
                SliverPadding(
                  key: ValueKey(('earlier', _jumps)),
                  padding: upper ? sides + top : EdgeInsets.zero,
                  // Upwards: the first is the one right above the lower part.
                  sliver: SliverList.builder(
                    itemCount: split,
                    findChildIndexCallback: (key) {
                      final i = ids.indexOf((key as ValueKey<String>).value);
                      return i < 0 || i >= split ? null : split - 1 - i;
                    },
                    itemBuilder: (_, i) => item(ids[split - 1 - i]),
                  ),
                ),
                SliverPadding(
                  key: center,
                  padding: (upper ? sides : sides + top) +
                      EdgeInsets.only(bottom: padding.bottom),
                  sliver: SliverList.builder(
                    itemCount: ids.length - split + (working ? 1 : 0),
                    findChildIndexCallback: (key) {
                      final i = ids.indexOf((key as ValueKey<String>).value);
                      return i < split ? null : i - split;
                    },
                    itemBuilder: (_, i) => i == ids.length - split
                        ? Align(
                            key: const ValueKey('working'),
                            alignment: Alignment.centerLeft,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 7),
                              child: TypingIndicator(
                                  label: compacting
                                      ? tr('Compressing the context…')
                                      : tr('Working…')),
                            ),
                          )
                        : item(ids[split + i]),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _MessageItem extends ConsumerWidget {
  const _MessageItem({
    required this.conversationId,
    required this.messageId,
    required this.onMenu,
    required this.onRetry,
    required this.onResume,
    super.key,
  });
  final String conversationId, messageId;
  final MessageMenuHandler onMenu;
  final void Function(ChatMessage message) onRetry;
  final void Function(ChatMessage message) onResume;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = chatProvider(conversationId);
    final message = ref.watch(
        provider.select((s) => s.value?.message(messageId)));
    if (message == null) return const SizedBox.shrink();
    final streaming = message.status == MessageStatus.streaming;
    final broken = message.status == MessageStatus.error ||
        message.status == MessageStatus.stopped ||
        message.error != null;
    final resumable = broken &&
        ref.watch(provider.select((s) =>
            s.value?.isStreaming == false &&
            s.value!.isLast(messageId))) &&
        ref.read(provider.notifier).canResume(message);
    final busy = broken &&
        ref.watch(provider.select((s) => s.value?.isStreaming ?? false));
    final verifying = streaming &&
        ref.watch(provider.select((s) => s.value?.isVerifying ?? false));
    if (message.isEvent) return EventRow(message);
    final bot = isBotId(conversationId);
    return Arrival(
      message: message,
      child: MessageView(
        message: message,
        bubble: bot,
        verifying: verifying,
        tools: message.toolCalls.isEmpty
            ? null
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (bot) ...[
                    for (final call in message.toolCalls)
                      if (call.name == sayTool) SaidText(call),
                    BotSteps(conversationId, message),
                  ] else
                    ToolCards(conversationId, message),
                  SentFiles(conversationId, message.id),
                ],
              ),
        onMenu: (rect) => onMenu(message, rect),
        onRetry: busy ? null : () => onRetry(message),
        onResume: resumable ? () => onResume(message) : null,
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState(this.padding, {required this.bot});
  final EdgeInsets padding;
  final bool bot;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: padding + const EdgeInsets.symmetric(horizontal: 32),
      child: Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(bot ? tr('What should be done?') : tr('What shall we talk about?'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w600,
                      color: c.text)),
              const SizedBox(height: 8),
              Text(
                  bot
                      ? tr('The orchestrator works on its own: it writes '
                          'as it goes, sends files and hands out tasks to '
                          'subagents. You can write to it while it is busy.')
                      : tr('The chat history is encrypted on this device.'),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 15, color: c.secondaryText)),
            ],
          ),
        ),
      ),
    );
  }
}
