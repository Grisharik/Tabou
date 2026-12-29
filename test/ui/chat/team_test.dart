import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/core/tools.dart';
import 'package:tabou/ui/chat/chat_screen.dart';
import 'package:tabou/ui/common/theme.dart';
import 'package:tabou/main.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' show MaterialApp;
import 'package:tabou/state/agent_state.dart';
import 'package:tabou/state/app_state.dart';

import 'harness.dart' hide call, chatId;
import 'shots_test.dart' show loadFonts, load, shot;

const shots = bool.fromEnvironment('SHOTS');
const _chat = 'c';

ToolCall _call(String id, String name, String args) =>
    ToolCall(id: id, name: name, arguments: args);

ChatMessage _m(String id, MessageRole role, String content,
        {List<ToolCall> calls = const [],
        String? callId,
        String? reaction,
        bool event = false}) =>
    ChatMessage(
        id: id,
        conversationId: _chat,
        role: role,
        content: content,
        createdAt: DateTime(2026),
        toolCalls: calls,
        reaction: reaction,
        isEvent: event,
        toolResult: callId == null
            ? null
            : ToolResultInfo(callId: callId, status: ToolStatus.ok));

Future<Harness> _pump(WidgetTester tester, Brightness brightness) async {
  tester.view
    ..physicalSize = const Size(427, 952)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final h = Harness(tools: [FakeTool(name: 'shell')]);
  await h.vault.repo.saveProvider(provider);
  final now = DateTime(2026);
  await h.vault.repo.saveConversation(Conversation(
      id: _chat,
      title: 'Сайт для кофейни',
      createdAt: now,
      updatedAt: now,
      tools: const {ToolGroup.sandbox, ToolGroup.agents}));
  for (final m in [
    _m('1', MessageRole.user, 'Сделай сайт для кофейни и выложи его',
        reaction: '👀'),
    _m('2', MessageRole.assistant, '', calls: [
      _call('a', 'say',
          '{"text":"Беру. Сначала соберу страницу, потом покажу картинкой."}'),
      _call('b', 'shell', '{"command":"mkdir -p /root/projects/coffee"}'),
      _call('c', 'agent_start', '{"name":"Дизайнер","task":"Сделай макет"}'),
    ]),
    _m('3', MessageRole.tool, 'Shown', callId: 'a'),
    _m('4', MessageRole.tool, '', callId: 'b'),
    _m('5', MessageRole.tool, 'Started', callId: 'c'),
    _m('6', MessageRole.user, '«Дизайнер» (a1): готово\n\nМакет в /root/x',
        event: true),
    _m('7', MessageRole.assistant,
        'Сайт готов: **https://coffee.example**. Проверил с телефона, всё открывается.',
        reaction: '❤️'),
    _m('8', MessageRole.user, 'А меню на английском?'),
  ]) {
    await h.vault.repo.saveMessage(m);
  }
  await tester.pumpWidget(ProviderScope(
    overrides: [
      vaultProvider.overrideWithValue(h.vault),
      chatServiceProvider.overrideWithValue(h.service),
      agentToolsProvider.overrideWith((_, _) => h.tools),
    ],
    child: wrapGlass(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildTheme(brightness),
      home: const ChatScreen(conversationId: _chat),
    )),
  ));
  await settle(tester);
  return h;
}

void main() {
  if (shots) {
    setUpAll(() async {
      await loadFonts();
      await load('Noto Color Emoji', ['/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf']);
    });
  }

  for (final b in Brightness.values) {
    testWidgets('a chat with subagents shows who does what, ${b.name}',
        (tester) async {
      final h = await _pump(tester, b);
      expect(find.textContaining('Беру. Сначала'), findsOneWidget);
      expect(find.text('Команда mkdir -p /root/projects/coffee'),
          findsOneWidget);
      expect(find.text('Новый подагент: Дизайнер'), findsOneWidget);
      expect(find.text('«Дизайнер»: готово'), findsOneWidget);
      expect(find.textContaining('Макет в'), findsNothing);
      await tester.tap(find.text('«Дизайнер»: готово'));
      await settle(tester);
      expect(find.textContaining('Макет в'), findsOneWidget);
      await tester.tap(find.text('«Дизайнер»: готово'));
      await settle(tester);

      // A subagent at work, and a message sent while it is.
      final never = Completer<void>();
      var turn = 0;
      h.service.respond = (r) async* {
        if (r.systemPrompt.contains('You are a subagent')) {
          await never.future;
        } else if (++turn == 1) {
          yield ToolCallEvent(_call('x', 'agent_start',
              '{"name":"Переводчик","task":"Переведи меню"}'));
        } else {
          yield const TextDelta('Добавляю, минут пять.');
        }
      };
      final field = find.byKey(const ValueKey('composer-field'));
      await tester.enterText(field, 'Да, добавь');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('send')));
      await settle(tester);
      expect(find.text('Переводчик'), findsOneWidget);
      expect(find.byKey(const ValueKey('stop')), findsOneWidget);
      if (shots) await shot(tester, 'team_${b.name}');
      await tester.enterText(field, 'И цены в евро');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('send')));
      await settle(tester);
      expect(find.text('И цены в евро'), findsOneWidget);
      expect(turn, 3);

      await tester.tap(find.text('Переводчик'));
      await settle(tester);
      expect(find.text('Переведи меню'), findsOneWidget);
      if (shots) await shot(tester, 'team_agent_${b.name}');
      await tester.tap(find.text('Остановить'));
      await settle(tester);
      await tester.tap(find.bySemanticsLabel('Назад'));
      await settle(tester);
      expect(find.text('Переводчик'), findsNothing);

      await tester.longPress(find.textContaining('И цены в евро').last);
      await settle(tester);
      expect(find.bySemanticsLabel('Реакция 🔥'), findsNothing);
      await tester.tapAt(const Offset(5, 400));
      await settle(tester);
      await tester.longPress(find.textContaining('Добавляю').last);
      await settle(tester);
      if (shots) await shot(tester, 'team_menu_${b.name}');
      await tester.tap(find.bySemanticsLabel('Реакция 🔥'));
      await settle(tester);
      expect((await h.vault.repo.messages(_chat)).map((m) => m.reaction),
          contains('🔥'));
      expect(tester.takeException(), isNull);
    });
  }
}
