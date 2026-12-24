import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/contracts.dart';
import '../l10n/l10n.dart';

/// Files in one message.
const maxFilesPerMessage = 10;

/// As much as the model may send back. A file is held in memory on its way.
const maxFileSize = 50 * 1024 * 1024;

final filePickerProvider = Provider<FilePicker>((_) => FilePicker());

/// A file chosen for the next message.
@immutable
class DraftFile {
  const DraftFile(this.name, this.data, {this.isPlaced = false});
  final String name;
  final Uint8List data;

  /// It is in the environment already, under [name].
  final bool isPlaced;
}

/// The system file picker, which needs no permission. Files are read straight
/// into memory, so no unencrypted copy is left behind.
class FilePicker {
  static const _channel = MethodChannel('tabou/pick');

  bool get isAvailable => defaultTargetPlatform == TargetPlatform.android;

  /// The app is in the background because the user is choosing a file.
  bool get isOpen => _open;
  bool _open = false;

  /// Empty when the user cancels. Throws [ProviderException].
  Future<List<DraftFile>> pick(int limit) async {
    if (_open) return const [];
    _open = true;
    final List<Map<Object?, Object?>> chosen;
    try {
      chosen = await _channel.invokeListMethod<Map<Object?, Object?>>(
              'pick', {'limit': limit}) ??
          const [];
    } on PlatformException {
      throw ProviderException(tr('Could not open the file picker.'));
    } finally {
      _open = false;
    }
    // One at a time: together they may not fit into the memory of Java.
    final files = <DraftFile>[];
    for (final f in chosen) {
      final name = f['name']! as String;
      try {
        files.add(DraftFile(
            name,
            (await _channel.invokeMethod<Uint8List>(
                'read', {'uri': f['uri'], 'max': maxFileSize}))!));
      } on PlatformException catch (e) {
        throw ProviderException(e.code == 'too_large'
            ? tr('The file “{0}” is larger than 50 MB.', [name])
            : tr('Could not read the file “{0}”.', [name]));
      }
    }
    return files;
  }
}
