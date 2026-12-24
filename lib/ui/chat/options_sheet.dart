import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../../agent/compaction.dart';
import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';
import 'common.dart';

enum ChatOptions { all, systemPrompt, parameters }

Future<void> showOptionsSheet(
  BuildContext context,
  String conversationId, [
  ChatOptions section = ChatOptions.all,
]) =>
    showChatSheet(context, (_) => OptionsSheet(conversationId, section));

class OptionsSheet extends ConsumerStatefulWidget {
  const OptionsSheet(this.conversationId, this.section, {super.key});
  final String conversationId;
  final ChatOptions section;
  @override
  ConsumerState<OptionsSheet> createState() => _OptionsSheetState();
}

class _OptionsSheetState extends ConsumerState<OptionsSheet> {
  final _title = TextEditingController();
  final _prompt = TextEditingController();
  final _temperature = TextEditingController();
  final _maxTokens = TextEditingController();
  final _compactAt = TextEditingController();
  var _thinking = ThinkingMode.auto;
  String? _error;

  @override
  void initState() {
    super.initState();
    final c =
        ref.read(chatProvider(widget.conversationId)).value?.conversation;
    _title.text = c?.title ?? '';
    _prompt.text = c?.systemPrompt ?? '';
    _temperature.text = c?.temperature?.toString() ?? '';
    _maxTokens.text = c?.maxTokens?.toString() ?? '';
    _compactAt.text = c?.compactAt?.toString() ?? '';
    _thinking = c?.thinking ?? ThinkingMode.auto;
  }

