import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/contracts.dart';
import '../l10n/l10n.dart';
import '../storage/storage_exceptions.dart';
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
  Future<bool> save(String name, Stream<Uint8List> data) async {
    if (_open) return false;
    _open = true;
    int? id;
    var done = false;
    try {
      id = await _channel.invokeMethod<int>('open', {'name': name});
      if (id == null) return false;
      await for (final part in data) {
        await _channel.invokeMethod<void>('write', {'id': id, 'data': part});
      }
      await _channel.invokeMethod<void>('finish', {'id': id});
      return done = true;
    } on StorageException catch (e) {
      throw ProviderException(e.message);
    } on PlatformException {
      throw ProviderException(
          tr('Could not save the file. Check the free space.'));
    } on MissingPluginException {
      throw ProviderException(
          tr('Saving files works only on Android.'));
    } finally {
      if (id != null && !done) {
        _channel.invokeMethod<void>('cancel', {'id': id}).ignore();
      }
      _open = false;
    }
  }
}
