import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../../state/file_picker.dart';
import '../../state/file_saver.dart';
import '../common/theme.dart';
import 'common.dart';
import 'picture_viewer.dart';
import 'pictures.dart';

/// The files that the tool calls of a message sent to the user.
class SentFiles extends ConsumerWidget {
  const SentFiles(this.conversationId, this.messageId, {super.key});
  final String conversationId, messageId;

  Iterable<ChatMessage> _results(ChatState? s) => (s?.messages ?? const [])
      .skipWhile((m) => m.id != messageId)
      .skip(1)
      .takeWhile((m) => m.role != MessageRole.assistant)
      .where((m) => m.files.isNotEmpty);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = chatProvider(conversationId);
    // Files never change, so the messages that have some say it all.
    ref.watch(provider
        .select((s) => _results(s.value).map((m) => m.id).join('\n')));
    final messages = _results(ref.read(provider).value).toList();
    if (messages.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Attachments(messages),
    );
  }
}

/// The pictures and files of [messages], which belong together.
class Attachments extends StatelessWidget {
  const Attachments(this.messages, {this.alignEnd = false, super.key});
  final List<ChatMessage> messages;
  final bool alignEnd;

  @override
  Widget build(BuildContext context) {
    final pictures = [
      for (final m in messages) ...[
        // What a tool shows the model is behind its card.
        if (m.role == MessageRole.user)
          for (final image in m.images) PictureItem.photo(image),
        for (final (i, file) in m.files.indexed)
          if (file.isImage) PictureItem.file((m.id, i), file),
      ],
    ];
    final files = [
      for (final m in messages)
        for (final (i, file) in m.files.indexed)
          if (!file.isImage) ((m.id, i), file),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment:
          alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      spacing: 6,
      children: [
        if (pictures.isNotEmpty)
          Pictures(pictures,
              alignEnd: alignEnd,
              spread: DateTime.now().difference(messages.last.createdAt) <
                  const Duration(seconds: 3)),
        if (files.isNotEmpty) _FileCards(files),
      ],
    );
  }
}

/// A few files, and the rest behind a line that opens them.
class _FileCards extends StatefulWidget {
  const _FileCards(this.files);
  final List<((String, int), ChatFile)> files;
  @override
  State<_FileCards> createState() => _FileCardsState();
}

class _FileCardsState extends State<_FileCards> {
  static const _few = 4;
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final files = widget.files;
    final shown = _all || files.length <= _few + 1 ? files.length : _few;
    return Column(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        for (final (id, file) in files.take(shown))
          _FileCard(id, file, key: ValueKey(id)),
        if (shown < files.length)
          CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            minimumSize: const Size(44, 40),
            onPressed: () => setState(() => _all = true),
            child: Text(tr('Show {0} more', [files.length - shown]),
                style: TextStyle(fontSize: 15, color: context.colors.accent)),
          ),
      ],
    );
  }
}

