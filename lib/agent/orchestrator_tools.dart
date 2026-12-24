import '../core/tools.dart';
import '../l10n/l10n.dart';
import 'agent_team.dart';
import 'agent_tool.dart';
import 'compaction.dart';
import 'mcp/mcp_connection.dart' show McpException;
import 'mcp/mcp_hub.dart';
import 'mcp/mcp_tools.dart';
import 'orchestrator_prompt.dart';
import 'sandbox/sandbox.dart';

/// What the orchestrator's tools act on.
class OrchestratorDesk {
  const OrchestratorDesk({
    required this.team,
    required this.react,
    required this.tools,
    required this.models,
    required this.model,
    required this.instructions,
    required this.compactAt,
    required this.used,
    required this.setCompactAt,
    required this.compactNow,
    this.hub,
  });
  final AgentTeam team;

  /// Puts an emoji on the user's latest message; false when there is none.
  final Future<bool> Function(String emoji) react;

  /// The tools of the chat that may be handed on.
  final List<AgentTool> tools;

  /// Of the chat's own provider only: a subagent must not send what it learns
  /// to a server the user did not choose for this chat.
  final List<String> models;
  final String model;
  final String instructions;
  final McpHub? hub;

  /// The size at which its own context is compressed; null for never.
  final int? Function() compactAt;

  /// About how many tokens its last request had.
  final int Function() used;
  final Future<void> Function(int tokens) setCompactAt;
  final void Function(String keep) compactNow;
}

const sayTool = 'say';

