import 'dart:convert';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../agent/agent_tool.dart';
import '../../agent/orchestrator_tools.dart';
import '../../core/tools.dart';

final _orchestrator = orchestratorTools(null);

/// A tool call in words for the user.
typedef CallInfo = ({String title, String detail, IconData icon});

/// Falls back to the raw name and arguments for a call the app cannot read.
CallInfo describeCall(ToolCall call, List<AgentTool> tools) {
  tools = [...tools, ..._orchestrator];
  final tool = tools.where((t) => t.spec.name == call.name).firstOrNull;
  final icon = _icon(tool);
  if (tool != null) {
    try {
      final args = call.arguments.trim().isEmpty
          ? <String, Object?>{}
          : (jsonDecode(call.arguments) as Map).cast<String, Object?>();
      return (title: tool.title(args), detail: tool.detail(args), icon: icon);
    } catch (_) {
      // Shown raw below.
    }
  }
  return (title: call.name, detail: call.arguments, icon: icon);
}

IconData _icon(AgentTool? tool) => switch (tool?.rule) {
      RuleKey.command => CupertinoIcons.chevron_left_slash_chevron_right,
      RuleKey.file => CupertinoIcons.doc_text,
      RuleKey.openSite => CupertinoIcons.globe,
      RuleKey.pageAction => CupertinoIcons.hand_point_right,
      RuleKey.mcpCall => CupertinoIcons.cube_box,
      RuleKey.mcpSetup => CupertinoIcons.cube_box,
      null => switch (tool?.group) {
          ToolGroup.browser => CupertinoIcons.globe,
          ToolGroup.sandbox => CupertinoIcons.doc_text_search,
          null when tool != null => CupertinoIcons.person_2,
          null => CupertinoIcons.wrench,
        },
    };
