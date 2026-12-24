import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/core/tools.dart';
import 'package:tabou/providers/api.dart';
import 'package:tabou/providers/openai.dart';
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
        {List<ChatImage> images = const []}) =>
    _msg(MessageRole.tool, text,
        result: ToolResultInfo(callId: id, status: ToolStatus.ok),
        images: images);

final _photo =
    ChatImage(bytes: Uint8List.fromList([1, 2, 3]), width: 1, height: 1);

Map<String, Object?> _body(List<ChatMessage> messages,
        [List<ToolSpec> tools = const []]) =>
    jsonDecode(openAiChatRequest('https://x.example/v1', 'k',
            ChatRequest(modelId: 'm', messages: messages, tools: tools))
        .body) as Map<String, Object?>;

String _chunk(Map<String, Object?> delta, [String? finish]) =>
    'data: ${jsonEncode({
          'choices': [
            {'index': 0, 'delta': delta, 'finish_reason': finish}
          ]
        })}\n\n';

Map<String, Object?> _piece({
  int? index,
  String? id,
  String? name,
  Object? args,
  Map<String, Object?> more = const {},
}) =>
    {
      'index': ?index,
      'id': ?id,
      if (id != null) 'type': 'function',
      'function': {'name': ?name, 'arguments': ?args},
      ...more,
    };

String _calls(List<Map<String, Object?>> pieces, [String? finish]) =>
    _chunk({'tool_calls': pieces}, finish);

List<ChatEvent> _parse(String sse, [OpenAiReplyParser? parser]) {
  final p = parser ?? OpenAiReplyParser();
  return [
    for (final event in SseDecoder().add(sse)) ...p.add(event),
  ];
}

List<ToolCall> _parsedCalls(List<ChatEvent> events) =>
    [for (final e in events.whereType<ToolCallEvent>()) e.call];

List<(String, String, String)> _triples(List<ChatEvent> events) =>
    [for (final c in _parsedCalls(events)) (c.id, c.name, c.arguments)];