/// Files waiting in the composer, each with a remove button.
class DraftFiles extends StatelessWidget {
  const DraftFiles(this.files,
      {required this.onRemove, this.progress, super.key});
  final List<DraftFile> files;
  final ValueChanged<DraftFile> onRemove;
  final ValueListenable<(DraftFile, int)?>? progress;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return SizedBox(
      height: 58,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
        children: [
          for (final file in files)
            Container(
              constraints: const BoxConstraints(maxWidth: 240),
              margin: const EdgeInsets.only(right: 8),
              padding: const EdgeInsets.only(left: 10),
              decoration: BoxDecoration(
                  color: c.neutralBubble,
                  borderRadius: BorderRadius.circular(14)),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(CupertinoIcons.doc_fill, size: 20, color: c.accent),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(file.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 15, color: c.text)),
                  ),
                  const SizedBox(width: 6),
                  ValueListenableBuilder(
                    valueListenable: progress ?? _noProgress,
                    builder: (_, now, _) => Text(_state(file, now),
                        maxLines: 1,
                        style:
                            TextStyle(fontSize: 13, color: c.secondaryText)),
                  ),
                  CupertinoButton(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(40, 44),
                    onPressed: () => onRemove(file),
                    child: Icon(CupertinoIcons.xmark_circle_fill,
                        size: 20,
                        color: c.secondaryText,
                        semanticLabel: tr('Remove {0}', [file.name])),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

final _noProgress = ValueNotifier<(DraftFile, int)?>(null);

String _state(DraftFile file, (DraftFile, int)? now) {
  final size = file.size;
  if (now == null || !identical(now.$1, file)) {
    return size == null ? '' : fileSize(size);
  }
  return size == null || size == 0
      ? fileSize(now.$2)
      : '${(now.$2 * 100 / size).floor().clamp(0, 100)}%';
}

/// A file without a preview: its name, its size and a download button.
class _FileCard extends ConsumerStatefulWidget {
  const _FileCard(this.id, this.file, {super.key});
  final (String, int) id;
  final ChatFile file;

  @override
  ConsumerState<_FileCard> createState() => _FileCardState();
}

class _FileCardState extends ConsumerState<_FileCard> {
  bool _saving = false;

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final data = await ref
          .read(repositoryProvider)
          ?.openFile(widget.id.$1, widget.id.$2);
      if (!mounted) return;
      if (data == null) {
        await showNotice(context, tr('The file is no longer there.'));
      } else {
        await saveFile(
            context, ref.read(fileSaverProvider), widget.file.name, data);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final (title, type) = splitName(widget.file.name);
    return Container(
      constraints: const BoxConstraints(maxWidth: 340),
      padding: const EdgeInsets.fromLTRB(12, 9, 4, 9),
      decoration: BoxDecoration(
          color: c.neutralBubble,
          border: Border.all(color: c.separator, width: .8),
          borderRadius: BorderRadius.circular(20)),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 46,
            decoration: BoxDecoration(
                color: c.accent.withValues(alpha: .14),
                borderRadius: BorderRadius.circular(11)),
            child: Icon(_icon(type), size: 22, color: c.accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style:
                        TextStyle(fontSize: 16, height: 1.25, color: c.text)),
                if (widget.file.caption.isNotEmpty)
                  Text(widget.file.caption,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 14, color: c.text)),
                const SizedBox(height: 2),
                Text(
                    [?type?.toUpperCase(), fileSize(widget.file.size)]
                        .join(' · '),
                    style: TextStyle(fontSize: 13, color: c.secondaryText)),
              ],
            ),
          ),
          CupertinoButton(
            padding: EdgeInsets.zero,
            minimumSize: const Size(48, 48),
            onPressed: _saving ? null : _save,
            child: _saving
                ? const CupertinoActivityIndicator()
                : Icon(CupertinoIcons.arrow_down_circle,
                    size: 28, color: c.accent, semanticLabel: tr('Download')),
          ),
        ],
      ),
    );
  }
}

/// The name and the extension, null when there is none.
(String, String?) splitName(String name) {
  final dot = name.lastIndexOf('.');
  final type = name.substring(dot + 1);
  return dot > 0 && RegExp(r'^\w{1,8}$').hasMatch(type)
      ? (name.substring(0, dot), type.toLowerCase())
      : (name, null);
}

IconData _icon(String? type) => switch (type) {
      'pdf' || 'doc' || 'docx' || 'odt' || 'rtf' || 'txt' || 'md' =>
        CupertinoIcons.doc_text_fill,
      'csv' || 'tsv' || 'xls' || 'xlsx' || 'ods' => CupertinoIcons.table_fill,
      'zip' || 'gz' || 'tar' || 'tgz' || 'xz' || '7z' || 'rar' =>
        CupertinoIcons.archivebox_fill,
      'mp3' || 'wav' || 'ogg' || 'm4a' || 'flac' || 'opus' =>
        CupertinoIcons.music_note_2,
      'mp4' || 'mkv' || 'webm' || 'mov' || 'avi' => CupertinoIcons.film_fill,
      'png' || 'jpg' || 'jpeg' || 'gif' || 'webp' || 'svg' || 'heic' =>
        CupertinoIcons.photo_fill,
      'glb' || 'gltf' || 'obj' || 'stl' || 'step' || '3mf' =>
        CupertinoIcons.cube_fill,
      'apk' || 'deb' => CupertinoIcons.cube_box_fill,
      'py' || 'js' || 'ts' || 'dart' || 'html' || 'css' || 'json' || 'sh' ||
      'java' || 'kt' || 'c' || 'cpp' || 'rs' || 'go' || 'yaml' || 'yml' ||
      'xml' || 'sql' =>
        CupertinoIcons.chevron_left_slash_chevron_right,
      _ => CupertinoIcons.doc_fill,
    };

String fileSize(int bytes) {
  if (bytes < 1024) return tr('{0} B', [bytes]);
  final kb = bytes / 1024;
  final (value, unit) = kb < 1024
      ? (kb, tr('KB'))
      : kb < 1 << 20
          ? (kb / 1024, tr('MB'))
          : (kb / (1 << 20), tr('GB'));
  return '${value < 10 ? decimal(value) : value.round()} $unit';
}
