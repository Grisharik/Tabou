import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/providers/providers.dart';
import 'package:tabou/ui/settings/provider_editor_screen.dart';
import 'package:tabou/ui/settings/settings_screen.dart';

import '../../support/fakes.dart';
import 'harness.dart';

class _FailingService extends FakeChatService {
  @override
  Future<List<ModelInfo>> fetchModels(ProviderConfig p) async =>
      throw const ProviderException('Неверный ключ API');
}

Finder get _save => find.bySemanticsLabel('Сохранить').last;
Finder get _back => find.bySemanticsLabel('Назад').last;

void main() {
  testWidgets('adds a provider from a preset, fetches and saves models',
      (tester) async {
    usePhone(tester);
    final vault = FakeVault();
    await tester.pumpWidget(testApp(const SettingsScreen(), vault: vault));
    await settle(tester);

    await tester.tapAndSettle(find.text('Добавить провайдера'));
    await tester.tapAndSettle(find.text(providerPresets.first.name));
    await tester.enterText(field('key'), 'sk-test');
    await tester.tapAndSettle(find.text('Загрузить модели'));
    expect(find.text('Включено: 0 из 2'), findsOneWidget);
    expect(await vault.repo.providers(), isEmpty);

    await tester.tapAndSettle(find.byType(GlassSwitch).first);
    await tester.enterText(field('manual'), 'my-model');
    await tester.tapAndSettle(find.bySemanticsLabel('Добавить модель'));
    expect(find.text('Включено: 2 из 3'), findsOneWidget);
    await tester.tapAndSettle(_save);

    final saved = (await vault.repo.providers()).single;
    expect(saved.apiKey, 'sk-test');
    expect(saved.baseUrl, providerPresets.first.baseUrl);
    expect(saved.enabledModels.map((m) => m.id), ['my-model', 'model-a']);

    // Saved, so leaving does not ask.
    await tester.tapAndSettle(_back);
    expect(find.text('Включено моделей: 2'), findsOneWidget);
  });

  testWidgets('keeps enabled models that a new fetch no longer lists',
      (tester) async {
    usePhone(tester);
    final vault = FakeVault();
    await vault.repo.saveProvider(const ProviderConfig(
        id: 'p',
        name: 'Мой',
        kind: ApiKind.openai,
        baseUrl: 'https://example.com/v1',
        models: [ModelInfo(id: 'gone', enabled: true)]));
    await tester.pumpWidget(testApp(const SettingsScreen(), vault: vault));
    await settle(tester);
    await tester.tapAndSettle(find.text('Мой'));
    await tester.tapAndSettle(find.text('Загрузить модели'));
    expect(find.text('нет в списке'), findsOneWidget);
    expect(find.text('Включено: 1 из 3'), findsOneWidget);
  });

  testWidgets('shows the fetch error and guards unsaved edits',
      (tester) async {
    usePhone(tester);
    final vault = FakeVault();
    await tester.pumpWidget(testApp(const SettingsScreen(),
        vault: vault, service: _FailingService()));
    await settle(tester);
    await tester.tapAndSettle(find.text('Добавить провайдера'));
    await tester.tapAndSettle(find.text(providerPresets.first.name));
    await tester.enterText(field('key'), 'bad');
    await tester.tapAndSettle(find.text('Загрузить модели'));
    expect(find.text('Неверный ключ API'), findsOneWidget);

    await tester.tapAndSettle(_back);
    expect(find.text('Закрыть без сохранения?'), findsOneWidget);
    await tester.tapAndSettle(find.text('Не сохранять'));
    expect(find.byType(ProviderEditorScreen), findsNothing);
    expect(await vault.repo.providers(), isEmpty);
  });

  testWidgets('returning the reasoning is on for DeepSeek and can be switched',
      (tester) async {
    usePhone(tester);
    final vault = FakeVault();
    await vault.repo.saveProvider(const ProviderConfig(
        id: 'p',
        name: 'Мой',
        kind: ApiKind.openai,
        baseUrl: 'https://api.deepseek.com'));
    await tester.pumpWidget(testApp(const SettingsScreen(), vault: vault));
    await settle(tester);
    await tester.tapAndSettle(find.text('Мой'));
    final toggle = find.byKey(const ValueKey('returnReasoning'));
    await tester.scrollUntilVisible(toggle, 200,
        scrollable: find.byType(Scrollable).last);
    await settle(tester);
    expect(tester.widget<GlassSwitch>(toggle).value, isTrue);
    await tester.tapAndSettle(toggle);
    expect(tester.widget<GlassSwitch>(toggle).value, isFalse);
    await tester.tapAndSettle(_save);
    final saved = (await vault.repo.providers()).single;
    expect((saved.returnReasoning, saved.returnsReasoning), (false, false));
    final again = ProviderConfig.fromJson(saved.toJson());
    expect(again.returnReasoning, isFalse);
  });

  testWidgets('rejects a bad address', (tester) async {
    usePhone(tester);
    final vault = FakeVault();
    await tester.pumpWidget(testApp(
        const ProviderEditorScreen(
            initial: ProviderConfig(
                id: 'p', name: '', kind: ApiKind.openai, baseUrl: ''),
            isNew: true),
        vault: vault));
    await settle(tester);
    await tester.enterText(field('url'), 'http://example.com/v1');
    await tester.tapAndSettle(_save);
    expect(find.text('Введите название.'), findsOneWidget);
    expect(find.text(validateBaseUrl('http://example.com/v1')!),
        findsOneWidget);
    expect(await vault.repo.providers(), isEmpty);
  });

  testWidgets('verifies protection and does not call skipped checks passed',
      (tester) async {
    usePhone(tester);
    final vault = FakeVault();
    await vault.repo.saveProvider(const ProviderConfig(
        id: 'p',
        name: 'Venice',
        kind: ApiKind.openai,
        baseUrl: 'https://api.venice.ai/api/v1',
        privacy: PrivacyMode.veniceE2ee,
        models: [ModelInfo(id: 'e2ee-model', enabled: true)]));
    await tester.pumpWidget(testApp(const SettingsScreen(), vault: vault));
    await settle(tester);
    await tester.tapAndSettle(find.text('Venice'));
    await tester.tapAndSettle(find.text('Проверить защиту'));
    await tester.tapAndSettle(find.text('Проверить'));
    expect(find.text('Проверено не всё: часть шагов пропущена'),
        findsOneWidget);
    expect(find.text('Пропущено. Нет эталонных значений'), findsOneWidget);
    expect(find.text('Все проверки пройдены'), findsNothing);
  });

  testWidgets('creates, edits, defaults and deletes prompts', (tester) async {
    usePhone(tester);
    final vault = FakeVault();
    await tester.pumpWidget(testApp(const SettingsScreen(), vault: vault));
    await settle(tester);
    await tester.tapAndSettle(find.text('Системные промпты'));

    for (final name in ['Первый', 'Второй']) {
      await tester.tapAndSettle(find.bySemanticsLabel('Новый промпт'));
      await tester.enterText(field('promptName'), name);
      await tester.enterText(field('promptText'), 'Отвечай кратко');
      await tester.tapAndSettle(find.byType(GlassSwitch));
      await tester.tapAndSettle(_save);
    }
    var prompts = await vault.repo.systemPrompts();
    expect(prompts.where((p) => p.isDefault).single.name, 'Второй');

    await tester.tapAndSettle(find.text('Первый'));
    await tester.enterText(field('promptText'), 'Новый текст');
    await tester.tapAndSettle(_save);
    prompts = await vault.repo.systemPrompts();
    expect(prompts.first.content, 'Новый текст');

    await tester.tapAndSettle(find.text('Первый'));
    await tester.tapAndSettle(find.text('Удалить промпт'));
    await tester.tapAndSettle(find.text('Удалить'));
    expect((await vault.repo.systemPrompts()).single.name, 'Второй');
  });

  testWidgets('keeps the strict check and the sources that are off',
      (tester) async {
    usePhone(tester);
    final vault = FakeVault();
    await tester
        .pumpWidget(testApp(const SettingsScreen(), vault: vault));
    await settle(tester);
    await tester.tapAndSettle(find.text('Сетевая безопасность'));
    await tester.tapAndSettle(find.text('Строгая'));
    final nvidia = find.byType(GlassSwitch).at(2);
    await tester.ensureVisible(nvidia);
    await settle(tester);
    await tester.tapAndSettle(nvidia);
    final saved = (await vault.repo.settings()).verify;
    expect(saved.strict, isTrue);
    expect(saved.disabled, {CheckSource.nvidia});
  });

  testWidgets('sets a passphrase and locks', (tester) async {
    usePhone(tester);
    final vault = FakeVault();
    await tester.pumpWidget(testApp(const SettingsScreen(),
        vault: vault, locked: const Text('LOCKED')));
    await settle(tester);
    await tester.tapAndSettle(find.text('Безопасность'));
    await tester.tapAndSettle(find.text('Задать пароль'));

    await tester.enterText(field('pass1'), 'short');
    await tester.tapAndSettle(find.text('Сохранить пароль'));
    expect(find.text('Не меньше 8 символов.'), findsOneWidget);
    await tester.enterText(field('pass1'), 'long enough');
    await tester.enterText(field('pass2'), 'different one');
    await tester.tapAndSettle(find.text('Сохранить пароль'));
    expect(find.text('Пароли не совпадают.'), findsOneWidget);
    expect(vault.passphrase, isNull);
    await tester.enterText(field('pass2'), 'long enough');
    await tester.tapAndSettle(find.text('Сохранить пароль'));
    expect(vault.passphrase, 'long enough');

    await tester.tapAndSettle(find.text('Через 5 минут'));
    expect((await vault.repo.settings()).autoLock, const Duration(minutes: 5));
    await tester.tapAndSettle(find.text('Заблокировать сейчас'));
    expect(vault.status, VaultStatus.locked);
    expect(find.text('LOCKED'), findsOneWidget);
  });

  testWidgets('large text on a narrow phone does not overflow',
      (tester) async {
    usePhone(tester, const Size(320, 640));
    await tester.pumpWidget(testApp(
        const ProviderEditorScreen(
            initial: ProviderConfig(
                id: 'p',
                name: 'Очень длинное название провайдера',
                kind: ApiKind.openai,
                baseUrl: 'https://example.com/v1',
                privacy: PrivacyMode.teeAttested)),
        vault: FakeVault(),
        textScale: 1.5));
    await settle(tester);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
    await settle(tester);
    expect(tester.takeException(), isNull);
  });
}
