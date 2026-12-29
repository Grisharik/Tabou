import 'dart:async';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Table, debugOnRebuildDirtyWidget;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/core/tools.dart';
import 'package:tabou/agent/sandbox/sandbox.dart';
import 'package:tabou/state/app_state.dart';
import 'package:tabou/state/file_picker.dart';
import 'package:tabou/ui/chat/common.dart';
import 'package:tabou/ui/chat/chat_screen.dart';
import 'package:tabou/ui/chat/sent_files.dart';
import 'package:tabou/ui/chat/message_images.dart';
import 'package:tabou/ui/chat/pictures.dart';
import 'package:tabou/ui/chat/select_text_page.dart';
import 'package:tabou/ui/chat/message_view.dart';

import 'harness.dart';

final field = find.byKey(const ValueKey('composer-field'));
final send = find.byKey(const ValueKey('send'));
final stop = find.byKey(const ValueKey('stop'));

String fieldText(WidgetTester tester) =>
    tester.widget<CupertinoTextField>(field).controller!.text;

Future<List<ChatMessage>> stored(Harness h) => h.vault.repo.messages(chatId);

List<ChatMessage> exchange() => [
      message('u1', MessageRole.user, 'Первый вопрос'),
      message('a1', MessageRole.assistant, 'Первый ответ'),
      message('u2', MessageRole.user, 'Второй вопрос'),
      message('a2', MessageRole.assistant, 'Второй ответ'),
    ];

Future<void> openMenu(WidgetTester tester, String text) async {
  await tester.longPress(find.text(text, findRichText: true));
  await settle(tester);
}

