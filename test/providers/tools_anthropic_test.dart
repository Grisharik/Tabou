import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/core/tools.dart';
import 'package:tabou/providers/anthropic.dart';
import 'package:tabou/providers/sse.dart';

const _tools = [
  ToolSpec(
      name: 'run_command',
      description: 'Run a command.',
      schema: {'type': 'object'}),
];

ChatMessage _msg(MessageRole role, String content,
        {List<ToolCall> calls = const [],
        ToolResultInfo? result,
        List<ChatImage> images = const [],
        Object? replay}) =>
    ChatMessage(
        id: '$role$content',
        conversationId: 'c',
        role: role,
        content: content,
        createdAt: DateTime(2026),
        toolCalls: calls,
        toolResult: result,
        images: images,
        replay: replay);

ChatMessage _result(String id, String text,
        {ToolStatus status = ToolStatus.ok,
        List<ChatImage> images = const []}) =>
    _msg(MessageRole.tool, text,
        result: ToolResultInfo(callId: id, status: status), images: images);

final _photo =
    ChatImage(bytes: Uint8List.fromList([1, 2, 3]), width: 1, height: 1);

const _image = {
  'type': 'image',
  'source': {'type': 'base64', 'media_type': 'image/jpeg', 'data': 'AQID'},
};

Map<String, Object?> _text(String text) => {'type': 'text', 'text': text};

Map<String, Object?> _body(List<ChatMessage> messages,
        {List<ToolSpec> tools = _tools,
        String base = 'https://x.example/v1'}) =>
    jsonDecode(anthropicChatRequest(base, 'k',
            ChatRequest(modelId: 'm', messages: messages, tools: tools))
        .body) as Map<String, Object?>;

String _event(String type, [Map<String, Object?> more = const {}]) =>
    'event: $type\ndata: ${jsonEncode({'type': type, ...more})}\n\n';

String _start(int i, Map<String, Object?> block) =>
    _event('content_block_start', {'index': i, 'content_block': block});

String _delta(int i, String type, String field, String value) =>
    _event('content_block_delta', {
      'index': i,
      'delta': {'type': type, field: value}
    });

String _stop(int i) => _event('content_block_stop', {'index': i});

String _end(String reason) =>
    '${_event('message_delta', {
          'delta': {'stop_reason': reason}
        })}${_event('message_stop')}';

String _toolUse(int i, String id, String name, List<String> json) =>
    '${_start(i, {
          'type': 'tool_use',
          'id': id,
          'name': name,
          'input': <String, Object?>{}
        })}'
    '${[for (final j in json) _delta(i, 'input_json_delta', 'partial_json', j)].join()}'
    '${_stop(i)}';

List<ChatEvent> _parse(String sse, [AnthropicReplyParser? parser]) {
  final p = parser ?? AnthropicReplyParser();
  return [
    for (final event in SseDecoder().add(sse)) ...p.add(event),
  ];
}

List<(String, String, String)> _triples(List<ChatEvent> events) => [
      for (final e in events.whereType<ToolCallEvent>())
        (e.call.id, e.call.name, e.call.arguments)
    ];

/// Thinking, redacted thinking, an empty and a real text block, a server tool
/// block and two calls.
final _reply = '${_event('message_start')}'
    '${_start(0, {'type': 'thinking', 'thinking': '', 'signature': ''})}'
    '${_delta(0, 'signature_delta', 'signature', 'sig==')}'
    '${_stop(0)}'
    '${_start(1, {'type': 'redacted_thinking', 'data': 'zzz'})}${_stop(1)}'
    '${_start(2, {'type': 'text', 'text': ''})}${_stop(2)}'
    '${_start(3, {'type': 'text', 'text': ''})}'
    '${_delta(3, 'text_delta', 'text', 'Смотрю')}${_stop(3)}'
    '${_start(4, {
          'type': 'server_tool_use',
          'id': 's',
          'name': 'web_search',
          'input': <String, Object?>{}
        })}'
    '${_delta(4, 'input_json_delta', 'partial_json', '{"q":1}')}'
    '${_delta(4, 'something_new_delta', 'x', 'y')}${_stop(4)}'
    '${_toolUse(5, 'toolu_1', 'run_command', ['{"comm', 'and":"ls"}'])}'
    '${_toolUse(6, 'toolu_2', 'run_command', [])}';

