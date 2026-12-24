import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tabou/agent/browser/browser.dart';
import 'package:tabou/ui/browser/browser_pill.dart';
import 'package:tabou/ui/browser/browser_screen.dart';

import '../../agent/browser/fake_platform.dart';
import 'harness.dart';

void main() {
  final address = find.byKey(const ValueKey('address'));

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(address, text);
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Object target) async {
    await tester.tap(switch (target) {
      IconData() => find.byIcon(target),
      Key() => find.byKey(target),
      _ => find.text(target as String),
    });
    await settle(tester);
  }

  testWidgets('the address field opens addresses and searches', (tester) async {
    final platform = FakeBrowserPlatform();
    final b = await pumpBrowser(tester, platform);
    expect(find.text('Введите адрес или запрос.'), findsOneWidget);
    await type(tester, 'example.com/page');
    expect(b.activeTab!.url, 'https://example.com/page');
    // Only the site while not editing.
    expect(find.text('example.com'), findsOneWidget);
    await type(tester, 'погода в Казани');
    expect(b.activeTab!.url, startsWith('https://duckduckgo.com/?q='));
    await type(tester, 'file:///etc');
    expect(find.text('Такой адрес здесь не открывается.'), findsOneWidget);
  });

  testWidgets('touches are blocked until the user takes over', (tester) async {
    var touches = 0;
    final platform = FakeBrowserPlatform();
    final b = await pumpBrowser(tester, platform,
        page: GestureDetector(
            onTap: () => touches++,
            child: const ColoredBox(color: Color(0xFFEEEEEE))));
    await type(tester, 'example.com');
    final page = find.byKey(const ValueKey('page'));
    await tester.tap(page);
    expect(touches, 1);
    expect(find.text('Взять управление'), findsNothing);

    b.beginCall();
    await settle(tester);
    expect(find.text('Модель управляет браузером'), findsOneWidget);
    await tester.tap(page, warnIfMissed: false);
    expect(touches, 1);
    expect(tester.widget<CupertinoTextField>(address).enabled, isFalse);

    await tap(tester, 'Взять управление');
    expect(find.text('Вы управляете'), findsOneWidget);
    await tester.tap(page);
    expect(touches, 2);

    await tap(tester, 'Вернуть модели');
    expect(b.control, BrowserControl.model);
    b.endCall();
    b.runEnded();
    await settle(tester);
    expect(find.text('Модель управляет браузером'), findsNothing);
  });

  testWidgets('shows why the model asks, and notices', (tester) async {
    final platform = FakeBrowserPlatform();
    final b = await pumpBrowser(tester, platform);
    await type(tester, 'example.com');
    b.beginCall();
    b.requestUser('Войдите в аккаунт', Future<void>.delayed(Duration.zero));
    await settle(tester);
    expect(find.text('Войдите в аккаунт'), findsOneWidget);
    platform.emit('notice', {'text': 'Загрузка файлов не поддерживается'});
    await settle(tester);
    expect(find.text('Загрузка файлов не поддерживается'), findsOneWidget);
    await tap(tester, CupertinoIcons.xmark_circle_fill);
    expect(find.text('Загрузка файлов не поддерживается'), findsNothing);
  });

  testWidgets('tabs can be added, switched and closed', (tester) async {
    final platform = FakeBrowserPlatform();
    final b = await pumpBrowser(tester, platform);
    await type(tester, 'one.example');
    await tap(tester, CupertinoIcons.plus);
    expect(b.tabs.length, 2);
    await type(tester, 'two.example');
    await tap(tester, const ValueKey('tabs'));
    expect(find.text('Вкладки'), findsOneWidget);
    await tap(tester, 'https://one.example');
    expect(b.activeTab!.url, 'https://one.example');
    await tap(tester, const ValueKey('tabs'));
    await tester.tap(find.byIcon(CupertinoIcons.xmark).last);
    await settle(tester);
    expect(b.tabs.length, 1);
    await tap(tester, 'Новая вкладка');
    expect(b.tabs.length, 2);
  });

  testWidgets('system back goes through the page history first',
      (tester) async {
    final platform = FakeBrowserPlatform();
    final b = await pumpBrowser(tester, platform,
        home: const Scaffold(body: Center(child: BrowserPill('c'))));
    expect(find.byType(GestureDetector), findsNothing);
    await b.open('https://one.example');
    await settle(tester);
    await tap(tester, 'one.example');
    await type(tester, 'two.example');

    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(BrowserScreen), findsOneWidget);
    expect(b.activeTab!.url, 'https://one.example');
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(BrowserScreen), findsNothing);

    b.beginCall();
    await settle(tester);
    expect(find.text('Модель работает'), findsOneWidget);
    b.runEnded();
    await settle(tester);
  });

  testWidgets('round buttons are at least 44 by 44', (tester) async {
    await pumpBrowser(tester, FakeBrowserPlatform());
    for (final icon in [
      CupertinoIcons.xmark,
      CupertinoIcons.plus,
      CupertinoIcons.chevron_back,
    ]) {
      final size = tester.getSize(find
          .ancestor(of: find.byIcon(icon), matching: find.byType(Tooltip))
          .first);
      expect(size, const Size(44, 44));
    }
  });

  testWidgets('other platforms say that there is no browser', (tester) async {
    await pumpBrowser(tester, FakeBrowserPlatform(isAvailable: false));
    expect(find.text('Браузер работает только на Android.'), findsOneWidget);
  });
}
