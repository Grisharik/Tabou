import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../l10n/l10n.dart';

/// Keeps the language outside the encrypted database: the lock screen needs
/// it before the database is open.
class LanguageStore {
  LanguageStore({Future<Directory> Function()? directory})
      : _directory = directory ?? getApplicationSupportDirectory;
  final Future<Directory> Function() _directory;

  Future<File> _file() async =>
      File(p.join((await _directory()).path, 'language'));

  /// English unless another one was chosen.
  Future<AppLanguage> load() async {
    try {
      final name = await (await _file()).readAsString();
      return AppLanguage.values.asNameMap()[name.trim()] ?? AppLanguage.en;
    } on Exception {
      return AppLanguage.en;
    }
  }

  Future<void> save(AppLanguage language) async =>
      (await _file()).writeAsString(language.name, flush: true);
}

final languageStoreProvider = Provider((_) => LanguageStore());

final languageProvider =
    NotifierProvider<LanguageController, AppLanguage>(LanguageController.new);

class LanguageController extends Notifier<AppLanguage> {
  @override
  AppLanguage build() => currentLanguage;

  Future<void> set(AppLanguage language) async {
    if (language == state) return;
    currentLanguage = state = language;
    // Texts are read during build, also by constant widgets, which nothing
    // else would rebuild.
    void rebuild(Element e) {
      e.markNeedsBuild();
      e.visitChildren(rebuild);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(rebuild);
    try {
      await ref.read(languageStoreProvider).save(language);
    } on Exception {
      // Still in effect until the app is closed.
    }
  }
}
