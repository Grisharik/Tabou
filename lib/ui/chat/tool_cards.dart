import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../core/tools.dart';
import '../../l10n/l10n.dart';
import '../../state/agent_state.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';
import 'pictures.dart';
import 'tool_info.dart';

/// Where a call is now.
enum CallState {
  queued('In the queue'),
  waiting('Waiting for permission'),
  running('Running'),
  done('Done'),
  error('Error'),
  denied('Not allowed'),
  stopped('Stopped');

  const CallState(this._label);
  final String _label;
  String get label => tr(_label);
}

const _shownOutput = 4000;

/// One card per tool call of an assistant message.
class ToolCards extends StatelessWidget {
  const ToolCards(this.conversationId, this.message,
      {this.hidden = const {}, super.key});
  final String conversationId;
  final ChatMessage message;

  /// Names of tools whose calls are shown in another way.
  final Set<String> hidden;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < message.toolCalls.length; i++)
            if (!hidden.contains(message.toolCalls[i].name))
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 4),
              child: _ToolCard(
                  key: ValueKey('tool-$i'), conversationId, message.id, i),
            ),
        ],
      );
}

class _ToolCard extends ConsumerStatefulWidget {
  const _ToolCard(this.conversationId, this.messageId, this.index,
      {super.key});
  final String conversationId, messageId;
  final int index;

  @override
  ConsumerState<_ToolCard> createState() => _ToolCardState();
}

class _ToolCardState extends ConsumerState<_ToolCard> {
  bool _open = false;

  /// Call ids may repeat between replies, so a result is looked up only among
  /// the messages right after the one that made the call.
  ({ToolCall? call, ChatMessage? result, CallState state, String? live}) _find(
      ChatState? s) {
    const none =
        (call: null, result: null, state: CallState.stopped, live: null);
    if (s == null) return none;
    final messages = s.messages;
    final at = messages.indexWhere((m) => m.id == widget.messageId);
    if (at < 0 || widget.index >= messages[at].toolCalls.length) return none;
    final calls = messages[at].toolCalls;
    final call = calls[widget.index];
    final results = <String, ChatMessage>{};
    var end = at + 1;
    // The user can write to the orchestrator between a call and its result.
    for (; end < messages.length && messages[end].role != MessageRole.assistant; end++) {
      final r = messages[end];
      if (r.toolResult case final info?) results[info.callId] = r;
    }
    final result = results[call.id];
    if (result != null) {
      final state = switch (result.toolResult!.status) {
        ToolStatus.ok => CallState.done,
        ToolStatus.error => CallState.error,
        ToolStatus.denied => CallState.denied,
        ToolStatus.stopped => CallState.stopped,
      };
      return (call: call, result: result, state: state, live: null);
    }
    final CallState state;
    if (!s.isStreaming || end < messages.length) {
      state = CallState.stopped;
    } else if (messages[at].status == MessageStatus.streaming ||
        calls.take(widget.index).any((c) => !results.containsKey(c.id))) {
      state = CallState.queued;
    } else if (s.approval?.call.id == call.id) {
      state = CallState.waiting;
    } else {
      state = CallState.running;
    }
    return (
      call: call,
      result: null,
      state: state,
      live: state == CallState.running ? s.toolOutput[call.id] : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (:call, :result, :state, :live) = ref.watch(
        chatProvider(widget.conversationId).select((s) => _find(s.value)));
    if (call == null) return const SizedBox.shrink();
    final info = describeCall(
        call, ref.watch(agentToolsProvider(widget.conversationId)));
    final color = switch (state) {
      CallState.error => c.danger,
      CallState.denied || CallState.waiting => c.warning,
      _ => c.secondaryText,
    };
    final trailing = switch (state) {
      CallState.running => const CupertinoActivityIndicator(radius: 8),
      CallState.done => _status(CupertinoIcons.checkmark, c.secure, state),
      CallState.error =>
        _status(CupertinoIcons.exclamationmark_circle, color, state),
      CallState.denied => _status(CupertinoIcons.nosign, color, state),
      CallState.stopped => _status(CupertinoIcons.stop_circle, color, state),
      CallState.waiting => _status(CupertinoIcons.hand_raised, color, state),
      CallState.queued => _status(CupertinoIcons.clock, color, state),
    };

    return Container(
      decoration: BoxDecoration(
          color: c.surface, borderRadius: BorderRadius.circular(14)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: _open,
            child: CupertinoButton(
              padding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              minimumSize: const Size(44, 46),
              onPressed: () => setState(() => _open = !_open),
              child: Row(
                children: [
                  Icon(info.icon, size: 18, color: c.secondaryText),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(info.title,
                            maxLines: _open ? 4 : 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 15, height: 1.25, color: c.text)),
                        if (state != CallState.done)
                          Text(state.label,
                              style: TextStyle(fontSize: 12, color: color)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  trailing,
                ],
              ),
            ),
          ),
          if (_open) ...[
            if (info.detail.isNotEmpty)
              _Mono(info.detail, maxHeight: 160, cut: false),
            if (state == CallState.running && live != null && live.isNotEmpty)
              _Mono(live, maxHeight: 220, tail: true),
            if (result != null && result.content.isNotEmpty)
              _Mono(result.content,
                  maxHeight: 240,
                  // The end of a log matters, the start of anything else.
                  tail: _isCommand(call)),
            if (result != null && result.images.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: Align(
                    alignment: Alignment.centerLeft,
                    child: Pictures([
                      for (final image in result.images)
                        PictureItem.photo(image),
                    ])),
              ),
          ],
        ],
      ),
    );
  }

  bool _isCommand(ToolCall call) => ref
      .read(agentToolsProvider(widget.conversationId))
      .any((t) => t.spec.name == call.name && t.rule == RuleKey.command);

  static Widget _status(IconData icon, Color color, CallState state) =>
      Icon(icon, size: 17, color: color, semanticLabel: state.label);
}

/// Selectable monospace text in a box of limited height.
class _Mono extends StatelessWidget {
  const _Mono(this.text,
      {required this.maxHeight, this.tail = false, this.cut = true});
  final String text;
  final double maxHeight;

  /// Show the end rather than the start.
  final bool tail;

  /// Whether long text is shortened; the detail of a call never is.
  final bool cut;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final long = cut && text.length > _shownOutput;
    final shown = !long
        ? text
        : tail
            ? text.substring(text.length - _shownOutput)
            : text.substring(0, _shownOutput);
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      decoration: BoxDecoration(
          color: c.background, borderRadius: BorderRadius.circular(10)),
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(
        reverse: tail,
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (long && tail) _note(c, tr('The beginning is not shown')),
            SelectableText(shown,
                style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 13,
                    height: 1.35,
                    color: c.text)),
            if (long && !tail) _note(c, tr('The rest is not shown')),
          ],
        ),
      ),
    );
  }

  static Widget _note(ChatColors c, String text) =>
      Text(text, style: TextStyle(fontSize: 12, color: c.secondaryText));
}
