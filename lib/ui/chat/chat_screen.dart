import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../../agent/sandbox/sandbox.dart' show SandboxException;
import '../../core/contracts.dart';
import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../state/agent_state.dart';
import '../../state/app_state.dart';
import '../../state/background_work.dart';
import '../../state/file_picker.dart';
import '../../state/image_picker.dart';
import '../chats/chats_panel.dart';
import '../common/round_button.dart';
import '../common/theme.dart';
import '../routes.dart';
import '../settings/background_section.dart';
import '../settings/widgets.dart' show pushPage;
import 'agent_strip.dart';
import 'approval_panel.dart';
import 'chat_header.dart';
import 'chat_scroll.dart';
import 'common.dart';
import 'composer.dart';
import 'message_list.dart';
import 'message_menu.dart';
import 'select_text_page.dart';
import 'side_drawer.dart';

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({required this.conversationId, super.key});
  final String conversationId;
  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ChatScroll();
  final _composerHeight = ValueNotifier<double>(108);
  ChatMessage? _editing;

  /// Photos picked for the next message.
  List<ChatImage> _images = const [];
  List<DraftFile> _files = const [];
  bool _sending = false;
  final _progress = ValueNotifier<(DraftFile, int)?>(null);
  final _dropped = <DraftFile>{};

  /// What was typed before edit mode replaced it.
  String _draft = '';
  bool _openedAtEnd = false;

  ChatController get _chat =>
      ref.read(chatProvider(widget.conversationId).notifier);
  ChatState? get _state =>
      ref.read(chatProvider(widget.conversationId)).value;

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    _scroll.dispose();
    _composerHeight.dispose();
    _progress.dispose();
    super.dispose();
  }

  /// Runs a controller action, showing why it failed.
  Future<bool> _guard(Future<void> Function() action) async {
    try {
      await action();
      return true;
    } on ProviderException catch (e) {
      if (mounted) await showNotice(context, e.message);
    } catch (_) {
      if (mounted) await showNotice(context, tr('That did not work.'));
    }
    return false;
  }

  bool _hasModel() {
    if (_chat.currentModel() != null) return true;
    showNotice(context,
        tr('No models are enabled. Add a provider in the settings.'));
    return false;
  }

  Future<void> _send() async {
    final text = _text.text;
    final images = _images;
    var files = _files;
    final state = _state;
    // Keep the draft unless the message will really be taken.
    if (state == null ||
        _sending ||
        (text.trim().isEmpty && images.isEmpty && files.isEmpty) ||
        !_hasModel()) {
      return;
    }
    if (files.isNotEmpty) {
      final chat = _chat;
      final chosen = files;
      List<DraftFile> kept() => [
            for (final (i, f) in files.indexed)
              if (!_dropped.contains(chosen[i])) f,
          ];
      _dropped.clear();
      setState(() => _sending = true);
      final placed = await _guard(() => chat.placeFiles(chosen,
          onPlaced: (i, file) => files = [...files]..[i] = file,
          onProgress: (file, bytes) {
            if (mounted) _progress.value = (file, bytes);
          },
          isDropped: _dropped.contains,
          afterwards: () async {
            if (!mounted && kept().isNotEmpty) {
              await chat.send(text, images: images, files: kept());
            }
          }));
      if (!mounted) return;
      files = kept();
      _progress.value = null;
      setState(() {
        _sending = false;
        _files = placed ? const [] : files;
      });
      if (!placed || files.isEmpty) return;
    }
    // What was typed while the files were on their way stays.
    if (_text.text == text) _text.clear();
    setState(() => _images = const []);
    _scroll.toBottom();
    // Long work is about to start: the best moment to ask, and only once.
    if (files.isNotEmpty || state.conversation.tools.isNotEmpty) {
      unawaited(_askBackground());
    }
    final ok = await _guard(() => _chat.send(text, images: images, files: files));
    if (!ok &&
        mounted &&
        _text.text.isEmpty &&
        _images.isEmpty &&
        _files.isEmpty) {
      _text.text = text;
      setState(() {
        _images = images;
        _files = files;
      });
    }
  }

  Future<void> _askBackground() async {
    final settings = await ref.read(agentSettingsProvider.future);
    if (settings.askedBackground) return;
    final access = await ref.read(backgroundWorkProvider).access();
    if (access == null || access.complete || !mounted) return;
    await ref
        .read(agentSettingsProvider.notifier)
        .change((s) => s.copyWith(askedBackground: true));
    if (!mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    await showChatSheet(
        context,
        (_) => SheetList(children: [
              SheetTitle(tr('Allow work in the background?')),
              BackgroundSection(),
            ]));
  }

  Future<void> _addImages() async {
    final free = maxImagesPerMessage - _images.length;
    if (free <= 0) {
      await showNotice(
          context, tr('One message can have up to {0} photos.',
              [maxImagesPerMessage]));
      return;
    }
    await _guard(() async {
      final picked = await ref.read(imagePickerProvider).pick(free);
      if (mounted && picked.isNotEmpty) {
        setState(() => _images = [..._images, ...picked]);
      }
    });
  }

  Future<void> _addFiles() async {
    final free = maxFilesPerMessage - _files.length;
    if (free <= 0) {
      await showNotice(context,
          tr('One message can have up to {0} files.', [maxFilesPerMessage]));
      return;
    }
    await _guard(() async {
      try {
        await _chat.checkFiles();
      } on SandboxException catch (e) {
        if (mounted &&
            await confirmAction(context,
                title: tr('The Ubuntu environment is needed'),
                message: tr('Files go to this chat’s folder in Ubuntu, '
                    'where the model works with them. {0}',
                    [e.message]),
                action: tr('Set up'),
                destructive: false) &&
            mounted) {
          openAgentSettings(context);
        }
        return;
      }
      final picked = await ref.read(filePickerProvider).pick(free);
      if (mounted && picked.isNotEmpty) {
        setState(() => _files = [..._files, ...picked]);
      }
    });
  }

  void _removeFile(DraftFile file) => setState(() {
        if (_sending) _dropped.add(file);
        _files = [
          for (final f in _files)
            if (!identical(f, file)) f,
        ];
      });

  void _startEdit(ChatMessage m) {
    if (_editing == null) _draft = _text.text;
    setState(() => _editing = m);
    _text.text = m.content;
    _focus.requestFocus();
  }

  void _endEdit() {
    setState(() => _editing = null);
    _text.text = _draft;
    _draft = '';
  }

  Future<void> _saveEdit(bool resend) async {
    final m = _editing;
    final content = _text.text;
    final state = _state;
    if (m == null ||
        state == null ||
        state.isStreaming ||
        (content.trim().isEmpty && m.images.isEmpty && m.files.isEmpty) ||
        (resend && !_hasModel())) {
      return;
    }
    _endEdit();
    if (resend) _scroll.toBottom();
    final ok = await _guard(
        () => _chat.editMessage(m.id, content, resend: resend));
    // Do not lose the new text when saving failed.
    if (!ok && mounted && _editing == null) {
      _startEdit(m);
      _text.text = content;
    }
  }

  Future<void> _regenerate(ChatMessage m) async {
    if (!_hasModel()) return;
    final messages = _state?.messages ?? const <ChatMessage>[];
    var i = messages.indexWhere((x) => x.id == m.id);
    if (i < 0) return;
    // Asking again about an earlier turn throws away the later ones.
    final later =
        messages.skip(i + 1).any((x) => x.role == MessageRole.user);
    if (later &&
        !await confirmAction(context,
            title: tr('Retry?'),
            message: tr('All messages after this one will be deleted.'),
            action: tr('Retry'))) {
      return;
    }
    if (!mounted) return;
    if (_editing != null) _endEdit();
    _scroll.toBottom();
    await _guard(() => _chat.regenerate(m.id));
  }

  Future<void> _resume(ChatMessage m) async {
    if (!_hasModel()) return;
    if (_editing != null) _endEdit();
    _scroll.toBottom();
    await _guard(() => _chat.resume(m.id));
  }

  Future<void> _delete(ChatMessage m) async {
    if (!await confirmAction(context,
        title: tr('Delete the message?'),
        message: tr('This cannot be undone.'),
        action: tr('Delete'))) {
      return;
    }
    if (!mounted) return;
    if (_editing?.id == m.id) _endEdit();
    await _guard(() => _chat.deleteMessage(m.id));
  }

  void _menu(ChatMessage m, Rect rect) {
    final busy = _state?.isStreaming ?? false;
    final user = m.role == MessageRole.user;
    FocusManager.instance.primaryFocus?.unfocus();
    showMessageMenu(context,
        message: m,
        rect: rect,
        // The user's own messages are for the model to react to.
        onReaction: m.role == MessageRole.assistant &&
                m.status != MessageStatus.streaming
            ? (emoji) => _chat.setReaction(
                m.id, m.reaction == emoji ? null : emoji)
            : null,
        actions: [
      if (m.content.isNotEmpty)
        MenuAction(tr('Copy'), CupertinoIcons.doc_on_doc,
            () => copyText(m.content)),
      if (m.content.isNotEmpty)
        MenuAction(tr('Select text'), CupertinoIcons.selection_pin_in_out,
            () => pushPage<void>(context, SelectTextPage(m))),
      if (!busy) ...[
        if (_chat.canResume(m))
          MenuAction(tr('Continue the reply'), CupertinoIcons.play,
              () => _resume(m)),
        // A message that is only tool calls has no text of its own to edit.
        if (m.toolCalls.isEmpty || m.content.isNotEmpty)
          MenuAction(tr('Edit'), CupertinoIcons.pencil, () => _startEdit(m)),
        MenuAction(user ? tr('Send again') : tr('Repeat the reply'),
            CupertinoIcons.arrow_clockwise, () => _regenerate(m)),
      ],
      MenuAction(tr('Delete'), CupertinoIcons.trash, () => _delete(m),
          destructive: true),
    ]);
  }

  /// A chat was chosen in the drawer.
  void _openFromList(BuildContext context, String id) {
    if (id == widget.conversationId) {
      SideDrawer.of(context).close();
    } else {
      openChat(context, id, replace: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final id = widget.conversationId;
    final c = context.colors;
    final failed = ref.watch(chatProvider(id).select((s) => s.hasError));
    // Loaded eagerly so the first send already knows the models.
    ref.watch(modelChoicesProvider.select((m) => m.length));
    final hasMessages = ref.watch(chatProvider(id)
        .select((s) => s.value?.messages.isNotEmpty ?? false));
    // A chat opens at its newest message.
    if (hasMessages && !_openedAtEnd) {
      _openedAtEnd = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scroll.toBottom();
      });
    }

    final media = MediaQuery.of(context);
    // On Android the scaffold lifts the bar above the system navigation.
    final android = defaultTargetPlatform == TargetPlatform.android;

    final body = Consumer(builder: (context, ref, _) {
      return ValueListenableBuilder(
        valueListenable: _composerHeight,
        builder: (context, height, _) {
          final padding = MediaQuery.paddingOf(context);
          final insets = EdgeInsets.only(
            top: padding.top + kHeaderHeight + 4,
            bottom: height + (android ? padding.bottom : 0) + 6,
          );
          if (failed) {
            return Center(
                child: Text(tr('Could not open the chat.'),
                    style: TextStyle(color: c.danger)));
          }
          return Stack(
            children: [
              Positioned.fill(
                child: MessageList(
                  conversationId: id,
                  scroll: _scroll,
                  padding: insets,
                  onMenu: _menu,
                  onRetry: _regenerate,
                  onResume: _resume,
                ),
              ),
              _EdgeFade(top: true, height: insets.top + 16),
              _EdgeFade(top: false, height: insets.bottom),
            ],
          );
        },
      );
    });

    // What is left above the input field and the model selector.
    final approvalRoom = media.size.height -
        media.viewInsets.bottom -
        media.padding.vertical -
        kHeaderHeight -
        (96 + media.textScaler.scale(17) * 1.3);

    final composer = _MeasureHeight(
      onHeight: (h) => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _composerHeight.value = h;
      }),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ApprovalPanel(id, maxHeight: approvalRoom),
          AgentStrip(id),
          Composer(
            conversationId: id,
            controller: _text,
            focusNode: _focus,
            editing: _editing,
            onSend: _send,
            onSaveEdit: _saveEdit,
            onCancelEdit: _endEdit,
            images: _images,
            onAddImages: ref.watch(imagePickerProvider).isAvailable
                ? _addImages
                : null,
            onRemoveImage: (image) => setState(() => _images = [
                  for (final i in _images)
                    if (!identical(i, image)) i,
                ]),
            files: _files,
            sending: _sending,
            fileProgress: _progress,
            onAddFiles: ref.watch(filePickerProvider).isAvailable && !_sending
                ? _addFiles
                : null,
            onRemoveFile: _removeFile,
          ),
        ],
      ),
    );

    return SideDrawer(
      panel: (context) =>
          ChatsPanel(onOpen: (chosen) => _openFromList(context, chosen)),
      child: Material(
        type: MaterialType.transparency,
        child: ValueListenableBuilder(
          valueListenable: _composerHeight,
          builder: (context, height, _) => GlassScaffold(
            backgroundColor: c.background,
            appBar: ChatHeader(id),
            bottomBar: composer,
            // The package's fade is too faint to keep the title readable.
            edgeFade: false,
            body: body,
            bodyOverlays: [
              _DownButton(
                scroll: _scroll,
                bottom: height + (android ? media.padding.bottom : 0) + 8,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Fades messages out where they pass under the floating controls.
class _EdgeFade extends StatelessWidget {
  const _EdgeFade({required this.top, required this.height});
  final bool top;
  final double height;

  @override
  Widget build(BuildContext context) {
    final color = context.colors.background;
    return Positioned(
      left: 0,
      right: 0,
      top: top ? 0 : null,
      bottom: top ? null : 0,
      height: height,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: top ? Alignment.topCenter : Alignment.bottomCenter,
              end: top ? Alignment.bottomCenter : Alignment.topCenter,
              colors: [
                color,
                color.withValues(alpha: .95),
                color.withValues(alpha: 0),
              ],
              stops: const [0, .82, 1],
            ),
          ),
        ),
      ),
    );
  }
}

class _DownButton extends StatelessWidget {
  const _DownButton({required this.scroll, required this.bottom});
  final ChatScroll scroll;
  final double bottom;

  @override
  Widget build(BuildContext context) => Positioned(
        right: 16,
        bottom: bottom,
        child: ValueListenableBuilder(
          valueListenable: scroll.away,
          builder: (context, away, _) => away
              ? RoundButton(
                  icon: const Icon(CupertinoIcons.arrow_down),
                  iconSize: 20,
                  label: tr('Down'),
                  onPressed: () => scroll.toBottom(animate: true),
                )
              : const SizedBox.shrink(),
        ),
      );
}

/// Reports the child's height after each layout that changes it.
class _MeasureHeight extends SingleChildRenderObjectWidget {
  const _MeasureHeight({required this.onHeight, required super.child});
  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasureHeight(onHeight);

  @override
  void updateRenderObject(
          BuildContext context, _RenderMeasureHeight renderObject) =>
      renderObject.onHeight = onHeight;
}

class _RenderMeasureHeight extends RenderProxyBox {
  _RenderMeasureHeight(this.onHeight);
  ValueChanged<double> onHeight;
  double? _last;

  @override
  void performLayout() {
    super.performLayout();
    if (_last != size.height) onHeight(_last = size.height);
  }
}