void main() {
  testWidgets('sends and shows the streamed reply', (tester) async {
    final h = Harness();
    await h.pump(tester);
    expect(find.text('О чём поговорим?'), findsOneWidget);
    await tester.enterText(field, 'Здравствуй');
    await tester.pump();
    await tester.tap(send);
    await settle(tester);
    expect(fieldText(tester), isEmpty);
    expect(find.text('Здравствуй', findRichText: true), findsWidgets);
    expect(find.text('Привет!', findRichText: true), findsOneWidget);
    expect((await stored(h)).last.content, 'Привет!');
  });

  testWidgets('stop keeps what arrived', (tester) async {
    final h = Harness();
    h.service
      ..delay = const Duration(seconds: 1)
      ..events = const [TextDelta('Начало'), TextDelta(' конец')];
    await h.pump(tester);
    await tester.enterText(field, 'Вопрос');
    await tester.pump();
    await tester.tap(send);
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(TypingIndicator), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(stop);
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(find.text('Начало', findRichText: true), findsOneWidget);
    expect(find.text('Остановлено'), findsOneWidget);
    expect((await stored(h)).last.status, MessageStatus.stopped);
  });

  testWidgets('only the streaming message rebuilds', (tester) async {
    final h = Harness();
    await h.seed(exchange());
    h.service
      ..delay = const Duration(milliseconds: 500)
      ..events = const [TextDelta('раз'), TextDelta(' два')];
    await h.pump(tester);
    await tester.enterText(field, 'Третий');
    await tester.pump();
    await tester.tap(send);
    await tester.pump(const Duration(milliseconds: 600));

    final rebuilt = <String>[];
    debugOnRebuildDirtyWidget = (element, _) {
      final w = element.widget;
      if (w is MessageView) rebuilt.add(w.message.role.name + w.message.id);
      if (w is MessageBody) rebuilt.add(w.message.content);
    };
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    debugOnRebuildDirtyWidget = null;
    expect(rebuilt, contains('раз два'));
    for (final old in ['u1', 'a1', 'u2', 'a2']) {
      expect(rebuilt.where((r) => r.endsWith(old)), isEmpty);
    }
    expect(rebuilt, isNot(contains('Первый ответ')));
    expect(rebuilt, isNot(contains('Второй ответ')));
    expect(find.text('раз два', findRichText: true), findsOneWidget);
    await settle(tester);
  });

  testWidgets('a failed reply can be retried', (tester) async {
    final h = Harness();
    h.service.events = const [ProviderException('Сервер недоступен')];
    await h.pump(tester);
    await tester.enterText(field, 'Вопрос');
    await tester.pump();
    await tester.tap(send);
    await settle(tester);
    expect(find.text('Сервер недоступен'), findsOneWidget);
    h.service.events = const [TextDelta('Получилось')];
    await tester.tap(find.text('Повторить'));
    await settle(tester);
    expect(find.text('Получилось', findRichText: true), findsOneWidget);
    expect(find.text('Сервер недоступен'), findsNothing);
  });

  testWidgets('editing an answer only saves it', (tester) async {
    final h = Harness();
    await h.seed(exchange());
    await h.pump(tester);
    await tester.enterText(field, 'черновик');
    await openMenu(tester, 'Второй ответ');
    await tester.tap(find.text('Изменить'));
    await settle(tester);
    expect(find.text('Изменение сообщения'), findsOneWidget);
    expect(find.text('Сохранить и отправить'), findsNothing);
    expect(fieldText(tester), 'Второй ответ');
    await tester.enterText(field, 'Исправлено');
    await tester.tap(find.text('Сохранить'));
    await settle(tester);
    expect(find.text('Исправлено', findRichText: true), findsOneWidget);
    expect(find.text('изменено'), findsOneWidget);
    expect(fieldText(tester), 'черновик');
    expect(h.service.requests, isEmpty);
  });

  testWidgets('edit and resend drops everything after', (tester) async {
    final h = Harness();
    await h.seed(exchange());
    await h.pump(tester);
    await openMenu(tester, 'Первый вопрос');
    await tester.tap(find.text('Изменить'));
    await settle(tester);
    await tester.enterText(field, 'Новый вопрос');
    await tester.tap(find.text('Сохранить и отправить'));
    await settle(tester);
    expect([for (final m in await stored(h)) m.content],
        ['Новый вопрос', 'Привет!']);
    expect(find.text('Второй вопрос', findRichText: true), findsNothing);
  });

  testWidgets('cancel leaves the message alone', (tester) async {
    final h = Harness();
    await h.seed(exchange());
    await h.pump(tester);
    await openMenu(tester, 'Первый вопрос');
    await tester.tap(find.text('Изменить'));
    await settle(tester);
    await tester.tap(find.byIcon(CupertinoIcons.xmark_circle_fill));
    await settle(tester);
    expect(find.text('Изменение сообщения'), findsNothing);
    expect(fieldText(tester), isEmpty);
  });

  testWidgets('delete asks first', (tester) async {
    final h = Harness();
    await h.seed(exchange());
    await h.pump(tester);
    await openMenu(tester, 'Второй ответ');
    await tester.tap(find.text('Удалить'));
    await settle(tester);
    expect(find.text('Удалить сообщение?'), findsOneWidget);
    expect(await stored(h), hasLength(4));
    await tester.tap(find.text('Удалить').last);
    await settle(tester);
    expect(await stored(h), hasLength(3));
    expect(find.text('Второй ответ', findRichText: true), findsNothing);
  });

  testWidgets('asking again about an earlier turn asks first', (tester) async {
    final h = Harness();
    await h.seed(exchange());
    await h.pump(tester);
    await openMenu(tester, 'Первый ответ');
    await tester.tap(find.text('Повторить ответ'));
    await settle(tester);
    expect(find.text('Все сообщения после этого будут удалены.'),
        findsOneWidget);
    await tester.tap(find.text('Отмена'));
    await settle(tester);
    expect(await stored(h), hasLength(4));
  });

  testWidgets('copy puts the message on the clipboard', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    final h = Harness();
    await h.seed(exchange());
    await h.pump(tester);
    await openMenu(tester, 'Первый ответ');
    await tester.tap(find.text('Копировать'));
    await settle(tester);
    expect(copied, 'Первый ответ');
  });

  testWidgets('the model can be changed', (tester) async {
    final h = Harness();
    await h.pump(tester);
    expect(find.text('Local · model-a'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('model-selector')));
    await settle(tester);
    expect(find.text('Управление моделями'), findsOneWidget);
    await tester.tap(find.text('model-b'));
    await settle(tester);
    expect(find.text('Local · model-b'), findsOneWidget);
    await tester.enterText(field, 'Вопрос');
    await tester.pump();
    await tester.tap(send);
    await settle(tester);
    expect(h.service.requests.single.modelId, 'model-b');
  });

  testWidgets('without models the draft survives', (tester) async {
    final h = Harness(providers: const []);
    await h.pump(tester);
    expect(find.text('Добавить модель'), findsOneWidget);
    await tester.enterText(field, 'Важный текст');
    await tester.pump();
    await tester.tap(send);
    await settle(tester);
    expect(find.textContaining('Нет включённых моделей'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await settle(tester);
    expect(fieldText(tester), 'Важный текст');
  });

  testWidgets('Enter sends on desktop, Shift+Enter does not', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final h = Harness();
    await h.pump(tester);
    await tester.enterText(field, 'Вопрос');
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(h.service.requests, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(h.service.requests, hasLength(1));
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the keyboard does not learn from the input', (tester) async {
    await Harness().pump(tester);
    expect(
        tester.widget<CupertinoTextField>(field).enableIMEPersonalizedLearning,
        isFalse);
  });

  testWidgets('a sent message rises into its place once', (tester) async {
    final h = Harness();
    await h.seed([for (var i = 0; i < 8; i++) ...exchange().map(
        (m) => message('${m.id}-$i', m.role, m.content))]);
    h.service.delay = const Duration(seconds: 5);
    await h.pump(tester);
    await tester.enterText(field, 'Новый');
    await tester.pump();
    await tester.tap(send);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    final text = find.text('Новый', findRichText: true);
    final tops = <double>[];
    for (var i = 0; i < 12; i++) {
      tops.add(tester.getTopLeft(text).dy);
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(tops.first, greaterThan(tops.last + 10));
    for (var i = 1; i < tops.length; i++) {
      expect(tops[i], lessThanOrEqualTo(tops[i - 1] + .5));
    }
    expect(tops[11], tops[10]);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 6));
    }
    await settle(tester);
  });

  testWidgets('tables, task lists and <br> are shown', (tester) async {
    final h = Harness();
    await h.seed([
      message('a', MessageRole.assistant, '''
| Что | Сколько | Зачем |
|---|---:|---|
| Чай<br>зелёный | 2 | ${'очень длинное пояснение ' * 12} |

- [x] сделано
- [ ] нет'''),
    ]);
    await h.pump(tester);
    expect(find.byType(Table), findsOneWidget);
    expect(find.textContaining('<br>', findRichText: true), findsNothing);
    expect(find.textContaining('|', findRichText: true), findsNothing);
    expect(tester.getSize(find.byType(Table)).width, lessThan(700));
    expect(find.byIcon(CupertinoIcons.checkmark_circle_fill), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('markdown images are never fetched', (tester) async {
    var requests = 0;
    await HttpOverrides.runZoned(() async {
      final h = Harness();
      await h.seed([
        message('a', MessageRole.assistant,
            'Смотрите ![кот](https://evil.invalid/leak?d=secret) '
            '![](data:image/png;base64,AAAA)'),
      ]);
      await h.pump(tester);
    }, createHttpClient: (_) {
      requests++;
      throw StateError('network');
    });
    expect(requests, 0);
    expect(find.byType(Image), findsNothing);
    expect(find.textContaining('evil.invalid/leak?d=secret'), findsOneWidget);
    expect(find.textContaining('кот'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('links show the address instead of opening', (tester) async {
    final h = Harness();
    await h.seed([
      message('a', MessageRole.assistant,
          '[сайт](https://example.invalid/path?q=1)'),
    ]);
    await h.pump(tester);
    await tester.tap(find.text('сайт', findRichText: true));
    await settle(tester);
    expect(find.text('https://example.invalid/path?q=1'), findsOneWidget);
    expect(find.text('Копировать'), findsOneWidget);
  });

  testWidgets('every prefix of a streamed reply renders', (tester) async {
    const sample = '# Заголовок\n\n**жирный** *курсив* ~~x~~ `код` '
        '[ссылка](https://e.invalid) ![a](https://e.invalid/i.png)\n\n'
        '- [x] раз\n- два\n  1. три\n\n> цитата\n\n'
        '| а | б |\n|---|---|\n| 1 | 2 |\n\n```dart\nvoid main() {}\n```\n\n'
        'Сноска[^1] <br> <img src="https://e.invalid/x.png">\n\n[^1]: текст\n';
    final h = Harness();
    h.service
      ..delay = const Duration(milliseconds: 10)
      ..events = [for (final r in sample.runes) TextDelta(String.fromCharCode(r))];
    await h.pump(tester);
    await tester.enterText(field, 'Покажи');
    await tester.pump();
    await tester.tap(send);
    for (var i = 0; i < sample.runes.length + 5; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      expect(tester.takeException(), isNull, reason: 'at step $i');
    }
    await settle(tester);
    expect((await stored(h)).last.content, sample);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('reasoning is collapsed until tapped', (tester) async {
    final h = Harness();
    await h.seed([
      message('a', MessageRole.assistant, 'Ответ', reasoning: 'Ход мыслей'),
    ]);
    await h.pump(tester);
    expect(find.text('Ход мыслей'), findsNothing);
    await tester.tap(find.text('Размышления'));
    await settle(tester);
    expect(find.text('Ход мыслей'), findsOneWidget);
  });

  testWidgets('skipped checks are visible as skipped', (tester) async {
    final h = Harness(providers: [
      provider.copyWith(privacy: PrivacyMode.teeAttested),
    ]);
    await h.pump(tester);
    expect(find.text('Не проверено'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('privacy-status')));
    await settle(tester);
    await tester.tap(find.text('Проверить снова'));
    await settle(tester);
    expect(find.text('Измерения кода'), findsOneWidget);
    expect(find.text('Пропущено'), findsOneWidget);
    expect(find.text('Нет эталонных значений'), findsOneWidget);
    expect(find.text('Intel TDX'), findsOneWidget);
    // Header and sheet title: partial, never plain "verified".
    expect(find.text('Проверено частично'), findsNWidgets(2));
    expect(find.text('Проверено'), findsNothing);
    final icon = tester.widget<Icon>(find.byWidgetPredicate(
        (w) => w is Icon && w.semanticLabel == 'Пропущено'));
    expect(icon.icon, CupertinoIcons.minus_circle);
  });

  testWidgets('parameters and system prompt reach the request', (tester) async {
    final h = Harness();
    await h.vault.repo.saveSystemPrompt(
        const SystemPrompt(id: 's', name: 'Краткий', content: 'Будь краток'));
    await h.pump(tester);
    await tester.tap(find.byKey(const ValueKey('chat-title')));
    await settle(tester);
    await tester.tap(find.text('Краткий'));
    await tester.pump();
    final fields = find.byType(CupertinoTextField);
    expect(fields, findsNWidgets(3));
    Finder labelled(String hint) => find.byWidgetPredicate(
        (w) => w is CupertinoTextField && w.placeholder == hint);
    Future<void> show(Finder f) async {
      await tester.scrollUntilVisible(f, 150,
          scrollable: find
              .descendant(
                  of: find.byType(SheetList), matching: find.byType(Scrollable))
              .first);
      await settle(tester);
    }

    await show(find.text('Максимум токенов ответа'));
    await tester.enterText(labelled('По умолчанию').first, '0,3');
    await tester.enterText(labelled('По умолчанию').last, '100');
    await show(labelled('Все'));
    await tester.enterText(labelled('Все'), '4');
    await show(labelled('Авто: 100000'));
    await tester.enterText(labelled('Авто: 100000'), '20 000');
    await show(find.text('Сохранить'));
    await tester.ensureVisible(find.text('Сохранить'));
    await tester.pump();
    await tester.tap(find.text('Сохранить'));
    await settle(tester);
    await tester.enterText(field, 'Вопрос');
    await tester.pump();
    await tester.tap(send);
    await settle(tester);
    final r = h.service.requests.single;
    expect(r.systemPrompt, endsWith('\n\nБудь краток'));
    expect(r.temperature, 0.3);
    expect(r.maxTokens, 100);
    final saved = (await h.vault.repo.conversations()).single;
    expect((saved.compactAt, saved.imageLimit), (20000, 4));
  });

  testWidgets('the thinking switch reaches the request', (tester) async {
    final h = Harness();
    await h.pump(tester);
    await tester.tap(find.byIcon(CupertinoIcons.plus));
    await settle(tester);
    await tester.tap(find.text('Параметры'));
    await settle(tester);
    await tester.tap(find.text('Вкл.').first, warnIfMissed: false);
    await settle(tester);
    expect(find.textContaining('Ответ дольше'), findsOneWidget);
    await tester.drag(find.text('Температура'), const Offset(0, -400));
    await settle(tester);
    await tester.tap(find.text('Сохранить'));
    await settle(tester);
    await tester.enterText(field, 'Вопрос');
    await tester.pump();
    await tester.tap(send);
    await settle(tester);
    expect(h.service.requests.single.thinking, ThinkingMode.on);
  });

  testWidgets('photos: pick, remove, send without text, view, delete',
      (tester) async {
    final h = Harness();
    h.picker.images = (await tester.runAsync(
        () async => [await photo(400, 300), await photo(30, 900)]))!;
    await h.pump(tester);
    await tester.tap(find.byIcon(CupertinoIcons.plus));
    await settle(tester);
    await tester.tap(find.text('Фото'));
    await settle(tester);
    expect(find.byType(DraftImages), findsOneWidget);
    final remove = find.descendant(
        of: find.byType(DraftImages), matching: find.byType(CupertinoButton));
    expect(remove, findsNWidgets(2));
    await tester.tap(remove.first);
    await tester.pump();
    expect(remove, findsOneWidget);
    await tester.tap(send);
    await settle(tester);

    expect(find.byType(DraftImages), findsNothing);
    final sent = h.service.requests.single.messages.single;
    expect((sent.content, sent.images.single.height), ('', 900));
    expect((await stored(h)).first.images, hasLength(1));
    expect((await h.vault.repo.conversations()).single.title, 'Фото');

    await tester.tap(find.byType(Pictures));
    await settle(tester);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.tap(find.byIcon(CupertinoIcons.xmark));
    await settle(tester);
    await tester.longPress(find.byType(Pictures));
    await settle(tester);
    expect(find.text('Копировать'), findsNothing);
    await tester.tap(find.text('Удалить'));
    await settle(tester);
    await tester.tap(find.text('Удалить').last);
    await settle(tester);
    expect(find.byType(Pictures), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('files: put into the folder of the chat and named to the model',
      (tester) async {
    final h = Harness();
    final folder = Directory('${h.home.path}/chat-1');
    final data = Uint8List.fromList([1, 2, 3]);
    h.filePicker.files = [
      draft('.env', data),
      draft('отчёт за май.pdf', data),
    ];
    // Real processes do the work.
    Future<void> work() async {
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 60)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await h.pump(tester);
    Future<void> attach() async {
      await tester.tap(find.byIcon(CupertinoIcons.plus));
      await settle(tester);
      await tester.tap(find.text('Файл'));
      await work();
      expect(find.byType(DraftFiles), findsOneWidget);
    }

    await attach();
    await tester.tap(find.byIcon(CupertinoIcons.xmark_circle_fill).first);
    await tester.pump();
    await tester.enterText(field, 'Что внутри?');
    await tester.pump();
    await tester.tap(send);
    await work();
    await settle(tester);

    expect(find.byType(DraftFiles), findsNothing);
    expect(File('${folder.path}/отчёт за май.pdf').readAsBytesSync(), data);
    expect(find.text('отчёт за май'), findsOneWidget);
    final asked = h.service.requests.single.messages.single.content;
    expect(asked, startsWith('Что внутри?'));
    expect(asked, contains('/root/chats/chat-1/отчёт за май.pdf (3 bytes)'));
    final kept = (await stored(h)).first;
    expect(kept.content, 'Что внутри?');
    expect(await h.vault.repo.fileData(kept.id, 0), data);
    expect((await h.vault.repo.conversations()).single.tools,
        {ToolGroup.sandbox});

    // The same name again does not replace what is there.
    await attach();
    await tester.tap(send);
    await work();
    await settle(tester);
    expect(find.text('отчёт за май-2'), findsOneWidget);
    expect(h.service.requests.last.messages.last.content,
        contains('/root/chats/chat-1/.env (3 bytes)'));
    expect(folder.listSync(), hasLength(3));

    h.sandbox.failure = const SandboxException('Нет приложения среды.');
    await tester.tap(find.byIcon(CupertinoIcons.plus));
    await settle(tester);
    await tester.tap(find.text('Файл'));
    await work();
    expect(find.text('Нужна среда Ubuntu'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a file can be dropped while it is being sent', (tester) async {
    final h = Harness();
    final source = StreamController<Uint8List>();
    addTearDown(source.close);
    h.filePicker.files = [
      DraftFile('big.bin', () => source.stream, size: 200),
    ];
    Future<void> work() async {
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 60)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await h.pump(tester);
    await tester.tap(find.byIcon(CupertinoIcons.plus));
    await settle(tester);
    await tester.tap(find.text('Файл'));
    await work();
    await tester.enterText(field, 'Смотри');
    await tester.pump();
    await tester.tap(send);
    await work();
    source.add(Uint8List(50));
    await work();
    expect(find.text('25%'), findsOneWidget);
    await tester.tap(find.byIcon(CupertinoIcons.xmark_circle_fill));
    source.add(Uint8List(50));
    await work();
    expect(find.byType(DraftFiles), findsNothing);
    expect(h.service.requests, isEmpty);
    expect(find.text('Смотри'), findsOneWidget);
    expect(h.vault.repo.stored, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a message with a file is sent after its screen is gone',
      (tester) async {
    final h = Harness();
    final source = StreamController<Uint8List>();
    h.filePicker.files = [DraftFile('big.bin', () => source.stream)];
    Future<void> work() async {
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 60)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await h.pump(tester);
    await tester.tap(find.byIcon(CupertinoIcons.plus));
    await settle(tester);
    await tester.tap(find.text('Файл'));
    await work();
    await tester.enterText(field, 'Смотри');
    await tester.pump();
    await tester.tap(send);
    await work();
    source.add(Uint8List(50));
    await work();
    final context = tester.element(find.byType(ChatScreen));
    final active =
        ProviderScope.containerOf(context).read(activeRepliesProvider);
    expect(active.running, [chatId]);
    unawaited(Navigator.of(context).pushReplacement(
        PageRouteBuilder<void>(pageBuilder: (_, _, _) => const SizedBox())));
    await settle(tester);
    expect(find.byType(ChatScreen), findsNothing);
    unawaited(source.close());
    await work();
    await settle(tester);
    expect(h.service.requests, hasLength(1));
    expect((await stored(h)).first.files.single.size, 50);
    expect(active.running, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a rejected request with a photo explains why', (tester) async {
    final h = Harness();
    h.picker.images = [(await tester.runAsync(() => photo(4, 3)))!];
    h.service.events = const [ProviderException('Ошибка', statusCode: 400)];
    await h.pump(tester);
    await tester.tap(find.byIcon(CupertinoIcons.plus));
    await settle(tester);
    await tester.tap(find.text('Фото'));
    await settle(tester);
    await tester.tap(send);
    await settle(tester);
    expect(find.textContaining('возможно, эта модель их не'), findsOneWidget);
  });

  testWidgets('a part of a message can be selected and copied',
      (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    final h = Harness();
    await h.seed([
      message('u', MessageRole.user, 'Вопрос'),
      message('a', MessageRole.assistant, 'Первое слово и **второе**.'),
    ]);
    await h.pump(tester);
    await tester.longPress(find.textContaining('Первое'));
    await settle(tester);
    await tester.tap(find.text('Выбрать текст'));
    await settle(tester);
    final text = find.descendant(
        of: find.byType(SelectTextPage), matching: find.textContaining('Перв'));
    await tester.longPressAt(tester.getTopLeft(text) + const Offset(12, 10));
    await settle(tester);
    await tester.tap(find.text('Копировать'));
    await settle(tester);
    expect(copied, 'Первое');
  });

  testWidgets('a broken reply offers to continue', (tester) async {
    final h = Harness();
    h.service.script = [
      [const TextDelta('Начало '), const ProviderException('Нет сети')],
      [const TextDelta('и конец')],
    ];
    await h.pump(tester);
    await tester.enterText(field, 'Привет');
    await tester.pump();
    await tester.tap(send);
    await settle(tester);
    expect(find.text('Повторить'), findsNothing);
    await tester.tap(find.text('Продолжить'));
    await settle(tester);
    expect(find.textContaining('Начало и конец'), findsOneWidget);
    expect(find.text('Продолжить'), findsNothing);
  });

  testWidgets('auto-scroll follows only while at the bottom', (tester) async {
    final h = Harness();
    await h.seed([
      for (var i = 0; i < 40; i++)
        message('m$i', i.isEven ? MessageRole.user : MessageRole.assistant,
            'Сообщение номер $i'),
    ]);
    await h.pump(tester);
    final position =
        tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    expect(position.extentAfter, lessThan(1));
    expect(find.byIcon(CupertinoIcons.arrow_down), findsNothing);

    h.service
      ..delay = const Duration(milliseconds: 200)
      ..events = [for (var i = 0; i < 10; i++) TextDelta('строка $i\n\n')];
    await tester.enterText(field, 'Ещё');
    await tester.pump();
    await tester.tap(send);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pump();
    expect(position.extentAfter, lessThan(1));

    await tester.drag(find.byType(CustomScrollView), const Offset(0, 500));
    await tester.pump(const Duration(milliseconds: 100));
    final where = position.pixels;
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(position.pixels, where);
    expect(find.byIcon(CupertinoIcons.arrow_down), findsOneWidget);
    await tester.tap(find.byIcon(CupertinoIcons.arrow_down));
    await settle(tester);
    expect(position.extentAfter, lessThan(1));
  });

  testWidgets('a very long chat opens at its end and loads pages upwards',
      (tester) async {
    final h = Harness();
    await h.seed([
      for (var i = 0; i < 3000; i++)
        message('m$i', i.isEven ? MessageRole.user : MessageRole.assistant,
            'Сообщение номер $i${'\nстрока' * (i % 7)}'),
    ]);
    final built = <String>{};
    debugOnRebuildDirtyWidget = (e, _) {
      if (e.widget case MessageView(:final message)) built.add(message.id);
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    await h.pump(tester);
    expect(find.textContaining('Сообщение номер 2999', findRichText: true),
        findsOneWidget);
    // Neither laid out nor read from the database.
    expect(built.length, lessThan(100));
    final container = ProviderScope.containerOf(
        tester.element(find.byType(CustomScrollView)));
    int loaded() =>
        container.read(chatProvider(chatId)).value!.messages.length;
    expect(loaded(), lessThan(200));
    final position =
        tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    expect(position.extentAfter, lessThan(1));

    // Pages come in without moving what is on the screen.
    final before = loaded();
    for (var i = 0; i < 40; i++) {
      await tester.drag(
          find.byType(CustomScrollView), const Offset(0, 400));
      await tester.pump(const Duration(milliseconds: 60));
    }
    await settle(tester);
    expect(loaded(), greaterThan(before));
    expect(loaded(), lessThan(1000));
    final texts = tester
        .widgetList<MessageView>(find.byType(MessageView))
        .map((w) => int.parse(w.message.id.substring(1)))
        .toList()
      ..sort();
    expect(texts.last, lessThan(2900));
    expect([for (var i = 0; i < texts.length; i++) texts.first + i], texts);
    final at = position.pixels;
    await tester.pump(const Duration(seconds: 1));
    expect(position.pixels, at);

    built.clear();
    await tester.tap(find.byIcon(CupertinoIcons.arrow_down));
    await settle(tester);
    expect(position.extentAfter, lessThan(1));
    expect(find.textContaining('Сообщение номер 2999', findRichText: true),
        findsOneWidget);
    expect(built.length, lessThan(100));

    // The model still gets all of it.
    await tester.enterText(field, 'Ещё');
    await tester.pump();
    await tester.tap(send);
    await settle(tester);
    expect(h.service.requests.last.messages, hasLength(3001));
    expect(tester.takeException(), isNull);
  });

  testWidgets('secondary click opens the menu on desktop', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final h = Harness();
    await h.seed(exchange());
    await h.pump(tester);
    for (final text in ['Второй ответ', 'Второй вопрос']) {
      await tester.tap(find.text(text, findRichText: true),
          buttons: kSecondaryButton);
      await settle(tester);
      expect(find.text('Копировать'), findsOneWidget);
      await tester.tapAt(const Offset(5, 5));
      await settle(tester);
    }
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a reply that failed with no text can be deleted',
      (tester) async {
    final h = Harness();
    await h.seed([
      message('u', MessageRole.user, 'Вопрос'),
      message('e', MessageRole.assistant, '',
          status: MessageStatus.error, error: 'Сбой'),
    ]);
    await h.pump(tester);
    await openMenu(tester, 'Сбой');
    expect(find.text('Копировать'), findsNothing);
    await tester.tap(find.text('Удалить'));
    await settle(tester);
    await tester.tap(find.text('Удалить').last);
    await settle(tester);
    expect(await stored(h), hasLength(1));
  });

  testWidgets('many models can be searched', (tester) async {
    final h = Harness(providers: [
      provider.copyWith(models: [
        for (var i = 0; i < 12; i++) ModelInfo(id: 'model-$i', enabled: true),
      ]),
    ]);
    await h.pump(tester);
    await tester.tap(find.byKey(const ValueKey('model-selector')));
    await settle(tester);
    await tester.enterText(find.byType(CupertinoSearchTextField), 'model-11');
    await settle(tester);
    expect(find.text('model-3'), findsNothing);
    await tester.tap(find.text('model-11').last);
    await settle(tester);
    expect(find.text('Local · model-11'), findsOneWidget);
  });

  testWidgets('the composer and the last message stay above the keyboard',
      (tester) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final h = Harness();
    await h.seed([
      for (var i = 0; i < 30; i++)
        message('m$i', MessageRole.user, 'Сообщение номер $i'),
    ]);
    await h.pump(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 336);
    await settle(tester);
    final composerTop = tester.getTopLeft(field).dy;
    expect(tester.getBottomLeft(field).dy, lessThan(852 - 336));
    expect(tester.getBottomLeft(find.text('Сообщение номер 29')).dy,
        lessThan(composerTop));
  });

  testWidgets('large text does not overflow', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final h = Harness(providers: [
      provider.copyWith(privacy: PrivacyMode.teeAttested),
    ]);
    await h.seed([
      ...exchange(),
      message('e', MessageRole.assistant, '',
          status: MessageStatus.error, error: 'Очень длинный текст ошибки ' * 4),
    ], title: 'Очень длинное название чата, которое не помещается');
    await h.pump(tester, textScale: 1.5);
    expect(tester.takeException(), isNull);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 120));
    await settle(tester);
    await openMenu(tester, 'Второй ответ');
    expect(find.text('Копировать'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tapAt(const Offset(5, 5));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('privacy-status')));
    await settle(tester);
    expect(tester.takeException(), isNull);
  });
}
