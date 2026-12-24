import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/ui/chats/chat_row.dart';
import 'package:tabou/ui/chats/chats_panel.dart';
import 'package:tabou/ui/common/round_button.dart';

import 'harness.dart';

final panel = find.byType(ChatsPanel);
final scrim = find.byKey(const ValueKey('drawer-scrim'));

void phone(WidgetTester tester, [Size size = const Size(360, 780)]) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<Harness> chatWithOther(WidgetTester tester,
    {String answer = 'Ответ'}) async {
  phone(tester);
  final h = Harness();
  await h.seed([
    message('u', MessageRole.user, 'Вопрос'),
    message('a', MessageRole.assistant, answer),
  ], title: 'Этот чат');
  await h.vault.repo.saveConversation(Conversation(
      id: 'other',
      title: 'Другой чат',
      createdAt: DateTime(2025),
      updatedAt: DateTime(2025)));
  await h.pump(tester);
  return h;
}

Future<void> swipe(WidgetTester tester, Offset from, double dx) async {
  await tester.timedDragFrom(
      from, Offset(dx, 0), const Duration(milliseconds: 300));
  await settle(tester);
}

void main() {
  testWidgets('swipes open and closed, built only while shown',
      (tester) async {
    await chatWithOther(tester);
    expect(panel, findsNothing);
    await swipe(tester, const Offset(300, 400), -220);
    expect(panel, findsOneWidget);
    expect(tester.getSize(panel).width, closeTo(360 * .86, .5));
    expect(tester.getTopRight(panel).dx, closeTo(360, .5));
    await swipe(tester, const Offset(150, 500), 250);
    expect(panel, findsNothing);
    // To the right there is nothing to open.
    await swipe(tester, const Offset(60, 400), 250);
    expect(panel, findsNothing);
  });

  testWidgets('a short slow swipe falls back', (tester) async {
    await chatWithOther(tester);
    await tester.timedDragFrom(const Offset(300, 400), const Offset(-60, 0),
        const Duration(seconds: 1));
    await settle(tester);
    expect(panel, findsNothing);
    // A fling counts even when short.
    await tester.flingFrom(const Offset(300, 400), const Offset(-80, 0), 1500);
    await settle(tester);
    expect(panel, findsOneWidget);
  });

  testWidgets('the button opens, the dimmed chat and back close',
      (tester) async {
    await chatWithOther(tester);
    await tester.tap(find.bySemanticsLabel('Чаты').first);
    await settle(tester);
    expect(panel, findsOneWidget);
    expect(find.semantics.byLabel('Настройки'), findsNothing);
    await tester.tapAt(const Offset(20, 400));
    await settle(tester);
    expect(panel, findsNothing);
    expect(find.semantics.byLabel('Настройки'), findsOne);

    await tester.tap(find.byIcon(CupertinoIcons.chat_bubble));
    await settle(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(panel, findsNothing);
  });

  testWidgets('the keyboard goes away when it opens', (tester) async {
    await chatWithOther(tester);
    await tester.tap(find.byKey(const ValueKey('composer-field')));
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    await swipe(tester, const Offset(300, 400), -220);
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('the open chat just closes, another replaces it',
      (tester) async {
    await chatWithOther(tester);
    await tester.tap(find.byIcon(CupertinoIcons.chat_bubble));
    await settle(tester);
    await tester.tap(find.descendant(of: panel, matching: find.text('Этот чат')));
    await settle(tester);
    expect(panel, findsNothing);
    await tester.tap(find.byIcon(CupertinoIcons.chat_bubble));
    await settle(tester);
    await tester.tap(find.text('Другой чат'));
    await settle(tester);
    expect(panel, findsNothing);
    expect(find.text('Другой чат'), findsOneWidget);
    expect(find.text('Вопрос'), findsNothing);
  });

  testWidgets('row actions keep the left swipe', (tester) async {
    await chatWithOther(tester);
    await tester.tap(find.byIcon(CupertinoIcons.chat_bubble));
    await settle(tester);
    final row = find.ancestor(
        of: find.text('Другой чат'), matching: find.byType(ChatRow));
    await tester.drag(row, const Offset(-200, 0));
    await settle(tester);
    expect(find.byIcon(CupertinoIcons.trash_fill), findsOneWidget);
    expect(panel, findsOneWidget);
    // Swiping right closes the row first, then the drawer.
    await tester.drag(row, const Offset(200, 0));
    await settle(tester);
    expect(find.byIcon(CupertinoIcons.trash_fill), findsNothing);
    expect(panel, findsOneWidget);
    await tester.drag(row, const Offset(250, 0));
    await settle(tester);
    expect(panel, findsNothing);
  });

  testWidgets('code and tables scroll without opening it', (tester) async {
    final long = 'x' * 200;
    await chatWithOther(tester,
        answer: '```\n$long\n```\n\n| а | б |\n|---|---|\n| $long | 2 |');
    for (final text in [find.text(long), find.text(long, findRichText: true)]) {
      final target = text.evaluate().length == 1 ? text : text.first;
      final at = tester.getTopLeft(target) + const Offset(150, 5);
      await swipe(tester, at, -100);
      expect(panel, findsNothing);
      expect(tester.getTopLeft(target).dx, lessThan(at.dx - 200));
    }
  });

  testWidgets('a wide window uses the button and a 400 pt panel',
      (tester) async {
    await chatWithOther(tester);
    tester.view.physicalSize = const Size(1200, 800);
    await settle(tester);
    await tester.tap(find.byIcon(CupertinoIcons.chat_bubble));
    await settle(tester);
    expect(tester.getSize(panel).width, 400);
    expect(tester.getSize(find.text('Другой чат')).width, greaterThan(50));
    expect(tester.takeException(), isNull);
  });

  testWidgets('without animations it jumps', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await chatWithOther(tester);
    await tester.tap(find.byIcon(CupertinoIcons.chat_bubble));
    await tester.pump();
    expect(tester.getTopRight(panel).dx, closeTo(360, .5));
  });

  testWidgets('icon buttons are true circles clear of the title',
      (tester) async {
    phone(tester);
    final h = Harness();
    h.picker.images = const [];
    await h.seed([
      for (var i = 0; i < 30; i++)
        message('m$i', MessageRole.user, 'Сообщение $i'),
    ], title: 'Очень длинное название чата, которое не помещается');
    await h.pump(tester);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 400));
    await settle(tester);
    final buttons = find.byType(RoundButton);
    // Gear, new chat, chats, plus, down.
    expect(buttons, findsNWidgets(5));
    for (final e in buttons.evaluate()) {
      expect(e.size, const Size(44, 44),
          reason: (e.widget as RoundButton).label);
    }
    final title = tester.getRect(find.byKey(const ValueKey('chat-title')));
    final left = tester.getRect(find.byWidgetPredicate(
        (w) => w is RoundButton && w.label == 'Новый чат'));
    final right = tester.getRect(find.byWidgetPredicate(
        (w) => w is RoundButton && w.label == 'Чаты'));
    expect(title.left, greaterThanOrEqualTo(left.right));
    expect(title.right, lessThanOrEqualTo(right.left));
    expect(title.center.dx, closeTo(180, .5));
    expect(right.right, closeTo(348, .5));
  });
}
