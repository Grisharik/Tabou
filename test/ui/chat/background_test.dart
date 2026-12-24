import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/core/tools.dart';

import 'harness.dart';
import 'shots_test.dart' show loadFonts, shot;

const _shots = bool.fromEnvironment('SHOTS');

void main() {
  if (_shots) setUpAll(loadFonts);

  testWidgets('long work asks once for the background and tells Android',
      (tester) async {
    tester.view
      ..physicalSize = const Size(427, 952)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var battery = false;
    final calls = <String>[];
    const channel = MethodChannel('tabou/work');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      calls.add(call.method);
      if (call.method == 'askBattery') battery = true;
      return call.method == 'access'
          ? {'notifications': true, 'battery': battery}
          : null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));
    final h = Harness(tools: [FakeTool()]);
    await h.seed([], groups: {ToolGroup.sandbox});
    await h.pump(tester);

    Future<void> send(String text) async {
      await tester.enterText(
          find.byKey(const ValueKey('composer-field')), text);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('send')));
      await settle(tester);
    }

    await send('Сделай');
    expect(find.text('Разрешить работу в фоне?'), findsOneWidget);
    expect(calls, containsAllInOrder(['start', 'stop']));
    if (_shots) await shot(tester, 'background');
    await tester.tap(find.text('Разрешить'));
    await settle(tester);
    expect(calls, contains('askBattery'));
    expect(find.text('Разрешить'), findsNothing);
    await tester.tapAt(const Offset(200, 60));
    await settle(tester);
    expect(find.text('Разрешить работу в фоне?'), findsNothing);
    await send('Ещё');
    expect(find.text('Разрешить работу в фоне?'), findsNothing);

    await tester.tap(find.byIcon(CupertinoIcons.chat_bubble));
    await settle(tester);
    if (_shots) await shot(tester, 'panel_bot');
    await tester.tap(find.byKey(const ValueKey('new-bot')));
    await settle(tester);
    expect(find.text('Что сделать?'), findsOneWidget);
    expect(find.text('Оркестратор'), findsOneWidget);
    if (_shots) await shot(tester, 'bot_empty');
    expect(tester.takeException(), isNull);
  });
}
