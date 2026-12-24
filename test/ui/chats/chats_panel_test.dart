import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/ui/chats/chat_row.dart';
import 'package:tabou/ui/chats/chats_panel.dart';
import 'package:tabou/ui/chats/date_label.dart';

import '../../support/fakes.dart';
import '../settings/harness.dart';

Future<FakeVault> _vault() async {
  final vault = FakeVault();
  var i = 0;
  for (final (id, title, text) in [
    ('a', 'Рецепт борща', 'свёкла и капуста'),
    ('b', 'Отпуск', 'билеты в Казань'),
  ]) {
    final at = DateTime.now().subtract(Duration(days: i++));
    await vault.repo.saveConversation(
        Conversation(id: id, title: title, createdAt: at, updatedAt: at));
    await vault.repo.saveMessage(ChatMessage(
        id: 'm$id',
        conversationId: id,
        role: MessageRole.user,
        content: text,
        createdAt: at));
  }
  return vault;
}

Finder _row(String title) =>
    find.ancestor(of: find.text(title), matching: find.byType(ChatRow));

Future<void> _menu(WidgetTester tester, String title, String action) async {
  await tester.longPress(_row(title));
  await settle(tester);
  await tester.tapAndSettle(find.text(action).last);
}

void main() {
  test('date labels', () {
    final now = DateTime(2026, 12, 23, 15);
    expect(chatDateLabel(DateTime(2026, 12, 23, 9, 5), now), '09:05');
    expect(chatDateLabel(DateTime(2026, 12, 22, 23, 59), now), 'Вчера');
    expect(chatDateLabel(DateTime(2026, 12, 18), now), 'Пятница');
    expect(chatDateLabel(DateTime(2026, 12, 16), now), '16.12.26');
  });

  testWidgets('searches titles and message text', (tester) async {
    usePhone(tester);
    await tester.pumpWidget(testApp(ChatsPanel(onOpen: (_) {}), vault: await _vault()));
    await settle(tester);
    expect(find.byType(ChatRow), findsNWidgets(2));

    await tester.enterText(find.byType(EditableText), 'казань');
    await settle(tester);
    expect(_row('Отпуск'), findsOneWidget);
    expect(_row('Рецепт борща'), findsNothing);

    await tester.enterText(find.byType(EditableText), 'zzz');
    await settle(tester);
    expect(find.text('Ничего не найдено'), findsOneWidget);

    await tester.enterText(find.byType(EditableText), '');
    await settle(tester);
    expect(find.byType(ChatRow), findsNWidgets(2));
  });

  testWidgets('renames and pins from the row menu', (tester) async {
    usePhone(tester);
    final vault = await _vault();
    await tester.pumpWidget(testApp(ChatsPanel(onOpen: (_) {}), vault: vault));
    await settle(tester);

    await _menu(tester, 'Отпуск', 'Переименовать');
    await tester.enterText(field('rename'), 'Поездка');
    await tester.tapAndSettle(find.text('Сохранить'));
    expect(_row('Поездка'), findsOneWidget);

    await _menu(tester, 'Поездка', 'Закрепить');
    final list = await vault.repo.conversations();
    expect(list.first.id, 'b');
    expect(list.first.pinned, isTrue);
    expect(find.bySemanticsLabel(RegExp('Закреплён')), findsOneWidget);
  });

  testWidgets('deletes only after confirmation', (tester) async {
    usePhone(tester);
    final vault = await _vault();
    await tester.pumpWidget(testApp(ChatsPanel(onOpen: (_) {}), vault: vault));
    await settle(tester);

    await _menu(tester, 'Отпуск', 'Удалить');
    await tester.tapAndSettle(find.text('Отмена'));
    expect(await vault.repo.conversations(), hasLength(2));

    await tester.drag(_row('Отпуск'), const Offset(-200, 0));
    await settle(tester);
    await tester.tap(find.byIcon(CupertinoIcons.trash_fill).last);
    await settle(tester);
    await tester.tapAndSettle(find.descendant(
        of: find.byType(GlassDialog), matching: find.text('Удалить')));
    expect((await vault.repo.conversations()).single.id, 'a');
    expect(_row('Отпуск'), findsNothing);
  });

  testWidgets('choosing a chat or a new one reports it', (tester) async {
    usePhone(tester);
    final opened = <String>[];
    await tester.pumpWidget(
        testApp(ChatsPanel(onOpen: opened.add), vault: await _vault()));
    await settle(tester);
    await tester.tap(_row('Отпуск'));
    await tester.tap(find.byIcon(CupertinoIcons.square_pencil));
    await settle(tester);
    expect(opened.first, 'b');
    expect(opened, hasLength(2));
    expect(find.byIcon(CupertinoIcons.chevron_back), findsNothing);
    expect(find.byIcon(CupertinoIcons.settings), findsNothing);
  });

  testWidgets('empty list and large text on a narrow phone', (tester) async {
    usePhone(tester, const Size(320, 640));
    await tester.pumpWidget(
        testApp(ChatsPanel(onOpen: (_) {}), vault: FakeVault(), textScale: 1.5));
    await settle(tester);
    expect(find.text('Чатов пока нет'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(testApp(ChatsPanel(onOpen: (_) {}),
        vault: await _vault(), textScale: 1.5));
    await settle(tester);
    expect(tester.takeException(), isNull);
  });
}
