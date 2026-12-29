import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/core/tools.dart';

import 'harness.dart';
import 'shots_test.dart' show loadFonts, shot;

const shots = bool.fromEnvironment('SHOTS');

/// A chat where the model sent a picture and an archive.
Future<Harness> pump(WidgetTester tester, Brightness brightness) async {
  tester.view
    ..physicalSize = const Size(427, 952)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final h = Harness();
  final photo_ = (await tester.runAsync(() => photo(640, 400)))!;
  await h.seed([
    message('u', MessageRole.user, 'Нарисуй график и пришли данные'),
    ChatMessage(
        id: 'a',
        conversationId: chatId,
        role: MessageRole.assistant,
        content: 'Готовлю файлы.',
        createdAt: DateTime(2026),
        toolCalls: const [
          ToolCall(id: '1', name: 'send_file', arguments: '{}'),
        ]),
  ]);
  await h.vault.repo.saveMessage(
      ChatMessage(
          id: 't',
          conversationId: chatId,
          role: MessageRole.tool,
          content: 'Sent',
          createdAt: DateTime(2026),
          files: [
            ChatFile(
                name: 'график.png',
                size: photo_.bytes.length,
                width: 640,
                height: 400),
            const ChatFile(name: 'данные.zip', size: 1300000),
          ],
          toolResult: const ToolResultInfo(callId: '1', status: ToolStatus.ok)),
      fileData: [
        h.vault.repo.store(photo_.bytes),
        h.vault.repo.store([7]),
      ]);
  await h.vault.repo.saveMessage(
      message('b', MessageRole.assistant, 'Вот график и архив с данными.'));
  await h.pump(tester, brightness: brightness);
  await tester.runAsync(() async {
    for (final e in find.byType(Image).evaluate()) {
      await precacheImage((e.widget as Image).image, e);
    }
  });
  await settle(tester);
  return h;
}

void main() {
  if (shots) setUpAll(loadFonts);

  testWidgets('a file has a size and a download button', (tester) async {
    final h = await pump(tester, Brightness.light);
    expect(find.text('данные'), findsOneWidget);
    expect(find.text('ZIP · 1,2 МБ'), findsOneWidget);
    if (shots) await shot(tester, 'files_light');
    await tester.tap(find.bySemanticsLabel('Скачать'));
    await settle(tester);
    expect(h.saver.saved, {
      'данные.zip': [7]
    });
    expect(find.textContaining('Сохранено в «Загрузки»'), findsOneWidget);
  });

  testWidgets('a picture opens full screen and is saved from the menu',
      (tester) async {
    final h = await pump(tester, Brightness.dark);
    if (shots) await shot(tester, 'files_dark');
    await tester.tap(find.bySemanticsLabel('Изображение график.png'));
    await settle(tester);
    expect(find.bySemanticsLabel('Закрыть'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Действия'));
    await settle(tester);
    if (shots) await shot(tester, 'files_viewer');
    await tester.tap(find.text('Скачать'));
    await settle(tester);
    expect(h.saver.saved.keys, ['график.png']);
  });

  testWidgets('several pictures are a pile that opens into a gallery',
      (tester) async {
    tester.view
      ..physicalSize = const Size(427 * 2, 952 * 2)
      ..devicePixelRatio = 2
      ..padding = const FakeViewPadding(top: 100, bottom: 48);
    addTearDown(tester.view.reset);
    final h = Harness();
    final pictures = (await tester.runAsync(() async => [
          await photo(600, 800),
          await photo(600, 600, const [Color(0xFF3355AA), Color(0xFFEE8866)]),
          await photo(800, 600, const [Color(0xFFAA3355), Color(0xFFFFEEAA)]),
          await photo(600, 800, const [Color(0xFF225522), Color(0xFFBBEEBB)]),
        ]))!;
    await h.seed([
      ChatMessage(
          id: 'u',
          conversationId: chatId,
          role: MessageRole.user,
          content: 'Сделай так же',
          createdAt: DateTime(2026),
          images: pictures.take(3).toList()),
      ChatMessage(
          id: 'a',
          conversationId: chatId,
          role: MessageRole.assistant,
          content: 'Готово, четыре варианта и модели.',
          createdAt: DateTime(2026),
          toolCalls: const [
            ToolCall(id: '1', name: 'send_file', arguments: '{}'),
          ]),
    ]);
    await h.vault.repo.saveMessage(
        ChatMessage(
            id: 't',
            conversationId: chatId,
            role: MessageRole.tool,
            content: 'Sent',
            createdAt: DateTime(2026),
            files: [
              for (final (i, p) in pictures.indexed)
                ChatFile(
                    name: 'вариант ${i + 1}.png',
                    size: p.bytes.length,
                    width: p.width,
                    height: p.height,
                    caption: 'Вариант ${i + 1}, вид спереди'),
              const ChatFile(name: 'knight.glb', size: 20900000),
              const ChatFile(name: 'смета.xlsx', size: 48000),
            ],
            toolResult:
                const ToolResultInfo(callId: '1', status: ToolStatus.ok)),
        fileData: [
          for (final p in pictures) h.vault.repo.store(p.bytes),
          h.vault.repo.store([1]),
          h.vault.repo.store([2]),
        ]);
    await h.pump(tester, brightness: Brightness.dark);
    Future<void> load() async {
      await tester.runAsync(() async {
        for (final e in find.byType(Image).evaluate()) {
          await precacheImage((e.widget as Image).image, e);
        }
      });
      await settle(tester);
    }

    // What is shown in the middle, decoded or not.
    double pictureHeight() => tester
        .getSize(find.descendant(
            of: find.byType(PageView), matching: find.byType(Image)))
        .height;

    await load();
    if (shots) await shot(tester, 'pile');
    expect(find.text('3 изображения'), findsOneWidget);
    expect(find.text('GLB · 20 МБ'), findsOneWidget);
    await tester.tap(find.text('4 изображения'));
    await settle(tester);
    await load();
    expect(pictureHeight(), greaterThan(300));
    if (shots) await shot(tester, 'gallery');
    expect(find.text('1 из 4'), findsOneWidget);
    expect(find.text('Вариант 1, вид спереди'), findsOneWidget);

    await tester.fling(find.byType(PageView), const Offset(-300, 0), 1000);
    await settle(tester);
    expect(find.text('2 из 4'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Изображение 4 из 4'));
    await settle(tester);
    await load();
    expect(find.text('4 из 4'), findsOneWidget);
    if (shots) await shot(tester, 'gallery-last');

    await tester.tap(find.bySemanticsLabel('Действия'));
    await settle(tester);
    await tester.tap(find.text('Скачать все'));
    await settle(tester);
    expect(h.saver.saved, hasLength(4));
    await tester.tap(find.text('OK'));
    await settle(tester);

    // Zoomed in, a drag moves the picture; otherwise down closes.
    final centre = tester.getCenter(find.byType(PageView));
    await tester.tapAt(centre);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(centre);
    await settle(tester);
    await tester.dragFrom(centre, const Offset(0, 200));
    await settle(tester);
    expect(find.byType(PageView), findsOneWidget);
    await tester.tapAt(centre);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(centre);
    await settle(tester);
    await tester.dragFrom(centre, const Offset(0, 200));
    await settle(tester);
    expect(find.byType(PageView), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
