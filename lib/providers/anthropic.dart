import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../core/contracts.dart';
import '../core/models.dart';
import '../core/tools.dart';
import '../l10n/l10n.dart';
import 'api.dart';
import 'errors.dart';
import 'sse.dart';

const defaultAnthropicMaxTokens = 8192;

Map<String, String> anthropicHeaders(String apiKey) => {
      if (apiKey.isNotEmpty) 'x-api-key': apiKey,
      'anthropic-version': '2023-06-01',
    };

http.Request anthropicChatRequest(
    String baseUrl, String apiKey, ChatRequest request) {
  // Roles must alternate and the first turn must be the user's, which edits
  // and deletions in the history can break.
  final turns = <({String role, List<ChatMessage> messages})>[];
  for (final m in request.messages) {
    if (m.isEmpty) continue;
    // Results of tools travel in the user's turn.
    final role = m.role == MessageRole.assistant ? 'assistant' : 'user';
    // A result whose call was dropped here must go too.
    if (turns.isEmpty && m.role != MessageRole.user) continue;
    if (turns.isNotEmpty && turns.last.role == role) {
      turns.last.messages.add(m);
    } else {
      turns.add((role: role, messages: [m]));
    }
  }
  if (turns.isEmpty) {
    throw ProviderException(tr('There are no messages to send'));
  }
  final maxTokens = request.maxTokens ?? defaultAnthropicMaxTokens;
  final thinking = claudeThinking(request.modelId, request.thinking, maxTokens);
  // Tool blocks are only accepted next to `tools`; without them the past calls
  // are retold as text.
  final hasTools = request.tools.isNotEmpty;
  final uri = Uri.parse('$baseUrl/messages');
  return jsonPost(uri, anthropicHeaders(apiKey), {
    'model': request.modelId,
    'max_tokens': maxTokens,
    'stream': true,
    if (request.systemPrompt.isNotEmpty) 'system': request.systemPrompt,
    if (hasTools)
      'tools': [
        for (final t in request.tools)
          {
            'name': t.name,
            'description': t.description,
            'input_schema': t.schema,
          },
      ],
    // A tool run resends a growing prefix many times. Other Claude-compatible
    // servers may reject the field.
    if (hasTools && uri.host == 'api.anthropic.com')
      'cache_control': {'type': 'ephemeral'},
    ...thinking,
    // Thinking only works with the default temperature.
    if (request.thinking != ThinkingMode.on)
      'temperature': ?request.temperature,
    'messages': [
      for (final t in turns)
        {'role': t.role, 'content': _content(t.role, t.messages, hasTools)},
    ],
  });
}

Object _content(String role, List<ChatMessage> messages, bool hasTools) {
  bool isRaw(ChatMessage m) => hasTools && m.replay is List;
  final plain = messages.every(
      (m) => m.toolCalls.isEmpty && m.toolResult == null && !isRaw(m));
  if (plain && messages.every((m) => m.images.isEmpty)) {
    return messages.map((m) => m.content).join('\n\n');
  }
  // All results have to come before anything else in their turn.
  final results = <Object?>[];
  final blocks = <Object?>[];
  for (final m in messages) {
    if (role == 'assistant' && isRaw(m)) {
      // Signed thinking is only accepted exactly as it arrived.
      blocks.addAll(m.replay! as List);
      continue;
    }
    final images = [for (final image in m.images) _image(image)];
    final text = {'type': 'text', 'text': m.content};
    if (m.toolResult case final result?) {
      final failed = result.status != ToolStatus.ok;
      if (!hasTools) {
        blocks
          ..add({
            'type': 'text',
            'text': '[Tool result (${result.status.name}): ${m.content}]',
          })
          ..addAll(images);
        continue;
      }
      // A failed result may hold text only, so its photos go after the results.
      if (failed) blocks.addAll(images);
      results.add({
        'type': 'tool_result',
        'tool_use_id': _wireName(result.callId),
        'content': !failed && images.isNotEmpty
            ? [if (m.content.isNotEmpty) text, ...images]
            : (failed && m.content.isEmpty ? 'Failed.' : m.content),
        if (failed) 'is_error': true,
      });
      continue;
    }
    blocks
      ..addAll(images)
      ..addAll([if (m.content.isNotEmpty) text]);
    for (final call in m.toolCalls) {
      blocks.add(hasTools
          ? {
              'type': 'tool_use',
              'id': _wireName(call.id),
              'name': _wireName(call.name),
              'input': _input(call.arguments),
            }
          : {
              'type': 'text',
              'text': '[Tool call: ${call.name}(${call.arguments})]',
            });
    }
  }
  return [...results, ...blocks];
}

