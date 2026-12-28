import 'dart:convert';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/models.dart';
import '../../core/tools.dart';
import '../common/theme.dart';
import 'markdown_view.dart';

/// What the model said in the middle of its work.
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
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: MarkdownView(text),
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
