import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/providers/anthropic.dart' show claudeThinking;
import 'package:tabou/providers/providers.dart';

const _key = 'sk-secret-123456';

class _Gateway implements ConfidentialGateway {
  _Gateway({this.report = true, this.ok = true});
  final bool report;
  final bool ok;
  var wraps = 0;

  AttestationReport _report(PrivacyMode mode, String model) =>
      AttestationReport(
        mode: mode,
        modelId: model,
        checks: [
          AttestationCheck('t', ok ? CheckStatus.passed : CheckStatus.failed),
        ],
        verifiedAt: DateTime(2026),
      );

  @override
  http.Client wrap(ProviderConfig provider, http.Client inner,
      {required void Function(AttestationReport) onAttestation}) {
    wraps++;
    return _Wrapped(inner, () {
      if (report) onAttestation(_report(provider.privacy, 'm'));
    });
  }

  @override
  Future<AttestationReport> verify(
          ProviderConfig provider, String modelId, http.Client inner) async =>
      _report(provider.privacy, modelId);
}

class _Wrapped extends http.BaseClient {
  _Wrapped(this.inner, this.attest);
  final http.Client inner;
  final void Function() attest;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    attest();
    return inner.send(request);
  }
}

typedef _Handler = FutureOr<void> Function(HttpRequest request, String body);

Future<String> _serve(_Handler handler) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((request) async {
    final body = await utf8.decodeStream(request);
    await handler(request, body);
  });
  return 'http://127.0.0.1:${server.port}/v1';
}

Future<void> _reply(HttpRequest r, String body,
    {int status = 200,
    String type = 'text/event-stream; charset=utf-8',
    int chunk = 0}) async {
  r.response
    ..statusCode = status
    ..bufferOutput = false
    ..headers.set('content-type', type);
  final bytes = utf8.encode(body);
  if (chunk == 0) {
    r.response.add(bytes);
  } else {
    for (var i = 0; i < bytes.length; i += chunk) {
      r.response.add(bytes.sublist(i, (i + chunk).clamp(0, bytes.length)));
      await r.response.flush();
    }
  }
  await r.response.close();
}

String _data(Object json) => 'data: ${jsonEncode(json)}\n\n';

String _delta(Map<String, Object?> delta, [String? finish]) => _data({
      'choices': [
        {'delta': delta, 'finish_reason': finish}
      ]
    });

ProviderConfig _provider(String url,
        {ApiKind kind = ApiKind.openai,
        String key = _key,
        PrivacyMode privacy = PrivacyMode.standard}) =>
    ProviderConfig(
        id: 'p',
        name: 'p',
        kind: kind,
        baseUrl: url,
        apiKey: key,
        privacy: privacy);

ChatMessage _msg(MessageRole role, String text) => ChatMessage(
    id: text,
    conversationId: 'c',
    role: role,
    content: text,
    createdAt: DateTime(2026));

final _request = ChatRequest(
    modelId: 'm', messages: [_msg(MessageRole.user, 'Привет')]);

final _withPhoto = [
  ChatMessage(
      id: '1',
      conversationId: 'c',
      role: MessageRole.user,
      content: 'Что тут?',
      createdAt: DateTime(2026),
      images: [
        ChatImage(bytes: Uint8List.fromList([1, 2, 3]), width: 1, height: 1),
      ]),
];

HttpChatService _service([ConfidentialGateway? gateway]) =>
    HttpChatService(gateway: gateway ?? _Gateway());

String _describe(ChatEvent e) => switch (e) {
      TextDelta(:final text) => 'T:$text',
      ReasoningDelta(:final text) => 'R:$text',
      TruncatedEvent() => 'truncated',
      AttestationEvent() => 'attestation',
      ToolCallEvent(:final call) => 'C:${call.name}(${call.arguments})',
      ReplayEvent() => 'replay',
    };

/// Events followed by the error message, if the stream failed.
Future<List<String>> _run(ProviderConfig p,
    {ChatRequest? request, ConfidentialGateway? gateway}) async {
  final out = <String>[];
  try {
    await for (final e in _service(gateway).send(p, request ?? _request)) {
      out.add(_describe(e));
    }
  } on ProviderException catch (e) {
    expect(e.message, isNot(contains(_key)));
    out.add('E:${e.message}');
  }
  return out;
}

