import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';
import '../settings/widgets.dart';
import 'chat_row.dart';

/// The list of chats, shown in the side drawer of the chat screen.
class ChatsPanel extends ConsumerStatefulWidget {
  const ChatsPanel({required this.onOpen, super.key});

  /// A chat was chosen, or a new one asked for.
  final ValueChanged<String> onOpen;

  @override
  ConsumerState<ChatsPanel> createState() => _ChatsPanelState();
}

class _ChatsPanelState extends ConsumerState<ChatsPanel> {
  static const _debounce = Duration(milliseconds: 250);

  final _title = GlassLargeTitleController();
  final _search = TextEditingController();
  Timer? _timer;
  int _generation = 0;
  String _query = '';

  /// Matches for the latest finished search; null before the first one.
  List<Conversation>? _results;

  @override
  void dispose() {
    _timer?.cancel();
    _search.dispose();
    _title.dispose();
    super.dispose();
  }

  void _onQuery(String text) {
    _timer?.cancel();
    // Anything still running now answers an outdated query.
    _generation++;
    setState(() {
      _query = text.trim();
      if (_query.isEmpty) _results = null;
    });
    if (_query.isNotEmpty) _timer = Timer(_debounce, _runSearch);
  }

  Future<void> _runSearch() async {
    final generation = ++_generation;
    final found =
        await ref.read(conversationsProvider.notifier).search(_query);
    if (!mounted || generation != _generation) return;
    setState(() => _results = found);
  }

  void _open(String id) {
    FocusManager.instance.primaryFocus?.unfocus();
    widget.onOpen(id);
  }

  Future<void> _menu(Conversation chat, Offset? at) async {
    final size = MediaQuery.sizeOf(context);
    final point = at ?? size.center(Offset.zero);
    FocusManager.instance.primaryFocus?.unfocus();
    final action = await showGlassConfirmationDialog<String>(
      context: context,
      morphFromRect: Rect.fromCenter(center: point, width: 44, height: 44),
      title: chatTitle(chat),
      actions: [
        for (final (value, label) in [
          ('rename', tr('Rename')),
          ('pin', chat.pinned ? tr('Unpin') : tr('Pin')),
          ('delete', tr('Delete')),
        ])
          GlassConfirmationDialogAction(
            label: label,
            isDestructive: value == 'delete',
            dismissOnPress: false,
            onPressed: () =>
                Navigator.of(context, rootNavigator: true).pop(value),
          ),
      ],
    );
    if (!mounted) return;
    switch (action) {
      case 'rename':
        await _rename(chat);
      case 'pin':
        await ref.read(conversationsProvider.notifier).togglePin(chat);
      case 'delete':
        await _delete(chat);
    }
  }

  Future<void> _rename(Conversation chat) async {
    final title = await showDialog<String>(
      context: context,
      barrierColor: Colors.black38,
      builder: (_) => _RenameDialog(chat.title),
    );
    if (!mounted || title == null || title.isEmpty || title == chat.title) {
      return;
    }
    await ref.read(conversationsProvider.notifier).rename(chat, title);
  }

