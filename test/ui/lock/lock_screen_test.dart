import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';
import 'package:tabou/ui/lock/lock_screen.dart';

import '../../support/fakes.dart';
import '../settings/harness.dart';

FakeVault _locked() =>
    FakeVault(status: VaultStatus.locked, passphrase: 'correct horse');

Widget _app(FakeVault vault, {double textScale = 1}) => testApp(
    const Text('HOME'),
    vault: vault,
    locked: const LockScreen(),
    textScale: textScale);

Future<void> _enter(WidgetTester tester, String password) async {
  await tester.enterText(find.byType(EditableText), password);
  await tester.tapAndSettle(find.text('Разблокировать'));
}

void main() {
  test('delay grows and is capped', () {
    expect([for (var i = 1; i <= 8; i++) lockDelaySeconds(i)],
        [0, 0, 2, 4, 8, 16, 30, 30]);
  });

  testWidgets('wrong password is reported, repeated errors wait, right opens',
      (tester) async {
    usePhone(tester);
    final vault = _locked();
    await tester.pumpWidget(_app(vault));
    await settle(tester);

    await _enter(tester, 'nope');
    expect(find.text('Неверный пароль'), findsOneWidget);
    await _enter(tester, 'nope');
    await _enter(tester, 'nope');
    expect(find.textContaining('Повтор через'), findsOneWidget);
    await _enter(tester, 'correct horse');
    expect(vault.status, VaultStatus.locked);

    await tester.pump(const Duration(seconds: 3));
    await _enter(tester, 'correct horse');
    expect(vault.status, VaultStatus.unlocked);
    expect(find.text('HOME'), findsOneWidget);
  });

  testWidgets('forgotten password wipes after two confirmations',
      (tester) async {
    usePhone(tester, const Size(320, 640));
    final vault = _locked();
    await vault.repo.saveSystemPrompt(
        const SystemPrompt(id: '1', name: 'n', content: 'c'));
    await tester.pumpWidget(_app(vault, textScale: 1.5));
    await settle(tester);

    await tester.tapAndSettle(find.text('Забыли пароль?'));
    await tester.tapAndSettle(find.text('Удалить данные'));
    expect(vault.passphrase, isNotNull);
    await tester.tapAndSettle(find.text('Удалить всё'));
    expect(vault.status, VaultStatus.open);
    expect(await vault.repo.systemPrompts(), isEmpty);
    expect(tester.takeException(), isNull);
  });
}
