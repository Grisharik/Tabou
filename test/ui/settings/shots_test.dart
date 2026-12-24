// Screenshots of the agent settings for visual review. Run with
// --dart-define=SHOTS=true.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/agent/agent_providers.dart';
import 'package:tabou/agent/sandbox/sandbox.dart';
import 'package:tabou/core/tools.dart';
import 'package:tabou/ui/settings/about_screen.dart';
import 'package:tabou/ui/settings/agent_settings_screen.dart';
import 'package:tabou/ui/settings/network_security_screen.dart';

import '../../support/fakes.dart';
import 'harness.dart';
import 'scripted_sandbox.dart';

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
  for (final f in ['Allo', 'CupertinoSystemText', 'CupertinoSystemDisplay']) {
    await load(f, ['assets/fonts/AlloVariable.ttf']);
  }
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
    File('/tmp/shots/settings/$name.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(data!.buffer.asUint8List());
  });
}

void main() {
  const enabled = bool.fromEnvironment('SHOTS');

  for (final b in Brightness.values) {
    testWidgets('agent settings ${b.name}', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      debugDisableShadows = false;
      await tester.runAsync(loadFonts);
      tester.view.physicalSize = const Size(786, 1704);
      tester.view.devicePixelRatio = 2;
      tester.view.padding = const FakeViewPadding(top: 96, bottom: 48);
      tester.view.viewPadding = const FakeViewPadding(top: 96, bottom: 48);
      addTearDown(tester.view.reset);
      final vault = FakeVault();
      await vault.repo.saveAgentSettings(const AgentSettings(
        rules: {RuleKey.command: RuleChoice.allow},
        instructions: 'Не удаляй файлы без вопроса.',
        mcpServers: [
          McpServerConfig(name: 'github', command: 'mcp github'),
          McpServerConfig(name: 'files', command: 'mcp files', enabled: false),
        ],
      ));
      final sandbox = ScriptedSandbox();

      Future<void> pump(Widget home) async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(testApp(home,
            vault: vault,
            brightness: b,
            overrides: [sandboxProvider.overrideWithValue(sandbox)]));
        await settle(tester);
      }

      Future<void> scroll(double by) async {
        await tester.drag(find.byType(CustomScrollView), Offset(0, -by));
        await settle(tester);
      }

      await pump(const AgentSettingsScreen());
      await tester.tap(find.text('Проверить'));
      await settle(tester);
      await shot(tester, 'agent-${b.name}-1');
      await scroll(620);
      await shot(tester, 'agent-${b.name}-2');
      await scroll(900);
      await shot(tester, 'agent-${b.name}-3');

      sandbox.status.value = const SandboxStatus(SandboxPhase.installing,
          message: 'Загрузка Ubuntu', progress: 0.35);
      await pump(const AgentSettingsScreen());
      await shot(tester, 'installing-${b.name}');
      sandbox.status.value = const SandboxStatus(SandboxPhase.appMissing);
      await pump(const AgentSettingsScreen());
      await shot(tester, 'missing-${b.name}');

      await pump(const AgentSettingsScreen());
      await scroll(200);
      await tester.tap(find.text('github'));
      await settle(tester);
      await tester.tap(find.text('Проверить'));
      await settle(tester);
      await shot(tester, 'server-${b.name}');
      await pump(const AboutScreen());
      await shot(tester, 'about-${b.name}');

      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      debugDisableShadows = true;
      debugDefaultTargetPlatformOverride = null;
    }, skip: !enabled);
  }

  testWidgets('network security', (tester) async {
    await tester.runAsync(loadFonts);
    tester.view.physicalSize = const Size(786, 2400);
    tester.view.devicePixelRatio = 2;
    tester.view.padding = const FakeViewPadding(top: 96, bottom: 48);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(testApp(const NetworkSecurityScreen(), vault: FakeVault()));
    await settle(tester);
    await shot(tester, 'network');
  }, skip: !enabled);
}
