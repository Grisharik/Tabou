import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/confidential/gateway.dart';
import 'package:tabou/providers/openai.dart';
import 'package:tabou/providers/providers.dart';
import 'package:tabou/state/app_state.dart';

import '../support/fakes.dart';

http.Response _json(int status, Object body) => http.Response(
    jsonEncode(body), status,
    headers: {'content-type': 'application/json'});

ProviderConfig _grok({Account? account}) => ProviderConfig(
      id: 'g',
      name: 'Grok',
      kind: ApiKind.openai,
      baseUrl: grokBaseUrl,
      grokSubscription: true,
      account: account,
    );

Account _account(String n, Duration left) => Account(
      accessToken: 'access-$n',
      refreshToken: 'refresh-$n',
      expiresAt: DateTime.now().add(left),
    );

const _code = {
  'device_code': 'secret',
  'user_code': 'ABCD-EFGH',
  'verification_uri': 'https://accounts.x.ai/device',
  'verification_uri_complete': 'https://accounts.x.ai/device?code=ABCD-EFGH',
  'expires_in': 600,
  'interval': 5,
};

void main() {
  GrokSignIn signIn(List<Object> answers, List<http.Request> seen,
          [List<Duration>? sleeps]) =>
      GrokSignIn(
        clientFactory: () => MockClient((r) async {
          seen.add(r);
          final next = answers.removeAt(0);
          if (next is Exception) throw next;
          return next as http.Response;
        }),
        sleep: (d) async => sleeps?.add(d),
      );

  test('signs in, waiting through pending, slow_down and a lost network',
      () async {
    final seen = <http.Request>[];
    final sleeps = <Duration>[];
    final s = signIn([
      _json(200, _code),
      _json(400, {'error': 'authorization_pending'}),
      http.ClientException('offline'),
      _json(400, {'error': 'slow_down'}),
      _json(200,
          {'access_token': 'a', 'refresh_token': 'r', 'expires_in': 21600}),
    ], seen, sleeps);
    final code = await s.begin();
    expect(code.page.toString(), _code['verification_uri_complete']);
    expect(code.userCode, 'ABCD-EFGH');
    final waiting = s.wait(code, () => false);
    expect(s.isWaiting, isTrue);
    final account = (await waiting)!;
    expect(s.isWaiting, isFalse);
    expect(account.accessToken, 'a');
    expect(account.expiresAt.isAfter(DateTime.now().add(const Duration(hours: 5))),
        isTrue);
    expect(sleeps.map((d) => d.inSeconds), [5, 5, 5, 10]);
    expect(seen.map((r) => r.url.host).toSet(), {'auth.x.ai'});
    expect(seen.map((r) => r.headers['user-agent']).toSet(), {'Tabou'});
    expect(seen.first.bodyFields['referrer'], 'tabou');
  });

  test('refuses a sign-in page that is not of xAI', () {
    for (final page in [
      'https://x.ai.evil.com/device',
      'http://accounts.x.ai/device',
      'intent://accounts.x.ai',
    ]) {
      expect(
          signIn([
            _json(200, {
              ..._code,
              'verification_uri_complete': page,
            })
          ], [])
              .begin(),
          throwsA(isA<ProviderException>()));
    }
  });

  test('stops when cancelled, denied or expired', () async {
    final code = await signIn([_json(200, _code)], []).begin();
    expect(await signIn([], []).wait(code, () => true), isNull);
    for (final error in ['access_denied', 'expired_token', 'invalid_client']) {
      await expectLater(
          signIn([
            _json(400, {'error': error})
          ], [])
              .wait(code, () => false),
          throwsA(isA<ProviderException>()));
    }
  });

  group('account', () {
    late FakeVault vault;
    late FakeChatService service;
    ProviderContainer container(List<Object> answers, List<http.Request> seen) {
      final c = ProviderContainer(overrides: [
        vaultProvider.overrideWithValue(vault),
        chatServiceProvider.overrideWithValue(service),
        grokSignInProvider.overrideWithValue(signIn(answers, seen)),
      ]);
      addTearDown(c.dispose);
      return c;
    }

    setUp(() {
      vault = FakeVault();
      service = FakeChatService();
    });

    test('is used as it is while fresh, and only at xAI', () async {
      final p = _grok(account: _account('1', const Duration(hours: 1)));
      await vault.repo.saveProvider(p);
      final seen = <http.Request>[];
      final ready = await container([], seen)
          .read(providersProvider.notifier)
          .ready(p.copyWith(baseUrl: 'https://evil.com/v1'));
      expect(ready.apiKey, 'access-1');
      expect(ready.baseUrl, grokBaseUrl);
      expect(seen, isEmpty);
    });

    test('is renewed once for requests that come together', () async {
      final p = _grok(account: _account('1', const Duration(minutes: 1)));
      await vault.repo.saveProvider(p);
      final seen = <http.Request>[];
      final controller = container([
        _json(200, {
          'access_token': 'access-2',
          'refresh_token': 'refresh-2',
          'expires_in': 21600,
        })
      ], seen)
          .read(providersProvider.notifier);
      final both =
          await Future.wait([controller.ready(p), controller.ready(p)]);
      expect(both.map((p) => p.apiKey), ['access-2', 'access-2']);
      expect(seen.single.bodyFields['refresh_token'], 'refresh-1');

      // A form opened before the renewal must not bring the old tokens back.
      await controller.save(p.copyWith(name: 'Новое имя'));
      final stored = (await vault.repo.providers()).single;
      expect(stored.name, 'Новое имя');
      expect(stored.account!.refreshToken, 'refresh-2');
    });

    test('is forgotten when xAI no longer accepts it', () async {
      final p = _grok(account: _account('1', Duration.zero));
      await vault.repo.saveProvider(p);
      final controller = container([
        _json(400, {'error': 'invalid_grant'})
      ], [])
          .read(providersProvider.notifier);
      await expectLater(
          controller.ready(p), throwsA(isA<SignInExpiredException>()));
      expect((await vault.repo.providers()).single.account, isNull);
      await expectLater(
          controller.ready(p), throwsA(isA<ProviderException>()));
    });

    test('survives a network failure', () async {
      final p = _grok(account: _account('1', Duration.zero));
      await vault.repo.saveProvider(p);
      final controller = container([http.ClientException('x')], [])
          .read(providersProvider.notifier);
      await expectLater(
          controller.ready(p), throwsA(isA<ProviderException>()));
      expect((await vault.repo.providers()).single.account, isNotNull);
    });
  });

  test('round-trips through JSON', () {
    final p = _grok(account: _account('1', const Duration(hours: 1)));
    final back = ProviderConfig.fromJson(
        (jsonDecode(jsonEncode(p.toJson())) as Map).cast());
    expect(back.grokSubscription, isTrue);
    expect(back.account!.refreshToken, 'refresh-1');
    expect(back.toJson(), p.toJson());
  });

  test('sends only efforts that the model knows', () {
    Object? effort(String model, ThinkingMode mode) {
      final r = openAiChatRequest(grokBaseUrl, 'k',
          ChatRequest(modelId: model, messages: const [], thinking: mode));
      return (jsonDecode(r.body) as Map)['reasoning_effort'];
    }

    expect(effort('grok-4.7', ThinkingMode.off), 'low');
    expect(effort('grok-4.7', ThinkingMode.on), 'high');
    expect(effort('grok-4.7', ThinkingMode.auto), isNull);
    expect(effort('grok-4.3', ThinkingMode.off), 'none');
    expect(effort('grok-4.20-0309-reasoning', ThinkingMode.off), isNull);
    expect(effort('grok-build-0.1', ThinkingMode.on), isNull);
  });

  test('names itself, lists chat models, explains a refusal', () async {
    final seen = <http.BaseRequest>[];
    final answers = [
      _json(200, {
        'data': [
          for (final id in [
            'grok-4.7',
            'grok-imagine-image',
            'grok-4.20-multi-agent-0309',
          ])
            {'id': id},
        ],
      }),
      _json(402, {'error': 'You have run out of credits'}),
    ];
    final service = HttpChatService(
      gateway: DefaultConfidentialGateway(),
      clientFactory: () => MockClient((r) async {
        seen.add(r);
        return answers.removeAt(0);
      }),
    );
    final p = _grok().copyWith(apiKey: 'access-1');
    expect((await service.fetchModels(p)).map((m) => m.id), ['grok-4.7']);
    await expectLater(
        service.send(p, const ChatRequest(modelId: 'grok-4.7', messages: [])),
        emitsError(isA<ProviderException>().having(
            (e) => e.message, 'message', contains('по подписке'))));
    expect(seen.map((r) => r.headers['user-agent']).toSet(), {'Tabou'});
    expect(seen.map((r) => r.headers['authorization']).toSet(),
        {'Bearer access-1'});
  });
}