  @override
  void dispose() {
    for (final c in [
      _title, _prompt, _temperature, _maxTokens, _compactAt, //
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  bool _shows(ChatOptions s) =>
      widget.section == ChatOptions.all || widget.section == s;

  Future<void> _save() async {
    final t = _temperature.text.trim().replaceAll(',', '.');
    final m = _maxTokens.text.trim();
    final temperature = t.isEmpty ? null : double.tryParse(t);
    final maxTokens = m.isEmpty ? null : int.tryParse(m);
    if (t.isNotEmpty &&
        (temperature == null || !(temperature >= 0 && temperature <= 2))) {
      setState(() => _error = tr('Temperature: a number from 0 to 2.'));
      return;
    }
    if (m.isNotEmpty && (maxTokens == null || maxTokens <= 0)) {
      setState(() => _error = tr('Token limit: a whole number above zero.'));
      return;
    }
    final size = _compactAt.text.replaceAll(RegExp(r'\s'), '');
    final compactAt = size.isEmpty ? null : int.tryParse(size);
    if (size.isNotEmpty &&
        (compactAt == null || compactAt != 0 && compactAt < minCompactAt)) {
      setState(() => _error = tr('Context compression: 0 or a number from '
          '{0}.', [minCompactAt]));
      return;
    }
    final provider = chatProvider(widget.conversationId);
    final chat = ref.read(provider.notifier);
    final before = ref.read(provider).value?.conversation;
    final navigator = Navigator.of(context);
    final title = _title.text.trim();
    final prompt = _prompt.text;
    final thinking = _thinking;
    final all = widget.section;
    navigator.pop();
    if (all == ChatOptions.all &&
        title.isNotEmpty &&
        title != before?.title) {
      await chat.rename(title);
    }
    if (all != ChatOptions.parameters) await chat.setSystemPrompt(prompt);
    if (all != ChatOptions.systemPrompt) {
      await chat.setParameters(
          temperature: temperature,
          maxTokens: maxTokens,
          thinking: thinking,
          compactAt: compactAt);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final bot = isBotId(widget.conversationId);
    final prompts = ref.watch(systemPromptsProvider).value ?? const [];
    return SheetList(
      children: [
        SheetTitle(switch (widget.section) {
          ChatOptions.all => tr('Chat settings'),
          ChatOptions.systemPrompt => bot ? tr('Persona') : tr('System prompt'),
          ChatOptions.parameters => tr('Parameters'),
        }),
        if (widget.section == ChatOptions.all) ...[
          _Label(tr('Name')),
          _Field(_title, placeholder: tr('New chat')),
        ],
        if (_shows(ChatOptions.systemPrompt)) ...[
          _Label(bot ? tr('Persona') : tr('System prompt')),
          if (prompts.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: ListenableBuilder(
                listenable: _prompt,
                builder: (context, _) => Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final p in prompts)
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        minimumSize: const Size(44, 44),
                        borderRadius: BorderRadius.circular(22),
                        color:
                            _prompt.text == p.content ? c.accent : c.surface,
                        onPressed: () => _prompt.text = p.content,
                        child: Text(p.name,
                            style: TextStyle(
                                fontSize: 15,
                                color: _prompt.text == p.content
                                    ? c.onUserBubble
                                    : c.text)),
                      ),
                  ],
                ),
              ),
            ),
          _Field(_prompt,
              placeholder: bot
                  ? tr('For example: your name is Max, you are calm and a '
                      'little ironic')
                  : tr('No system prompt'),
              minLines: 3,
              maxLines: 8),
          if (bot)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
              child: Text(
                  tr('Name, character and manner of speech. The '
                      'orchestrator already knows how to work and lead '
                      'subagents.'),
                  style: TextStyle(fontSize: 13, color: c.secondaryText)),
            ),
        ],
        if (_shows(ChatOptions.parameters)) ...[
          _Label(tr('Thinking before the reply')),
          GlassSegmentedControl(
            segments: [
              GlassSegment(label: tr('Auto')),
              GlassSegment(label: tr('Off')),
              GlassSegment(label: tr('On')),
            ],
            height: 44,
            useOwnLayer: true,
            selectedTextStyle: TextStyle(
                fontFamily: 'Allo',
                color: c.text,
                fontWeight: FontWeight.w600),
            unselectedTextStyle:
                TextStyle(fontFamily: 'Allo', color: c.secondaryText),
            selectedIndex: _thinking.index,
            onSegmentSelected: (i) =>
                setState(() => _thinking = ThinkingMode.values[i]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
            child: Text(
                switch (_thinking) {
                  ThinkingMode.auto => tr('As the model itself is set up.'),
                  ThinkingMode.off => tr('The reply is faster. Some models '
                      'do not turn thinking off completely.'),
                  ThinkingMode.on => tr('The reply takes longer but is '
                      'more accurate. If the model answers with an error, go '
                      'back to “Auto”.'),
                },
                style: TextStyle(fontSize: 13, color: c.secondaryText)),
          ),
          _Label(tr('Temperature')),
          _Field(_temperature,
              placeholder: tr('Default'),
              keyboard: const TextInputType.numberWithOptions(decimal: true)),
          _Label(tr('Maximum tokens in a reply')),
          _Field(_maxTokens,
              placeholder: tr('Default'), keyboard: TextInputType.number),
          _Label(tr('Compress the context after, tokens')),
          _Field(_compactAt,
              placeholder: tr('Auto: {0}', [defaultCompactAt]),
              keyboard: TextInputType.number),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
            child: Text(
                tr('The model will replace the start of the conversation '
                    'with a short summary for itself. All messages stay in '
                    'the chat. 0 turns compression off.{0}',
                    [bot ? tr(' The orchestrator can change the size itself.') : '']),
                style: TextStyle(fontSize: 13, color: c.secondaryText)),
          ),
        ],
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(_error!, style: TextStyle(color: c.danger)),
          ),
        const SizedBox(height: 16),
        SheetButton(label: tr('Save'), onPressed: _save),
      ],
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 14, 4, 6),
        child: Text(text,
            style: TextStyle(
                fontSize: 13, color: context.colors.secondaryText)),
      );
}

class _Field extends StatelessWidget {
  const _Field(this.controller,
      {required this.placeholder,
      this.keyboard,
      this.minLines = 1,
      this.maxLines = 1});
  final TextEditingController controller;
  final String placeholder;
  final TextInputType? keyboard;
  final int minLines, maxLines;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return CupertinoTextField(
      controller: controller,
      placeholder: placeholder,
      placeholderStyle: TextStyle(color: c.secondaryText),
      style: TextStyle(fontSize: 16, color: c.text),
      keyboardType:
          keyboard ?? (maxLines > 1 ? TextInputType.multiline : null),
      minLines: minLines,
      maxLines: maxLines,
      enableIMEPersonalizedLearning: kImeLearning,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
          color: dark ? c.neutralBubble : c.surface,
          borderRadius: BorderRadius.circular(14)),
    );
  }
}
