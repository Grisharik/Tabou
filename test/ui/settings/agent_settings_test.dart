import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/agent/agent_providers.dart';
import 'package:tabou/agent/sandbox/sandbox.dart';
import 'package:tabou/core/tools.dart';
import 'package:tabou/ui/settings/about_screen.dart';
import 'package:tabou/ui/settings/agent_settings_screen.dart';
import 'package:tabou/ui/settings/mcp_server_screen.dart';
import 'package:tabou/ui/settings/settings_screen.dart';
import 'package:tabou/ui/common/round_button.dart';

import '../../support/fakes.dart';
import 'harness.dart';
import 'scripted_sandbox.dart';

void main() {
  late FakeVault vault;
  late ScriptedSandbox sandbox;
  var cleared = 0;

  setUp(() {
    vault = FakeVault();
    sandbox = ScriptedSandbox();
    cleared = 0;
  });

  Future<void> open(WidgetTester tester,
      {Widget home = const AgentSettingsScreen(),
      Size size = const Size(393, 1800),
      double textScale = 1}) async {
    usePhone(tester, size);
    await tester.pumpWidget(testApp(home,
        vault: vault,
        textScale: textScale,
        overrides: [
          sandboxProvider.overrideWithValue(sandbox),
          clearBrowserDataProvider.overrideWithValue(() async => cleared++),
        ]));
    await settle(tester);
  }

  testWidgets('is linked from the settings', (tester) async {
    await open(tester, home: const SettingsScreen());
    await tester.tapAndSettle(find.text('Среда и инструменты'));
    expect(find.byType(AgentSettingsScreen), findsOneWidget);
    expect(sandbox.calls, ['refresh']);
  });

  testWidgets('follows the phases of the environment', (tester) async {
    sandbox = ScriptedSandbox(SandboxPhase.unsupported);
    await open(tester);
    expect(find.textContaining('64-битным процессором ARM'), findsOneWidget);
    expect(find.textContaining('Установить'), findsNothing);

    Future<void> show(SandboxStatus status) async {
      sandbox.status.value = status;
      await settle(tester);
    }

    await show(const SandboxStatus(SandboxPhase.appMissing));
    expect(find.textContaining('Tabou Environment'), findsOneWidget);
    await tester.tapAndSettle(find.text('Установить приложение'));
    expect(sandbox.calls.last, 'installApp');

    await show(const SandboxStatus(SandboxPhase.notInstalled));
    expect(find.textContaining('около 1 ГБ'), findsOneWidget);
    await tester.tapAndSettle(find.text('Установить Ubuntu'));
    expect(sandbox.calls.last, 'install');

    await show(const SandboxStatus(SandboxPhase.installing,
        message: 'Загрузка', progress: 0.42));
    expect(find.text('Загрузка'), findsOneWidget);
    expect(find.text('42%'), findsOneWidget);
    expect(find.byType(GlassProgressIndicator), findsOneWidget);

    await show(const SandboxStatus(SandboxPhase.failed, message: 'Нет места'));
    expect(find.text('Нет места'), findsOneWidget);
    await tester.tapAndSettle(find.text('Проверить снова'));
    expect(sandbox.calls.last, 'refresh');

    await show(const SandboxStatus(SandboxPhase.ready, sizeBytes: 1288490189));
    expect(find.text('Занимает 1,2 ГБ'), findsOneWidget);
    await tester.tapAndSettle(find.text('Проверить'));
    expect(find.textContaining('Пользователь: root'), findsOneWidget);

    await tester.tapAndSettle(find.text('Удалить среду'));
    await tester.tapAndSettle(find.text('Отмена'));
    expect(sandbox.calls, isNot(contains('remove')));
    await tester.tapAndSettle(find.text('Удалить среду'));
    await tester.tapAndSettle(find.text('Удалить'));
    expect(sandbox.calls.last, 'remove');
    expect(find.text('Ubuntu не установлена'), findsOneWidget);
  });

  testWidgets('refreshes when the app comes back', (tester) async {
    await open(tester);
    sandbox.calls.clear();
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    expect(sandbox.calls, ['refresh']);
  });

  testWidgets('sets rules and warns about the risky ones', (tester) async {
    await open(tester);
    Finder inRule(RuleKey key, String text) => find.descendant(
        of: find.byKey(ValueKey('rule-${key.name}')),
        matching: find.text(text));
    // The control paints each label twice (selected and not).
    Future<void> choose(RuleKey key, String text) =>
        tester.tapAndSettle(inRule(key, text).first);

    expect(find.textContaining('без спроса'), findsNothing);
    await choose(RuleKey.command, 'Разрешать');
    await choose(RuleKey.pageAction, 'Разрешать');
    await choose(RuleKey.file, 'Запрещать');
    expect(vault.repo.agent.rule(RuleKey.command), RuleChoice.allow);
    expect(vault.repo.agent.rule(RuleKey.pageAction), RuleChoice.allow);
    expect(vault.repo.agent.rule(RuleKey.file), RuleChoice.deny);
    expect(vault.repo.agent.rule(RuleKey.openSite), RuleChoice.ask);
    expect(find.textContaining('без спроса'), findsNWidgets(2));
    await choose(RuleKey.command, 'Спрашивать');
    expect(find.textContaining('без спроса'), findsOneWidget);
  });

  testWidgets('edits the rules for the model and guards unsaved text',
      (tester) async {
    await open(tester);
    await tester.tapAndSettle(find.text('Правила для модели'));
    await tester.enterText(field('instructions'), 'Не удаляй файлы');
    await tester.pump();
    await tester.tapAndSettle(find.bySemanticsLabel('Назад'));
    expect(find.text('Закрыть без сохранения?'), findsOneWidget);
    await tester.tapAndSettle(find.text('Отмена'));
    await tester.tapAndSettle(find.bySemanticsLabel('Сохранить'));
    expect(vault.repo.agent.instructions, 'Не удаляй файлы');
    expect(find.text('Не удаляй файлы'), findsOneWidget);
  });

  testWidgets('browser settings', (tester) async {
    await open(tester);
    await tester.tapAndSettle(find.byType(GlassSwitch));
    expect(vault.repo.agent.keepBrowserData, isTrue);
    await tester.tapAndSettle(find.text('Очистить данные браузера'));
    expect(cleared, 0);
    await tester.tapAndSettle(find.text('Очистить'));
    expect(cleared, 1);
    expect(find.text('Данные браузера очищены.'), findsOneWidget);
  });

  testWidgets('adds, checks, switches off and deletes an MCP server',
      (tester) async {
    await open(tester);
    await tester.tapAndSettle(find.text('Добавить сервер'));
    await tester.tapAndSettle(find.bySemanticsLabel('Сохранить'));
    expect(find.text('Заполните название и команду.'), findsOneWidget);
    await tester.enterText(field('mcpName'), 'мой');
    await tester.enterText(field('mcpCommand'), 'mcp serve');
    await tester.tapAndSettle(find.text('Проверить'));
    expect(find.textContaining('латинские буквы'), findsOneWidget);
    await tester.enterText(field('mcpName'), 'web');
    await tester.enterText(field('mcpEnv'), 'TOKEN');
    await tester.tapAndSettle(find.text('Проверить'));
    expect(find.textContaining('ИМЯ=значение'), findsWidgets);
    expect(sandbox.scripted, isEmpty);

    await tester.enterText(field('mcpCommand'), 'broken');
    await tester.enterText(field('mcpEnv'), 'TOKEN=a=b\n\n');
    await tester.tapAndSettle(find.text('Проверить'));
    expect(find.textContaining('command not found'), findsOneWidget);

    await tester.enterText(field('mcpCommand'), 'mcp serve');
    await tester.tapAndSettle(find.text('Проверить'));
    expect(find.text('Сервер работает. Инструменты: search, fetch'),
        findsOneWidget);
    expect(sandbox.scripted.last.exited, isTrue,
        reason: 'an unsaved server is stopped');
    expect(vault.repo.agent.mcpServers, isEmpty);

    await tester.tapAndSettle(find.bySemanticsLabel('Сохранить'));
    var saved = vault.repo.agent.mcpServers.single;
    expect((saved.name, saved.command), ('web', 'mcp serve'));
    expect(saved.env, {'TOKEN': 'a=b'});
    expect(find.text('Запустится при первом обращении'), findsOneWidget);

    await tester.tapAndSettle(find.text('web'));
    await tester.tapAndSettle(find.text('Проверить'));
    await tester.tapAndSettle(find.bySemanticsLabel('Назад'));
    expect(find.text('Подключён, инструментов: 2'), findsOneWidget);

    await tester.tapAndSettle(find.descendant(
        of: find.byKey(const ValueKey('mcp-web')),
        matching: find.byType(GlassSwitch)));
    expect(vault.repo.agent.mcpServers.single.enabled, isFalse);
    expect(find.text('Выключен'), findsOneWidget);
    expect(sandbox.scripted.last.exited, isTrue);

    await tester.tapAndSettle(find.text('web'));
    await tester.enterText(field('mcpName'), 'web2');
    await tester.tapAndSettle(find.bySemanticsLabel('Сохранить'));
    saved = vault.repo.agent.mcpServers.single;
    expect((saved.name, saved.enabled), ('web2', false));

    await tester.tapAndSettle(find.text('web2'));
    await tester.tapAndSettle(find.text('Удалить сервер'));
    await tester.tapAndSettle(find.text('Удалить'));
    expect(vault.repo.agent.mcpServers, isEmpty);
    expect(find.byType(McpServerScreen), findsNothing);
  });

  testWidgets('about says what goes to the network', (tester) async {
    await open(tester, home: const AboutScreen());
    expect(find.textContaining('proot (GPL-2.0)'), findsOneWidget);
    expect(find.textContaining('(LGPL-3.0)'), findsOneWidget);
    expect(find.textContaining('Телеметрии нет'), findsOneWidget);
  });

  testWidgets('large text on a narrow phone does not overflow',
      (tester) async {
    await vault.repo.saveAgentSettings(const AgentSettings(
        rules: {RuleKey.command: RuleChoice.allow},
        mcpServers: [
          McpServerConfig(name: 'a-rather-long-server-name', command: 'mcp')
        ]));
    await open(tester, size: const Size(320, 640), textScale: 1.5);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -900));
    await settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('bar buttons are circles', (tester) async {
    await open(tester, home: const SettingsScreen());
    await tester.tapAndSettle(find.text('Системные промпты'));
    final buttons = find.byType(RoundButton);
    expect(buttons, findsWidgets);
    for (var i = 0; i < buttons.evaluate().length; i++) {
      expect(tester.getSize(buttons.at(i)), const Size(44, 44));
    }
  });
}