Map<String, Object?> _image(ChatImage image) => {
      'type': 'image',
      'source': {
        'type': 'base64',
        'media_type': ChatImage.mimeType,
        'data': base64.encode(image.bytes),
      },
    };

/// Ids and names made by other providers may use characters this API rejects.
String _wireName(String value) =>
    value.replaceAll(RegExp('[^a-zA-Z0-9_-]'), '_');

/// The API takes an object. Arguments that are not one were already answered
/// with an error result.
Map<String, Object?> _input(String arguments) {
  try {
    if (jsonDecode(arguments) case final Map<String, Object?> map) return map;
  } on FormatException {
    // Falls through.
  }
  return {};
}

/// The request fields that turn thinking on or off, which differ between
/// Claude generations. Unknown models are treated like the older ones, whose
/// format other Claude-compatible servers copy.
Map<String, Object?> claudeThinking(
    String modelId, ThinkingMode mode, int maxTokens) {
  if (mode == ThinkingMode.auto) return const {};
  final match =
      RegExp(r'claude-(opus|sonnet|haiku|fable|mythos)-(\d+)(?:[-.](\d{1,2})(?!\d))?')
          .firstMatch(modelId);
  final family = match?[1];
  final version = match == null
      ? 0
      : int.parse(match[2]!) * 100 + int.parse(match[3] ?? '0');
  if (mode == ThinkingMode.on) {
    if (version >= 406) {
      // Without `display` the newer models think but send no text.
      return const {
        'thinking': {'type': 'adaptive', 'display': 'summarized'},
      };
    }
    final budget = math.min(4096, maxTokens ~/ 2);
    return budget < 1024
        ? const {}
        : {
            'thinking': {'type': 'enabled', 'budget_tokens': budget},
          };
  }
  if (family == 'sonnet' && version == 505) {
    return const {
      'thinking': {'type': 'between_tools'},
    };
  }
  // These always think; the least they can do is think briefly.
  final always = family == 'fable' ||
      family == 'mythos' ||
      (family != 'haiku' && version >= 505);
  return always
      ? const {
          'output_config': {'effort': 'low'},
        }
      : const {
          'thinking': {'type': 'disabled'},
        };
}

/// A content block of the reply being received.
class _Block {
  _Block(this.data);
  final Map<String, Object?> data;
  final json = StringBuffer();
  var closed = false;

  bool get isCall => data['type'] == 'tool_use';

  String get arguments =>
      json.isNotEmpty ? json.toString() : jsonEncode(data['input'] ?? {});

  void add(Map<String, Object?> delta) {
    void append(String field, Object? piece) {
      if (piece is String) data[field] = '${data[field] ?? ''}$piece';
    }

    switch (delta['type']) {
      case 'text_delta':
        append('text', delta['text']);
      case 'thinking_delta':
        append('thinking', delta['thinking']);
      case 'signature_delta':
        append('signature', delta['signature']);
      case 'input_json_delta':
        if (delta['partial_json'] case final String piece) json.write(piece);
      case 'citations_delta':
        data['citations'] = [
          ...data['citations'] as List? ?? const [],
          delta['citation'],
        ];
    }
  }
}

class AnthropicReplyParser extends ReplyParser {
  AnthropicReplyParser([Set<String>? usedIds]) : _usedIds = usedIds ?? {};

  final Set<String> _usedIds;

  /// By position in the reply.
  final _blocks = <int, _Block>{};
  String? _stop;

