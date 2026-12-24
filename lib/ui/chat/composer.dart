import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../../state/file_picker.dart';
import '../browser/browser_pill.dart';
import '../common/round_button.dart';
import '../common/theme.dart';
import '../routes.dart';
import 'common.dart';
import 'floating_shadow.dart';
import 'message_images.dart';
import 'message_view.dart' show isDesktop;
import 'model_selector.dart';
import 'options_sheet.dart';
import 'sent_files.dart';
import 'tools_sheet.dart';

/// Input field, "+" menu, edit mode and the model selector.
class Composer extends ConsumerWidget {
  const Composer({
    required this.conversationId,
    required this.controller,
    required this.focusNode,
    required this.editing,
    required this.onSend,
    required this.onSaveEdit,
    required this.onCancelEdit,
    this.images = const [],
    this.onAddImages,
    this.onRemoveImage,
    this.files = const [],
    this.onAddFiles,
    this.onRemoveFile,
    this.sending = false,
    super.key,
  });

  final String conversationId;
  final TextEditingController controller;
  final FocusNode focusNode;

  /// The message being edited, if any.
  final ChatMessage? editing;
  final VoidCallback onSend;
  final void Function(bool resend) onSaveEdit;
  final VoidCallback onCancelEdit;

  /// Photos to be sent with the next message.
  final List<ChatImage> images;

  /// Null where the app has no photo picker.
  final VoidCallback? onAddImages;
  final ValueChanged<ChatImage>? onRemoveImage;

  /// Files to be sent with the next message.
  final List<DraftFile> files;

  /// Null where the app has no file picker.
  final VoidCallback? onAddFiles;
  final ValueChanged<DraftFile>? onRemoveFile;

  /// The files are on their way into the environment.
  final bool sending;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final streaming = ref.watch(chatProvider(conversationId)
        .select((s) => s.value?.isStreaming ?? false));
    final edit = editing;

    void submit() {
      if (edit != null) {
        onSaveEdit(false);
      } else if (!streaming || isBotId(conversationId)) {
        onSend();
      }
    }

    return SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.bottomCenter,
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: kChatMaxWidth),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 2),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (edit == null) BrowserPill(conversationId),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (edit == null) ...[
                      _PlusButton(conversationId,
                          onAddImages: onAddImages, onAddFiles: onAddFiles),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: FloatingShadow(
                        child: GlassContainer(
                          useOwnLayer: true,
                          shape: const LiquidRoundedSuperellipse(
                              borderRadius: 22),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (edit != null)
                                _EditHeader(onCancelEdit)
                              else ...[
                                if (images.isNotEmpty)
                                  DraftImages(images,
                                      onRemove: (i) =>
                                          onRemoveImage?.call(i)),
                                if (files.isNotEmpty)
                                  DraftFiles(files,
                                      onRemove:
                                          sending ? null : onRemoveFile),
                              ],
                              _InputRow(
                                controller: controller,
                                focusNode: focusNode,
                                onSubmit: submit,
                                trailing: edit != null
                                    ? null
                                    : sending
                                    ? const SizedBox.square(
                                        dimension: 44,
                                        child: CupertinoActivityIndicator())
                                    : _SendButton(
                                        controller: controller,
                                        hasAttachments: images.isNotEmpty ||
                                            files.isNotEmpty,
                                        streaming: streaming,
                                        talkative: isBotId(conversationId),
                                        onSend: onSend,
                                        onStop: () => ref
                                            .read(chatProvider(conversationId)
                                                .notifier)
                                            .stop(),
                                      ),
                              ),
                              if (edit != null)
                                _EditActions(
                                  canResend: edit.role == MessageRole.user,
                                  enabled: !streaming,
                                  onSave: onSaveEdit,
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                if (edit == null)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Flexible(child: ModelSelector(conversationId)),
                      _ToolsChip(conversationId),
                    ],
                  )
                else
                  Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 6),
                    child: edit.role == MessageRole.user
                        ? Text(
                            tr('“Save and send” will delete everything '
                                'after this message.'),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                fontSize: 12, color: c.secondaryText))
                        : null,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _InputRow extends StatelessWidget {
  const _InputRow({
    required this.controller,
    required this.focusNode,
    required this.onSubmit,
    required this.trailing,
  });
  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onSubmit;
  final Widget? trailing;

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    final enter = e.logicalKey == LogicalKeyboardKey.enter ||
        e.logicalKey == LogicalKeyboardKey.numpadEnter;
    // Enter while an input method is composing confirms the composition.
    if (!isDesktop ||
        !enter ||
        e is KeyUpEvent ||
        HardwareKeyboard.instance.isShiftPressed ||
        controller.value.composing.isValid) {
      return KeyEventResult.ignored;
    }
    if (e is KeyDownEvent) onSubmit();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: _onKey,
            child: CupertinoTextField(
              key: const ValueKey('composer-field'),
              controller: controller,
              focusNode: focusNode,
              placeholder: tr('Message'),
              placeholderStyle:
                  TextStyle(fontSize: 17, color: c.secondaryText),
              style: TextStyle(fontSize: 17, height: 1.3, color: c.text),
              minLines: 1,
              maxLines: 6,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              textCapitalization: TextCapitalization.sentences,
              enableIMEPersonalizedLearning: kImeLearning,
              padding: const EdgeInsets.fromLTRB(16, 11, 6, 11),
              decoration: null,
            ),
          ),
        ),
        ?trailing,
      ],
    );
  }
}

