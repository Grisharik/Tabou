import 'dart:convert';

import '../../core/models.dart';
import '../../core/tools.dart';
import '../../l10n/l10n.dart';
import '../agent_tool.dart';
import '../sandbox/sandbox.dart';
import '../sandbox/sandbox_tools.dart' show jpegImage;
import 'mcp_hub.dart';

/// Generic tools for all servers, so that the list the model sees does not
/// change while it connects new ones.
List<AgentTool> mcpTools(McpHub hub) => [
      _Servers(hub),
      _Add(hub),
      _Remove(hub),
      _Tools(hub),
      _Call(hub),
    ];

abstract class _McpTool implements AgentTool {
  _McpTool(this.hub);
  final McpHub hub;

  @override
  ToolGroup get group => ToolGroup.sandbox;

  @override
  Future<ToolOutput> run(Map<String, Object?> args, ToolContext context) async {
    try {
      return await execute(args, context);
    } on McpException catch (e) {
      return ToolOutput.error(e.message);
    } on SandboxException catch (e) {
      return ToolOutput.error('The environment is not available: ${e.message}');
    }
  }

  Future<ToolOutput> execute(Map<String, Object?> args, ToolContext context);
}

Map<String, Object?> _object(
        [Map<String, Object?> properties = const {},
        List<String> required = const []]) =>
    {'type': 'object', 'properties': properties, 'required': required};

const _string = {'type': 'string'};

String _required(Map<String, Object?> args, String name) {
  final v = args[name];
  if (v is! String || v.isEmpty) {
    throw McpException('"$name" must be a non-empty string.');
  }
  return v;
}

/// An object argument; some models send it as JSON text.
Map<String, Object?> _map(Map<String, Object?> args, String name) {
  var v = args[name];
  if (v is String && v.trim().isNotEmpty) {
    try {
      v = jsonDecode(v);
    } on FormatException {
      throw McpException('"$name" must be an object.');
    }
  }
  if (v == null || v == '') return const {};
  if (v is! Map) throw McpException('"$name" must be an object.');
  return v.cast<String, Object?>();
}

String _firstLine(String text) {
  final line = text.trim().split('\n').first;
  return line.length > 200 ? '${line.substring(0, 200)}…' : line;
}

class _Servers extends _McpTool {
  _Servers(super.hub);

  @override
  RuleKey? get rule => null;

  @override
  ToolSpec get spec => ToolSpec(
        name: 'mcp_servers',
        description: 'List the MCP servers connected to you, their state and '
            'tool names.',
        schema: _object(),
      );

  @override
  String title(Map<String, Object?> args) => tr('List of MCP servers');

  @override
  String detail(Map<String, Object?> args) => '';

  @override
  Future<ToolOutput> execute(
      Map<String, Object?> args, ToolContext context) async {
    final servers = await hub.servers();
    if (servers.isEmpty) {
      return const ToolOutput('No MCP servers. Add one with mcp_add.');
    }
    return ToolOutput([
      for (final s in servers)
        [
          '${s.config.name}: ',
          switch (s.state) {
            McpState.disabled => 'turned off by the user',
            McpState.idle => 'not running, starts on first use',
            McpState.connecting => 'starting',
            McpState.connected => 'connected',
            McpState.failed => 'failed: ${_firstLine(s.error)}',
          },
          if (s.tools case final tools?)
            '; tools: ${tools.map((t) => t.name).join(', ')}',
        ].join(),
    ].join('\n'));
  }
}

class _Add extends _McpTool {
  _Add(super.hub);

  @override
  RuleKey get rule => RuleKey.mcpSetup;

  @override
  ToolSpec get spec => ToolSpec(
        name: 'mcp_add',
        description: 'Connect to yourself an MCP server that runs in your '
            'Ubuntu environment and talks over stdio. Install it first if '
            'needed. It is started at once and saved only if it answers; the '
            'same name replaces the old entry.',
        schema: _object({
          'name': {..._string, 'description': 'Letters, digits, "_", "-".'},
          'command': {
            ..._string,
            'description': 'Shell command that starts the server, e.g. '
                '"npx -y @modelcontextprotocol/server-everything".'
          },
          'env': {
            'type': 'object',
            'description': 'Environment variables.',
            'additionalProperties': _string,
          },
        }, [
          'name',
          'command'
        ]),
      );