  @override
  List<ChatEvent> add(SseEvent event) {
    if (event.data.trim().isEmpty) return const [];
    final json = jsonObject(jsonDecode(event.data));
    final index = asInt(json['index']) ?? 0;
    switch (json['type'] ?? event.event) {
      case 'error':
        throwIfError(json);
        throw ServerError(tr('no description'));
      case 'content_block_start':
        if (json['content_block'] case final Map<Object?, Object?> block) {
          _blocks[index] = _Block({...block.cast<String, Object?>()});
        }
      case 'content_block_delta':
        final delta = jsonObject(json['delta']);
        _blocks[index]?.add(delta);
        return switch (delta['type']) {
          'text_delta' => [
              if (nonEmpty(delta['text']) case final t?) TextDelta(t),
            ],
          'thinking_delta' => [
              if (nonEmpty(delta['thinking']) case final t?) ReasoningDelta(t),
            ],
          _ => const [],
        };
      case 'content_block_stop':
        _blocks[index]?.closed = true;
      case 'message_delta':
        return _stopReason(jsonObject(json['delta'])['stop_reason']);
      case 'message_stop':
        // Calls are held until here: only now is it known that the reply was
        // not cut off.
        final events = _takeCalls();
        done = complete = true;
        return events;
    }
    return const [];
  }

  @override
  List<ChatEvent> addMessage(Object? json) {
    final map = jsonObject(json);
    throwIfError(map);
    final content = map['content'];
    if (content is! List) throw const FormatException('no content');
    for (final (i, block) in content.indexed) {
      _blocks[i] = _Block({...jsonObject(block)})..closed = true;
    }
    final events = <ChatEvent>[
      for (final block in content)
        if (block case {'type': 'thinking', 'thinking': final String t})
          ReasoningDelta(t)
        else if (block case {'type': 'text', 'text': final String t})
          TextDelta(t),
      ..._stopReason(map['stop_reason']),
      ..._takeCalls(),
    ];
    done = complete = true;
    return events;
  }

  List<ChatEvent> _stopReason(Object? reason) {
    if (reason is String) _stop = reason;
    switch (reason) {
      case 'max_tokens' || 'model_context_window_exceeded':
        return const [TruncatedEvent()];
      case 'refusal':
        throw ProviderException(
            tr('The model refused to answer this request (the provider’s '
                'safety rules)'));
      case 'schema_enforcement_failed':
        throw ProviderException(
            tr('The model made an invalid tool call: repeat the request'));
      // With calls to run, the next request carries on by itself.
      case 'pause_turn' when !_blocks.values.any((b) => b.isCall):
        throw ProviderException(
            tr('The server paused the reply before it was finished: repeat '
                'the request'));
    }
    return const [];
  }

  /// The calls of a reply that ended properly, then what has to be sent back
  /// with their results.
  List<ChatEvent> _takeCalls() {
    if (_stop == 'max_tokens' || _stop == 'model_context_window_exceeded') {
      return const [];
    }
    final blocks = [
      for (final i in _blocks.keys.toList()..sort()) _blocks[i]!,
    ];
    if (!blocks.any((b) => b.isCall)) return const [];
    if (_stop == null || blocks.any((b) => b.isCall && !b.closed)) {
      throw ProviderException(interruptedMessage);
    }
    final events = <ChatEvent>[];
    final replay = <Map<String, Object?>>[];
    for (final block in blocks) {
      final data = block.data;
      if (data['type'] == 'text' && nonEmpty(data['text']) == null) continue;
      if (block.isCall) {
        final name = nonEmpty(data['name']);
        if (name == null) throw const FormatException('unnamed tool call');
        final id = uniqueCallId(
            _wireName(nonEmpty(data['id']) ?? ''), _usedIds);
        final arguments = block.arguments;
        events.add(ToolCallEvent(
            ToolCall(id: id, name: name, arguments: arguments)));
        replay.add({...data, 'id': id, 'input': _input(arguments)});
      } else {
        replay.add({
          ...data,
          if (block.json.isNotEmpty) 'input': _input(block.json.toString()),
        });
      }
    }
    return [...events, ReplayEvent(replay)];
  }
}

/// One page of `GET /models`.
({List<ModelInfo> models, String? nextAfterId}) parseAnthropicModels(
    Object? json) {
  final map = jsonObject(json);
  final data = map['data'];
  if (data is! List) throw const FormatException('no model list');
  return (
    models: [
      for (final item in data)
        if (item is Map)
          if (nonEmpty(item['id']) case final id?)
            ModelInfo(
              id: id,
              displayName: nonEmpty(item['display_name']),
              contextLength: asInt(item['max_input_tokens']),
            ),
    ],
    nextAfterId: map['has_more'] == true ? nonEmpty(map['last_id']) : null,
  );
}
