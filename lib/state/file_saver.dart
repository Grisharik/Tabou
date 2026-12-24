import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/contracts.dart';
import '../l10n/l10n.dart';
import 'app_state.dart';

final fileSaverProvider = Provider<FileSaver>((_) => FileSaver());

/// The content of a sent file, by message and position.
final fileDataProvider = FutureProvider.autoDispose
    .family<Uint8List?, (String, int)>((ref, key) async =>
        await ref.watch(repositoryProvider)?.fileData(key.$1, key.$2));

/// Copies a file out of the encrypted chat into the user's downloads.
class FileSaver {
  static const _channel = MethodChannel('tabou/files');

  /// The app is in the background because the user is choosing a folder, which
  /// only old Android versions ask for.
  bool get isOpen => _open;
  bool _open = false;

  /// False when the user cancels. Throws [ProviderException].
  Future<bool> save(String name, Uint8List data) async {
    if (_open) return false;
    _open = true;
    try {
      return await _channel
              .invokeMethod<bool>('save', {'name': name, 'data': data}) ??
          false;
    } on PlatformException {
      throw ProviderException(
          tr('Could not save the file. Check the free space.'));
    } on MissingPluginException {
      throw ProviderException(
          tr('Saving files works only on Android.'));
    } finally {
      _open = false;
    }
  }
}