void main() {
  group('request', () {
    test('without tools the body is unchanged', () {
      final request = openAiChatRequest(
          'https://x.example/v1',
          'k',
          ChatRequest(modelId: 'm', systemPrompt: 's', maxTokens: 5, messages: [
            _msg(MessageRole.user, 'a'),
          ]));
      expect(
          request.body,
          '{"model":"m","stream":true,"messages":[{"role":"system",'
          '"content":"s"},{"role":"user","content":"a"}],"max_tokens":5}');
    });

    test('tools, calls, results, photos and reasoning', () {
      final body = _body([
        _msg(MessageRole.user, 'go'),
        _msg(MessageRole.assistant, '',
            replay: {
              'reasoning_content': 'think'
            },
            calls: const [
              ToolCall(
                  id: 'a',
                  name: 'run_command',
                  arguments: '{"c":1}',
                  extra: {
                    'extra_content': {
                      'google': {'thought_signature': 'sig'}
                    }
                  }),
              ToolCall(id: 'b', name: 'run_command', arguments: '{}'),
            ]),
        _result('a', 'one', images: [_photo]),
        _result('b', 'two'),
        _msg(MessageRole.assistant, 'done'),
      ], _tools);
      expect(body['tools'], [
        {
          'type': 'function',
          'function': {
            'name': 'run_command',
            'description': 'Run a command.',
            'parameters': {'type': 'object'},
          },
        },
      ]);
      expect(body.containsKey('tool_choice'), false);
      expect(body['messages'], [
        {'role': 'user', 'content': 'go'},
        {
          'role': 'assistant',
          'content': null,
          'tool_calls': [
            {
              'extra_content': {
                'google': {'thought_signature': 'sig'}
              },
              'id': 'a',
              'type': 'function',
              'function': {'name': 'run_command', 'arguments': '{"c":1}'},
            },
            {
              'id': 'b',
              'type': 'function',
              'function': {'name': 'run_command', 'arguments': '{}'},
            },
          ],
          'reasoning_content': 'think',
        },
        {'role': 'tool', 'tool_call_id': 'a', 'content': 'one'},
        {'role': 'tool', 'tool_call_id': 'b', 'content': 'two'},
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Image from the tool result above.'},
            {
              'type': 'image_url',
              'image_url': {'url': 'data:image/jpeg;base64,AQID'},
            },
          ],
        },
        {'role': 'assistant', 'content': 'done'},
      ]);
    });

    test('history with tools is sent without `tools`', () {
      final body = _body([
        _msg(MessageRole.user, 'go'),
        _msg(MessageRole.assistant, 'x',
            calls: const [ToolCall(id: 'a', name: 'n', arguments: '{}')]),
        _result('a', 'one', images: [_photo]),
      ]);
      expect(body.containsKey('tools'), false);
      expect([for (final m in body['messages'] as List) (m as Map)['role']],
          ['user', 'assistant', 'tool', 'user']);
    });
  });

  group('stream', () {
    test('parallel calls with split arguments, in index order', () {
      final parser = OpenAiReplyParser();
      final events = _parse(
          '${_chunk({'role': 'assistant', 'reasoning_content': 'hm '})}'
          '${_chunk({'reasoning_content': 'ok'})}'
          '${_calls([_piece(index: 1, id: 'b', name: 'two', args: '')])}'
          '${_calls([_piece(index: 0, id: 'a', name: 'one', args: '{"x"')])}'
          '${_calls([_piece(index: 0, args: ':1}')])}'
          '${_calls([_piece(index: 1, args: '{}')])}'
          '${_chunk({}, 'tool_calls')}'
          'data: [DONE]\n\n',
          parser);
      expect(_triples(events), [('a', 'one', '{"x":1}'), ('b', 'two', '{}')]);
      expect((events.last as ReplayEvent).data, {'reasoning_content': 'hm ok'});
      expect(parser.complete, true);
    });

    test('repeated id and name, and finish_reason stop', () {
      final events = _parse(
          '${_calls([_piece(index: 0, id: 'a', name: 'one', args: '{"x":')])}'
          '${_calls([_piece(index: 0, id: 'a', name: 'one', args: '1}')])}'
          '${_chunk({}, 'stop')}');
      expect(_triples(events), [('a', 'one', '{"x":1}')]);
      expect(events.whereType<ReplayEvent>(), isEmpty);
    });

    test('no index: repeats continue, new ids and names start calls', () {
      final events = _parse(
          '${_calls([_piece(id: 'a', name: 'one', args: '{"x":')])}'
          '${_calls([_piece(name: 'one', args: '1}')])}'
          '${_calls([_piece(id: 'b', name: 'one', args: '{}')])}'
          '${_calls([_piece(name: 'two')])}'
          '${_calls([_piece(args: '{}')], 'tool_calls')}');
      expect(_triples(events), [
        ('a', 'one', '{"x":1}'),
        ('b', 'one', '{}'),
        (_parsedCalls(events).last.id, 'two', '{}'),
      ]);
    });

    test('whole calls with empty ids, no index, extra fields kept', () {
      final events = _parse(
          '${_calls([
                _piece(id: '', name: 'one', args: '{"a":1}', more: {
                  'extra_content': {'s': 'sig'}
                }),
                _piece(id: '', name: 'one', args: '{"a":2}'),
              ])}'
          '${_calls([_piece(id: '', name: 'one', args: '')], 'tool_calls')}');
      final calls = _parsedCalls(events);
      expect([for (final c in calls) c.arguments],
          ['{"a":1}', '{"a":2}', '{}']);
      expect(calls.map((c) => c.id).toSet(), hasLength(3));
      expect(calls.every((c) => c.id.startsWith('call_')), true);
      expect(calls.first.extra, {
        'extra_content': {'s': 'sig'}
      });
      expect(calls.last.extra, isNull);
    });

    test('an id already used in the chat is replaced', () {
      final ids = callIds([
        _msg(MessageRole.assistant, '',
            calls: const [ToolCall(id: 'call_0', name: 'n', arguments: '{}')]),
      ]);
      final events = _parse(
          _calls([_piece(index: 0, id: 'call_0', name: 'n')], 'tool_calls'),
          OpenAiReplyParser(ids));
      expect(_parsedCalls(events).single.id, isNot('call_0'));
    });

    test('length: truncated and no calls', () {
      final events = _parse(
          '${_calls([_piece(index: 0, id: 'a', name: 'one', args: '{"x')])}'
          '${_chunk({}, 'length')}data: [DONE]\n\n');
      expect(events.single, isA<TruncatedEvent>());
    });

    test('a cut reply never yields a call', () {
      final half =
          _calls([_piece(index: 0, id: 'a', name: 'one', args: '{"x')]);
      final parser = OpenAiReplyParser();
      expect(_parse(half, parser), isEmpty);
      expect(parser.complete, false);
      expect(() => _parse('${half}data: [DONE]\n\n'),
          throwsA(isA<ProviderException>()));
      // An empty finish reason is not an end.
      final empty = OpenAiReplyParser();
      expect(
          _parse(
              _calls([_piece(index: 0, id: 'a', name: 'one', args: '{')], ''),
              empty),
          isEmpty);
      expect(empty.complete, false);
    });

    test('a reply without streaming', () {
      Map<String, Object?> reply(String? finish) => {
            'choices': [
              {
                'message': {
                  'content': null,
                  'reasoning_content': 'r',
                  'tool_calls': [
                    _piece(id: 'a', name: 'one', args: '{}'),
                    _piece(id: 'b', name: 'one', args: ''),
                  ],
                },
                'finish_reason': finish,
              },
            ],
          };
      for (final finish in ['tool_calls', null]) {
        final events = OpenAiReplyParser().addMessage(reply(finish));
        expect(_triples(events), [('a', 'one', '{}'), ('b', 'one', '{}')]);
        expect(events.whereType<ReplayEvent>(), hasLength(1));
      }
      expect(
          OpenAiReplyParser()
              .addMessage(reply('length'))
              .whereType<ToolCallEvent>(),
          isEmpty);
    });

    test('reasoning under another name is not replayed', () {
      final events = _parse('${_chunk({'reasoning': 'r'})}'
          '${_calls([_piece(index: 0, id: 'a', name: 'n')], 'tool_calls')}');
      expect(events.whereType<ReplayEvent>(), isEmpty);
    });
  });
}