void main() {
  group('OpenAI', () {
    test('streams text and reasoning split at any byte', () async {
      late HttpRequest seen;
      late Map<String, Object?> sent;
      final url = await _serve((r, body) {
        seen = r;
        sent = jsonDecode(body) as Map<String, Object?>;
        return _reply(
            r,
            ': keep-alive\n\n${_delta({'reasoning_content': 'дума'})}'
            '${_delta({'content': 'Привет '})}'
            '${_delta({
                  'content': [
                    {'type': 'text', 'text': '👋'}
                  ]
                })}'
            '${_delta({}, 'length')}data: [DONE]\n\n',
            chunk: 3);
      });
      final events = await _run(_provider(url),
          request: ChatRequest(
              modelId: 'm',
              systemPrompt: 'sys',
              maxTokens: 5,
              messages: _request.messages));
      expect(events, ['R:дума', 'T:Привет ', 'T:👋', 'truncated']);
      expect(seen.uri.path, '/v1/chat/completions');
      expect(seen.headers.value('authorization'), 'Bearer $_key');
      expect(seen.headers.value('user-agent'), 'Mozilla/5.0');
      expect(sent['stream'], true);
      expect(sent['max_tokens'], 5);
      expect(sent.containsKey('temperature'), false);
      expect((sent['messages'] as List).first,
          {'role': 'system', 'content': 'sys'});
    });

    test('photos and the thinking switch', () async {
      late Map<String, dynamic> sent;
      final url = await _serve((r, body) {
        sent = jsonDecode(body) as Map<String, dynamic>;
        return _reply(r, '${_delta({'content': 'a'}, 'stop')}data: [DONE]');
      });
      for (final (mode, effort) in [
        (ThinkingMode.auto, null),
        (ThinkingMode.off, 'none'),
        (ThinkingMode.on, 'medium'),
      ]) {
        await _run(_provider(url),
            request: ChatRequest(
                modelId: 'm', messages: _withPhoto, thinking: mode));
        expect(sent['reasoning_effort'], effort);
        expect(sent.containsKey('reasoning_effort'), effort != null);
      }
      expect((sent['messages'] as List).single['content'], [
        {
          'type': 'image_url',
          'image_url': {'url': 'data:image/jpeg;base64,AQID'},
        },
        {'type': 'text', 'text': 'Что тут?'},
      ]);
    });

    test('no key means no Authorization header', () async {
      String? auth = 'unset';
      final url = await _serve((r, _) {
        auth = r.headers.value('authorization');
        return _reply(r, '${_delta({'content': 'a'}, 'stop')}data: [DONE]');
      });
      expect(await _run(_provider(url, key: '')), ['T:a']);
      expect(auth, isNull);
    });

    test('a JSON reply is parsed whole', () async {
      final url = await _serve((r, _) => _reply(
          r,
          jsonEncode({
            'choices': [
              {
                'message': {'content': 'ok'},
                'finish_reason': 'stop'
              }
            ]
          }),
          type: 'application/json'));
      expect(await _run(_provider(url)), ['T:ok']);
    });

    test('a stream without an end is an error', () async {
      final url =
          await _serve((r, _) => _reply(r, _delta({'content': 'half'})));
      final events = await _run(_provider(url));
      expect(events.first, 'T:half');
      expect(events.last, contains('прервано'));
    });

    test('a half-written event is an interruption', () async {
      final url = await _serve((r, _) => _reply(r, 'data: {"choi'));
      expect((await _run(_provider(url))).single, contains('прервано'));
    });

    test('a connection dropped mid-stream is an error', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((s) {
        s.listen((_) async {
          final chunk = _delta({'content': 'a'});
          s.write('HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\n'
              'transfer-encoding: chunked\r\n\r\n'
              '${utf8.encode(chunk).length.toRadixString(16)}\r\n$chunk\r\n');
          await s.flush();
          s.destroy();
        });
      });
      final events =
          await _run(_provider('http://127.0.0.1:${server.port}/v1'));
      expect(events.last, startsWith('E:'));
    });

    test('a mid-stream error object surfaces, redacted', () async {
      final url = await _serve((r, _) => _reply(
          r,
          '${_delta({'content': 'a'})}${_data({
                'error': {'message': 'boom $_key'}
              })}'));
      expect(await _run(_provider(url)),
          ['T:a', 'E:Ошибка провайдера: boom ***']);
    });

    test('HTTP errors are mapped, trimmed and redacted', () async {
      final url = await _serve((r, _) => _reply(
          r,
          jsonEncode({
            'error': {'message': 'Bad key $_key ${'x' * 500}'}
          }),
          status: 401,
          type: 'application/json'));
      final error = (await _run(_provider(url))).single;
      expect(error, contains('ключ'));
      expect(error, contains('***'));
      expect(error.length, lessThan(400));
    });

    test('redirects are not followed', () async {
      var followed = false;
      final other = await _serve((r, _) {
        followed = true;
        return _reply(r, '');
      });
      final url = await _serve((r, _) async {
        r.response.statusCode = 307;
        r.response.headers.set('location', '$other/chat/completions');
        await r.response.close();
      });
      expect((await _run(_provider(url))).single, contains('перенаправляет'));
      await expectLater(_service().fetchModels(_provider(url)),
          throwsA(isA<ProviderException>()));
      expect(followed, false);
    });

    test('unsafe URL and bad key are refused before sending', () async {
      expect((await _run(_provider('http://example.com/v1'))).single,
          contains('https'));
      final error =
          (await _run(_provider('https://example.invalid', key: 'ключ')))
              .single;
      expect(error, contains('недопустимые'));
    });

    test('silence hits the idle timeout', () async {
      final url = await _serve((r, _) {});
      final service = HttpChatService(
          gateway: _Gateway(), idleTimeout: const Duration(milliseconds: 200));
      await expectLater(
          service.send(_provider(url), _request),
          emitsError(isA<ProviderException>()
              .having((e) => e.message, 'message', contains('время'))));
    });

    test('unreachable server', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = server.port;
      await server.close();
      expect((await _run(_provider('http://127.0.0.1:$port/v1'))).single,
          contains('подключиться'));
    });
  });

  group('cancel closes the connection', () {
    /// A raw server that reports when the client hangs up.
    Future<(String, Future<void>, Future<void>)> raw(String? reply) async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final got = Completer<void>();
      final closed = Completer<void>();
      void close() {
        if (!closed.isCompleted) closed.complete();
      }

      server.listen((s) {
        addTearDown(s.destroy);
        s.listen((_) {
          if (got.isCompleted) return;
          got.complete();
          if (reply != null) {
            s.write('HTTP/1.1 200 OK\r\ncontent-type: text/event-stream\r\n'
                'transfer-encoding: chunked\r\n\r\n'
                '${utf8.encode(reply).length.toRadixString(16)}\r\n$reply\r\n');
          }
        }, onDone: close, onError: (_) => close());
      });
      return (
        'http://127.0.0.1:${server.port}/v1',
        got.future,
        closed.future
      );
    }

    test('while streaming', () async {
      final (url, _, closed) = await raw(_delta({'content': 'a'}));
      final first = Completer<void>();
      final sub = _service()
          .send(_provider(url), _request)
          .listen((_) => first.complete());
      await first.future;
      await sub.cancel();
      await closed.timeout(const Duration(seconds: 5));
    });

    test('while waiting for headers', () async {
      final (url, got, closed) = await raw(null);
      final sub = _service().send(_provider(url), _request).listen((_) {});
      await got;
      await sub.cancel().timeout(const Duration(seconds: 1));
      await closed.timeout(const Duration(seconds: 5));
    });
  });

  group('Anthropic', () {
    String event(String type, [Map<String, Object?> more = const {}]) =>
        'event: $type\n${_data({'type': type, ...more})}';
    String delta(String type, String field, String text) =>
        event('content_block_delta', {
          'delta': {'type': type, field: text}
        });
    ProviderConfig provider(String url) =>
        _provider(url, kind: ApiKind.anthropic);

    test('request shape and stream', () async {
      late HttpRequest seen;
      late Map<String, Object?> sent;
      final url = await _serve((r, body) {
        seen = r;
        sent = jsonDecode(body) as Map<String, Object?>;
        return _reply(
            r,
            '${event('message_start')}${event('ping')}'
            '${delta('thinking_delta', 'thinking', 'хм')}'
            '${delta('signature_delta', 'signature', 'zz')}'
            '${delta('text_delta', 'text', 'Ответ 🙂')}'
            '${event('message_delta', {
                  'delta': {'stop_reason': 'max_tokens'}
                })}'
            '${event('message_stop')}',
            chunk: 5);
      });
      final events = await _run(provider(url),
          request: ChatRequest(modelId: 'm', systemPrompt: 'sys', messages: [
            _msg(MessageRole.assistant, 'orphan'),
            _msg(MessageRole.user, 'a'),
            _msg(MessageRole.user, 'b'),
            _msg(MessageRole.assistant, 'c'),
            _msg(MessageRole.user, 'd'),
          ]));
      expect(events, ['R:хм', 'T:Ответ 🙂', 'truncated']);
      expect(seen.uri.path, '/v1/messages');
      expect(seen.headers.value('x-api-key'), _key);
      expect(seen.headers.value('anthropic-version'), '2023-06-01');
      expect(seen.headers.value('authorization'), isNull);
      expect(sent['system'], 'sys');
      expect(sent['max_tokens'], 8192);
      expect(sent['messages'], [
        {'role': 'user', 'content': 'a\n\nb'},
        {'role': 'assistant', 'content': 'c'},
        {'role': 'user', 'content': 'd'},
      ]);
    });

    test('photos come before the text of their message', () async {
      late Map<String, dynamic> sent;
      final url = await _serve((r, body) {
        sent = jsonDecode(body) as Map<String, dynamic>;
        return _reply(r, event('message_stop'));
      });
      await _run(provider(url),
          request: ChatRequest(modelId: 'm', messages: _withPhoto));
      expect(sent['messages'], [
        {
          'role': 'user',
          'content': [
            {
              'type': 'image',
              'source': {
                'type': 'base64',
                'media_type': 'image/jpeg',
                'data': 'AQID',
              },
            },
            {'type': 'text', 'text': 'Что тут?'},
          ],
        },
      ]);
    });

    test('thinking follows the model generation', () {
      Object? on(String id) =>
          (claudeThinking(id, ThinkingMode.on, 8192)['thinking'] as Map)['type'];
      Object? off(String id) {
        final f = claudeThinking(id, ThinkingMode.off, 8192);
        return (f['thinking'] as Map?)?['type'] ?? f['output_config'];
      }

      const low = {'effort': 'low'};
      for (final (id, enabled, disabled) in [
        ('claude-opus-5-6', 'adaptive', low),
        ('claude-sonnet-5-6', 'adaptive', low),
        ('claude-fable-5', 'adaptive', low),
        ('claude-sonnet-5-5', 'adaptive', 'between_tools'),
        ('claude-haiku-5-5', 'adaptive', 'disabled'),
        ('claude-opus-5', 'adaptive', 'disabled'),
        ('anthropic/claude-opus-4.6', 'adaptive', 'disabled'),
        ('claude-haiku-4-5-20251001', 'enabled', 'disabled'),
        ('claude-sonnet-4-20250514', 'enabled', 'disabled'),
        ('claude-3-7-sonnet-20250219', 'enabled', 'disabled'),
        ('other-model', 'enabled', 'disabled'),
      ]) {
        expect((on(id), off(id)), (enabled, disabled), reason: id);
        expect(claudeThinking(id, ThinkingMode.auto, 8192), isEmpty);
      }
      expect(claudeThinking('m', ThinkingMode.on, 1500), isEmpty);
    });

    test('error event, refusal and truncated stream', () async {
      var body = event('error', {
        'error': {'type': 'overloaded_error', 'message': 'Overloaded'}
      });
      final url = await _serve((r, _) => _reply(r, body));
      expect((await _run(provider(url))).single, contains('Overloaded'));
      body = event('message_delta', {
        'delta': {'stop_reason': 'refusal'}
      });
      expect((await _run(provider(url))).single, contains('отказалась'));
      body = delta('text_delta', 'text', 'x');
      expect((await _run(provider(url))).last, contains('прервано'));
    });

    test('models are paginated', () async {
      final queries = <Map<String, String>>[];
      final url = await _serve((r, _) {
        queries.add(r.uri.queryParameters);
        final second = r.uri.queryParameters['after_id'] == 'b';
        return _reply(
            r,
            jsonEncode({
              'data': [
                second
                    ? {'id': 'a', 'display_name': 'Alpha'}
                    : {'id': 'b', 'display_name': 'Beta'}
              ],
              'has_more': !second,
              'last_id': second ? 'a' : 'b',
            }),
            type: 'application/json');
      });
      final models = await _service().fetchModels(provider(url));
      expect([for (final m in models) m.label], ['Alpha', 'Beta']);
      expect(queries, [
        {'limit': '1000'},
        {'limit': '1000', 'after_id': 'b'},
      ]);
    });
  });

  test('OpenAI-style model list is parsed tolerantly', () async {
    final url = await _serve((r, _) => _reply(
        r,
        jsonEncode({
          'data': [
            {'id': 'z', 'context_window': 10},
            {
              'id': 'venice',
              'model_spec': {
                'name': 'Alpha',
                'availableContextTokens': 20,
                'capabilities': {
                  'supportsE2EE': true,
                  'supportsTeeAttestation': true
                },
              },
            },
            {'id': 'm', 'name': 'Mid', 'context_length': '30'},
            {'id': 'v', 'max_model_len': 40},
            {'object': 'junk'},
          ]
        }),
        type: 'application/json'));
    final models = await _service().fetchModels(_provider(url));
    expect([for (final m in models) m.id], ['venice', 'm', 'v', 'z']);
    expect([for (final m in models) m.contextLength], [20, 30, 40, 10]);
    expect(models.first.supportsE2ee && models.first.supportsTee, true);
    expect(models.last.supportsE2ee || models.last.enabled, false);
  });

  test('Prem: chat models only, called by their model name', () async {
    Uri? asked;
    final service = HttpChatService(
      gateway: _Gateway(),
      clientFactory: () => MockClient((r) async {
        asked = r.url;
        return http.Response(
            jsonEncode({
              'data': [
                {'id': '1', 'model': 'glm', 'name': 'GLM', 'type': 'CHAT'},
                {'id': '2', 'model': 'tts', 'type': 'AUDIO_SPEECH'},
              ]
            }),
            200);
      }),
    );
    final models = await service.fetchModels(
        _provider('https://gateway.prem.io/rvenc')
            .copyWith(privacy: PrivacyMode.premE2ee));
    expect(asked.toString(), 'https://gateway.prem.io/rvenc/models?type=CHAT');
    expect(models.single.id, 'glm');
    expect(models.single.supportsE2ee, isTrue);
  });

  group('Enclave42', () {
    ProviderConfig provider() => _provider('https://api.enclave42.com/v1');

    test('models come from the public catalogue, without the key', () async {
      final seen = <http.BaseRequest>[];
      final service = HttpChatService(
        gateway: _Gateway(),
        clientFactory: () => MockClient((r) async {
          seen.add(r);
          return r.url.host == 'api.enclave42.com'
              ? http.Response('{"error":"not found"}', 404)
              : http.Response(
                  '{"models":[{"id":"open"},'
                  '{"id":"glm-tee","confidential_compute":true}]}',
                  200);
        }),
      );
      final models = await service.fetchModels(provider());
      expect({for (final m in models) m.id: m.supportsE2ee},
          {'glm-tee': true, 'open': false});
      expect(seen.last.url.toString(),
          'https://enclave42.com/api/public/catalog');
      expect(seen.last.headers.keys, isNot(contains('authorization')));
    });

    test('a rejected key is reported, not hidden by the catalogue', () async {
      final service = HttpChatService(
        gateway: _Gateway(),
        clientFactory: () => MockClient((_) async => http.Response('{}', 401)),
      );
      await expectLater(
          service.fetchModels(provider()),
          throwsA(isA<ProviderException>()
              .having((e) => e.statusCode, 'status', 401)));
    });

    test('a TEE model in the ordinary mode gets a useful hint', () async {
      final url = await _serve((r, _) async {
        r.response.statusCode = 403;
        r.response.write(
            '{"error":{"code":"model_requires_confidential_pipeline"}}');
        await r.response.close();
      });
      expect((await _run(_provider(url))).single, contains('Enclave42 E2EE'));
    });
  });

  group('confidential', () {
    Future<String> ok() => _serve((r, _) =>
        _reply(r, '${_delta({'content': 'a'}, 'stop')}data: [DONE]\n\n'));

    test('attestation comes before text', () async {
      final events = await _run(
          _provider(await ok(), privacy: PrivacyMode.nearE2ee));
      expect(events, ['attestation', 'T:a']);
    });

    test('no report or a failed report means no text', () async {
      final url = await ok();
      final p = _provider(url, privacy: PrivacyMode.teeAttested);
      final silent = await _run(p, gateway: _Gateway(report: false));
      expect(silent.single, startsWith('E:'));
      final failed = await _run(p, gateway: _Gateway(ok: false));
      expect(failed.first, 'attestation');
      expect(failed.last, startsWith('E:'));
      expect(failed, hasLength(2));
    });

    test('Anthropic format is refused up front', () async {
      final gateway = _Gateway();
      await expectLater(
          _service(gateway).send(
              _provider('https://example.invalid/v1',
                  kind: ApiKind.anthropic, privacy: PrivacyMode.teeAttested),
              _request),
          emitsError(isA<ConfidentialException>()));
      expect(gateway.wraps, 0);
    });
  });
}
