import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';
import '../routes.dart';
import 'common.dart';
import 'privacy_status.dart';

/// The capsule under the input field.
class ModelSelector extends ConsumerWidget {
  const ModelSelector(this.conversationId, {super.key});
  final String conversationId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final wanted = ref.watch(chatProvider(conversationId)
        .select((s) => s.value?.conversation.model));
    final current = pickModel(ref.watch(modelChoicesProvider), wanted);
    final label = current == null
        ? tr('Add a model')
        : '${current.provider.name} · ${current.model.label}';
    final confidential = current?.provider.privacy.isConfidential ?? false;

    return Semantics(
      button: true,
      label: current == null
          ? label
          : tr('Model: {0}{1}', [label, confidential ? tr(', protected') : '']),
      excludeSemantics: true,
      onTap: () => _open(context, ref, current == null),
      child: CupertinoButton(
        key: const ValueKey('model-selector'),
        padding: const EdgeInsets.symmetric(vertical: 6),
        minimumSize: const Size(44, 44),
        onPressed: () => _open(context, ref, current == null),
        child: GlassContainer(
          useOwnLayer: true,
          shape: const LiquidRoundedSuperellipse(borderRadius: 16),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (confidential) ...[
                Icon(CupertinoIcons.lock_fill,
                    size: 12, color: c.secondaryText),
                const SizedBox(width: 5),
              ],
              Flexible(
                child: Text(label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: c.text)),
              ),
              const SizedBox(width: 5),
              Icon(
                  current == null
                      ? CupertinoIcons.chevron_right
                      : CupertinoIcons.chevron_up_chevron_down,
                  size: 11,
                  color: c.secondaryText),
            ],
          ),
        ),
      ),
    );
  }

  void _open(BuildContext context, WidgetRef ref, bool empty) {
    if (empty) {
      openSettings(context);
      return;
    }
    final navigator = context;
    showChatSheet(
      context,
      (sheetContext) => _ModelSheet(
        conversationId,
        onManage: () {
          Navigator.of(sheetContext).pop();
          openSettings(navigator);
        },
      ),
    );
  }
}

class _ModelSheet extends ConsumerStatefulWidget {
  const _ModelSheet(this.conversationId, {required this.onManage});
  final String conversationId;
  final VoidCallback onManage;
  @override
  ConsumerState<_ModelSheet> createState() => _ModelSheetState();
}

class _ModelSheetState extends ConsumerState<_ModelSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final choices = ref.watch(modelChoicesProvider);
    final chat = ref.watch(chatProvider(widget.conversationId)).value;
    final current = pickModel(choices, chat?.conversation.model);
    final q = _query.trim().toLowerCase();
    final shown = [
      for (final m in choices)
        if ('${m.provider.name} ${m.model.label} ${m.model.id}'
            .toLowerCase()
            .contains(q))
          m,
    ];

    return SheetList(
      children: [
        SheetTitle(tr('Model')),
        if (choices.length > 8)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: CupertinoSearchTextField(
              placeholder: tr('Search'),
              enableIMEPersonalizedLearning: kImeLearning,
              style: TextStyle(color: c.text),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
        for (final (i, choice) in shown.indexed) ...[
          if (i == 0 || shown[i - 1].provider.id != choice.provider.id)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 16, 4, 4),
              child: Row(
                children: [
                  if (choice.provider.privacy.isConfidential)
                    Padding(
                      padding: const EdgeInsets.only(right: 5),
                      child: Icon(CupertinoIcons.lock_fill,
                          size: 12,
                          color: c.secondaryText,
                          semanticLabel: tr('Protected provider')),
                    ),
                  Expanded(
                    child: Text(choice.provider.name,
                        style: TextStyle(
                            fontSize: 13, color: c.secondaryText)),
                  ),
                ],
              ),
            ),
          _SheetRow(
            label: choice.model.label,
            selected: choice.ref == current?.ref,
            onTap: () {
              final notifier =
                  ref.read(chatProvider(widget.conversationId).notifier);
              Navigator.of(context).pop();
              notifier.setModel(choice.ref);
            },
          ),
        ],
        if (shown.isEmpty)
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(tr('Nothing found'),
                textAlign: TextAlign.center,
                style: TextStyle(color: c.secondaryText)),
          ),
        const SizedBox(height: 8),
        Divider(height: 0, color: c.separator),
        _SheetRow(
          label: tr('Manage models'),
          icon: CupertinoIcons.slider_horizontal_3,
          onTap: widget.onManage,
        ),
      ],
    );
  }
}

class _SheetRow extends StatelessWidget {
  const _SheetRow(
      {required this.label,
      required this.onTap,
      this.selected = false,
      this.icon});
  final String label;
  final VoidCallback onTap;
  final bool selected;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      selected: selected,
      child: CupertinoButton(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        minimumSize: const Size(44, 48),
        onPressed: onTap,
        child: Row(
          children: [
            Expanded(
              child: Text(label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 17, color: c.text)),
            ),
            if (selected)
              Icon(CupertinoIcons.checkmark, size: 18, color: c.accent),
            if (icon != null) Icon(icon, size: 20, color: c.secondaryText),
          ],
        ),
      ),
    );
  }
}
