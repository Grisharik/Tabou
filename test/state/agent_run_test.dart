import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/agent/agent_tool.dart';
import 'package:tabou/agent/compaction.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/core/tools.dart';
import 'package:tabou/state/agent_state.dart';
import 'package:tabou/state/app_state.dart';

import '../support/fakes.dart';

const _provider = ProviderConfig(
  id: 'p',
  name: 'Local',
  kind: ApiKind.openai,
  baseUrl: 'https://example.invalid/v1',
  models: [ModelInfo(id: 'm', enabled: true)],
);

class _Tool implements AgentTool {
  _Tool(this._run);
  final Future<ToolOutput> Function(Map<String, Object?>, ToolContext) _run;
  @override
  RuleKey? get rule => RuleKey.command;
  final calls = <Map<String, Object?>>[];
  @override
  ToolSpec get spec =>
      const ToolSpec(name: 'shell', description: '', schema: {});
  @override
  ToolGroup get group => ToolGroup.sandbox;
  @override
  String title(Map<String, Object?> args) => 'Команда';
  @override
  String detail(Map<String, Object?> args) => '${args['command']}';
  @override
  Future<ToolOutput> run(Map<String, Object?> args, ToolContext c) {
    calls.add(args);
    return _run(args, c);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeVault vault;
  late FakeChatService service;
  late ProviderContainer container;
  late ChatController chat;

  ToolCallEvent call(String id, [String arguments = '{"command":"ls"}']) =>
      ToolCallEvent(ToolCall(id: id, name: 'shell', arguments: arguments));

  Future<void> setUpWith(_Tool tool,
      {Map<RuleKey, RuleChoice> rules = const {}}) async {
    vault = FakeVault();
    await vault.repo.saveProvider(_provider);
    vault.repo.agent =
        AgentSettings(rules: rules, lastTools: const {ToolGroup.sandbox});
    service = FakeChatService();
    container = ProviderContainer(overrides: [
      vaultProvider.overrideWithValue(vault),
      chatServiceProvider.overrideWithValue(service),
      agentToolsProvider.overrideWith((_, _) => [tool]),
    ]);
    addTearDown(container.dispose);
    container.listen(chatProvider('c'), (_, _) {});
    await container.read(providersProvider.future);
    await container.read(chatProvider('c').future);
    chat = container.read(chatProvider('c').notifier);
  }

  ChatState state() => container.read(chatProvider('c')).value!;
  Future<void> until(bool Function() ok) async {
    for (var i = 0; i < 200 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(ok(), isTrue);
  }

  test('runs allowed tools and gives the results back', () async {
    final tool = _Tool((a, _) async => ToolOutput('out of ${a['command']}'));
    await setUpWith(tool, rules: {RuleKey.command: RuleChoice.allow});
    service.script = [
      [const TextDelta('Смотрю'), call('1'), call('2', '{"command":"pwd"}'),
        const ReplayEvent('signed')],
      [const TextDelta('Готово')],
    ];
    await chat.send('что там?');
    expect(state().isStreaming, isFalse);
    expect([for (final m in state().messages) m.role.name],
        ['user', 'assistant', 'tool', 'tool', 'assistant']);
    expect(state().messages.last.content, 'Готово');
    expect(tool.calls, hasLength(2));
    final second = service.requests.last;
    expect(second.tools.single.name, 'shell');
    expect(second.systemPrompt, contains('Ubuntu'));
    expect(second.messages[1].replay, 'signed');
    expect(second.messages[2].content, 'out of ls');
    expect(second.messages[3].toolResult!.callId, '2');
    // Kept for the run only.
    expect(state().messages[1].replay, isNull);
    expect(await vault.repo.messages('c'), hasLength(5));
  });

  test('asks, remembers "in this chat", and tells the model about a refusal',
      () async {
    final tool = _Tool((_, _) async => const ToolOutput('ok'));
    await setUpWith(tool);
    service.script = [
      [call('1')],
      [call('2')],
      [call('3')],
      [const TextDelta('Всё')],
    ];
    final sent = chat.send('давай');
    await until(() => state().approval?.call.id == '1');
    expect(tool.calls, isEmpty);
    chat.answerApproval(ApprovalAnswer.deny);
    await until(() => state().approval?.call.id == '2');
    chat.answerApproval(ApprovalAnswer.chat);
    await sent;
    expect(tool.calls, hasLength(2));
    expect([
      for (final m in state().messages) ?m.toolResult?.status,
    ], [ToolStatus.denied, ToolStatus.ok, ToolStatus.ok]);
  });

  test('a long chat is compressed for the model and stays whole for the user',
      () async {
    await setUpWith(_Tool((_, _) async => const ToolOutput('ok')),
        rules: {RuleKey.command: RuleChoice.allow});
    final long = 'слово ' * 1000;
    service.respond = (r) async* {
      yield TextDelta(
          r.systemPrompt.startsWith('You compress') ? 'Суть' : 'Ответ $long');
    };
    await chat.setParameters(compactAt: 10000);
    await chat.send('Вопрос 0 $long');
    final first = state().messages.first.id;
    for (var i = 1; i < 6; i++) {
      await chat.send('Вопрос $i $long');
    }
    expect(state().messages.where((m) => m.summaryOf != null), isNotEmpty);
    expect(state().messages.where((m) => m.summaryOf == null), hasLength(12));
    final sent = service.requests.last;
    expect(sent.messages.first.content, contains('Суть'));
    expect(sent.messages.last.content, startsWith('Вопрос 5'));
    expect(sent.messages.length, lessThan(6));
    expect(state().isCompacting, isFalse);

    // Still so after a restart, with only the end of the chat read.
    container.invalidate(chatProvider('c'));
    await container.read(chatProvider('c').future);
    chat = container.read(chatProvider('c').notifier);
    expect(state().conversation.compactAt, 10000);
    await chat.send('Коротко');
    expect(service.requests.last.messages.first.content, contains('Суть'));

    // What the user deletes is not kept in a summary.
    await chat.deleteMessage(first);
    expect(state().messages.where((m) => m.summaryOf != null), isEmpty);
  });

  Future<void> talk(int turns, {String summary = 'Суть'}) async {
    await setUpWith(_Tool((_, _) async => const ToolOutput('ok')));
    final long = 'слово ' * 300;
    service.respond = (r) async* {
      yield TextDelta(
          r.systemPrompt.startsWith('You compress') ? summary : 'Ответ $long');
    };
    for (var i = 0; i < turns; i++) {
      await chat.send('Вопрос $i $long');
    }
  }

  test('compressing by hand takes everything', () async {
    await talk(3);
    await chat.setParameters(compactAt: 0);
    await chat.compactNow();
    expect((state().isStreaming, state().isCompacting), (false, false));
    expect(state().messages.last.summaryOf, state().messages[5].id);
    final usage = (await chat.contextUsage())!;
    expect(usage.tokens[ContextPart.summary], greaterThan(0));
    expect(usage.tokens[ContextPart.user], 0);
    expect(usage.hasMessages, isFalse);
    await chat.send('Дальше');
    final sent = service.requests.last.messages;
    expect(sent, hasLength(2));
    expect(sent.first.content, contains('Суть'));
    expect(sent.last.content, 'Дальше');
  });

  test('compressing by hand keeps the last messages, also when asked again',
      () async {
    await talk(4);
    await chat.compactNow(keep: 2);
    await chat.regenerate();
    var sent = service.requests.last.messages;
    expect(sent, hasLength(2));
    expect(sent.first.content, contains('Суть'));
    expect(sent.last.content, startsWith('Вопрос 3'));
    expect((await vault.repo.messages('c')).where((m) => m.summaryOf != null),
        hasLength(1));

    await chat.compactNow();
    await chat.regenerate();
    sent = service.requests.last.messages;
    expect(sent.last.content, startsWith('Вопрос 3'));
  });

  test('compressing by hand reports what went wrong', () async {
    await talk(1);
    await expectLater(
        chat.compactNow(keep: 5), throwsA(isA<ProviderException>()));
    service.respond = (_) async* {
      throw const ProviderException('Нет сети');
    };
    await expectLater(chat.compactNow(), throwsA(isA<ProviderException>()));
    expect((state().isStreaming, state().isCompacting), (false, false));
    expect(state().messages, hasLength(2));
  });

  test('compressing by hand can be stopped', () async {
    await talk(2);
    final never = Completer<void>();
    service.respond = (_) async* {
      await never.future;
    };
    final work = chat.compactNow();
    await until(() => state().isCompacting);
    await chat.stop();
    await work;
    expect((state().isStreaming, state().isCompacting), (false, false));
    expect(state().messages, hasLength(4));
  });

  test('a stopped reply that was compressed can still go on', () async {
    await talk(2);
    final last = state().messages.last.copyWith(status: MessageStatus.stopped);
    await vault.repo.saveMessage(last);
    container.invalidate(chatProvider('c'));
    await container.read(chatProvider('c').future);
    chat = container.read(chatProvider('c').notifier);
    await chat.compactNow();
    await chat.resume(last.id);
    final sent = service.requests.last.messages;
    expect(sent[sent.length - 2].id, last.id);
  });

  test('earlier reasoning is returned when the provider wants it', () async {
    await setUpWith(_Tool((_, _) async => const ToolOutput('ok')),
        rules: {RuleKey.command: RuleChoice.allow});
    Future<List<Object?>> sentWith(ProviderConfig p) async {
      await container.read(providersProvider.notifier).save(p);
      service.script = [
        [
          const ReasoningDelta('план'),
          call('${service.requests.length}'),
          const ReplayEvent({'reasoning_content': 'план'}),
        ],
        [const ReasoningDelta('итог'), const TextDelta('Готово')],
        [const TextDelta('Без размышлений')],
        [const TextDelta('Да')],
      ];
      await chat.send('раз');
      await chat.send('два');
      await chat.send('три');
      return [
        for (final m in service.requests.last.messages)
          if (m.role == MessageRole.assistant) m.replay,
      ];
    }

    expect(await sentWith(_provider), [null, null, null]);
    final deepseek = _provider.copyWith(baseUrl: 'https://api.deepseek.com');
    expect((await sentWith(deepseek)).skip(4), [
      {'reasoning_content': 'план'},
      {'reasoning_content': 'итог'},
      {'reasoning_content': ' '},
    ]);
    expect(state().messages.every((m) => m.replay == null), isTrue);
  });

  test('a refusal about reasoning names the switch, not the photos', () async {
    await setUpWith(_Tool((_, _) async => const ToolOutput('ok')));
    service.respond = (r) async* {
      throw const ProviderException(
          'The `reasoning_content` in the thinking mode must be passed back',
          statusCode: 400);
    };
    final picture = ChatImage(bytes: Uint8List(1), width: 1, height: 1);
    await chat.send('что тут?', images: [picture]);
    final error = state().messages.last.error!;
    expect(error, contains('Возвращать размышления'));
    expect(error, isNot(contains('фото')));
    expect(error.split('\n'), hasLength(2));
  });

  test('old pictures are not sent', () async {
    await talk(0);
    await chat.setParameters(imageLimit: 1);
    final picture = ChatImage(bytes: Uint8List(1), width: 1, height: 1);
    await chat.send('', images: [picture]);
    await chat.send('ещё', images: [picture]);
    final sent = service.requests.last.messages;
    expect([for (final m in sent) m.images.length], [0, 0, 1]);
    expect(state().messages.first.images, hasLength(1));
    final usage = (await chat.contextUsage())!;
    expect((usage.images, usage.allImages), (1, 2));
  });

  test('a refusal because of the length is answered by compressing', () async {
    await setUpWith(_Tool((_, _) async => const ToolOutput('ok')),
        rules: {RuleKey.command: RuleChoice.allow});
    final long = 'слово ' * 1000;
    var refused = 0;
    service.respond = (r) async* {
      if (r.systemPrompt.startsWith('You compress')) {
        yield const TextDelta('Суть');
      } else if (r.messages.length > 6) {
        refused++;
        throw const ProviderException(
            'Сервер отклонил запрос (HTTP 400): maximum context length is '
            '8192 tokens',
            statusCode: 400);
      } else {
        yield TextDelta('Ответ $long');
      }
    };
    for (var i = 0; i < 4; i++) {
      await chat.send('Вопрос $i $long');
    }
    expect(refused, 1);
    expect(state().messages.last.status, MessageStatus.complete);
    expect(state().messages.any((m) => m.status == MessageStatus.error),
        isFalse);
  });

  test('a page never begins inside a step, and asking again finds the question',
      () async {
    await setUpWith(_Tool((_, _) async => const ToolOutput('ok')),
        rules: {RuleKey.command: RuleChoice.allow});
    service.script = [
      for (var i = 0; i < 80; i++) [call('$i')],
      [const TextDelta('Готово')],
      [const TextDelta('Снова')],
    ];
    await chat.send('работай');
    expect(state().messages, hasLength(162));
    container.invalidate(chatProvider('c'));
    await container.read(chatProvider('c').future);
    chat = container.read(chatProvider('c').notifier);
    expect(state().messages.length, inInclusiveRange(50, 60));
    expect(state().messages.first.role, isNot(MessageRole.tool));
    expect(state().hasEarlier, isTrue);
    await chat.regenerate();
    expect(state().messages.map((m) => m.content), ['работай', 'Снова']);
    expect(service.requests.last.messages, hasLength(1));
  });

  test('a broken reply goes on from where it stopped', () async {
    await setUpWith(_Tool((_, _) async => const ToolOutput('ok')),
        rules: {RuleKey.command: RuleChoice.allow});
    service.script = [
      [const TextDelta('Раз, дв'), const ProviderException('Нет сети')],
      [const ProviderException('Нет сети')],
      [const TextDelta('а, три')],
    ];
    await chat.send('считай');
    var last = state().messages.last;
    expect((last.content, last.status), ('Раз, дв', MessageStatus.error));
    // Without a connection still, nothing is lost.
    await chat.resume(last.id);
    last = state().messages.last;
    expect((last.content, last.status, last.error),
        ('Раз, дв', MessageStatus.error, 'Нет сети'));
    await chat.resume(last.id);
    last = state().messages.last;
    expect((last.content, last.status, last.error),
        ('Раз, два, три', MessageStatus.complete, null));
    expect(state().messages, hasLength(2));
    final sent = service.requests.last.messages;
    expect([for (final m in sent) m.role.name], ['user', 'assistant', 'user']);
    expect(sent[1].content, 'Раз, дв');
    expect((await vault.repo.messages('c')).last.content, 'Раз, два, три');
    expect(chat.canResume(last), isFalse);
  });

  test('long work goes on after a lost connection without repeating steps',
      () async {
    final tool = _Tool((_, _) async => const ToolOutput('ok'));
    await setUpWith(tool, rules: {RuleKey.command: RuleChoice.allow});
    service.script = [
      [call('1')],
      [const ProviderException('Нет сети')],
      [const TextDelta('Готово')],
    ];
    await chat.send('сделай');
    expect(state().messages.last.status, MessageStatus.error);
    await chat.resume(state().messages.last.id);
    expect([for (final m in state().messages) m.role.name],
        ['user', 'assistant', 'tool', 'assistant']);
    expect(state().messages.last.content, 'Готово');
    expect(tool.calls, hasLength(1));
  });

  test('a forbidden tool never runs and nobody is asked', () async {
    final tool = _Tool((_, _) async => const ToolOutput('ok'));
    await setUpWith(tool, rules: {RuleKey.command: RuleChoice.deny});
    service.script = [
      [call('1')],
      [const TextDelta('Нельзя')],
    ];
    await chat.send('давай');
    expect(tool.calls, isEmpty);
    expect(state().messages[2].toolResult!.status, ToolStatus.denied);
  });

  test('stop ends a running tool, and the next message is valid', () async {
    var cancelled = false;
    final tool = _Tool((_, c) async {
      await c.cancelled;
      cancelled = true;
      return const ToolOutput('late');
    });
    await setUpWith(tool, rules: {RuleKey.command: RuleChoice.allow});
    service.script = [
      [call('1'), call('2')],
      [const TextDelta('Дальше')],
    ];
    unawaited(chat.send('давай'));
    await until(() => tool.calls.isNotEmpty);
    await chat.stop();
    expect(cancelled, isTrue);
    expect(state().isStreaming, isFalse);
    expect(service.requests, hasLength(1));
    await chat.send('ещё');
    final history = service.requests.last.messages;
    expect([for (final m in history) m.toolResult?.callId ?? m.role.name],
        ['user', 'assistant', '1', '2', 'user']);
    expect(history[3].toolResult!.status, ToolStatus.stopped);
  });

  test('stop while a question is open', () async {
    final tool = _Tool((_, _) async => const ToolOutput('ok'));
    await setUpWith(tool);
    service.script = [
      [call('1')],
    ];
    unawaited(chat.send('давай'));
    await until(() => state().approval != null);
    await chat.stop();
    expect(state().approval, isNull);
    expect(tool.calls, isEmpty);
    expect(state().isStreaming, isFalse);
  });

  test('bad arguments, unknown tools and crashes go back to the model',
      () async {
    final tool = _Tool((_, _) async => throw StateError('boom'));
    await setUpWith(tool, rules: {RuleKey.command: RuleChoice.allow});
    service.script = [
      [
        call('1', '{"command":'),
        const ToolCallEvent(ToolCall(id: '2', name: 'nope', arguments: '{}')),
        call('3'),
      ],
      [const TextDelta('Понял')],
    ];
    await chat.send('давай');
    final results = [
      for (final m in state().messages)
        if (m.toolResult != null) m,
    ];
    expect(results, hasLength(3));
    expect(results.every((m) => m.toolResult!.status == ToolStatus.error),
        isTrue);
    expect(results.last.content, contains('boom'));
    expect(state().messages.last.content, 'Понял');
  });

  test('long results keep both ends', () async {
    final tool =
        _Tool((_, _) async => ToolOutput('start${'x' * 100000}end'));
    await setUpWith(tool, rules: {RuleKey.command: RuleChoice.allow});
    service.script = [
      [call('1')],
    ];
    await chat.send('давай');
    final text = state().messages[2].content;
    expect(text.length, lessThan(31000));
    expect(text, allOf(startsWith('start'), endsWith('end')));
  });

  test('deleting an answer deletes its results; regenerating redoes the run',
      () async {
    final tool = _Tool((_, _) async => const ToolOutput('ok'));
    await setUpWith(tool, rules: {RuleKey.command: RuleChoice.allow});
    service.script = [
      [call('1')],
      [const TextDelta('Раз')],
      [const TextDelta('Два')],
    ];
    await chat.send('давай');
    await chat.regenerate();
    expect([for (final m in state().messages) m.content], ['давай', 'Два']);
    service.script = [
      [call('2')],
      [const TextDelta('Три')],
    ];
    await chat.regenerate();
    await chat.deleteMessage(state().messages[1].id);
    expect([for (final m in state().messages) m.content], ['давай', 'Три']);
    expect(await vault.repo.messages('c'), hasLength(2));
  });
}
