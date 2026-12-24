import 'package:flutter/widgets.dart';

import 'ru.dart';
import 'zh.dart';

enum AppLanguage {
  en('English', Locale('en')),
  zh('简体中文',
      Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans')),
  ru('Русский', Locale('ru'));

  const AppLanguage(this.label, this.locale);

  /// In the language itself, so that anyone finds theirs.
  final String label;
  final Locale locale;
}

/// The language of [tr]. The UI changes it through `languageProvider`, which
/// also redraws the app.
AppLanguage currentLanguage = AppLanguage.en;

const translations = {AppLanguage.zh: zh, AppLanguage.ru: ru};

/// [text] is English and is also the key of its translations; {0}, {1}…
/// stand for [args]. The result must not be kept: the language can change.
String tr(String text, [List<Object?> args = const []]) {
  final table = translations[currentLanguage];
  assert(table == null || table.containsKey(text), 'not translated: $text');
  final translated = table?[text] ?? text;
  if (args.isEmpty) return translated;
  return translated.replaceAllMapped(
      _place, (m) => '${args[int.parse(m[1]!)]}');
}

/// One digit after the decimal mark of the language.
String decimal(double n) {
  final text = n.toStringAsFixed(1);
  return currentLanguage == AppLanguage.ru ? text.replaceAll('.', ',') : text;
}

final _place = RegExp(r'\{(\d)\}');

/// Texts the Kotlin side sends, in English.
@visibleForTesting
const nativeTexts = [
  'File downloads are not supported',
  'Links of this kind do not open',
  'HTTP password sign-in is not supported',
  'Too many tabs are open',
  'The certificate of the site did not pass the check',
  'The page stopped responding',
  'Preparing',
  'Removing',
  'Downloading Ubuntu',
  'Downloading Node.js',
  'Unpacking',
  'Installing programs',
  'Not enough space: about 1.5 GB must be free.',
  'Could not install the programs (code {0}).\n{1}',
  'The server answered with code {0}: {1}',
  'The downloaded file did not pass the check: {0}',
  'It failed: {0}',
];

final _native = [
  for (final text in nativeTexts)
    (
      text,
      RegExp(
          '^${RegExp.escape(text).replaceAll(RegExp(r'\\\{\d\\\}'), '(.*?)')}\$',
          dotAll: true)
    ),
];

/// Translates a text from the Kotlin side; an unknown one stays as it is.
String trNative(String text) {
  for (final (key, pattern) in _native) {
    if (pattern.firstMatch(text) case final m?) {
      return tr(key, [for (var i = 1; i <= m.groupCount; i++) m[i]]);
    }
  }
  return text;
}