  @override
  String title(Map<String, Object?> args) =>
      tr('Connecting MCP: {0}', [args['name'] ?? '']);

  @override
  String detail(Map<String, Object?> args) => [
        '${args['command'] ?? ''}',
        if (args['env'] case final Map env)
          for (final e in env.entries) '${e.key}=${e.value}'
        else if (args['env'] case final Object env)
          '$env',
      ].join('\n');

  @override
  Future<ToolOutput> execute(
      Map<String, Object?> args, ToolContext context) async {
    final config = McpServerConfig(
      name: _required(args, 'name'),
      command: _required(args, 'command'),
      env: {
        for (final e in _map(args, 'env').entries) e.key: '${e.value}',
      },
    );
    context.onProgress(tr('Starting the server'));
    final tools = await hub.add(config, cancelled: context.cancelled);
    return ToolOutput([
      'Connected "${config.name}". '
          '${tools.isEmpty ? 'It offers no tools.' : 'Tools:'}',
      for (final t in tools) '- ${t.name}: ${_firstLine(t.description)}',
      if (tools.isNotEmpty)
        'Use mcp_tools for argument schemas and mcp_call to run them.',
    ].join('\n'));
  }
}

class _Remove extends _McpTool {
  _Remove(super.hub);

  @override
  RuleKey get rule => RuleKey.mcpSetup;

  @override
  ToolSpec get spec => ToolSpec(
        name: 'mcp_remove',
        description: 'Disconnect an MCP server and forget it. Installed '
            'packages stay.',
        schema: _object({'name': _string}, ['name']),
      );

  @override
  String title(Map<String, Object?> args) =>
      tr('Removing MCP: {0}', [args['name'] ?? '']);

  @override
  String detail(Map<String, Object?> args) => '${args['name'] ?? ''}';

  @override
  Future<ToolOutput> execute(
      Map<String, Object?> args, ToolContext context) async {
    final name = _required(args, 'name');
    await hub.remove(name);
    return ToolOutput('Removed "$name".');
  }
}

class _Tools extends _McpTool {
  _Tools(super.hub);

  @override
  RuleKey? get rule => null;

  @override
  ToolSpec get spec => ToolSpec(
        name: 'mcp_tools',
        description: 'Full descriptions and argument schemas of the tools of '
            'one MCP server.',
        schema: _object({'server': _string}, ['server']),
      );

  @override
  String title(Map<String, Object?> args) =>
      tr('MCP tools: {0}', [args['server'] ?? '']);

  @override
  String detail(Map<String, Object?> args) => '${args['server'] ?? ''}';

  @override
  Future<ToolOutput> execute(
      Map<String, Object?> args, ToolContext context) async {
    final tools = await hub.tools(_required(args, 'server'),
        cancelled: context.cancelled);
    if (tools.isEmpty) return const ToolOutput('The server offers no tools.');
    return ToolOutput([
      for (final t in tools)
        '## ${t.name}\n${t.description.trim()}\n'
            'Arguments: ${jsonEncode(t.schema)}',
    ].join('\n\n'));
  }
}

class _Call extends _McpTool {
  _Call(super.hub);

  static const _maxImages = 4;
  static const _maxImageBytes = 4 * 1024 * 1024;

  @override
  RuleKey get rule => RuleKey.mcpCall;

  @override
  ToolSpec get spec => ToolSpec(
        name: 'mcp_call',
        description: 'Call a tool of an MCP server. See mcp_tools for its '
            'arguments.',
        schema: _object({
          'server': _string,
          'tool': _string,
          'arguments': {'type': 'object'},
        }, [
          'server',
          'tool'
        ]),
      );

  @override
  String title(Map<String, Object?> args) =>
      'MCP ${args['server'] ?? ''}: ${args['tool'] ?? ''}';

  @override
  String detail(Map<String, Object?> args) {
    final a = args['arguments'];
    return '${args['server'] ?? ''} / ${args['tool'] ?? ''}\n'
        '${a == null ? '' : a is String ? a : const JsonEncoder.withIndent('  ').convert(a)}';
  }

  @override
  Future<ToolOutput> execute(
      Map<String, Object?> args, ToolContext context) async {
    return callMcp(hub, _required(args, 'server'), _required(args, 'tool'),
        _map(args, 'arguments'), context);
  }

