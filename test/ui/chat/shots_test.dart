// Renders screenshots for visual review. Run with --dart-define=SHOTS=true.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/core/tools.dart';

import 'harness.dart';

const fonts = '/root/flutter/bin/cache/artifacts/material_fonts';

Future<void> load(String family, List<String> paths) async {
  final loader = FontLoader(family);
  for (final p in paths) {
    if (File(p).existsSync()) {
      loader.addFont(
          Future.value(ByteData.view(File(p).readAsBytesSync().buffer)));
    }
  }
  await loader.load();
}

Future<void> loadFonts() async {
  final roboto = [
    for (final w in ['Regular', 'Medium', 'Bold', 'Italic'])
      '$fonts/Roboto-$w.ttf',
  ];
  // The app's own font, under the names it is registered with.
  for (final f in ['Allo', 'CupertinoSystemText', 'CupertinoSystemDisplay']) {
    await load(f, ['assets/fonts/AlloVariable.ttf']);
  }
  for (final f in [
    'Roboto',
    '.SF UI Text',
    '.SF UI Display',
    '.SF Pro Text',
    '.SF Pro Display',
  ]) {
    await load(f, roboto);
  }
  await load('monospace',
      ['/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf']);
  final icons = '${Platform.environment['HOME']}/.pub-cache/hosted/pub.dev/'
      'cupertino_icons-1.0.9/assets/CupertinoIcons.ttf';
  await load('CupertinoIcons', [icons]);
  await load('packages/cupertino_icons/CupertinoIcons', [icons]);
}

