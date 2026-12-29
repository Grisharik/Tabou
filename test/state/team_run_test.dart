import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/agent/agent_team.dart';
import 'package:tabou/agent/agent_tool.dart';
import 'package:tabou/agent/team_tools.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/core/tools.dart';
import 'package:tabou/state/agent_state.dart';
import 'package:tabou/state/app_state.dart';

import '../support/fakes.dart';

const _id = 'c';

class _Shell implements AgentTool {
  _Shell(this.name, this.group);
  final String name;
  @override
  final ToolGroup group;
  @override
  RuleKey? get rule => RuleKey.command;
  int runs = 0;
  Completer<void>? hold;
  @override
  ToolSpec get spec => ToolSpec(name: name, description: '', schema: const {});
  @override
  String title(Map<String, Object?> args) => 'Команда';
  @override
  String detail(Map<String, Object?> args) => '';
  @override
  Future<ToolOutput> run(Map<String, Object?> args, ToolContext c) async {
    runs++;
    await hold?.future;
    return const ToolOutput('ok');
  }
}

ToolCallEvent _call(String id, String name, [Map<String, Object?> args = const {}]) =>
    ToolCallEvent(ToolCall(id: id, name: name, arguments: jsonEncode(args)));

bool _isSub(ChatRequest r) => r.systemPrompt.contains('You are a subagent');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeVault vault;
  late FakeChatService service;
  late ProviderContainer container;
  late ChatController chat;
  final shell = _Shell('shell', ToolGroup.sandbox);
  final open = _Shell('browser_open', ToolGroup.browser);
  final mcp = _Shell('mcp_call', ToolGroup.sandbox);

  setUp(() async {
    vault = FakeVault(status: VaultStatus.unlocked, passphrase: 'secret');
    await vault.repo.saveProvider(const ProviderConfig(
      id: 'p',
      name: 'Local',
      kind: ApiKind.openai,
      baseUrl: 'https://example.invalid/v1',
      models: [
        ModelInfo(id: 'm', enabled: true),
        ModelInfo(id: 'small', enabled: true),
        ModelInfo(id: 'off'),
      ],
    ));
    vault.repo.agent = AgentSettings(
        lastTools: ToolGroup.values.toSet(), instructions: 'Не трогай /etc');
    await vault.repo.saveSystemPrompt(const SystemPrompt(
        id: 's', name: 'Макс', content: 'Тебя зовут Макс', isDefault: true));
    service = FakeChatService();
    container = ProviderContainer(overrides: [
      vaultProvider.overrideWithValue(vault),
      chatServiceProvider.overrideWithValue(service),
      agentToolsProvider.overrideWith((_, _) => [shell, open, mcp]),
    ]);
    addTearDown(container.dispose);
    container.listen(chatProvider(_id), (_, _) {});
    await container.read(providersProvider.future);
    await container.read(chatProvider(_id).future);
    chat = container.read(chatProvider(_id).notifier);
  });

  ChatState state() => container.read(chatProvider(_id)).value!;
  Future<void> until(bool Function() ok) async {
    for (var i = 0; i < 400 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(ok(), isTrue);
  }

  test('a subagent works alone, its report wakes the chat', () async {
    final release = Completer<void>();
    var turn = 0;
    service.respond = (r) async* {
      if (_isSub(r)) {
        await release.future;
        yield const TextDelta('Нашёл 3 ошибки в /root/a');
        return;
      }
      turn++;
      if (turn == 1) {
        yield _call('1', 'react', {'emoji': '👀'});
        yield _call('2', 'agent_start', {
          'name': 'Проверка',
          'task': 'Проверь /root/a',
          'tools': ['ubuntu'],
          'model': 'small',
        });
      } else if (turn == 2) {
        yield const TextDelta('Запустил проверку.');
      } else {
        yield const TextDelta('Нашлись три ошибки.');
      }
    };
    final sent = chat.send('Проверь проект');
    await until(() => turn == 2 && chat.team.working.length == 1);
    await until(() => state().messages.lastOrNull?.content == 'Запустил проверку.');
    expect(state().isStreaming, isTrue);
    release.complete();
    await sent;

    expect(state().isStreaming, isFalse);
    expect(state().messages.first.reaction, '👀');
    final event = state().messages.firstWhere((m) => m.isEvent);
    expect(event.content, contains('Нашёл 3 ошибки'));
    expect(state().messages.last.content, 'Нашлись три ошибки.');

    final first = service.requests.first;
    expect(first.systemPrompt, contains('# Subagents'));
    expect(first.systemPrompt, contains('Тебя зовут Макс'));
    expect(first.systemPrompt, contains('Не трогай /etc'));
    final sub = service.requests.firstWhere(_isSub);
    expect(sub.modelId, 'small');
    expect(sub.messages.single.content, 'Проверь /root/a');
    // Neither MCP nor the browser unless they were handed over.
    expect([for (final t in sub.tools) t.name], ['shell']);
    expect(sub.systemPrompt, contains('Не трогай /etc'));
    expect(sub.systemPrompt, isNot(contains('Макс')));
    expect(service.requests.last.messages.last.content,
        startsWith('<event>\n«Проверка»'));
  });

  test('the model chooses the size of its context and of a subagent',
      () async {
    final long = 'слово ' * 2000;
    var turn = 0, steps = 0, summaries = 0;
    service.respond = (r) async* {
      if (r.systemPrompt.startsWith('You compress')) {
        summaries++;
        yield const TextDelta('Суть дела');
      } else if (_isSub(r)) {
        yield ++steps <= 6
            ? _call('s$steps', 'shell', {'command': long})
            : const TextDelta('Отчёт');
      } else if (++turn == 1) {
        yield _call('1', 'context', {'compact_at': 30000});
        yield _call('2', 'agent_start', {
          'name': 'Чтец',
          'task': 'Читай',
          'tools': ['ubuntu'],
          'compact_at': 20000,
        });
        yield _call('3', 'context', {'compact_at': 5});
      } else {
        yield const TextDelta('Ок');
      }
    };
    container.read(chatAllowancesProvider)[_id] = {RuleKey.command};
    await chat.send('Начни');
    expect(state().conversation.compactAt, 30000);
    final results = [
      for (final m in state().messages)
        if (m.toolResult != null) m.content,
    ];
    expect(results.first, contains('compressed at 30000'));
    expect(results.last, contains('at least 8000'));
    final agent = chat.team.agents.single;
    expect((agent.compactAt, agent.report), (20000, 'Отчёт'));
    expect(summaries, greaterThan(0));
    expect(agent.messages.any((m) => m.summaryOf != null), isTrue);
    final last = service.requests.lastWhere(_isSub);
    expect(last.messages.first.content, contains('Суть дела'));
    expect(last.messages.length, lessThan(12));

    // On its own wish, before its next step.
    turn = 10;
    service.respond = (r) async* {
      if (r.systemPrompt.startsWith('You compress')) {
        expect(r.messages.single.content, contains('ключ в /root/key'));
        yield const TextDelta('Моя суть');
      } else if (++turn == 11) {
        yield _call('9', 'context', {'now': true, 'keep': 'ключ в /root/key'});
      } else {
        yield const TextDelta('Дальше');
      }
    };
    await chat.send('Ещё ${'слово ' * 3000}');
    final own = service.requests.last.messages.first.content;
    expect(own, contains('Моя суть'));
    expect(own, isNot(contains('<event>')));
  });

  test('the user is heard while it works, also in the middle of a reply',
      () async {
    var turn = 0;
    service.respond = (r) async* {
      if (++turn == 1) {
        yield const TextDelta('Дум');
        await Completer<void>().future;
      } else {
        yield const TextDelta('Хорошо, синий');
      }
    };
    final sent = chat.send('Сделай логотип');
    await until(() => state().messages.lastOrNull?.content == 'Дум');
    await chat.send('синий');
    expect(state().messages[2].content, 'синий');
    await sent;
    expect([for (final m in state().messages) m.content],
        ['Сделай логотип', 'Дум', 'синий', 'Хорошо, синий']);
    expect([for (final m in await vault.repo.messages(_id)) m.content],
        ['Сделай логотип', 'Дум', 'синий', 'Хорошо, синий']);
    expect(turn, 2);
  });

  test('without subagents a chat hears the user and reactions, but has no '
      'team', () async {
    await chat.setTools(const {});
    service.events = const [TextDelta('Раз')];
    await chat.send('один');
    await chat.setReaction(state().messages.last.id, '👍');
    var turn = 0;
    service.respond = (r) async* {
      yield TextDelta('Ответ ${++turn}');
      if (turn == 1) await Completer<void>().future;
    };
    final sent = chat.send('два');
    await until(() => state().messages.last.content == 'Ответ 1');
    await chat.send('три');
    await sent;
    expect([for (final m in state().messages) m.content],
        ['один', 'Раз', 'два', 'Ответ 1', 'три', 'Ответ 2']);
    expect(service.requests[1].messages.last.content,
        startsWith('<reaction>👍'));
    for (final r in service.requests) {
      expect(r.tools, isEmpty);
      expect(r.systemPrompt, isNot(contains('# Subagents')));
    }
  });

  test('a model chosen during a reply gets the next message, subagents keep '
      'theirs', () async {
    await vault.repo.saveProvider(const ProviderConfig(
      id: 'q',
      name: 'Other',
      kind: ApiKind.openai,
      baseUrl: 'https://other.invalid/v1',
      models: [ModelInfo(id: 'x', enabled: true)],
    ));
    container.invalidate(providersProvider);
    await container.read(providersProvider.future);
    final release = Completer<void>();
    var sub = 0;
    service.respond = (r) async* {
      if (_isSub(r)) {
        if (++sub == 1) {
          await release.future;
          yield _call('s', 'missing');
        } else {
          yield const TextDelta('Отчёт');
        }
      } else if (r.messages.length == 1) {
        yield _call('1', 'agent_start', {'name': 'А', 'task': 'т'});
      } else {
        yield const TextDelta('Жду');
      }
    };
    final sent = chat.send('Начни');
    await until(() => state().messages.lastOrNull?.content == 'Жду');
    await chat.setModel(const ModelRef('q', 'x'));
    await chat.send('секрет');
    await until(() => service.requests.last.modelId == 'x');
    release.complete();
    await sent;
    final asked = [
      for (final (i, r) in service.requests.indexed)
        if (r.messages.any((m) => m.content == 'секрет'))
          (service.providers[i].id, r.modelId),
    ];
    expect(asked, isNotEmpty);
    expect(asked.toSet(), {('q', 'x')});
    expect([
      for (final (i, r) in service.requests.indexed)
        if (_isSub(r)) service.providers[i].id,
    ], ['p', 'p']);
  });

  test('a message before the first word leaves no empty reply', () async {
    var turn = 0;
    service.respond = (r) async* {
      if (++turn == 1) await Completer<void>().future;
      yield const TextDelta('Хорошо');
    };
    final sent = chat.send('раз');
    await until(() => turn == 1);
    await chat.send('два');
    await sent;
    expect([for (final m in state().messages) m.content],
        ['раз', 'два', 'Хорошо']);
    expect([for (final m in await vault.repo.messages(_id)) m.content],
        ['раз', 'два', 'Хорошо']);
  });

  test('a message instead of a permission skips the calls that wait',
      () async {
    var turn = 0;
    service.respond = (r) async* {
      if (++turn == 1) {
        yield _call('1', 'shell');
        yield _call('2', 'shell');
      } else {
        yield const TextDelta('Понял');
      }
    };
    final before = shell.runs;
    final sent = chat.send('Собери');
    await until(() => state().approval != null);
    await chat.send('Нет, сначала покажи план');
    await sent;
    expect(shell.runs, before);
    expect(state().approval, isNull);
    final results =
        state().messages.where((m) => m.toolResult != null).toList();
    expect(results, hasLength(2));
    for (final m in results) {
      expect(m.toolResult!.status, ToolStatus.stopped);
      expect(m.content, contains('Not run'));
    }
    final last = service.requests.last.messages;
    expect([for (final m in last) m.toolResult?.callId], [null, null, '1', '2', null]);
    expect(last.last.content, 'Нет, сначала покажи план');
    expect(turn, 2);
  });

  test('a running tool finishes, the next one is skipped', () async {
    container.read(chatAllowancesProvider)[_id] = {RuleKey.command};
    var turn = 0;
    service.respond = (r) async* {
      if (++turn == 1) {
        yield _call('1', 'shell');
        yield _call('2', 'shell');
      } else {
        yield const TextDelta('Понял');
      }
    };
    final before = shell.runs;
    final release = shell.hold = Completer<void>();
    final sent = chat.send('Собери');
    await until(() => shell.runs == before + 1);
    await chat.send('Хватит');
    release.complete();
    shell.hold = null;
    await sent;
    expect(shell.runs, before + 1);
    expect([
      for (final m in state().messages)
        if (m.toolResult case final r?) r.status,
    ], [ToolStatus.ok, ToolStatus.stopped]);
    expect(state().messages.last.content, 'Понял');
  });

  test('the model learns of reactions with the next message', () async {
    service.events = const [TextDelta('Готово, смотри')];
    await chat.send('раз');
    await chat.setReaction(state().messages.last.id, '👎');
    await chat.send('два');
    final sent = service.requests.last.messages;
    expect(sent[1].content, 'Готово, смотри');
    expect(sent.last.content,
        '<reaction>👎 on your message "Готово, смотри"</reaction>\nдва');
    expect(state().messages[2].content, 'два');
  });

  test('a subagent returns its reasoning too', () async {
    await vault.repo.saveProvider(const ProviderConfig(
      id: 'p',
      name: 'Local',
      kind: ApiKind.openai,
      baseUrl: 'https://example.invalid/v1',
      returnReasoning: true,
      models: [ModelInfo(id: 'm', enabled: true)],
    ));
    container.invalidate(providersProvider);
    await container.read(providersProvider.future);
    vault.repo.agent = const AgentSettings();
    var lead = 0, sub = 0;
    service.respond = (r) async* {
      if (_isSub(r)) {
        yield const ReasoningDelta('думаю');
        if (sub++ == 0) {
          yield _call('s1', 'unknown_tool');
        } else {
          yield const TextDelta('Готово');
        }
      } else if (lead++ == 0) {
        yield _call('1', 'agent_start',
            {'name': 'А', 'task': 'Б', 'tools': <String>[]});
      } else {
        yield const TextDelta('Ладно');
      }
    };
    await chat.send('Начни');
    final last = service.requests.lastWhere(_isSub);
    expect(last.messages[1].replay, {'reasoning_content': 'думаю'});
  });

  test('actions of a subagent follow the rules and ask in its name', () async {
    service.respond = (r) async* {
      final calls = r.messages.where((m) => m.toolResult != null).length;
      if (_isSub(r)) {
        yield calls == 0 ? _call('s', 'shell') : const TextDelta('Отчёт');
      } else if (calls == 0) {
        yield _call('1', 'agent_start',
            {'name': 'Сборка', 'task': 'Собери', 'tools': 'ubuntu'});
      } else {
        yield const TextDelta('Ок');
      }
    };
    final before = shell.runs;
    final sent = chat.send('Собери');
    await until(() => state().approval != null);
    expect(state().approval!.agent, 'Сборка');
    expect(shell.runs, before);
    chat.answerApproval(ApprovalAnswer.once);
    await sent;
    expect(shell.runs, before + 1);
    expect(state().approval, isNull);
  });

  test('stop ends the subagents too', () async {
    service.respond = (r) async* {
      if (_isSub(r)) {
        await Completer<void>().future;
      } else if (r.messages.length == 1) {
        yield _call('1', 'agent_start', {'name': 'А', 'task': 'т'});
      } else {
        yield const TextDelta('Жду');
      }
    };
    final sent = chat.send('Начни');
    await until(() => state().messages.lastOrNull?.content == 'Жду');
    await chat.stop();
    await sent;
    expect(chat.team.agents.single.phase, AgentPhase.stopped);
    expect(state().isStreaming, isFalse);
  });

  test('locking the screen lets the work go on, then closes the vault',
      () async {
    final release = Completer<void>();
    service.respond = (r) async* {
      await release.future;
      yield const TextDelta('Сделано');
    };
    final sent = chat.send('Долгая работа');
    await until(() => state().isStreaming);
    final lock = container.read(vaultStatusProvider.notifier);
    await lock.lockScreen();
    expect(container.read(screenLockProvider), isTrue);
    expect(vault.status, VaultStatus.unlocked);
    await expectLater(
        lock.unlock('wrong'), throwsA(isA<WrongPassphraseException>()));
    expect(container.read(screenLockProvider), isTrue);
    release.complete();
    await sent;
    await until(() => vault.status == VaultStatus.locked);
    expect(container.read(screenLockProvider), isFalse);
    expect((await vault.repo.messages(_id)).last.content, 'Сделано');
  });

  test('only an emoji is a reaction', () {
    for (final ok in ['👍', '❤️', '👨‍👩‍👧', '🇷🇺']) {
      expect(isReaction(ok), isTrue, reason: ok);
    }
    for (final no in ['', 'ok', '👍 да', '<b>', '1']) {
      expect(isReaction(no), isFalse, reason: no);
    }
  });
}