/// Tools that only the orchestrator has. Without a [desk] they can only
/// describe their calls, for the cards of finished chats.
List<AgentTool> orchestratorTools(OrchestratorDesk? desk) {
  final groups = {for (final t in desk?.tools ?? const <AgentTool>[]) t.group};
  final models = desk?.models ?? const <String>[];
  return [
    _Tool(
      sayTool,
      'Send the user a short chat message now and keep working.',
      {
        'text': {'type': 'string'},
      },
      const ['text'],
      (_) => tr('Message'),
      (args, _) async {
        _string(args, 'text');
        return const ToolOutput('Shown to the user.');
      },
    ),
    _Tool(
      'react',
      'Put one emoji on the user\'s latest message, like a person in a '
          'messenger.',
      {
        'emoji': {'type': 'string', 'description': 'One emoji, such as 👍'},
      },
      const ['emoji'],
      (a) => tr('Reaction {0}', [a['emoji'] ?? '']),
      (args, _) async {
        final emoji = _string(args, 'emoji').trim();
        if (!isReaction(emoji)) {
          return const ToolOutput.error('"emoji" must be a single emoji.');
        }
        return await desk!.react(emoji)
            ? const ToolOutput('Done.')
            : const ToolOutput.error('There is no message to react to.');
      },
    ),
    _Tool(
      'agent_start',
      'Start a subagent that works on its own in parallel. Returns its id at '
          'once; the report arrives later as an <event>.',
      {
        'name': {
          'type': 'string',
          'description': 'Short role in the user\'s language.',
        },
        'task': {
          'type': 'string',
          'description': 'The complete brief: it knows nothing else.',
        },
        'tools': {
          'type': 'array',
          'items': {
            'type': 'string',
            'enum': [
              if (groups.contains(ToolGroup.sandbox)) 'ubuntu',
              if (groups.contains(ToolGroup.browser)) 'browser',
              if (groups.isEmpty) 'none',
            ],
          },
          'description': 'Tool groups it gets, none by default.',
        },
        if (groups.contains(ToolGroup.sandbox))
          'mcp': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': 'MCP access it gets: "server" for all tools of a '
                'server, "server/tool" for one.',
          },
        if (models.length > 1)
          'model': {
            'type': 'string',
            'enum': models,
            'description': 'Your own model by default.',
          },
        'compact_at': {
          'type': 'integer',
          'description': 'Tokens after which its older work is compressed '
              'into a summary, at least $minCompactAt. Your own size by '
              'default.',
        },
      },
      const ['name', 'task'],
      (a) => tr('New subagent: {0}', [_line(a['name'])]),
      (args, context) async {
        final d = desk!;
        final wanted = _strings(args, 'tools');
        final mcp = _strings(args, 'mcp');
        final ubuntu = wanted.contains('ubuntu');
        final browser = wanted.contains('browser');
        for (final (on, group, name) in [
          (ubuntu, ToolGroup.sandbox, 'ubuntu'),
          (browser, ToolGroup.browser, 'browser'),
          (mcp.isNotEmpty, ToolGroup.sandbox, 'ubuntu'),
        ]) {
          if (on && !groups.contains(group)) {
            return ToolOutput.error('The user has not switched "$name" on in '
                'this chat.');
          }
        }
        final model = args['model'] == null ? d.model : _string(args, 'model');
        if (model != d.model && !models.contains(model)) {
          return ToolOutput.error('There is no model "$model". Choose one of: '
              '${models.join(', ')}.');
        }
        final name = _line(_string(args, 'name'));
        final compactAt = _size(args);
        final passed = mcp.isEmpty
            ? const <AgentTool>[]
            : await passMcpTools(d.hub!, mcp, cancelled: context.cancelled);
        final agent = d.team.start(
          name: name,
          task: _string(args, 'task'),
          model: model,
          compactAt: compactAt,
          tools: [
            for (final t in d.tools)
              if (t.group == ToolGroup.browser && browser ||
                  t.group == ToolGroup.sandbox &&
                      ubuntu &&
                      // Only what was handed over, and files go to the
                      // orchestrator.
                      !t.spec.name.startsWith('mcp_') &&
                      t.spec.name != 'send_file')
                t,
            ...passed,
          ],
          systemPrompt: subagentPrompt(
            name: name,
            ubuntu: ubuntu,
            browser: browser,
            mcp: mcp.isNotEmpty,
            instructions: d.instructions,
          ),
        );
        return ToolOutput('Started "$name" as ${agent.id}'
            '${passed.isEmpty ? '' : ' with ${passed.map((t) => t.spec.name).join(', ')}'}'
            '. Its report will arrive as an event.');
      },
    ),
    _Tool(
      'context',
      'See how full your context is, choose at what size it is compressed, or '
          'compress it now. Compressing replaces the older part of what you '
          'see by a summary; the user keeps the whole chat.',
      {
        'compact_at': {
          'type': 'integer',
          'description': 'Tokens after which it happens by itself, at least '
              '$minCompactAt. Stays for this chat.',
        },
        'now': {
          'type': 'boolean',
          'description': 'Compress before your next step.',
        },
        'keep': {
          'type': 'string',
          'description': 'With now: what the summary must not lose.',
        },
      },
      const [],
      (a) => a['now'] == true
          ? tr('Compress the context')
          : a['compact_at'] != null
              ? tr('Context size: {0}', [a['compact_at']])
              : tr('How full the context is'),
      (args, _) async {
        final d = desk!;
        final size = _size(args);
        if (d.compactAt() == null && (size != null || args['now'] == true)) {
          return const ToolOutput.error(
              'The user has switched compression off in this chat.');
        }
        if (size != null) await d.setCompactAt(size);
        final limit = d.compactAt();
        if (args['now'] == true) {
          d.compactNow('${args['keep'] ?? ''}'.trim());
        }
        return ToolOutput([
          'About ${d.used()} tokens in use.',
          limit == null
              ? 'Compression is switched off.'
              : 'It is compressed at $limit.',
          if (args['now'] == true)
            'It is compressed before your next step, if there is enough to '
                'compress.',
        ].join(' '));
      },
    ),
    _Tool(
      'agent_send',
      'Tell a subagent something. A working one gets it at its next step, a '
          'finished one goes back to work with it.',
      {
        'id': {'type': 'string'},
        'text': {'type': 'string'},
      },
      const ['id', 'text'],
      (a) => tr('Instruction to subagent {0}', [_name(desk, a)]),
      (args, _) async {
        final team = desk!.team;
        team.send(team.find(_string(args, 'id')), _string(args, 'text'));
        return const ToolOutput('Sent.');
      },
    ),
    _Tool(
      'agent_status',
      'See what the subagents are doing. Not needed to wait for a report.',
      const {},
      const [],
      (_) => tr('What the subagents are doing'),
      (_, _) async {
        final agents = desk!.team.agents;
        if (agents.isEmpty) return const ToolOutput('There are no subagents.');
        return ToolOutput([
          for (final a in agents)
            '${a.id} "${a.name}": ${a.phase.name}, step ${a.steps}'
                '${a.isWorking ? ', now: ${a.activity}' : ''}',
        ].join('\n'));
      },
    ),
    _Tool(
      'agent_stop',
      'Stop a subagent whose work is no longer needed.',
      {
        'id': {'type': 'string'},
      },
      const ['id'],
      (a) => tr('Stop subagent {0}', [_name(desk, a)]),
      (args, _) async {
        final team = desk!.team;
        team.stop(team.find(_string(args, 'id')));
        return const ToolOutput('Stopped.');
      },
    ),
  ];
}

