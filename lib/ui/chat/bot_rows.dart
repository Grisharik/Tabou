import 'dart:convert';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/orchestrator_tools.dart' show sayTool;
import '../../core/models.dart';
import '../../core/tools.dart';
import '../../l10n/l10n.dart';
import '../../state/agent_state.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';
import 'markdown_view.dart';
import 'message_view.dart';
import 'tool_cards.dart';
import 'tool_info.dart';

/// What the orchestrator said in the middle of its work.
class SaidText extends StatelessWidget {
  const SaidText(this.call, {super.key});
  final ToolCall call;

  @override
  Widget build(BuildContext context) {
    String? text;
    try {
      text = (jsonDecode(call.arguments) as Map)['text'] as String?;
    } catch (_) {
      // The model gets an error and says it again.
    }
    if (text == null || text.trim().isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Align(
        alignment: Alignment.centerLeft,
        child: BotBubble(child: MarkdownView(text)),
      ),
    );
  }
}

/// The work between two messages in one quiet line; a tap shows the calls.
class BotSteps extends ConsumerStatefulWidget {
  const BotSteps(this.conversationId, this.message, {super.key});
  final String conversationId;
  final ChatMessage message;

  @override
  ConsumerState<BotSteps> createState() => _BotStepsState();
}

class _BotStepsState extends ConsumerState<BotSteps> {
  // What is visible in the chat anyway needs no line of its own.
  static const _quiet = {sayTool, 'react'};
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final calls = [
      for (final call in widget.message.toolCalls)
        if (!_quiet.contains(call.name)) call,
    ];
    if (calls.isEmpty) return const SizedBox.shrink();
    final first = describeCall(
        calls.first, ref.watch(agentToolsProvider(widget.conversationId)));
    final failed = ref.watch(chatProvider(widget.conversationId).select((s) =>
        (s.value?.messages ?? const <ChatMessage>[])
            .skipWhile((m) => m.id != widget.message.id)
            .skip(1)
            .takeWhile((m) => m.role != MessageRole.assistant)
            .any((m) =>
                m.toolResult?.status == ToolStatus.error ||
                m.toolResult?.status == ToolStatus.denied)));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          child: CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            minimumSize: const Size(44, 34),
            onPressed: () => setState(() => _open = !_open),
            child: Row(
              children: [
                Icon(first.icon,
                    size: 14, color: failed ? c.warning : c.secondaryText),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                      calls.length == 1
                          ? first.title
                          : tr('{0} and {1} more',
                              [first.title, calls.length - 1]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 13, color: c.secondaryText)),
                ),
                Icon(
                    _open
                        ? CupertinoIcons.chevron_down
                        : CupertinoIcons.chevron_right,
                    size: 11,
                    color: c.secondaryText),
              ],
            ),
          ),
        ),
        if (_open)
          ToolCards(widget.conversationId, widget.message, hidden: _quiet),
      ],
    );
  }
}

/// News from a subagent: one line, with the report behind it.
class EventRow extends StatefulWidget {
  const EventRow(this.message, {super.key});
  final ChatMessage message;

  @override
  State<EventRow> createState() => _EventRowState();
}

class _EventRowState extends State<EventRow> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final text = widget.message.content;
    final cut = text.indexOf('\n');
    final title = cut < 0 ? text : text.substring(0, cut);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        children: [
          Semantics(
            button: true,
            expanded: _open,
            child: CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              minimumSize: const Size(44, 36),
              onPressed: () => setState(() => _open = !_open),
              child: Text(title.replaceFirst(RegExp(r' \(a\d+\)'), ''),
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: c.secondaryText)),
            ),
          ),
          if (_open && cut >= 0)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                  color: c.surface, borderRadius: BorderRadius.circular(14)),
              child: MarkdownView(text.substring(cut).trim()),
            ),
        ],
      ),
    );
  }
}
