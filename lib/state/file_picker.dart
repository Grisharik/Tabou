import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../agent/sandbox/chat_files.dart';
import '../core/contracts.dart';
import '../core/models.dart';
import '../l10n/l10n.dart';

/// Files in one message.
const maxFilesPerMessage = 10;

final filePickerProvider = Provider<FilePicker>((_) => FilePicker());

ProviderException fileTooLarge(String name) =>
    ProviderException(tr('The file “{0}” is larger than 2 GB.', [name]));

/// A file chosen for the next message.
@immutable
class DraftFile {
  const DraftFile(this.name, this.open, {this.size, this.stored});
  final String name;
  final Stream<Uint8List> Function() open;

  /// Null when the app that has the file does not say.
  final int? size;

  /// Set once it is in the environment, under [name].
  final StoredFile? stored;
}

/// The system file picker, which needs no permission. Files are read piece by
/// piece, so no unencrypted copy is left behind.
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
    final files = <DraftFile>[];
    for (final f in chosen) {
      final name = f['name']! as String;
      final uri = f['uri']! as String;
      final size = f['size'] as int?;
      if (size != null && size > maxFileSize) throw fileTooLarge(name);
      files.add(DraftFile(name, () => _read(uri, name), size: size));
    }
    return files;
  }

  static Stream<Uint8List> _read(String uri, String name) async* {
    int? id;
    try {
      id = await _channel.invokeMethod<int>('open', {'uri': uri});
      while (true) {
        final part = await _channel.invokeMethod<Uint8List>('read', {'id': id});
        if (part == null || part.isEmpty) return;
        yield part;
      }
    } on PlatformException {
      throw ProviderException(tr('Could not read the file “{0}”.', [name]));
    } finally {
      if (id != null) {
        _channel.invokeMethod<void>('close', {'id': id}).ignore();
      }
    }
  }
}
