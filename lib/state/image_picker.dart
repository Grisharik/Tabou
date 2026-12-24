import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/contracts.dart';
import '../core/models.dart';
import '../l10n/l10n.dart';

/// Photos in one message.
const maxImagesPerMessage = 10;

/// Longest side after scaling down. Large enough to read text in a photo;
/// models scale bigger images down themselves.
const _maxSide = 1568;

final imagePickerProvider = Provider<ImagePicker>((_) => ImagePicker());

/// The system photo picker. The native side scales photos down and re-encodes
/// them in memory, so no unencrypted copy or metadata is left behind.
class ImagePicker {
  static const _channel = MethodChannel('tabou/images');

  bool get isAvailable => defaultTargetPlatform == TargetPlatform.android;

  /// The app is in the background because the user is choosing a photo.
  bool get isOpen => _open;
  bool _open = false;

  /// Empty when the user cancels. Throws [ProviderException].
  Future<List<ChatImage>> pick(int limit) async {
    if (_open) return const [];
    _open = true;
    try {
      final picked = await _channel.invokeListMethod<Map<Object?, Object?>>(
          'pick', {'limit': limit, 'maxSide': _maxSide});
      return [
        for (final p in picked ?? const <Map<Object?, Object?>>[])
          ChatImage(
            bytes: p['bytes']! as Uint8List,
            width: p['width']! as int,
            height: p['height']! as int,
          ),
      ];
    } on PlatformException {
      throw ProviderException(tr('Could not open the photo.'));
    } finally {
      _open = false;
    }
  }
}