class _SendButton extends StatelessWidget {
  const _SendButton({
    required this.controller,
    required this.hasAttachments,
    required this.streaming,
    required this.talkative,
    required this.onSend,
    required this.onStop,
  });
  final TextEditingController controller;
  final bool hasAttachments, streaming;

  /// Messages can be sent while the model works.
  final bool talkative;
  final VoidCallback onSend, onStop;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return ValueListenableBuilder(
      valueListenable: controller,
      builder: (context, value, _) {
        final written = hasAttachments || value.text.trim().isNotEmpty;
        final streaming = this.streaming && !(talkative && written);
        final enabled = streaming || written;
        final label = streaming ? tr('Stop') : tr('Send');
        return Tooltip(
          message: label,
          excludeFromSemantics: true,
          child: CupertinoButton(
            key: ValueKey(streaming ? 'stop' : 'send'),
            padding: EdgeInsets.zero,
            minimumSize: const Size(44, 44),
            onPressed: !enabled ? null : (streaming ? onStop : onSend),
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: c.accent.withValues(alpha: enabled ? 1 : .35),
              ),
              child: Icon(
                streaming
                    ? CupertinoIcons.stop_fill
                    : CupertinoIcons.arrow_up,
                size: streaming ? 15 : 19,
                color: c.onUserBubble,
                semanticLabel: label,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _EditHeader extends StatelessWidget {
  const _EditHeader(this.onCancel);
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Row(
      children: [
        const SizedBox(width: 16),
        Icon(CupertinoIcons.pencil, size: 16, color: c.accent),
        const SizedBox(width: 8),
        Expanded(
          child: Text(tr('Editing a message'),
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: c.accent)),
        ),
        Tooltip(
          message: tr('Cancel editing'),
          excludeFromSemantics: true,
          child: CupertinoButton(
            padding: EdgeInsets.zero,
            minimumSize: const Size(44, 44),
            onPressed: onCancel,
            child: Icon(CupertinoIcons.xmark_circle_fill,
                size: 22,
                color: c.secondaryText,
                semanticLabel: tr('Cancel editing')),
          ),
        ),
      ],
    );
  }
}

class _EditActions extends StatelessWidget {
  const _EditActions(
      {required this.canResend, required this.enabled, required this.onSave});
  final bool canResend, enabled;
  final void Function(bool resend) onSave;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    Widget button(String text, bool resend, bool primary) => CupertinoButton(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          minimumSize: const Size(44, 44),
          onPressed: enabled ? () => onSave(resend) : null,
          child: Text(text,
              style: TextStyle(
                  fontSize: 15,
                  fontWeight: primary ? FontWeight.w600 : FontWeight.w400,
                  color: enabled ? c.accent : c.secondaryText)),
        );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Align(
        alignment: Alignment.centerRight,
        child: Wrap(
          alignment: WrapAlignment.end,
          children: [
            button(tr('Save'), false, !canResend),
            if (canResend) button(tr('Save and send'), true, true),
          ],
        ),
      ),
    );
  }
}

class _PlusButton extends StatelessWidget {
  const _PlusButton(this.conversationId, {this.onAddImages, this.onAddFiles});
  final String conversationId;
  final VoidCallback? onAddImages, onAddFiles;

  @override
  Widget build(BuildContext context) {
    final color = context.colors.text;
    GlassMenuItem item(String title, IconData icon, VoidCallback onTap) =>
        GlassMenuItem(
          title: title,
          icon: Icon(icon),
          iconColor: color,
          titleStyle: TextStyle(fontSize: 17, color: color),
          onTap: onTap,
        );
    void options(ChatOptions section) =>
        showOptionsSheet(context, conversationId, section);
    return GlassMenu(
      autoAdjustToScreen: true,
      menuWidth: 290,
      triggerBuilder: (context, toggle) => RoundButton(
        icon: const Icon(CupertinoIcons.plus),
        label: tr('More'),
        onPressed: toggle,
      ),
      items: [
        if (onAddImages case final add?) item(tr('Photo'), CupertinoIcons.photo, add),
        if (onAddFiles case final add?) item(tr('File'), CupertinoIcons.doc, add),
        item(isBotId(conversationId) ? tr('Persona') : tr('System prompt'),
            CupertinoIcons.text_quote,
            () => options(ChatOptions.systemPrompt)),
        item(tr('Parameters'), CupertinoIcons.slider_horizontal_3,
            () => options(ChatOptions.parameters)),
        item(tr('Tools'), CupertinoIcons.wrench,
            () => showToolsSheet(context, conversationId)),
        item(tr('Open the browser'), CupertinoIcons.globe,
            () => openBrowser(context, conversationId)),
      ],
    );
  }
}

/// Says quietly which tools the chat has; nothing when it has none.
class _ToolsChip extends ConsumerWidget {
  const _ToolsChip(this.conversationId);
  final String conversationId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final label = ref.watch(chatProvider(conversationId).select(
        (s) => toolsLabel(s.value?.conversation.tools ?? const {})));
    if (label.isEmpty) return const SizedBox.shrink();
    void open() => showToolsSheet(context, conversationId);
    return Semantics(
      button: true,
      label: tr('Tools: {0}', [label]),
      excludeSemantics: true,
      onTap: open,
      child: CupertinoButton(
        key: const ValueKey('tools-chip'),
        padding: const EdgeInsets.fromLTRB(6, 6, 0, 6),
        minimumSize: const Size(44, 44),
        onPressed: open,
        child: GlassContainer(
          useOwnLayer: true,
          shape: const LiquidRoundedSuperellipse(borderRadius: 16),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(CupertinoIcons.wrench, size: 13, color: c.secondaryText),
              const SizedBox(width: 5),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 130),
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: c.secondaryText)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
