import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/agent_tool.dart';
import '../core/tools.dart';
import 'app_state.dart';

final agentSettingsProvider =
    AsyncNotifierProvider<AgentSettingsController, AgentSettings>(
        AgentSettingsController.new);

class AgentSettingsController extends AsyncNotifier<AgentSettings> {
  @override
  Future<AgentSettings> build() async =>
      await ref.watch(repositoryProvider)?.agentSettings() ??
      const AgentSettings();

  Future<void> change(AgentSettings Function(AgentSettings) f) async {
    final s = f(await future);
    state = AsyncData(s);
    await ref.read(repositoryProvider)?.saveAgentSettings(s);
  }
}

/// Every tool there is; a chat uses those of its groups. Overridden in main()
/// and in tests.
final agentToolsProvider =
    Provider.family<List<AgentTool>, String>((_, conversationId) => const []);

/// Actions the user allowed for the rest of a chat. Kept in memory only and
/// forgotten when the app locks.
final chatAllowancesProvider = Provider((ref) {
  ref.watch(repositoryProvider);
  return <String, Set<RuleKey>>{};
});

enum ApprovalAnswer { once, chat, deny }

/// A tool call that waits for the user.
class ToolApproval {
  const ToolApproval(
      {required this.call, required this.rule, required this.tool, this.agent});
  final ToolCall call;
  final RuleKey rule;

  /// What would run; tools of subagents are in no common list.
  final AgentTool tool;

  /// The subagent that asks; null for the model of the chat itself.
  final String? agent;
}

/// Opens a page in the user's own browser; false when there is none.
final openPageProvider = Provider<Future<bool> Function(Uri page)>((_) =>
    (page) async {
      try {
        return await const MethodChannel('tabou/window')
                .invokeMethod<bool>('openPage', '$page') ??
            false;
      } on MissingPluginException {
        return false;
      }
    });

/// Keeps the screen on while the model works: Android stops the app and the
/// environment soon after the screen goes off.
final keepAwakeProvider = Provider<Future<void> Function(bool on)>((_) {
  const channel = MethodChannel('tabou/window');
  // Several things can need the screen at once.
  var wanted = 0;
  return (on) async {
    final before = wanted > 0;
    wanted += on ? 1 : -1;
    if (before == wanted > 0) return;
    try {
      await channel.invokeMethod<void>('keepAwake', on);
    } on MissingPluginException {
      // Desktop and tests.
    }
  };
});
