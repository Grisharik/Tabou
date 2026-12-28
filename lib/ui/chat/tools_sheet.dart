import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../core/tools.dart';
import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';
import '../routes.dart';
import 'common.dart';

/// Short names of what is switched on, for the chip under the input field.
String toolsLabel(Set<ToolGroup> tools) => [
      if (tools.contains(ToolGroup.sandbox)) 'Ubuntu',
      if (tools.contains(ToolGroup.browser)) tr('Browser'),
      if (tools.contains(ToolGroup.agents)) tr('Subagents'),
    ].join(', ');

Future<void> showToolsSheet(BuildContext context, String conversationId) =>
    showChatSheet(
      context,
      (sheetContext) => _ToolsSheet(
        conversationId,
        onSettings: () {
          Navigator.of(sheetContext).pop();
          openAgentSettings(context);
        },
      ),
    );

class _ToolsSheet extends ConsumerWidget {
  const _ToolsSheet(this.conversationId, {required this.onSettings});
  final String conversationId;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.colors;
    final provider = chatProvider(conversationId);
    final tools = ref.watch(
            provider.select((s) => s.value?.conversation.tools)) ??
        const <ToolGroup>{};

    Widget row(ToolGroup group, String name, String about) => Padding(
          padding: const EdgeInsets.fromLTRB(4, 14, 4, 0),
          child: Row(
            children: [
              Expanded(
                child: ExcludeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name,
                          style: TextStyle(fontSize: 17, color: c.text)),
                      const SizedBox(height: 2),
                      Text(about,
                          style: TextStyle(
                              fontSize: 13, color: c.secondaryText)),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 12),
              GlassSwitch(
                key: ValueKey('tool-${group.name}'),
                value: tools.contains(group),
                useOwnLayer: true,
                activeColor: c.secure,
                semanticLabel: '$name. $about',
                onChanged: (on) => ref.read(provider.notifier).setTools({
                  for (final g in ToolGroup.values)
                    if (g == group ? on : tools.contains(g)) g,
                }),
              ),
            ],
          ),
        );

    return SheetList(
      children: [
        SheetTitle(tr('Tools')),
        row(ToolGroup.sandbox, tr('Ubuntu environment'),
            tr('Its own system on the phone: commands, files and MCP.')),
        row(ToolGroup.browser, tr('Browser'),
            tr('Opens websites and taps on them. You can take over at any '
                'time.')),
        row(ToolGroup.agents, tr('Subagents'),
            tr('The model hands out parts of the work to helpers, writes as '
                'it goes and brings the results together.')),
        if (defaultTargetPlatform != TargetPlatform.android)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
            child: Text(tr('Ubuntu and the browser work only on Android.'),
                style: TextStyle(fontSize: 13, color: c.secondaryText)),
          ),
        const SizedBox(height: 10),
        CupertinoButton(
          minimumSize: const Size(44, 44),
          onPressed: onSettings,
          child: Text(tr('Environment settings'),
              style: TextStyle(fontSize: 17, color: c.accent)),
        ),
      ],
    );
  }
}
