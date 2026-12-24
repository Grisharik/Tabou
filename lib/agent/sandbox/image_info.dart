import 'dart:typed_data';

import 'sandbox_tools.dart';

bool _at(Uint8List b, int i, List<int> magic) {
  if (b.length < i + magic.length) return false;
  for (var j = 0; j < magic.length; j++) {
    if (b[i + j] != magic[j]) return false;
  }
  return true;
}

/// The picture format by its first bytes; null for anything else.
String? imageType(Uint8List b) {
  if (_at(b, 0, const [0xFF, 0xD8, 0xFF])) return 'JPEG';
  if (_at(b, 0, const [0x89, 0x50, 0x4E, 0x47])) return 'PNG';
  if (_at(b, 0, 'GIF8'.codeUnits)) return 'GIF';
  if (_at(b, 0, 'RIFF'.codeUnits) && _at(b, 8, 'WEBP'.codeUnits)) return 'WebP';
  return null;
}

/// Width and height of a picture the app can show, read from its header.
(int, int)? imageSize(Uint8List b) {
  final d = ByteData.sublistView(b);
  final (int, int)? size;
  switch (imageType(b)) {
    case 'JPEG':
      final image = jpegImage(b);
      size = image == null ? null : (image.width, image.height);
    case 'PNG' when b.length >= 24:
      size = (d.getUint32(16), d.getUint32(20));
    case 'GIF' when b.length >= 10:
      size = (
        d.getUint16(6, Endian.little),
        d.getUint16(8, Endian.little),
      );
    case 'WebP' when b.length >= 30:
      int u24(int i) => b[i] | b[i + 1] << 8 | b[i + 2] << 16;
      if (_at(b, 12, 'VP8X'.codeUnits)) {
        size = (u24(24) + 1, u24(27) + 1);
      } else if (_at(b, 12, 'VP8L'.codeUnits)) {
        final bits = d.getUint32(21, Endian.little);
        size = ((bits & 0x3FFF) + 1, (bits >> 14 & 0x3FFF) + 1);
      } else if (_at(b, 12, 'VP8 '.codeUnits)) {
        size = (
          d.getUint16(26, Endian.little) & 0x3FFF,
          d.getUint16(28, Endian.little) & 0x3FFF,
        );
      } else {
        size = null;
      }
    default:
      size = null;
  }
  return size == null || size.$1 == 0 || size.$2 == 0 ? null : size;
}
