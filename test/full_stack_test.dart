import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/agent/prompt.dart';
import 'package:tabou/confidential/gateway.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/providers/providers.dart';
import 'package:tabou/state/app_state.dart';
import 'package:tabou/state/background_work.dart';
import 'package:tabou/storage/secure_vault.dart';

import 'support/fakes.dart';

/// Real vault, real database, real HTTP client against a local server.
void main() {
  late HttpServer server;
  late Directory dir;
  late ProviderContainer container;
  late SecureVault vault;
  late List<Map<String, Object?>> bodies;
  late Completer<void> gate;

  setUp(() async {
    bodies = [];
    gate = Completer()..complete();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) async {
      if (r.uri.path == '/v1/models') {
        r.response.write('{"data":[{"id":"a"},{"id":"b"}]}');
        return r.response.close();
      }
      // Attestation requests; this server is no enclave.
      if (r.method == 'GET') {
        r.response.statusCode = 404;
        return r.response.close();
      }
      bodies.add(jsonDecode(await utf8.decodeStream(r)) as Map<String, Object?>);
      r.response
        ..headers.contentType = ContentType('text', 'event-stream')
        ..bufferOutput = false;
      void send(String t) => r.response.add(utf8.encode(
          'data: ${jsonEncode({'choices': [{'delta': {'content': t}}]})}\n\n'));
      try {
        send('Ответ ');
        await r.response.flush();
        await gate.future;
        send('${bodies.length}');
        r.response.write('data: [DONE]\n\n');
        await r.response.close();
      } catch (_) {
        // The client went away.
      }
    });
    dir = await Directory.systemTemp.createTemp('full');
    vault = SecureVault(
        store: InMemorySecretStore(),
        directory: () async => dir,
        kdf: const Argon2Params(memoryKiB: 64, iterations: 1));
    await vault.initialize();
    container = ProviderContainer(overrides: [
      backgroundWorkProvider.overrideWithValue(NoBackgroundWork()),
      vaultProvider.overrideWithValue(vault),
      chatServiceProvider.overrideWithValue(
          HttpChatService(gateway: DefaultConfidentialGateway())),
    ]);
    final draft = ProviderConfig(
        id: 'p',
        name: 'Local',
        kind: ApiKind.openai,
        baseUrl: 'http://127.0.0.1:${server.port}/v1');
    final providers = container.read(providersProvider.notifier);
    final models = await providers.fetchModels(draft);
    expect(models.map((m) => m.id), ['a', 'b']);
    await providers.save(draft
        .copyWith(models: [models.first, models.last.copyWith(enabled: true)]));
  });

  tearDown(() async {
    container.dispose();
    if (!gate.isCompleted) gate.complete();
    await server.close(force: true);
    await dir.delete(recursive: true);
  });

  Future<ChatController> open(String id) async {
    container.listen(chatProvider(id), (_, _) {});
    await container.read(chatProvider(id).future);
    return container.read(chatProvider(id).notifier);
  }

  ChatState read(String id) => container.read(chatProvider(id)).value!;

  test('send, edit and resend, delete, reopen after lock', () async {
    final chat = await open('c');
    await chat.setSystemPrompt('Кратко');
    await chat.send('Первый');
    await chat.send('Второй');
    expect(read('c').messages.map((m) => m.content),
        ['Первый', 'Ответ 1', 'Второй', 'Ответ 2']);
    expect(bodies.last['model'], 'b');
    expect((bodies.last['messages']! as List).first,
        {'role': 'system', 'content': '$formatPrompt\n\nКратко'});

    await chat.editMessage(read('c').messages.first.id, 'Иначе', resend: true);
    expect(read('c').messages.map((m) => m.content), ['Иначе', 'Ответ 3']);
    expect(bodies.last['messages'], hasLength(2));

    await container
        .read(vaultStatusProvider.notifier)
        .setPassphrase('correct horse');
    await container.read(vaultStatusProvider.notifier).lock();
    expect(vault.repository, isNull);
    await expectLater(container.read(vaultStatusProvider.notifier).unlock('no'),
        throwsA(isA<WrongPassphraseException>()));
    await container.read(vaultStatusProvider.notifier).unlock('correct horse');
    await container.read(chatProvider('c').future);
    expect(read('c').messages.map((m) => m.content), ['Иначе', 'Ответ 3']);

    await chat.deleteMessage(read('c').messages.last.id);
    expect(await vault.repository!.messages('c'), hasLength(1));
  });

  /// A record, because returning the bare future would await it.
  Future<(Future<void>,)> startHanging(ChatController chat) async {
    gate = Completer();
    final sending = chat.send('Долго');
    while (read('c').messages.lastOrNull?.content != 'Ответ ') {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return (sending,);
  }

  test('stop keeps the partial reply', () async {
    final chat = await open('c');
    final (sending,) = await startHanging(chat);
    await chat.stop();
    await sending;
    final stored = await vault.repository!.messages('c');
    expect(stored.last.status, MessageStatus.stopped);
    expect(stored.last.content, 'Ответ ');
    expect(read('c').isStreaming, isFalse);
  });

  test('locking mid-reply saves it first', () async {
    final chat = await open('c');
    final vaults = container.read(vaultStatusProvider.notifier);
    await vaults.setPassphrase('correct horse');
    final (sending,) = await startHanging(chat);
    await vaults.lock();
    await sending;
    await vaults.unlock('correct horse');
    final stored = await vault.repository!.messages('c');
    expect(stored.last.content, 'Ответ ');
    expect(stored.last.status, MessageStatus.stopped);
  });

  test('deleting a chat mid-reply does not bring it back', () async {
    final chat = await open('c');
    final (sending,) = await startHanging(chat);
    await container.read(conversationsProvider.notifier).delete('c');
    await sending;
    expect(await vault.repository!.conversations(), isEmpty);
  });

  test('confidential provider fails closed without attestation', () async {
    final providers = container.read(providersProvider.notifier);
    final p = (await container.read(providersProvider.future)).single;
    for (final mode in PrivacyMode.values.where((m) => m.isConfidential)) {
      await providers.save(p.copyWith(privacy: mode));
      final chat = await open(mode.name);
      await chat.send('Секрет');
      expect(read(mode.name).messages.last.status, MessageStatus.error,
          reason: mode.name);
      expect(read(mode.name).protectionFailed, isTrue, reason: mode.name);
    }
    // Enclave42 opens an attestation session with a POST naming the model.
    expect(
        bodies,
        everyElement(equals({'model': 'b', 'stream': true})),
        reason: 'no message left the device');
    expect(bodies, hasLength(1));
  });
}
