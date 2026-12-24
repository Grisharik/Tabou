import 'package:flutter/foundation.dart';

import 'models.dart';

/// What the user can switch on for a chat.
enum ToolGroup {
  /// Commands, files and MCP servers in the Ubuntu environment.
  sandbox,
  browser,
}

/// Kinds of action the user sets rules for.
enum RuleKey { command, file, openSite, pageAction, mcpCall, mcpSetup }

enum RuleChoice { allow, ask, deny }

/// A tool as the model sees it.
@immutable
class ToolSpec {
  const ToolSpec(
      {required this.name, required this.description, required this.schema});

  /// `[a-zA-Z0-9_-]+`, at most 64 characters.
  final String name;
  final String description;

  /// JSON Schema of the arguments; always an object.
  final Map<String, Object?> schema;
}

/// A tool call made by the model.
@immutable
class ToolCall {
  const ToolCall(
      {required this.id,
      required this.name,
      required this.arguments,
      this.extra});
  final String id;
  final String name;

  /// The raw JSON text, exactly as the model wrote it.
  final String arguments;

  /// Provider fields that must be sent back unchanged. Not stored.
  final Object? extra;

  Map<String, Object?> toJson() =>
      {'id': id, 'name': name, 'arguments': arguments};

  factory ToolCall.fromJson(Map<String, Object?> j) => ToolCall(
        id: j['id']! as String,
        name: j['name']! as String,
        arguments: j['arguments']! as String,
      );
}

enum ToolStatus { ok, error, denied, stopped }

/// Marks a message as the result of a [ToolCall]. Its text and photos are the
/// message's own.
@immutable
class ToolResultInfo {
  const ToolResultInfo({required this.callId, required this.status});
  final String callId;
  final ToolStatus status;

  Map<String, Object?> toJson() => {'callId': callId, 'status': status.name};

  factory ToolResultInfo.fromJson(Map<String, Object?> j) => ToolResultInfo(
        callId: j['callId']! as String,
        status: ToolStatus.values.byName(j['status']! as String),
      );
}

@immutable
class ToolOutput {
  const ToolOutput(this.text,
      {this.images = const [], this.files = const [], this.isError = false});
  const ToolOutput.error(this.text)
      : images = const [],
        files = const [],
        isError = true;
  final String text;

  /// Shown to the model.
  final List<ChatImage> images;

  /// Shown to the user in the chat.
  final List<(ChatFile, Uint8List)> files;
  final bool isError;
}

/// An MCP server that runs inside the environment and talks over stdio.
@immutable
class McpServerConfig {
  const McpServerConfig({
    required this.name,
    required this.command,
    this.env = const {},
    this.enabled = true,
  });

  /// Unique; `[A-Za-z0-9_-]+`.
  final String name;

  /// A shell command line, run by bash.
  final String command;
  final Map<String, String> env;
  final bool enabled;

  McpServerConfig copyWith(
          {String? command, Map<String, String>? env, bool? enabled}) =>
      McpServerConfig(
        name: name,
        command: command ?? this.command,
        env: env ?? this.env,
        enabled: enabled ?? this.enabled,
      );

  Map<String, Object?> toJson() =>
      {'name': name, 'command': command, 'env': env, 'enabled': enabled};

  factory McpServerConfig.fromJson(Map<String, Object?> j) => McpServerConfig(
        name: j['name']! as String,
        command: j['command']! as String,
        env: (j['env'] as Map? ?? const {}).cast<String, String>(),
        enabled: j['enabled'] as bool? ?? true,
      );
}

@immutable
class AgentSettings {
  const AgentSettings({
    this.rules = const {},
    this.instructions = '',
    this.mcpServers = const [],
    this.keepBrowserData = false,
    this.lastTools = const {},
    this.persona = '',
    this.askedBackground = false,
  });
  final Map<RuleKey, RuleChoice> rules;

  /// The user's own rules for the model, added to the system prompt whenever
  /// tools are on.
  final String instructions;
  final List<McpServerConfig> mcpServers;

  /// Keep cookies and site data when the app locks or closes.
  final bool keepBrowserData;

  /// Preselected in new chats.
  final Set<ToolGroup> lastTools;

  /// The personality given to new orchestrator chats.
  final String persona;

  /// The user has been asked once to let the app work in the background.
  final bool askedBackground;

  RuleChoice rule(RuleKey key) => rules[key] ?? RuleChoice.ask;

  AgentSettings copyWith({
    Map<RuleKey, RuleChoice>? rules,
    String? instructions,
    List<McpServerConfig>? mcpServers,
    bool? keepBrowserData,
    Set<ToolGroup>? lastTools,
    String? persona,
    bool? askedBackground,
  }) =>
      AgentSettings(
        rules: rules ?? this.rules,
        instructions: instructions ?? this.instructions,
        mcpServers: mcpServers ?? this.mcpServers,
        keepBrowserData: keepBrowserData ?? this.keepBrowserData,
        lastTools: lastTools ?? this.lastTools,
        persona: persona ?? this.persona,
        askedBackground: askedBackground ?? this.askedBackground,
      );

  Map<String, Object?> toJson() => {
        'rules': {for (final e in rules.entries) e.key.name: e.value.name},
        'instructions': instructions,
        'mcpServers': [for (final s in mcpServers) s.toJson()],
        'keepBrowserData': keepBrowserData,
        'lastTools': [for (final t in lastTools) t.name],
        'persona': persona,
        'askedBackground': askedBackground,
      };

  factory AgentSettings.fromJson(Map<String, Object?> j) => AgentSettings(
        rules: {
          for (final e in (j['rules'] as Map? ?? const {}).entries)
            RuleKey.values.byName(e.key as String):
                RuleChoice.values.byName(e.value as String),
        },
        instructions: j['instructions'] as String? ?? '',
        mcpServers: [
          for (final s in (j['mcpServers'] as List? ?? const []))
            McpServerConfig.fromJson((s as Map).cast<String, Object?>()),
        ],
        keepBrowserData: j['keepBrowserData'] as bool? ?? false,
        lastTools: {
          for (final t in (j['lastTools'] as List? ?? const []))
            ToolGroup.values.byName(t as String),
        },
        persona: j['persona'] as String? ?? '',
        askedBackground: j['askedBackground'] as bool? ?? false,
      );
}

/// Makes the history valid for every API: each call is followed at once by its
/// result, and no result stands alone. Edits, deletions and stopped runs can
/// break both.
List<ChatMessage> pairToolMessages(List<ChatMessage> messages) {
  final results = {
    for (final m in messages)
      if (m.toolResult case final r?) r.callId: m,
  };
  return [
    for (final m in messages)
      if (m.toolResult == null) ...[
        m,
        for (final call in m.toolCalls)
          results[call.id] ??
              ChatMessage(
                id: '${m.id}/${call.id}',
                conversationId: m.conversationId,
                role: MessageRole.tool,
                content: 'Not run: the user stopped this.',
                createdAt: m.createdAt,
                toolResult: ToolResultInfo(
                    callId: call.id, status: ToolStatus.stopped),
              ),
      ],
  ];
}
