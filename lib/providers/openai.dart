import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/contracts.dart';
import '../core/models.dart';
import '../core/tools.dart';
import '../l10n/l10n.dart';
import 'api.dart';
import 'errors.dart';
import 'sse.dart';

Map<String, String> openAiHeaders(String apiKey) =>
    {if (apiKey.isNotEmpty) 'authorization': 'Bearer $apiKey'};

http.Request openAiChatRequest(
    String baseUrl, String apiKey, ChatRequest request) {
  final uri = Uri.parse('$baseUrl/chat/completions');
  // api.openai.com rejects max_tokens for new models; most compatible servers
  // only know max_tokens.
  final limitKey = const {'api.openai.com', 'api.x.ai'}.contains(uri.host)
      ? 'max_completion_tokens'
      : 'max_tokens';
  return jsonPost(uri, openAiHeaders(apiKey), {
    'model': request.modelId,
    'stream': true,
    'messages': [
      if (request.systemPrompt.isNotEmpty)
        {'role': 'system', 'content': request.systemPrompt},
      ..._messages(request.messages),
    ],
    if (request.tools.isNotEmpty)
      'tools': [
        for (final t in request.tools)
          {
            'type': 'function',
            'function': {
              'name': t.name,
              'description': t.description,
              'parameters': t.schema,
            },
          },
      ],
    // Also understood by vLLM, Ollama, OpenRouter and Venice.
    'reasoning_effort': ?uri.host == 'api.x.ai'
        ? _grokEffort(request.modelId, request.thinking)
        : switch (request.thinking) {
            ThinkingMode.auto => null,
            ThinkingMode.off => 'none',
            ThinkingMode.on => 'medium',
          },
    'temperature': ?request.temperature,
    limitKey: ?request.maxTokens,
  });
}

/// xAI answers 400 to an effort that a model does not know. Only grok-4.3 can
/// stop thinking; for 4.5 and later "low" is the least there is.
String? _grokEffort(String modelId, ThinkingMode thinking) {
  if (thinking == ThinkingMode.auto) return null;
  final on = thinking == ThinkingMode.on;
  if (RegExp(r'^grok-4\.3(?!\d)').hasMatch(modelId)) {
    return on ? 'medium' : 'none';
  }
  if (RegExp(r'^grok-4\.[5-9](?!\d)').hasMatch(modelId)) {
    return on ? 'high' : 'low';
  }
  return null;
}

List<Map<String, Object?>> _messages(List<ChatMessage> history) {
  final out = <Map<String, Object?>>[];
  // A tool message carries text only: the photos of a group of results follow
  // it in a user message of their own.
  final photos = <ChatImage>[];
  void flushPhotos() {
    if (photos.isEmpty) return;
    out.add({
      'role': 'user',
      'content': [
        {'type': 'text', 'text': 'Image from the tool result above.'},
        for (final image in photos) _imagePart(image),
      ],
    });
    photos.clear();
  }

  for (final m in history) {
    if (m.isEmpty) continue;
    if (m.toolResult case final result?) {
      out.add({
        'role': 'tool',
        'tool_call_id': result.callId,
        'content': m.content,
      });
      photos.addAll(m.images);
      continue;
    }
    flushPhotos();
    out.add({
      'role': m.role.name,
      'content':
          m.toolCalls.isNotEmpty && m.content.isEmpty ? null : _content(m),
      if (m.toolCalls.isNotEmpty)
        'tool_calls': [for (final call in m.toolCalls) _toolCall(call)],
      if (m.role == MessageRole.assistant)
        if (m.replay case {'reasoning_content': final String reasoning})
          'reasoning_content': reasoning,
    });
  }
  flushPhotos();
  return out;
}

Map<String, Object?> _toolCall(ToolCall call) => {
      if (call.extra case final Map<Object?, Object?> extra)
        ...extra.cast<String, Object?>(),
      'id': call.id,
      'type': 'function',
      'function': {'name': call.name, 'arguments': call.arguments},
    };

Map<String, Object?> _imagePart(ChatImage image) => {
      'type': 'image_url',
      'image_url': {
        'url': 'data:${ChatImage.mimeType};base64,'
            '${base64.encode(image.bytes)}',
      },
    };

