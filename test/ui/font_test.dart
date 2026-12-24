import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/main.dart';
import 'package:tabou/state/app_state.dart';

import '../support/fakes.dart';

/// Glass widgets like to replace the font; all text has to stay in Allo.
void main() {
  const allowed = {'Allo', 'CupertinoSystemText', 'CupertinoSystemDisplay'};

  final wrong = <String>[];
  void expectAllo(String where) {
    for (final e in find.byType(RichText).evaluate()) {
      (e.renderObject! as RenderParagraph).text.visitChildren((span) {
        final text = span is TextSpan ? span.text ?? '' : '';
        final family = span.style?.fontFamily;
        if (text.trim().isNotEmpty && !(family ?? '').contains('Icons')) {
          if (!allowed.contains(family)) wrong.add('$where: "$text"');
        }
        return true;
      });
    }
  }

  testWidgets('screens use the app font', (tester) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        vaultProvider.overrideWithValue(FakeVault()),
        chatServiceProvider.overrideWithValue(FakeChatService()),
      ],
      child: wrapGlass(const TabouApp()),
    ));
    Future<void> settle() async {
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 80));
      }
    }

    Future<void> visit(Finder f, String name) async {
      await tester.tap(f);
      await settle();
      expectAllo(name);
    }

    await settle();
    expectAllo('chat');
    await visit(find.byIcon(CupertinoIcons.plus), 'plus menu');
    await tester.tapAt(const Offset(400, 200));
    await settle();
    await visit(find.byKey(const ValueKey('chat-title')), 'options');
    await tester.tapAt(const Offset(400, 5));
    await settle();
    await visit(find.byIcon(CupertinoIcons.gear), 'settings');
    await visit(find.text('Добавить провайдера'), 'presets');
    await visit(find.text('OpenAI'), 'editor');
    await visit(find.byIcon(CupertinoIcons.chevron_back), 'back');
    await visit(find.byIcon(CupertinoIcons.chevron_back), 'back');
    await visit(find.byIcon(CupertinoIcons.chat_bubble), 'chats');
    expect(wrong, isEmpty);
  });
}
