import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';
import 'widgets.dart';

class PromptsScreen extends ConsumerWidget {
  const PromptsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prompts = ref.watch(systemPromptsProvider).value ?? const [];
    return GroupedPage(
      title: tr('Prompts'),
      actions: [
        BarButton(
          icon: CupertinoIcons.add,
          label: tr('New prompt'),
          onPressed: () => pushPage<void>(context, const PromptEditorScreen()),
        ),
      ],
      children: [
        if (prompts.isEmpty)
          Note(tr('No system prompts yet.'))
        else
          Section(children: [
            for (final p in prompts)
              Row2(
                key: ValueKey(p.id),
                title: p.name,
                subtitle: [
                  if (p.isDefault) tr('Default'),
                  p.content.replaceAll('\n', ' ').characters.take(60).string,
                ].join(' · '),
                chevron: true,
                onTap: () =>
                    pushPage<void>(context, PromptEditorScreen(prompt: p)),
              ),
          ]),
      ],
    );
  }
}

class PromptEditorScreen extends ConsumerStatefulWidget {
  const PromptEditorScreen({super.key, this.prompt});
  final SystemPrompt? prompt;

  @override
  ConsumerState<PromptEditorScreen> createState() => _PromptEditorScreenState();
}

class _PromptEditorScreenState extends ConsumerState<PromptEditorScreen> {
  late final _name = TextEditingController(text: widget.prompt?.name);
  late final _content = TextEditingController(text: widget.prompt?.content);
  late bool _isDefault = widget.prompt?.isDefault ?? false;
  bool _closed = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _content.dispose();
    super.dispose();
  }

  bool _dirty() =>
      !_closed &&
      (_name.text != (widget.prompt?.name ?? '') ||
          _content.text != (widget.prompt?.content ?? '') ||
          _isDefault != (widget.prompt?.isDefault ?? false));

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty || _content.text.trim().isEmpty) {
      setState(() => _error = tr('Fill in the name and the text.'));
      return;
    }
    final nav = Navigator.of(context);
    await ref.read(systemPromptsProvider.notifier).save(SystemPrompt(
          id: widget.prompt?.id ?? newId(),
          name: name,
          content: _content.text,
          isDefault: _isDefault,
        ));
    _closed = true;
    nav.pop();
  }

  Future<void> _delete() async {
    if (!await confirm(context,
        title: tr('Delete the prompt?'), action: tr('Delete'))) {
      return;
    }
    if (!mounted) return;
    final nav = Navigator.of(context);
    await ref.read(systemPromptsProvider.notifier).delete(widget.prompt!.id);
    _closed = true;
    nav.pop();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return UnsavedGuard(
      dirty: _dirty,
      child: GroupedPage(
        title: widget.prompt == null ? tr('New prompt') : tr('Prompt'),
        actions: [
          BarButton(
              icon: CupertinoIcons.check_mark,
              label: tr('Save'),
              onPressed: _save),
        ],
        children: [
          Section(children: [
            SectionField(
                key: const ValueKey('promptName'),
                controller: _name,
                placeholder: tr('Name'),
                onChanged: (_) => setState(() => _error = null)),
          ]),
          Section(children: [
            SectionField(
                key: const ValueKey('promptText'),
                controller: _content,
                placeholder: tr('Text of the system prompt'),
                keyboardType: TextInputType.multiline,
                minLines: 6,
                maxLines: 18,
                onChanged: (_) => setState(() => _error = null)),
          ]),
          if (_error != null) Note(_error!, error: true),
          Section(children: [
            MergeSemantics(
              child: Row2(
                title: tr('Default for new chats'),
                trailing: GlassSwitch(
                  value: _isDefault,
                  activeColor: c.secure,
                  onChanged: (v) => setState(() => _isDefault = v),
                ),
              ),
            ),
          ]),
          if (widget.prompt != null)
            Section(children: [
              Row2(title: tr('Delete the prompt'), color: c.danger, onTap: _delete),
            ]),
        ],
      ),
    );
  }
}