  static Future<ToolOutput> callMcp(McpHub hub, String server, String tool,
      Map<String, Object?> arguments, ToolContext context) async {
    final result = await hub.call(server, tool, arguments,
        cancelled: context.cancelled);
    final text = <String>[];
    final images = <ChatImage>[];
    var hasText = false;
    for (final item in result['content'] as List? ?? const []) {
      if (item is! Map) continue;
      switch (item['type']) {
        case 'text':
          hasText = true;
          text.add('${item['text']}');
        case 'image':
          final image = images.length < _maxImages ? _image(item) : null;
          if (image != null) {
            images.add(image);
          } else {
            text.add('[${item['mimeType']} image that cannot be shown]');
          }
        case 'resource_link':
          text.add('[resource: ${item['name'] ?? ''} ${item['uri']}]');
        case 'resource':
          final r = item['resource'];
          if (r is! Map) continue;
          hasText |= r['text'] != null;
          text.add(r['text'] != null
              ? '[resource ${r['uri']}]\n${r['text']}'
              : '[binary resource ${r['uri']}, ${r['mimeType'] ?? 'unknown '
                  'type'}]');
        case final type:
          text.add('[$type content that cannot be shown]');
      }
    }
    // Servers repeat structured results as text; add them only when not.
    if (!hasText && result['structuredContent'] != null) {
      text.add(jsonEncode(result['structuredContent']));
    }
    return ToolOutput(
      text.isEmpty && images.isEmpty ? '(no output)' : text.join('\n'),
      images: images,
      isError: result['isError'] == true,
    );
  }

  static ChatImage? _image(Map<Object?, Object?> item) {
    final data = item['data'];
    if (item['mimeType'] != 'image/jpeg' ||
        data is! String ||
        data.length > _maxImageBytes * 4 ~/ 3 + 4) {
      return null;
    }
    try {
      return jpegImage(base64.decode(base64.normalize(data)));
    } on FormatException {
      return null;
    }
  }
}

/// The MCP tools named by [wanted] as tools of their own, for a subagent that
/// gets nothing else: "server" is all tools of a server, "server/tool" is one.
/// Throws [McpException] when something is not there.
Future<List<AgentTool>> passMcpTools(McpHub hub, Iterable<String> wanted,
    {Future<void>? cancelled}) async {
  final out = <String, AgentTool>{};
  for (final entry in wanted.toSet()) {
    final slash = entry.indexOf('/');
    final server = slash < 0 ? entry : entry.substring(0, slash);
    final only = slash < 0 ? null : entry.substring(slash + 1);
    final tools = [
      for (final t in await hub.tools(server, cancelled: cancelled))
        if (only == null || t.name == only) t,
    ];
    if (only != null && tools.isEmpty) {
      throw McpException('The MCP server "$server" has no tool "$only".');
    }
    for (final t in tools) {
      if (out.values.any((o) =>
          o is _Passed && o.server == server && o.tool.name == t.name)) {
        continue;
      }
      var name = 'mcp_${server}_${t.name}'
          .replaceAll(RegExp('[^a-zA-Z0-9_-]'), '_');
      if (name.length > 60) name = name.substring(0, 60);
      final base = name;
      for (var i = 2; out.containsKey(name); i++) {
        name = '${base}_$i';
      }
      out[name] = _Passed(hub, server, t, name);
    }
  }
  return out.values.toList();
}

class _Passed extends _McpTool {
  _Passed(super.hub, this.server, this.tool, this.name);
  final String server, name;
  final McpTool tool;

  @override
  RuleKey get rule => RuleKey.mcpCall;

  @override
  ToolSpec get spec => ToolSpec(
        name: name,
        description: tool.description,
        schema: {...tool.schema, 'type': 'object'},
      );

  @override
  String title(Map<String, Object?> args) => 'MCP $server: ${tool.name}';

  @override
  String detail(Map<String, Object?> args) => '$server / ${tool.name}\n'
      '${const JsonEncoder.withIndent('  ').convert(args)}';

  @override
  Future<ToolOutput> execute(
          Map<String, Object?> args, ToolContext context) =>
      _Call.callMcp(hub, server, tool.name, args, context);
}
