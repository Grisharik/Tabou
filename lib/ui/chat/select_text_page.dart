import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../common/theme.dart';
import '../settings/widgets.dart';
import 'markdown_view.dart';

/// Shows one message so that any part of it can be marked and copied. In the
/// chat itself a long press already opens the message menu.
class SelectTextPage extends StatelessWidget {
  const SelectTextPage(this.message, {super.key});
  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return GroupedPage(
      title: tr('Text selection'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
          child: Text(tr('Hold a finger on a word, then move the handles.'),
              style: TextStyle(fontSize: 14, color: c.secondaryText)),
        ),
        Container(
          margin: const EdgeInsets.symmetric(horizontal: 16),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
              color: cardColor(context),
              borderRadius: BorderRadius.circular(20)),
          child: SelectionArea(
            contextMenuBuilder: _menu,
            child: message.role == MessageRole.assistant
                ? MarkdownView(message.content)
                : Text(message.content,
                    style: TextStyle(
                        fontSize: 17, height: 1.3, color: c.text)),
          ),
        ),
      ],
    );
  }

  /// The system menu with labels in the language of the app.
  static Widget _menu(BuildContext context, SelectableRegionState region) =>
      AdaptiveTextSelectionToolbar.buttonItems(
        anchors: region.contextMenuAnchors,
        buttonItems: [
          for (final item in region.contextMenuButtonItems)
            switch (item.type) {
              ContextMenuButtonType.copy =>
                item.copyWith(label: tr('Copy')),
              ContextMenuButtonType.selectAll =>
                item.copyWith(label: tr('Select all')),
              ContextMenuButtonType.share =>
                item.copyWith(label: tr('Share')),
              _ => item,
            },
        ],
      );
}
