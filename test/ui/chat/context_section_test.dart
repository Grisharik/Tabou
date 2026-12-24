import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/l10n/l10n.dart';
import 'package:tabou/ui/chat/common.dart';

import 'harness.dart';
import 'shots_test.dart' show loadFonts, shot;

const _shots = bool.fromEnvironment('SHOTS');

void main() {
  Future<Harness> open(WidgetTester tester,
      {Brightness brightness = Brightness.light}) async {
    final h = Harness();
    final pictures = [
      for (var i = 0; i < 4; i++)
        (await tester.runAsync(() => photo(40, 30)))!,
    ];
    await h.seed([
      for (var i = 0; i < 4; i++) ...[
        message('u$i', MessageRole.user, 'Вопрос $i ${'слово ' * 500}')
            .copyWith(images: [pictures[i]]),
        message('a$i', MessageRole.assistant, 'Ответ $i ${'слово ' * 900}'),
      ],
    ]);
    h.service.respond = (r) async* {
      yield const TextDelta('Краткая суть разговора');
    };
    await h.pump(tester, brightness: brightness);
    await tester.tap(find.byIcon(CupertinoIcons.plus));
    await settle(tester);
    await tester.tap(find.text('Параметры'));
    await settle(tester);
    return h;
  }

  testWidgets('shows what takes the context and compresses it',
      (tester) async {
    final h = await open(tester);
    expect(find.text('Картинки: 4'), findsOneWidget);
    expect(find.text('Ваши сообщения'), findsOneWidget);
    await tester.tap(find.text('Оставить последние').first,
        warnIfMissed: false);
    await settle(tester);
    final keep = find.byWidgetPredicate(
        (w) => w is CupertinoTextField && w.placeholder == '10');
    await tester.enterText(keep, '0');
    final button = find.text('Сжать контекст');
    await tester.ensureVisible(button);
    await settle(tester);
    await tester.tap(button);
    await settle(tester);
    expect(find.textContaining('целое число больше нуля'), findsOneWidget);
    await tester.enterText(keep, '2');
    final list = find
        .descendant(
            of: find.byType(SheetList), matching: find.byType(Scrollable))
        .first;
    await tester.scrollUntilVisible(find.text('Сохранить'), 200,
        scrollable: list);
    await tester.scrollUntilVisible(button, -200, scrollable: list);
    await tester.ensureVisible(button);
    await settle(tester);
    await tester.tap(button);
    await settle(tester);
    expect(find.text('Картинки: 1'), findsOneWidget);
    expect(find.text('Пересказ начала'), findsOneWidget);
    final all = await h.vault.repo.messages(chatId);
    expect(all.last.summaryOf, 'a2');
    expect(tester.takeException(), isNull);
  });

  for (final language in AppLanguage.values) {
    testWidgets('fits a small phone in ${language.name}', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final h = Harness();
      await h.seed([
        message('u', MessageRole.user, 'word ' * 90000),
        message('a', MessageRole.assistant, 'word ' * 900),
      ]);
      currentLanguage = language;
      addTearDown(() => currentLanguage = AppLanguage.ru);
      await h.pump(tester, textScale: 1.3);
      await tester.tap(find.byIcon(CupertinoIcons.plus));
      await settle(tester);
      await tester.tap(find.text(tr('Parameters')));
      await settle(tester);
      expect(find.text(tr('Your messages')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final b in Brightness.values) {
    testWidgets('looks ${b.name}', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await tester.runAsync(loadFonts);
      tester.view.physicalSize = const Size(786, 1704);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await open(tester, brightness: b);
      await shot(tester, 'context-${b.name}');
      await tester.tap(find.text('Оставить последние').first,
          warnIfMissed: false);
      await settle(tester);
      await tester.drag(find.text('Инструкции'), const Offset(0, -500));
      await settle(tester);
      await shot(tester, 'context-${b.name}-2');
      debugDefaultTargetPlatformOverride = null;
    }, skip: !_shots);
  }
}