Future<void> shot(WidgetTester tester, String name) async {
  await tester.runAsync(() async {
    final view = tester.binding.renderViews.first;
    // ignore: invalid_use_of_protected_member
    final layer = view.layer! as OffsetLayer;
    final image = await layer.toImage(view.paintBounds);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File('/tmp/shots/chat/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
  });
}

const answer = '''
Конечно! Вот план на **три дня** в Казани:

1. Кремль и мечеть Кул-Шариф
2. Старо-Татарская слобода
3. Свияжск

```python
def total(days: list[int]) -> int:
    return sum(days)  # бюджет на всю поездку целиком
```

Подробнее: [расписание](https://example.invalid/kazan).''';

const listing = 'total 24\n'
    'drwxr-xr-x 3 root root 4096 Dec 23 10:00 .\n'
    '-rw-r--r-- 1 root root  812 Dec 23 10:00 main.py\n'
    '-rw-r--r-- 1 root root   64 Dec 23 10:00 requirements.txt\n'
    'drwxr-xr-x 2 root root 4096 Dec 23 10:00 tests';

ToolCall step(String id, String command) => call(id, command).call;

ChatMessage steps(String id, String text, List<ToolCall> calls) => ChatMessage(
    id: id,
    conversationId: chatId,
    role: MessageRole.assistant,
    content: text,
    createdAt: DateTime(2026),
    toolCalls: calls);

ChatMessage result(String id, String callId, String text,
        {ToolStatus status = ToolStatus.ok}) =>
    ChatMessage(
        id: id,
        conversationId: chatId,
        role: MessageRole.tool,
        content: text,
        createdAt: DateTime(2026),
        toolResult: ToolResultInfo(callId: callId, status: status));

void main() {
  const enabled = bool.fromEnvironment('SHOTS');

  for (final b in Brightness.values) {
    testWidgets('screens ${b.name}', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      debugDisableShadows = false;
      await tester.runAsync(loadFonts);
      tester.view.physicalSize = const Size(786, 1704);
      tester.view.devicePixelRatio = 2;
      tester.view.padding = const FakeViewPadding(top: 118, bottom: 68);
      tester.view.viewPadding = const FakeViewPadding(top: 118, bottom: 68);
      addTearDown(tester.view.reset);
      final suffix = b.name;
      const secure = ProviderConfig(
        id: 'p',
        name: 'NEAR AI',
        kind: ApiKind.openai,
        baseUrl: 'https://example.invalid/v1',
        privacy: PrivacyMode.nearE2ee,
        models: [
          ModelInfo(id: 'llama-3.3-70b', enabled: true),
          ModelInfo(id: 'deepseek-v3', enabled: true),
        ],
      );
      const plain = ProviderConfig(
        id: 'q',
        name: 'Anthropic',
        kind: ApiKind.anthropic,
        baseUrl: 'https://example.invalid/v1',
        models: [ModelInfo(id: 'claude-sonnet', enabled: true)],
      );

      Future<void> restart() async {
        await tester.pumpWidget(const SizedBox());
        await settle(tester);
      }

      final tables = Harness(providers: const [plain]);
      await tables.seed([
        message('u1', MessageRole.user, 'Сравни планшеты'),
        message('a1', MessageRole.assistant, '''
### Сравнение

| Модель | Экран | Цена, ₽ |
|---|:---:|---:|
| **Альфа** | 11″ | 54 990 |
| Бета<br>`2026` | 12,9″ | 119 990 |

| Модель | Плюсы | Минусы | Кому подойдёт |
|---|---|---|---|
| Альфа | Лёгкая, долго держит заряд и быстро заряжается | Нет стилуса | Для чтения и поездок |
| Бета | Яркий экран | Тяжёлая | Для рисования |

- [x] Экран
- [ ] Стилус

> Цены примерные[^1].

[^1]: На декабрь.'''),
      ]);
      await tables.pump(tester, brightness: b);
      await shot(tester, 'table-$suffix');
      tables.service.delay = const Duration(seconds: 5);
      await tester.enterText(
          find.byKey(const ValueKey('composer-field')), 'Беру Бету');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('send')));
      await tester.pump();
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 70));
        await shot(tester, 'send$i-$suffix');
      }
      await tester.pump(const Duration(seconds: 12));
      await restart();

      final docs = Harness(providers: const [plain]);
      final data = Uint8List(248000);
      docs.filePicker.files = [
        draft('Договор аренды 2026.pdf', data),
        draft('данные.csv', data),
      ];
      await docs.seed([], groups: {ToolGroup.sandbox});
      await docs.vault.repo.saveMessage(
          ChatMessage(
              id: 'u1',
              conversationId: chatId,
              role: MessageRole.user,
              content: 'Проверь договор и сведи данные в таблицу',
              createdAt: DateTime(2026),
              files: const [
                ChatFile(name: 'Договор аренды.pdf', size: 2480000),
                ChatFile(name: 'данные.csv', size: 14200),
              ]),
          fileData: [
            docs.vault.repo.store(data),
            docs.vault.repo.store(data),
          ]);
      await docs.pump(tester, brightness: b);
      await tester.tap(find.byIcon(CupertinoIcons.plus));
      await settle(tester);
      await shot(tester, 'file-menu-$suffix');
      await tester.tap(find.text('Файл'));
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 60)));
        await settle(tester);
      }
      await shot(tester, 'files-$suffix');
      await restart();

      final photos = Harness(providers: const [plain]);
      late final List<ChatImage> pictures;
      await tester.runAsync(() async {
        pictures = [
          await photo(1200, 900),
          await photo(700, 1100, const [Color(0xFF3355AA), Color(0xFFEE8866)]),
          await photo(900, 900, const [Color(0xFFAA3355), Color(0xFFFFEEAA)]),
        ];
      });
      ChatMessage withPhotos(String id, String text, List<ChatImage> images) =>
          ChatMessage(
              id: id,
              conversationId: chatId,
              role: MessageRole.user,
              content: text,
              createdAt: DateTime(2026),
              images: images);
      photos.picker.images = pictures;
      await photos.seed([
        withPhotos('u1', 'Что на фото?', [pictures[0]]),
        message('a1', MessageRole.assistant, 'Закат над морем.'),
        withPhotos('u2', '', pictures),
        message('a2', MessageRole.assistant, 'Три градиента.'),
      ], title: 'Фото');
      await photos.pump(tester, brightness: b);
      await tester.tap(find.byIcon(CupertinoIcons.plus));
      await settle(tester);
      await shot(tester, 'photo-menu-$suffix');
      await tester.tap(find.text('Фото').last);
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)));
        await settle(tester);
      }
      await shot(tester, 'photos-$suffix');
      await restart();

      await Harness(providers: const [plain]).pump(tester, brightness: b);
      await shot(tester, 'empty-$suffix');
      await restart();

      final h = Harness(providers: const [secure, plain]);
      await h.seed([
        message('u1', MessageRole.user, 'Привет!'),
        message('a1', MessageRole.assistant, 'Привет! Чем помочь?'),
        message('u2', MessageRole.user,
            'Хочу поехать в Казань на выходные. Составь маршрут и прикинь бюджет.'),
        message('a2', MessageRole.assistant, answer, reasoning: 'Думаю'),
      ], title: 'Поездка в Казань');
      await h.pump(tester, brightness: b);
      await shot(tester, 'chat-$suffix');

      await tester.tap(find.byKey(const ValueKey('model-selector')));
      await settle(tester);
      await shot(tester, 'models-$suffix');
      await tester.tapAt(const Offset(10, 100));
      await settle(tester);

      await tester.longPress(find.textContaining('Хочу поехать'),
          warnIfMissed: false);
      await settle(tester);
      await shot(tester, 'menu-$suffix');
      await tester.tap(find.text('Изменить'));
      await settle(tester);
      await shot(tester, 'edit-$suffix');
      await tester.tap(find.byIcon(CupertinoIcons.xmark_circle_fill));
      await settle(tester);

      await tester.tap(find.byIcon(CupertinoIcons.plus));
      await settle(tester);
      await shot(tester, 'plus-$suffix');
      await tester.tap(find.text('Параметры'));
      await settle(tester);
      await shot(tester, 'params-$suffix');
      await tester.tapAt(const Offset(10, 100));
      await settle(tester);

      await tester.tap(find.byKey(const ValueKey('privacy-status')));
      await settle(tester);
      await tester.tap(find.text('Проверить снова'));
      await settle(tester);
      await shot(tester, 'attestation-$suffix');
      await tester.tapAt(const Offset(10, 70));
      await settle(tester);

      h.service
        ..delay = const Duration(seconds: 5)
        ..events = const [TextDelta('x')];
      await tester.enterText(
          find.byType(CupertinoTextField).first, 'А что по погоде?');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('send')));
      await settle(tester);
      await shot(tester, 'streaming-$suffix');
      await tester.pump(const Duration(seconds: 6));
      await restart();

      final long = Harness(providers: const [secure]);
      await long.seed([
        for (var i = 0; i < 3; i++) ...[
          message('u$i', MessageRole.user, 'Расскажи подробнее про пункт $i'),
          message('a$i', MessageRole.assistant, answer),
        ],
        message('e', MessageRole.assistant, 'Начало ответа',
            status: MessageStatus.error, error: 'Сервер недоступен'),
      ], title: 'Очень длинное название чата о поездке');
      await long.pump(tester, brightness: b);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 230));
      await settle(tester);
      await shot(tester, 'long-$suffix');
      await restart();
      await long.pump(tester, brightness: b, textScale: 1.5);
      await shot(tester, 'scaled-$suffix');
      await restart();

      // The drawer and tools, on a narrow Android phone.
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.view.physicalSize = const Size(720, 1560);
      final tool = FakeTool()..output = const ToolOutput(listing);
      final agent = Harness(providers: const [plain], tools: [tool]);
      await agent.seed([
        message('u1', MessageRole.user, 'Собери проект и проверь тесты'),
        steps('a1', 'Сначала посмотрю, что внутри.', [step('c1', 'ls -la')]),
        result('r1', 'c1', listing),
        steps('a2', '', [step('c2', 'apt-get install -y python3-pytest')]),
        result('r2', 'c2', 'The user did not allow this.',
            status: ToolStatus.denied),
        steps('a3', '', [step('c3', 'python3 -m unittest')]),
        result('r3', 'c3', 'Ran 3 tests\nFAILED', status: ToolStatus.error),
      ], title: 'Сборка проекта', groups: {
        ToolGroup.sandbox,
        ToolGroup.browser
      });
      await agent.vault.repo.saveConversation(Conversation(
          id: 'old',
          title: 'Поездка в Казань',
          preview: '',
          pinned: true,
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026)));
      await agent.pump(tester, brightness: b);
      await shot(tester, 'header-tools-$suffix');
      await tester.tap(find.text('Команда ls -la'));
      await settle(tester);
      await shot(tester, 'tool-done-$suffix');

      final hold = Completer<ToolOutput>();
      tool
        ..hold = hold
        ..progress = 'Collecting pytest\nDownloading 45%';
      agent.service.script = [
        [
          call('c4', 'cd /root/project && pip install -r requirements.txt && '
              'python3 -m pytest -q --maxfail=3')
        ],
        [const TextDelta('Готово.')],
      ];
      await tester.enterText(
          find.byKey(const ValueKey('composer-field')), 'Ещё раз');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('send')));
      await settle(tester);
      await shot(tester, 'approval-$suffix');
      tester.view.viewInsets = const FakeViewPadding(bottom: 600);
      await settle(tester);
      await shot(tester, 'approval-keyboard-$suffix');
      tester.view.viewInsets = FakeViewPadding.zero;
      await settle(tester);
      await tester.tap(find.text('Разрешить'));
      await settle(tester);
      await tester.tap(find.textContaining('Команда cd /root'));
      await settle(tester);
      await shot(tester, 'tool-running-$suffix');
      hold.complete(const ToolOutput('3 passed'));
      await settle(tester);

      await tester.tap(find.byKey(const ValueKey('tools-chip')));
      await settle(tester);
      await shot(tester, 'tools-sheet-$suffix');
      await tester.tapAt(const Offset(10, 70));
      await settle(tester);
      await tester.tap(find.byIcon(CupertinoIcons.plus));
      await settle(tester);
      await shot(tester, 'plus-tools-$suffix');
      await tester.tapAt(const Offset(350, 200));
      await settle(tester);
      await tester.tap(find.byIcon(CupertinoIcons.chat_bubble));
      await settle(tester);
      await shot(tester, 'drawer-$suffix');
      await restart();

      debugDisableShadows = true;
      debugDefaultTargetPlatformOverride = null;
    }, skip: !enabled);
  }
}
