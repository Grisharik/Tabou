import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/agent_team.dart';
import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../state/app_state.dart';
import '../common/theme.dart';
import '../settings/widgets.dart';
import 'common.dart';
import 'markdown_view.dart';

/// The subagents that work now, above the input field.
class AgentStrip extends ConsumerWidget {
  const AgentStrip(this.conversationId, {super.key});
  final String conversationId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The team is there once the chat is loaded.
    final loaded = ref.watch(
        chatProvider(conversationId).select((s) => s.value != null));
    if (!loaded) return const SizedBox.shrink();
    final team = ref.read(chatProvider(conversationId).notifier).team;
    final c = context.colors;
    return ListenableBuilder(
      listenable: team,
      builder: (context, _) {
        final working = team.working.toList();
        if (working.isEmpty) return const SizedBox.shrink();
        return Align(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: kChatMaxWidth),
            child: Container(
              margin: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              decoration: BoxDecoration(
                  color: c.surface, borderRadius: BorderRadius.circular(18)),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final a in working)
                    CupertinoButton(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      minimumSize: const Size(44, 44),
                      onPressed: () =>
                          pushPage<void>(context, _AgentPage(team, a)),
                      child: Row(
                        children: [
                          const CupertinoActivityIndicator(radius: 7),
                          const SizedBox(width: 10),
                          Flexible(
                            child: Text(a.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: c.text)),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 2,
                            child: Text(a.activity,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 13, color: c.secondaryText)),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// What one subagent was asked to do and how far it is.
class _AgentPage extends StatelessWidget {
  const _AgentPage(this.team, this.agent);
  final AgentTeam team;
  final SubAgent agent;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: team,
        builder: (context, _) {
          final c = context.colors;
          return GroupedPage(
            title: agent.name,
            children: [
              Section(
                header: tr('State'),
                children: [
                  Row2(
                    title: agent.phase.label,
                    subtitle: agent.isWorking ? agent.activity : null,
                    trailing: agent.isWorking
                        ? const CupertinoActivityIndicator()
                        : null,
                  ),
                  Row2(title: tr('Model'), subtitle: agent.model),
                  Row2(
                    title: tr('Tools'),
                    subtitle: agent.tools.isEmpty
                        ? tr('None')
                        : agent.tools.map((t) => t.spec.name).join(', '),
                  ),
                  if (agent.isWorking)
                    Row2(
                      title: tr('Stop'),
                      color: c.danger,
                      onTap: () => team.stop(agent),
                    ),
                ],
              ),
              _Box(tr('Task'), agent.task),
              for (final m in agent.messages.skip(1))
                if (m.role != MessageRole.tool && m.content.isNotEmpty)
                  _Box(
                      switch (m) {
                        _ when m.summaryOf != null => tr('Context'),
                        _ when m.role == MessageRole.user => tr('Instruction'),
                        _ => tr('Subagent'),
                      },
                      m.content),
            ],
          );
        },
      );
}

class _Box extends StatelessWidget {
  const _Box(this.title, this.text);
  final String title, text;

  @override
  Widget build(BuildContext context) => Section(
        header: title,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: MarkdownView(text),
          ),
        ],
      );
}
