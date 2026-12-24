import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/agent_state.dart';
import 'widgets.dart';

/// The user's own rules for the model.
class InstructionsScreen extends ConsumerStatefulWidget {
  const InstructionsScreen({super.key, required this.initial});
  final String initial;

  @override
  ConsumerState<InstructionsScreen> createState() => _InstructionsScreenState();
}

class _InstructionsScreenState extends ConsumerState<InstructionsScreen> {
  late final _text = TextEditingController(text: widget.initial);
  bool _closed = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final nav = Navigator.of(context);
    await ref
        .read(agentSettingsProvider.notifier)
        .change((s) => s.copyWith(instructions: _text.text.trim()));
    _closed = true;
    nav.pop();
  }

  @override
  Widget build(BuildContext context) => UnsavedGuard(
        dirty: () => !_closed && _text.text != widget.initial,
        child: GroupedPage(
          title: tr('Rules for the model'),
          actions: [
            BarButton(
                icon: CupertinoIcons.check_mark,
                label: tr('Save'),
                onPressed: _save),
          ],
          children: [
            Section(children: [
              SectionField(
                  key: const ValueKey('instructions'),
                  controller: _text,
                  placeholder: tr('For example: do not delete files '
                      'without asking'),
                  keyboardType: TextInputType.multiline,
                  minLines: 8,
                  maxLines: 20,
                  onChanged: (_) => setState(() {})),
            ]),
            Note(tr('They are added to every chat with tools.')),
          ],
        ),
      );
}
