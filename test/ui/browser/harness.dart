import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tabou/agent/browser/browser.dart';
import 'package:tabou/main.dart';
import 'package:tabou/state/app_state.dart';
import 'package:tabou/ui/browser/browser_screen.dart';
import 'package:tabou/ui/browser/browser_view.dart';
import 'package:tabou/ui/common/theme.dart';

import '../../agent/browser/fake_platform.dart';
import '../../support/fakes.dart';

/// Pumps [home] with a fake browser; [page] stands in for the web page.
Future<BrowserController> pumpBrowser(
  WidgetTester tester,
  FakeBrowserPlatform platform, {
  Widget home = const BrowserScreen('c'),
  Widget page = const ColoredBox(color: Color(0xFFFFFFFF)),
  Brightness brightness = Brightness.light,
  double textScale = 1,
}) async {
  late BrowserController controller;
  await tester.pumpWidget(ProviderScope(
    overrides: [
      vaultProvider.overrideWithValue(FakeVault()),
      browserPlatformProvider.overrideWith((_, _) => platform),
      browserProvider.overrideWith(
          (_, _) => controller = fakeController(platform)),
      browserViewProvider.overrideWithValue((_, _) => page),
    ],
    child: wrapGlass(MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildTheme(brightness),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Consumer(builder: (context, ref, _) {
        ref.watch(browserProvider('c'));
        return home;
      }),
    )),
  ));
  await settle(tester);
  return controller;
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}
