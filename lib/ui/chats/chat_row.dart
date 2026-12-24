import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../common/theme.dart';
import 'date_label.dart';

String chatTitle(Conversation c) => c.title.isNotEmpty
    ? c.title
    : c.isBot
        ? tr('Orchestrator')
        : tr('New chat');

/// One line of the chat list with its hairline separator.
class ChatRow extends StatelessWidget {
  const ChatRow({
    super.key,
    required this.chat,
    required this.onTap,
    required this.onMenu,
  });
  final Conversation chat;
  final VoidCallback onTap;

  /// Long press or secondary click, with the global position of the gesture.
  final ValueChanged<Offset?> onMenu;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final title = chatTitle(chat);
    // Markdown marks are noise in a one-line preview.
    final preview = chat.preview
        .replaceAll(RegExp(r'\*\*|__|`+|(^|\s)#{1,6}(?=\s)'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    Offset? pressed;
    return InkWell(
      onTap: onTap,
      onTapDown: (d) => pressed = d.globalPosition,
      onLongPress: () => onMenu(pressed),
      onSecondaryTapUp: (d) => onMenu(d.globalPosition),
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 11, 20, 11),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(children: [
                if (chat.isBot)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Icon(CupertinoIcons.sparkles,
                        size: 17,
                        color: c.accent,
                        semanticLabel: tr('Orchestrator')),
                  ),
                Expanded(
                  child: Text(title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: c.text,
                          fontSize: 17,
                          fontWeight: FontWeight.w600)),
                ),
                const SizedBox(width: 8),
                Text(chatDateLabel(chat.updatedAt, DateTime.now()),
                    style: TextStyle(color: c.secondaryText, fontSize: 14)),
              ]),
              const SizedBox(height: 3),
              Row(children: [
                Expanded(
                  child: Text(preview.isEmpty ? tr('No messages') : preview,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.secondaryText, fontSize: 15)),
                ),
                if (chat.pinned)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Icon(CupertinoIcons.pin_fill,
                        size: 15,
                        color: c.secondaryText,
                        semanticLabel: tr('Pinned')),
                  ),
              ]),
            ],
          ),
        ),
        Divider(height: 0.5, thickness: 0.5, indent: 20, color: c.separator),
      ]),
    );
  }
}