  Future<void> _delete(Conversation chat) async {
    if (!await confirm(context,
        title: tr('Delete the chat?'),
        message: tr('The conversation will be deleted from this device.'),
        action: tr('Delete'))) {
      return;
    }
    if (!mounted) return;
    await ref.read(conversationsProvider.notifier).delete(chat.id);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(conversationsProvider, (_, next) {
      if (_query.isNotEmpty && next.hasValue) _runSearch();
    });
    final all = ref.watch(conversationsProvider).value;
    final searching = _query.isNotEmpty;
    final shown = (searching ? _results : all) ?? const <Conversation>[];
    final loaded = searching ? _results != null : all != null;
    final c = context.colors;
    final side = sideInset(context);
    return GlassScaffold(
      backgroundColor: c.background,
      appBar: GlassAppBar(
        largeTitleController: _title,
        title: Text(tr('Chats'),
            textScaler: MediaQuery.textScalerOf(context)
                .clamp(maxScaleFactor: 1.2)),
        actions: [
          BarButton(
            icon: CupertinoIcons.square_pencil,
            label: tr('New chat'),
            onPressed: () => _open(newId()),
          ),
        ],
      ),
      body: GlassSwipeActionScope(
        child: CustomScrollView(
          controller: _title.scrollController,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverToBoxAdapter(child: SizedBox(height: topBarInset(context))),
            SliverPadding(
              padding: EdgeInsets.symmetric(horizontal: side),
              sliver: GlassLargeTitle(
                text: tr('Chats'),
                controller: _title,
                color: c.text,
                padding: const EdgeInsetsDirectional.fromSTEB(20, 4, 20, 4),
                searchBar: GlassSearchBar(
                  controller: _search,
                  placeholder: tr('Search'),
                  autocorrect: false,
                  enableSuggestions: false,
                  surfaceStyle: GlassSurfaceStyle.solid,
                  color: c.surface,
                  textStyle: TextStyle(color: c.text, fontSize: 17),
                  clearButtonSemanticLabel: tr('Clear'),
                  onChanged: _onQuery,
                ),
              ),
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 6)),
            if (!searching)
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(side + 16, 4, side + 16, 8),
                  child: _NewBot(() => _open(newBotId())),
                ),
              ),
            if (loaded && shown.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: _Empty(searching: searching),
              )
            else
              SliverPadding(
                padding: EdgeInsets.fromLTRB(side, 0, side,
                    MediaQuery.paddingOf(context).bottom + 16),
                sliver: SliverList.builder(
                  itemCount: shown.length,
                  itemBuilder: (context, i) => _swipeable(shown[i]),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _swipeable(Conversation chat) => GlassSwipeActions(
        key: ValueKey(chat.id),
        allowsFullSwipe: false,
        trailingActions: [
          GlassSwipeAction(
            icon: Icon(chat.pinned
                ? CupertinoIcons.pin_slash_fill
                : CupertinoIcons.pin_fill),
            semanticLabel: chat.pinned ? tr('Unpin') : tr('Pin'),
            backgroundColor: CupertinoColors.systemOrange,
            onTap: () =>
                ref.read(conversationsProvider.notifier).togglePin(chat),
          ),
          GlassSwipeAction(
            icon: const Icon(CupertinoIcons.trash_fill),
            semanticLabel: tr('Delete'),
            isDestructive: true,
            onTap: () => _delete(chat),
          ),
        ],
        child: ChatRow(
          chat: chat,
          onTap: () => _open(chat.id),
          onMenu: (at) => _menu(chat, at),
        ),
      );
}

/// Starts a chat with the orchestrator.
class _NewBot extends StatelessWidget {
  const _NewBot(this.onTap);
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return CupertinoButton(
      key: const ValueKey('new-bot'),
      color: Theme.of(context).brightness == Brightness.dark
          ? c.neutralBubble
          : c.surface,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      minimumSize: const Size(44, 52),
      borderRadius: BorderRadius.circular(18),
      onPressed: onTap,
      child: Row(
        children: [
          Icon(CupertinoIcons.sparkles, size: 24, color: c.accent),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(tr('New orchestrator'),
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: c.text)),
                Text(tr('Does the work itself and with subagents'),
                    style: TextStyle(fontSize: 13, color: c.secondaryText)),
              ],
            ),
          ),
          Icon(CupertinoIcons.chevron_right,
              size: 14, color: c.secondaryText),
        ],
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.searching});
  final bool searching;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(searching ? tr('Nothing found') : tr('No chats yet'),
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: c.text, fontSize: 20, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text(
              searching
                  ? tr('Check the search text.')
                  : tr('The button at the top starts a new chat.'),
              textAlign: TextAlign.center,
              style: TextStyle(color: c.secondaryText, fontSize: 15)),
        ],
      ),
    );
  }
}

class _RenameDialog extends StatefulWidget {
  const _RenameDialog(this.title);
  final String title;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _text = TextEditingController(text: widget.title)
    ..selection =
        TextSelection(baseOffset: 0, extentOffset: widget.title.length);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _save() => Navigator.of(context).pop(_text.text.trim());

  @override
  Widget build(BuildContext context) => Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
              24, 24, 24, MediaQuery.viewInsetsOf(context).bottom + 24),
          child: GlassDialog(
            title: tr('Rename the chat'),
            content: SectionField(
              key: const ValueKey('rename'),
              controller: _text,
              placeholder: tr('Name'),
              autofocus: true,
              fill: context.colors.text.withValues(alpha: 0.08),
              onSubmitted: (_) => _save(),
            ),
            actions: [
              GlassDialogAction(
                  label: tr('Cancel'),
                  onPressed: () => Navigator.of(context).pop()),
              GlassDialogAction(
                  label: tr('Save'), isPrimary: true, onPressed: _save),
            ],
          ),
        ),
      );
}
