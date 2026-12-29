import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/core/tools.dart';
import 'package:tabou/ui/chat/message_view.dart';

import 'harness.dart';

final field = find.byKey(const ValueKey('composer-field'));
final send = find.byKey(const ValueKey('send'));
final detail = find.byKey(const ValueKey('approval-detail'));
const groups = {ToolGroup.sandbox};

/// A chat with tools where the model calls [calls] and then answers.
Future<Harness> ask(WidgetTester tester, FakeTool tool,
    {List<Object>? calls,
    RuleChoice? rule,
    String text = 'Сделай',
    double textScale = 1}) async {
  final h = Harness(tools: [tool]);
  if (rule != null) {
    h.vault.repo.agent = AgentSettings(rules: {RuleKey.command: rule});
  }
  h.service.script = [
    calls ?? [call('c1', 'ls -la')],
    [const TextDelta('Всё.')],
  ];
  await h.seed([], groups: groups);
  await h.pump(tester, textScale: textScale);
  await tester.enterText(field, text);
  await tester.pump();
  await tester.tap(send);
  await settle(tester);
  return h;
}

Future<List<ChatMessage>> results(Harness h) async => [
      for (final m in await h.vault.repo.messages(chatId))
        if (m.toolResult != null) m,
    ];

void main() {
  testWidgets('a running call shows live output, then its result',
      (tester) async {
    final tool = FakeTool()
      ..hold = Completer()
      ..progress = 'скачивается';
    await ask(tester, tool, rule: RuleChoice.allow);
    expect(find.text('Команда ls -la'), findsOneWidget);
    expect(find.text('Выполняется'), findsOneWidget);
    expect(find.byType(CupertinoActivityIndicator), findsOneWidget);
    await tester.tap(find.text('Команда ls -la'));
    await tester.pump();
    expect(find.text('скачивается'), findsOneWidget);
    expect(find.text('ls -la'), findsOneWidget);
    tool.hold!.complete(const ToolOutput('итог'));
    await settle(tester);
    expect(find.text('Выполняется'), findsNothing);
    expect(find.text('скачивается'), findsNothing);
    expect(find.text('итог'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Готово')), findsOneWidget);
    expect(find.text('Всё.', findRichText: true), findsOneWidget);
  });

  testWidgets('long output is shortened on screen only', (tester) async {
    final long = '${'a' * 5000}конец';
    final tool = FakeTool()..output = ToolOutput(long);
    final h = await ask(tester, tool, rule: RuleChoice.allow);
    await tester.tap(find.text('Команда ls -la'));
    await settle(tester);
    // A command shows the end of its log.
    expect(find.text('Начало не показано'), findsOneWidget);
    expect(find.textContaining('конец'), findsOneWidget);
    expect((await results(h)).single.content, long);
  });

  testWidgets('errors, forbidden calls and unknown tools', (tester) async {
    final tool = FakeTool()..output = const ToolOutput.error('no such file');
    await ask(tester, tool, rule: RuleChoice.allow, calls: [
      call('c1', 'cat x'),
      call('c2', 'y', name: 'missing_tool'),
    ]);
    expect(find.text('Ошибка'), findsNWidgets(2));
    expect(find.text('missing_tool'), findsOneWidget);
    await tester.tap(find.text('missing_tool'));
    await settle(tester);
    expect(find.text('{"command":"y"}'), findsOneWidget);
  });

  testWidgets('a rule can forbid a call', (tester) async {
    final tool = FakeTool();
    await ask(tester, tool, rule: RuleChoice.deny);
    expect(find.text('Не разрешено'), findsOneWidget);
    expect(detail, findsNothing);
    expect(tool.runs, isEmpty);
  });

  testWidgets('stopping marks the call', (tester) async {
    final tool = FakeTool()..hold = Completer();
    await ask(tester, tool, rule: RuleChoice.allow);
    await tester.tap(find.byKey(const ValueKey('stop')));
    await settle(tester);
    expect(find.text('Остановлено'), findsOneWidget);
    expect(find.byType(CupertinoActivityIndicator), findsNothing);
  });

  testWidgets('allowing ignores taps in the first moment', (tester) async {
    final tool = FakeTool();
    final h = Harness(tools: [tool]);
    h.service.script = [
      [call('c1', 'rm -rf build')],
      [const TextDelta('Всё.')],
    ];
    await h.seed([], groups: groups);
    await h.pump(tester);
    await tester.enterText(field, 'Сделай');
    await tester.pump();
    await tester.tap(send);
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(detail, findsOneWidget);
    expect(find.text('Ждёт разрешения'), findsOneWidget);
    await tester.tap(find.text('Разрешить'));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tool.runs, isEmpty);
    expect(detail, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Разрешить'));
    await settle(tester);
    expect(tool.runs.single['command'], 'rm -rf build');
    expect(detail, findsNothing);
  });

  testWidgets('each new request is guarded again', (tester) async {
    final tool = FakeTool();
    await ask(tester, tool, calls: [call('c1', 'one'), call('c2', 'two')]);
    expect(find.text('В очереди'), findsOneWidget);
    await tester.tap(find.text('Разрешить'));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('Разрешить'));
    await tester.pump(const Duration(milliseconds: 50));
    expect(tool.runs, hasLength(1));
    await settle(tester);
    await tester.tap(find.text('Запретить'));
    await settle(tester);
    expect(tool.runs, hasLength(1));
    expect(find.text('Не разрешено'), findsOneWidget);
  });

  testWidgets('allowing for the chat asks once', (tester) async {
    final tool = FakeTool();
    await ask(tester, tool, calls: [call('c1', 'one'), call('c2', 'two')]);
    await tester.tap(find.text('Разрешать в этом чате'));
    await settle(tester);
    expect(tool.runs, hasLength(2));
    expect(detail, findsNothing);
  });

  testWidgets('a long command is readable in full with keyboard and big text',
      (tester) async {
    tester.view.physicalSize = const Size(360, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final command = [for (var i = 0; i < 80; i++) 'echo строка $i'].join('\n');
    final tool = FakeTool();
    await ask(tester, tool,
        calls: [call('c1', command)], textScale: 2);
    expect(tester.takeException(), isNull);
    // All of it is there, inside a box that scrolls.
    expect(find.descendant(of: detail, matching: find.text(command)),
        findsOneWidget);
    expect(find.text('Прокрутите, чтобы прочитать всё'), findsOneWidget);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await settle(tester);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Запретить'));
    await tester.pump();
    expect(tester.getBottomLeft(find.text('Запретить')).dy, lessThan(400));
    await tester.tap(find.text('Запретить'));
    await settle(tester);
    expect(detail, findsNothing);
    expect(tool.runs, isEmpty);
  });

  testWidgets('tool steps stay one list, with an indicator between',
      (tester) async {
    final tool = FakeTool();
    final h = Harness(tools: [tool]);
    h.vault.repo.agent =
        const AgentSettings(rules: {RuleKey.command: RuleChoice.allow});
    h.service
      ..delay = const Duration(seconds: 1)
      ..script = [
        [call('c1', 'one')],
        [call('c2', 'two')],
        [const TextDelta('Всё.')],
      ];
    await h.seed([], groups: groups);
    await h.pump(tester);
    await tester.enterText(field, 'Сделай');
    await tester.pump();
    await tester.tap(send);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(TypingIndicator), findsOneWidget);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 1));
      await settle(tester);
    }
    expect(find.byType(TypingIndicator), findsNothing);
    final gap = tester.getTopLeft(find.text('Команда two')).dy -
        tester.getTopLeft(find.text('Команда one')).dy;
    expect(gap, lessThan(56));
    // Results are not messages of their own.
    expect(find.byType(MessageView), findsNWidgets(4));
  });

  testWidgets('the menu of a step copies and deletes, without editing',
      (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    final h = await ask(tester, FakeTool(), rule: RuleChoice.allow);
    await tester.longPress(find.text('Команда ls -la'));
    await settle(tester);
    expect(find.text('Копировать'), findsNothing);
    expect(find.text('Изменить'), findsNothing);
    await tester.tap(find.text('Удалить'));
    await settle(tester);
    await tester.tap(find.text('Удалить').last);
    await settle(tester);
    expect(await results(h), isEmpty);
    expect(find.text('Команда ls -la'), findsNothing);
    await tester.longPress(find.text('Всё.', findRichText: true));
    await settle(tester);
    await tester.tap(find.text('Копировать'));
    await settle(tester);
    expect(copied, 'Всё.');
  });

  testWidgets('tools are switched from the plus menu', (tester) async {
    final h = Harness();
    await h.pump(tester);
    expect(find.byKey(const ValueKey('tools-chip')), findsNothing);
    await tester.tap(find.byIcon(CupertinoIcons.plus));
    await settle(tester);
    expect(find.text('Открыть браузер'), findsOneWidget);
    await tester.tap(find.text('Инструменты'));
    await settle(tester);
    expect(find.text('Настройки среды'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tool-browser')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('tool-sandbox')));
    await settle(tester);
    expect(h.vault.repo.agent.lastTools,
        {ToolGroup.sandbox, ToolGroup.browser});
    await tester.tapAt(const Offset(10, 60));
    await settle(tester);
    expect(find.text('Ubuntu, Браузер'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tools-chip')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('tool-agents')));
    await settle(tester);
    expect(h.vault.repo.agent.lastTools, ToolGroup.values.toSet());
    await tester.tapAt(const Offset(10, 60));
    await settle(tester);
    expect(find.text('Ubuntu, Браузер, Подагенты'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tools-chip')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('tool-sandbox')));
    await settle(tester);
    expect(h.vault.repo.agent.lastTools,
        {ToolGroup.browser, ToolGroup.agents});
  });
}