Object _content(ChatMessage m) => m.images.isEmpty
    ? m.content
    : [
        for (final image in m.images) _imagePart(image),
        if (m.content.isNotEmpty) {'type': 'text', 'text': m.content},
      ];

/// A call being put together from the pieces of a stream.
class _Call {
  _Call(this.index);
  final int index;
  var id = '';
  var name = '';
  final arguments = StringBuffer();
  final extra = <String, Object?>{};

  bool get hasWholeArguments {
    try {
      return jsonDecode(arguments.toString()) is Map;
    } on FormatException {
      return false;
    }
  }
}

class OpenAiReplyParser extends ReplyParser {
  OpenAiReplyParser([Set<String>? usedIds]) : _usedIds = usedIds ?? {};

  final Set<String> _usedIds;
  final _calls = <_Call>[];
  final _reasoning = StringBuffer();

  @override
  List<ChatEvent> add(SseEvent event) {
    final data = event.data.trim();
    if (data.isEmpty) return const [];
    if (data == '[DONE]') {
      // Without a finish reason the arguments may be cut short.
      if (_calls.isNotEmpty) throw ProviderException(interruptedMessage);
      done = complete = true;
      return const [];
    }
    if (event.event == 'error') {
      var text = data;
      try {
        text = errorText(jsonDecode(data));
      } on FormatException {
        // Plain text error.
      }
      throw ServerError(text);
    }
    return _read(jsonObject(jsonDecode(data)), 'delta');
  }

  @override
  List<ChatEvent> addMessage(Object? json) {
    final map = jsonObject(json);
    throwIfError(map);
    if (map['choices'] case List(isNotEmpty: true)) {
      final events = [..._read(map, 'message'), ..._takeCalls()];
      done = complete = true;
      return events;
    }
    throw const FormatException('no choices');
  }

  List<ChatEvent> _read(Map<String, Object?> json, String field) {
    throwIfError(json);
    final choices = json['choices'];
    if (choices is! List || choices.isEmpty) return const []; // usage chunk
    final choice = jsonObject(choices.first);
    final events = <ChatEvent>[];
    if (choice[field] case final Map<Object?, Object?> delta) {
      final reasoning =
          nonEmpty(delta['reasoning_content']) ?? nonEmpty(delta['reasoning']);
      if (reasoning != null) events.add(ReasoningDelta(reasoning));
      final content = delta['content'];
      final text = content is List
          ? [
              for (final part in content)
                if (part is Map && part['text'] is String) part['text'] as String,
            ].join()
          : content;
      if (nonEmpty(text) case final text?) events.add(TextDelta(text));
      if (delta['reasoning_content'] case final String piece) {
        _reasoning.write(piece);
      }
      if (delta['tool_calls'] case final List<Object?> calls
          when calls.isNotEmpty) {
        _addCalls(calls, whole: field == 'message');
        complete = false;
      }
    }
    switch (choice['finish_reason']) {
      case 'length':
        complete = true;
        _calls.clear();
        events.add(const TruncatedEvent());
      case 'content_filter':
        throw ProviderException(
            tr('The reply was stopped by the provider’s content filter'));
      case 'error':
        throw ServerError(tr('generation was interrupted'));
      case final String reason:
        // Some servers send an empty reason on every chunk.
        if (reason.isNotEmpty || _calls.isEmpty) {
          complete = true;
          events.addAll(_takeCalls());
        }
    }
    return events;
  }