/// One emoji, possibly built from several characters, and no text.
bool isReaction(String s) =>
    s.isNotEmpty &&
    s.runes.length <= 8 &&
    !RegExp(r'[\p{L}\s<>&"]', unicode: true).hasMatch(s) &&
    s.runes.any((r) => r > 0x2000);

String _name(OrchestratorDesk? desk, Map<String, Object?> args) =>
    '«${desk?.team.agents.where((a) => a.id == args['id']).firstOrNull?.name ?? args['id'] ?? ''}»';

int? _size(Map<String, Object?> args) => switch (args['compact_at']) {
      null => null,
      final num n when n >= minCompactAt => n.toInt(),
      _ => throw const AgentTeamException(
          '"compact_at" must be a number of at least $minCompactAt.'),
    };

String _line(Object? value) {
  final s = '${value ?? ''}'.replaceAll(RegExp(r'\s+'), ' ').trim();
  return s.length > 40 ? '${s.substring(0, 40)}…' : s;
}

String _string(Map<String, Object?> args, String name) {
  final v = args[name];
  if (v is String && v.trim().isNotEmpty) return v;
  throw AgentTeamException('"$name" must be a non-empty string.');
}

List<String> _strings(Map<String, Object?> args, String name) =>
    switch (args[name]) {
      null => const [],
      // Some models send a single value instead of a list.
      final String s => [if (s.isNotEmpty) s],
      final List l => [for (final v in l) '$v'],
      _ => throw AgentTeamException('"$name" must be a list of strings.'),
    };

class _Tool implements AgentTool {
  _Tool(String name, String description, Map<String, Object?> properties,
      List<String> required, this._title, this._body)
      : spec = ToolSpec(name: name, description: description, schema: {
          'type': 'object',
          'properties': properties,
          'required': required,
        });
  final String Function(Map<String, Object?>) _title;
  final Future<ToolOutput> Function(Map<String, Object?>, ToolContext) _body;

  @override
  final ToolSpec spec;
  @override
  ToolGroup? get group => null;

  /// The subagents' own actions are checked against the rules one by one.
  @override
  RuleKey? get rule => null;
  @override
  String title(Map<String, Object?> args) => _title(args);
  @override
  String detail(Map<String, Object?> args) =>
      '${args['task'] ?? args['text'] ?? ''}';

  @override
  Future<ToolOutput> run(
      Map<String, Object?> args, ToolContext context) async {
    try {
      return await _body(args, context);
    } on AgentTeamException catch (e) {
      return ToolOutput.error(e.message);
    } on McpException catch (e) {
      return ToolOutput.error(e.message);
    } on SandboxException catch (e) {
      return ToolOutput.error('The environment is not available: ${e.message}');
    }
  }
}
