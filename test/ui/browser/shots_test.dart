// Renders screenshots for visual review. Run with --dart-define=SHOTS=true.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tabou/ui/browser/browser_pill.dart';

import '../../agent/browser/fake_platform.dart';
import 'harness.dart';

Future<void> loadFonts() async {
  Future<void> load(String family, String path) async {
    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.view(File(path).readAsBytesSync().buffer)));
    await loader.load();
  }

  for (final f in ['Allo', 'CupertinoSystemText', 'CupertinoSystemDisplay']) {
    await load(f, 'assets/fonts/AlloVariable.ttf');
  }
  final icons = '${Platform.environment['HOME']}/.pub-cache/hosted/pub.dev/'
      'cupertino_icons-1.0.9/assets/CupertinoIcons.ttf';
  await load('packages/cupertino_icons/CupertinoIcons', icons);
  await load('CupertinoIcons', icons);
}

Future<void> shot(WidgetTester tester, String name) async {
  await tester.runAsync(() async {
    final view = tester.binding.renderViews.first;
    // ignore: invalid_use_of_protected_member
    final layer = view.layer! as OffsetLayer;
    final image = await layer.toImage(view.paintBounds);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    File('/tmp/shots/browser/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
  });
}

const page = ColoredBox(
  color: Color(0xFFFAFAFA),
  child: Padding(
    padding: EdgeInsets.all(20),
    child: Text('Страница сайта\n\nЗдесь показывается содержимое вкладки.',
        style: TextStyle(
            fontFamily: 'Allo', fontSize: 16, color: Color(0xFF222222))),
  ),
);

void main() {
  const enabled = bool.fromEnvironment('SHOTS');

  for (final b in Brightness.values) {
    testWidgets('browser ${b.name}', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      debugDisableShadows = false;
      await tester.runAsync(loadFonts);
      tester.view.physicalSize = const Size(786, 1704);
      tester.view.devicePixelRatio = 2;
      tester.view.padding = const FakeViewPadding(top: 64, bottom: 48);
      tester.view.viewPadding = const FakeViewPadding(top: 64, bottom: 48);
      addTearDown(tester.view.reset);

      Future<void> reset() async {
        await tester.pumpWidget(const SizedBox());
        await settle(tester);
      }

      final platform = FakeBrowserPlatform();
      final c =
          await pumpBrowser(tester, platform, page: page, brightness: b);
      await shot(tester, 'empty-${b.name}');
      await c.open('http://example.com/long/path');
      await c.open('https://ru.wikipedia.org', newTab: true);
      await settle(tester);
      await shot(tester, 'page-${b.name}');
      c.beginCall();
      await settle(tester);
      await shot(tester, 'model-${b.name}');
      c.requestUser('Войдите в аккаунт: пароль вводить только вам.',
          Future<void>.value());
      await settle(tester);
      await shot(tester, 'asks-${b.name}');
      c.takeOver();
      platform.emit('notice', {'text': 'Загрузка файлов не поддерживается'});
      await settle(tester);
      await shot(tester, 'user-${b.name}');
      c.runEnded();
      c.dismissNotice();
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('tabs')));
      await settle(tester);
      await shot(tester, 'tabs-${b.name}');
      await reset();

      final p2 = FakeBrowserPlatform();
      final c2 = await pumpBrowser(tester, p2,
          brightness: b,
          home: const Scaffold(body: Center(child: BrowserPill('c'))));
      await c2.open('https://ru.wikipedia.org');
      c2.beginCall();
      await settle(tester);
      await shot(tester, 'pill-${b.name}');
      c2.runEnded();
      await reset();

      final c3 = await pumpBrowser(tester, FakeBrowserPlatform(),
          page: page, brightness: b, textScale: 1.6);
      await c3.open('https://example.com');
      c3.beginCall();
      await settle(tester);
      await shot(tester, 'scaled-${b.name}');
      c3.runEnded();
      await reset();

      debugDisableShadows = true;
      debugDefaultTargetPlatformOverride = null;
    }, skip: !enabled);
  }
}
