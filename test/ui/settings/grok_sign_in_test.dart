import 'dart:async';
import 'dart:convert';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabou/providers/providers.dart';
import 'package:tabou/state/agent_state.dart';
import 'package:tabou/state/app_state.dart';
import 'package:tabou/ui/settings/provider_presets_screen.dart';

import '../../support/fakes.dart';
import 'harness.dart';
import 'shots_test.dart' show loadFonts, shot;

const _shots = bool.fromEnvironment('SHOTS');

void main() {
  if (_shots) setUpAll(loadFonts);

  testWidgets('signs in with a Grok subscription instead of a key',
      (tester) async {
    usePhone(tester);
    final vault = FakeVault();
    final opened = <Uri>[];
    var poll = Completer<void>();
    final signIn = GrokSignIn(
      sleep: (_) => poll.future,
      clientFactory: () => MockClient((r) async => http.Response(
          jsonEncode(r.url.path.endsWith('code')
              ? {
                  'device_code': 'secret',
                  'user_code': 'ABCD-EFGH',
                  'verification_uri': 'https://accounts.x.ai/device',
                  'verification_uri_complete':
                      'https://accounts.x.ai/device?code=ABCD-EFGH',
                  'expires_in': 600,
                  'interval': 5,
                }
              : {
                  'access_token': 'a',
                  'refresh_token': 'r',
                  'expires_in': 21600,
                }),
          200)),
    );
    await tester.pumpWidget(testApp(const ProviderPresetsScreen(),
        vault: vault,
        brightness: Brightness.dark,
        overrides: [
          grokSignInProvider.overrideWithValue(signIn),
          openPageProvider.overrideWithValue((page) async {
            opened.add(page);
            return true;
          }),
        ]));
    await settle(tester);
    await tester.tap(find.text('Grok Build (подписка)'));
    await settle(tester);
    expect(find.text('API-ключ'), findsNothing);
    if (_shots) await shot(tester, 'grok-out');

    await tester.tap(find.text('Войти через браузер'));
    await settle(tester);
    expect(opened.single.host, 'accounts.x.ai');
    expect(find.text('ABCD-EFGH'), findsOneWidget);
    expect(find.text('Скопировать ссылку'), findsOneWidget);
    if (_shots) await shot(tester, 'grok-code');

    // Cancelled: a later answer must not sign in.
    await tester.tap(find.text('Ждём подтверждения'));
    await settle(tester);
    poll.complete();
    await settle(tester);
    expect((await vault.repo.providers()).single.account, isNull);

    poll = Completer();
    await tester.tap(find.text('Войти через браузер'));
    await settle(tester);
    poll.complete();
    await settle(tester);
    // Signing in goes straight on to the models.
    expect(find.text('model-a'), findsOneWidget);
    if (_shots) await shot(tester, 'grok-models');
    await tester.tap(find.bySemanticsLabel('Назад').last);
    await settle(tester);
    expect(find.text('Вход выполнен'), findsOneWidget);
    final saved = (await vault.repo.providers()).single;
    expect((saved.account?.accessToken, saved.apiKey), ('a', ''));
    if (_shots) await shot(tester, 'grok-in');
  });
}
