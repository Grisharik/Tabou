import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabou/confidential/gateway.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/core/tools.dart';
import 'package:tabou/providers/providers.dart';

import '../confidential/support.dart';

const _tools = [
  ToolSpec(name: 'n', description: 'd', schema: {'type': 'object'}),
];

ChatMessage _msg(MessageRole role, String content,
        {List<ToolCall> calls = const [], ToolResultInfo? result}) =>
    ChatMessage(
        id: '$role$content',
        conversationId: 'c',
        role: role,
        content: content,
        createdAt: DateTime(2026),
        toolCalls: calls,
        toolResult: result);

final _user = _msg(MessageRole.user, 'go');
final _history = [
  _user,
  _msg(MessageRole.assistant, '',
      calls: const [ToolCall(id: 'a', name: 'n', arguments: '{}')]),
  _msg(MessageRole.tool, 'secret output',
      result: const ToolResultInfo(callId: 'a', status: ToolStatus.ok)),
];

ProviderConfig _provider(ApiKind kind,
        [PrivacyMode privacy = PrivacyMode.standard]) =>
    ProviderConfig(
        id: 'p',
        name: 'p',
        kind: kind,
        baseUrl: 'https://provider.example/v1',
        apiKey: 'sk-test',
        privacy: privacy);

void main() {
  test('a stream that ends inside a call is an error, not a call', () async {
    final halves = {
      ApiKind.openai: 'data: ${jsonEncode({
            'choices': [
              {
                'delta': {
                  'tool_calls': [
                    {
                      'index': 0,
                      'id': 'a',
                      'function': {'name': 'n', 'arguments': '{"x'},
                    }
                  ]
                }
              }
            ]
          })}\n\n',
      ApiKind.anthropic: 'data: ${jsonEncode({
            'type': 'content_block_start',
            'index': 0,
            'content_block': {'type': 'tool_use', 'id': 'a', 'name': 'n'}
          })}\n\n',
    };
    for (final MapEntry(key: kind, value: body) in halves.entries) {
      final service = HttpChatService(
          gateway: DefaultConfidentialGateway(),
          clientFactory: () => MockClient((_) async => http.Response(body, 200,
              headers: {'content-type': 'text/event-stream'})));
      final events = <ChatEvent>[];
      await expectLater(
          service
              .send(_provider(kind),
                  ChatRequest(modelId: 'm', messages: [_user], tools: _tools))
              .forEach(events.add),
          throwsA(isA<ProviderException>()),
          reason: kind.name);
      expect(events, isEmpty);
    }
  });

  group('confidential', () {
    final intel = FakeIntel();
    HttpChatService service(FakeProvider server) => HttpChatService(
        gateway: DefaultConfidentialGateway.forTesting(
            intel.anchors, () => DateTime.utc(2026, 12, 1)),
        clientFactory: () => server);

    test('NEAR E2EE carries tools and results inside the envelope', () async {
      final server = FakeNear(intel);
      await service(server)
          .send(
              _provider(ApiKind.openai, PrivacyMode.nearE2ee),
              ChatRequest(modelId: 'm', messages: _history, tools: _tools))
          .drain<void>();
      expect(server.received!['tools'], hasLength(1));
      expect((server.received!['messages'] as List).last,
          {'role': 'tool', 'tool_call_id': 'a', 'content': 'secret output'});
      final wire = utf8.decode(server.posts.single, allowMalformed: true);
      expect(wire, isNot(contains('secret output')));
      expect(wire, isNot(contains('tools')));
    });

    test('Venice E2EE refuses tools and tool history', () async {
      for (final (messages, tools, text) in [
        ([_user], _tools, 'выключите их'),
        (_history, const <ToolSpec>[], 'начните новый чат'),
      ]) {
        final server = FakeVenice(intel);
        await expectLater(
            service(server)
                .send(_provider(ApiKind.openai, PrivacyMode.veniceE2ee),
                    ChatRequest(modelId: 'm', messages: messages, tools: tools))
                .drain<void>(),
            throwsA(isA<ConfidentialException>()
                .having((e) => e.message, 'message', contains(text))));
        expect(server.posts, isEmpty);
      }
    });
  });
}
