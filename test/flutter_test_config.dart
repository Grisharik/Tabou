import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabou/l10n/l10n.dart';

/// The tests look for the Russian texts, which also checks that every text
/// they meet is translated. A test of another language sets
/// [currentLanguage] itself.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  currentLanguage = AppLanguage.ru;
  setUp(() => currentLanguage = AppLanguage.ru);
  await testMain();
}