  void _addCalls(List<Object?> pieces, {required bool whole}) {
    final seen = <_Call>{};
    for (final piece in pieces) {
      if (piece is! Map) throw const FormatException('bad tool call');
      final index = asInt(piece['index']);
      final id = nonEmpty(piece['id']) ?? '';
      final function = piece['function'] is Map
          ? piece['function'] as Map
          : const <Object?, Object?>{};
      final name = nonEmpty(function['name']) ?? '';

      var call = whole ? null : _find(index, id, name);
      // Not every server numbers its calls: tell a new one from a repeat.
      if (call != null && name.isNotEmpty && call.name.isNotEmpty) {
        final another = name != call.name ||
            (id.isNotEmpty && call.id.isNotEmpty && id != call.id) ||
            (index == null &&
                id.isEmpty &&
                (seen.contains(call) || call.hasWholeArguments));
        if (another) call = null;
      }
      if (call == null) {
        final next = _calls.fold(0, (n, c) => c.index >= n ? c.index + 1 : n);
        _calls.add(call = _Call(index ?? next));
      }
      seen.add(call);

      if (call.id.isEmpty) call.id = id;
      if (call.name.isEmpty) call.name = name;
      final arguments = function['arguments'];
      if (arguments is String) call.arguments.write(arguments);
      if (arguments is Map) call.arguments.write(jsonEncode(arguments));
      for (final MapEntry(:key, :value) in piece.entries) {
        if (value != null &&
            !const {'index', 'id', 'type', 'function'}.contains(key)) {
          call.extra['$key'] = value;
        }
      }
    }
  }

  /// The call that a piece continues, if any.
  _Call? _find(int? index, String id, String name) {
    for (final call in _calls.reversed) {
      if (index != null ? call.index == index : id.isEmpty || call.id == id) {
        return call;
      }
    }
    final last = _calls.lastOrNull;
    return index == null && name.isEmpty && last?.id == '' ? last : null;
  }

  List<ChatEvent> _takeCalls() {
    if (_calls.isEmpty) return const [];
    // In index order; calls that share an index keep the order of arrival.
    final ordered = _calls.indexed.toList()
      ..sort((a, b) {
        final byIndex = a.$2.index.compareTo(b.$2.index);
        return byIndex != 0 ? byIndex : a.$1.compareTo(b.$1);
      });
    final events = <ChatEvent>[];
    for (final (_, call) in ordered) {
      if (call.name.isEmpty) throw const FormatException('unnamed tool call');
      final arguments = call.arguments.toString();
      events.add(ToolCallEvent(ToolCall(
        id: uniqueCallId(call.id, _usedIds),
        name: call.name,
        arguments: arguments.trim().isEmpty ? '{}' : arguments,
        extra: call.extra.isEmpty ? null : call.extra,
      )));
    }
    _calls.clear();
    if (_reasoning.isNotEmpty) {
      events.add(ReplayEvent({'reasoning_content': _reasoning.toString()}));
    }
    return events;
  }
}

List<ModelInfo> parseOpenAiModels(Object? json) {
  final list = switch (json) {
    List() => json,
    {'data': final List<Object?> data} => data,
    {'models': final List<Object?> models} => models,
    _ => throw const FormatException('no model list'),
  };
  return sortedModels([
    for (final item in list)
      if (item is Map)
        if (nonEmpty(item['id']) case final id?) _model(id, item),
  ]);
}

/// xAI also lists models for pictures and video, and ones that only its
/// Responses API serves.
List<ModelInfo> parseGrokModels(Object? json) => [
      for (final m in parseOpenAiModels(json))
        if (!m.id.contains(RegExp('imagine|image|video|multi-agent'))) m,
    ];

/// Prem lists audio and image models too, and a model is called by its `model`
/// field.
List<ModelInfo> parsePremModels(Object? json) => parseOpenAiModels([
      if (json case {'data': final List<Object?> data})
        for (final item in data)
          if (item is Map && (item['type'] ?? 'CHAT') == 'CHAT')
            {
              ...item,
              'id': nonEmpty(item['model']) ?? item['id'],
              'confidential_compute': true,
            },
    ]);

ModelInfo _model(String id, Map<Object?, Object?> item) {
  final spec = item['model_spec'] is Map ? item['model_spec'] as Map : const {};
  final caps =
      spec['capabilities'] is Map ? spec['capabilities'] as Map : const {};
  final name = nonEmpty(item['name']) ??
      nonEmpty(item['display_name']) ??
      nonEmpty(spec['name']);
  return ModelInfo(
    id: id,
    displayName: name == id ? null : name,
    contextLength: asInt(item['context_length']) ??
        asInt(item['context_window']) ??
        asInt(item['max_model_len']) ??
        asInt(spec['availableContextTokens']),
    supportsE2ee: caps['supportsE2EE'] == true ||
        item['confidential_compute'] == true,
    supportsTee: caps['supportsTeeAttestation'] == true ||
        item['confidential_compute'] == true,
  );
}
