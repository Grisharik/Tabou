import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/agent/agent_team.dart';
import 'package:tabou/l10n/l10n.dart';
import 'package:tabou/state/language.dart';
import 'package:tabou/ui/chat/pictures.dart';
import 'package:tabou/ui/chat/privacy_status.dart';
import 'package:tabou/ui/chat/tool_cards.dart';
import 'package:tabou/ui/chats/date_label.dart';
import 'package:tabou/ui/settings/about_screen.dart';
import 'package:tabou/ui/settings/agent_settings_screen.dart';
import 'package:tabou/ui/settings/network_security_screen.dart';
import 'package:tabou/ui/settings/provider_presets_screen.dart';
import 'package:tabou/ui/settings/security_screen.dart';
import 'package:tabou/ui/settings/settings_screen.dart';

import 'support/fakes.dart';
import 'ui/settings/harness.dart';

final _literal = RegExp(r"""'((?:[^'\\]|\\.)*)'|"((?:[^"\\]|\\.)*)"\s*""");

/// The literal keys given to `tr` in [source].
Iterable<String> _keys(String source) sync* {
  for (final call in RegExp(r'\btr\(\s*').allMatches(source)) {
    final key = StringBuffer();
    var at = call.end;
    while (true) {
      final m = _literal.matchAsPrefix(source, at);
      if (m == null) break;
      key.write((m[1] ?? m[2])!.replaceAllMapped(RegExp(r'\\(.)'),
          (e) => e[1] == 'n' ? '\n' : e[1]!));
      at = RegExp(r'\s*').matchAsPrefix(source, m.end)!.end;
    }
    if (key.isNotEmpty) yield '$key';
  }
}

void main() {
  final files = Directory('lib')
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart') && !f.path.contains('l10n'));

  test('every text in the code has all translations', () {
    final keys = {
      for (final f in files) ..._keys(f.readAsStringSync()),
      ...nativeTexts,
    };
    expect(keys.length, greaterThan(800));
    for (final MapEntry(key: language, value: table) in translations.entries) {
      expect(keys.where((k) => !table.containsKey(k)), isEmpty,
          reason: language.name);
    }
    for (final language in AppLanguage.values) {
      currentLanguage = language;
      for (final label in [
        for (final v in AgentPhase.values) v.label,
        for (final v in CallState.values) v.label,
        for (final v in PrivacyStatus.values) v.label,
      ]) {
        expect(label, isNotEmpty);
      }
    }
  });

  test('translations keep the places and lines of the original', () {
    List<String> places(String s) =>
        [for (final m in RegExp(r'\{\d\}|\n').allMatches(s)) m[0]!]..sort();
    for (final table in translations.values) {
      for (final MapEntry(:key, :value) in table.entries) {
        expect(value.trim(), isNotEmpty, reason: key);
        expect(places(value), places(key), reason: key);
      }
    }
    expect(translations[AppLanguage.zh]!.keys.toSet(),
        translations[AppLanguage.ru]!.keys.toSet());
  });

  test('no Russian is left in the code', () {
    expect([
      for (final f in files)
        if (!f.path.endsWith('pictures.dart') &&
            f.readAsStringSync().contains(RegExp('[А-Яа-яЁё]')))
          f.path,
    ], isEmpty);
  });

  test('texts from the Kotlin side are translated', () {
    expect(trNative('Could not install the programs (code 7).\na {1}\nb'),
        'Не удалось установить программы (код 7).\na {1}\nb');
    expect(trNative('something new'), 'something new');
    for (final text in nativeTexts) {
      final sent = text.replaceAll(RegExp(r'\{\d\}'), 'x');
      expect(trNative(sent), isNot(sent), reason: text);
    }
  });

  test('counts and dates', () {
    final day = DateTime(2026, 3, 5), now = DateTime(2026, 12, 24);
    String all(AppLanguage l) {
      currentLanguage = l;
      return [countPictures(1), countPictures(3), chatDateLabel(day, now)]
          .join(', ');
    }

    expect(all(AppLanguage.en), '1 picture, 3 pictures, Mar 5, 2026');
    expect(all(AppLanguage.zh), '1 张图片, 3 张图片, 2026/3/5');
    expect(all(AppLanguage.ru), '1 изображение, 3 изображения, 05.03.26');
  });

  test('English until another language is chosen', () async {
    final directory = await Directory.systemTemp.createTemp('tabou');
    addTearDown(() => directory.delete(recursive: true));
    final store = LanguageStore(directory: () async => directory);
    expect(await store.load(), AppLanguage.en);
    await store.save(AppLanguage.zh);
    expect(await store.load(), AppLanguage.zh);
    File('${directory.path}/language').writeAsStringSync('?');
    expect(await store.load(), AppLanguage.en);
  });

  testWidgets('choosing a language changes the open screens and is kept',
      (tester) async {
    currentLanguage = AppLanguage.en;
    final store = _Store();
    usePhone(tester);
    await tester.pumpWidget(testApp(const SettingsScreen(),
        vault: FakeVault(),
        overrides: [languageStoreProvider.overrideWithValue(store)]));
    await settle(tester);
    expect(find.text('Settings'), findsWidgets);
    Finder row(String l) => find.byKey(ValueKey('language-$l'));
    await tester.scrollUntilVisible(row('ru'), 200);
    await tester.tapAndSettle(row('zh'));
    expect(find.text('设置'), findsWidgets);
    expect(find.text('Settings'), findsNothing);
    expect(store.saved, AppLanguage.zh);
    await tester.tapAndSettle(row('ru'));
    expect(find.text('Настройки'), findsWidgets);
    await tester.tapAndSettle(row('en'));
    expect(find.text('Settings'), findsWidgets);
  });

  for (final language in [AppLanguage.en, AppLanguage.zh]) {
    testWidgets('settings fit a small phone in ${language.name}',
        (tester) async {
      currentLanguage = language;
      usePhone(tester, const Size(320, 640));
      for (final screen in const [
        SettingsScreen(),
        AboutScreen(),
        AgentSettingsScreen(),
        NetworkSecurityScreen(),
        SecurityScreen(),
        ProviderPresetsScreen(),
      ]) {
        await tester.pumpWidget(
            testApp(screen, vault: FakeVault(), textScale: 1.3));
        await settle(tester);
        // Only the name of the language itself.
        expect(
            find.textContaining(RegExp('[А-Яа-я]{3}')).evaluate().length,
            lessThan(2));
        expect(tester.takeException(), isNull, reason: '$screen');
      }
    });
  }
}

class _Store extends LanguageStore {
  AppLanguage? saved;
  @override
  Future<void> save(AppLanguage language) async => saved = language;
}