const _replayed = [
  {'type': 'thinking', 'thinking': '', 'signature': 'sig=='},
  {'type': 'redacted_thinking', 'data': 'zzz'},
  {'type': 'text', 'text': 'Смотрю'},
  {
    'type': 'server_tool_use',
    'id': 's',
    'name': 'web_search',
    'input': {'q': 1}
  },
  {
    'type': 'tool_use',
    'id': 'toolu_1',
    'name': 'run_command',
    'input': {'command': 'ls'}
  },
  {
    'type': 'tool_use',
    'id': 'toolu_2',
    'name': 'run_command',
    'input': <String, Object?>{}
  },
];

void main() {
  group('request', () {
    test('without tools the body is unchanged', () {
      final request = anthropicChatRequest(
          'https://api.anthropic.com/v1',
          'k',
          ChatRequest(modelId: 'm', systemPrompt: 's', messages: [
            _msg(MessageRole.user, 'a'),
            _msg(MessageRole.user, 'b'),
          ]));
      expect(
          request.body,
          '{"model":"m","max_tokens":8192,"stream":true,"system":"s",'
          '"messages":[{"role":"user","content":"a\\n\\nb"}]}');
    });

    test('automatic caching only with tools on api.anthropic.com', () {
      final messages = [_msg(MessageRole.user, 'a')];
      const home = 'https://api.anthropic.com/v1';
      expect(_body(messages, base: home)['cache_control'],
          {'type': 'ephemeral'});
      expect(_body(messages).containsKey('cache_control'), false);
      expect(
          _body(messages, base: home, tools: const [])
              .containsKey('cache_control'),
          false);
    });

    test('calls and results, merged with the following user message', () {
      final body = _body([
        _msg(MessageRole.user, 'go'),
        _msg(MessageRole.assistant, 'x', calls: const [
          ToolCall(id: 'a', name: 'run_command', arguments: '{"c":1}'),
          ToolCall(id: 'f.g:0', name: 'run_command', arguments: 'broken'),
          ToolCall(id: 'c', name: 'run_command', arguments: '{}'),
        ]),
        _result('a', 'shot', images: [_photo]),
        _result('f.g:0', '', status: ToolStatus.denied, images: [_photo]),
        _result('c', 'no', status: ToolStatus.stopped),
        _msg(MessageRole.user, 'next'),
      ]);
      expect(body['tools'], [
        {
          'name': 'run_command',
          'description': 'Run a command.',
          'input_schema': {'type': 'object'},
        },
      ]);
      expect(body.containsKey('tool_choice'), false);
      Map<String, Object?> use(String id, Map<String, Object?> input) =>
          {'type': 'tool_use', 'id': id, 'name': 'run_command', 'input': input};
      expect(body['messages'], [
        {'role': 'user', 'content': 'go'},
        {
          'role': 'assistant',
          'content': [
            _text('x'),
            use('a', {'c': 1}),
            use('f_g_0', {}),
            use('c', {}),
          ],
        },
        {
          'role': 'user',
          'content': [
            {
              'type': 'tool_result',
              'tool_use_id': 'a',
              'content': [_text('shot'), _image],
            },
            {
              'type': 'tool_result',
              'tool_use_id': 'f_g_0',
              'content': 'Failed.',
              'is_error': true,
            },
            {
              'type': 'tool_result',
              'tool_use_id': 'c',
              'content': 'no',
              'is_error': true,
            },
            _image,
            _text('next'),
          ],
        },
      ]);
    });

    test('history with tools is retold as text without `tools`', () {
      final body = _body(tools: const [], [
        _msg(MessageRole.user, 'go'),
        _msg(MessageRole.assistant, '',
            replay: _replayed,
            calls: const [ToolCall(id: 'a', name: 'n', arguments: '{}')]),
        _result('a', 'one', images: [_photo]),
      ]);
      expect(body.containsKey('tools'), false);
      expect(body['messages'], [
        {'role': 'user', 'content': 'go'},
        {
          'role': 'assistant',
          'content': [_text('[Tool call: n({})]')],
        },
        {
          'role': 'user',
          'content': [_text('[Tool result (ok): one]'), _image],
        },
      ]);
    });

    test('a history that starts inside a tool run drops the orphans', () {
      final body = _body([
        _msg(MessageRole.assistant, '',
            calls: const [ToolCall(id: 'a', name: 'n', arguments: '{}')]),
        _result('a', 'one'),
        _msg(MessageRole.user, 'hi'),
      ]);
      expect(body['messages'], [
        {'role': 'user', 'content': 'hi'},
      ]);
    });
  });

  group('stream', () {
    test('calls and the blocks to send back', () {
      final parser = AnthropicReplyParser();
      // Nothing is released before the reply is known to be whole.
      final before = _parse('$_reply${_event('message_delta', {
            'delta': {'stop_reason': 'tool_use'}
          })}', parser);
      expect(before.whereType<ToolCallEvent>(), isEmpty);
      final events = _parse(_event('message_stop'), parser);
      expect(_triples(events), [
        ('toolu_1', 'run_command', '{"command":"ls"}'),
        ('toolu_2', 'run_command', '{}'),
      ]);
      expect((events.last as ReplayEvent).data, _replayed);
      expect(parser.complete, true);
    });

    test('signed thinking goes back exactly as it came', () {
      final events = _parse('$_reply${_end('tool_use')}');
      final replay = events.whereType<ReplayEvent>().single.data;
      final body = _body([
        _msg(MessageRole.user, 'go'),
        _msg(MessageRole.assistant, 'Смотрю', replay: replay, calls: [
          for (final e in events.whereType<ToolCallEvent>()) e.call,
        ]),
        _result('toolu_1', 'one'),
        _result('toolu_2', 'two'),
      ]);
      final messages = body['messages'] as List;
      expect((messages[1] as Map)['content'], _replayed);
      expect((messages[2] as Map)['content'], hasLength(2));
    });

    test('max_tokens: truncated, no calls', () {
      final events = _parse('${_start(0, {
            'type': 'tool_use',
            'id': 'a',
            'name': 'n',
            'input': <String, Object?>{}
          })}'
          '${_delta(0, 'input_json_delta', 'partial_json', '{"x')}'
          '${_end('max_tokens')}');
      expect(events.single, isA<TruncatedEvent>());
    });

    test('a call without its end is an error', () {
      final open = _start(0,
          {'type': 'tool_use', 'id': 'a', 'name': 'n', 'input': <String, Object?>{}});
      expect(() => _parse('$open${_end('tool_use')}'),
          throwsA(isA<ProviderException>()));
      expect(
          () => _parse(
              '${_toolUse(0, 'a', 'n', [])}${_event('message_stop')}'),
          throwsA(isA<ProviderException>()));
    });

    test('pause_turn and schema_enforcement_failed', () {
      expect(
          () => _parse(_end('pause_turn')), throwsA(isA<ProviderException>()));
      expect(
          _parse('${_toolUse(0, 'a', 'n', [])}${_end('pause_turn')}')
              .whereType<ToolCallEvent>(),
          hasLength(1));
      final parser = AnthropicReplyParser();
      expect(_parse(_toolUse(0, 'a', 'n', []), parser), isEmpty);
      expect(
          () => _parse(_end('schema_enforcement_failed'), parser),
          throwsA(isA<ProviderException>().having(
              (e) => e.message, 'message', contains('повторите запрос'))));
    });

    test('a reply without tools has no replay', () {
      final events = _parse('${_start(0, {'type': 'text', 'text': ''})}'
          '${_delta(0, 'text_delta', 'text', 'ok')}${_stop(0)}'
          '${_end('end_turn')}');
      expect(events.single, isA<TextDelta>());
    });

    test('a reply without streaming', () {
      Map<String, Object?> reply(String reason) => {
            'content': [
              {'type': 'thinking', 'thinking': 't', 'signature': 's'},
              _text(''),
              {
                'type': 'tool_use',
                'id': 'a',
                'name': 'n',
                'input': {'x': 1}
              },
            ],
            'stop_reason': reason,
          };
      final events = AnthropicReplyParser().addMessage(reply('tool_use'));
      expect(_triples(events), [('a', 'n', '{"x":1}')]);
      expect((events.last as ReplayEvent).data, [
        {'type': 'thinking', 'thinking': 't', 'signature': 's'},
        {
          'type': 'tool_use',
          'id': 'a',
          'name': 'n',
          'input': {'x': 1}
        },
      ]);
      expect(
          AnthropicReplyParser()
              .addMessage(reply('max_tokens'))
              .whereType<ToolCallEvent>(),
          isEmpty);
    });
  });
}
