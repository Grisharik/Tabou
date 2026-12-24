/// Encrypted HTTP Body Protocol: HPKE Base mode with DHKEM(X25519,
/// HKDF-SHA256), HKDF-SHA256 and AES-256-GCM (RFC 9180), plus EHBP framing.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' as cg;

import '../core/contracts.dart';
import '../l10n/l10n.dart';
import 'crypto.dart';
import 'stream.dart';

const _maxChunk = 16 * 1024 * 1024;
const _requestChunk = 64 * 1024;

final _kemSuite = concat([ascii.encode('KEM'), beBytes(0x0020, 2)]);
final _hpkeSuite = concat([
  ascii.encode('HPKE'),
  beBytes(0x0020, 2), // DHKEM(X25519, HKDF-SHA256)
  beBytes(0x0001, 2), // HKDF-SHA256
  beBytes(0x0002, 2), // AES-256-GCM
]);

Future<Uint8List> _labeledExtract(
  List<int> suite,
  List<int> salt,
  String label,
  List<int> ikm,
) => hkdfExtract(
  salt,
  concat([ascii.encode('HPKE-v1'), suite, ascii.encode(label), ikm]),
);

Future<Uint8List> _labeledExpand(
  List<int> suite,
  List<int> prk,
  String label,
  List<int> info,
  int length,
) => hkdfExpand(
  prk,
  concat([
    beBytes(length, 2),
    ascii.encode('HPKE-v1'),
    suite,
    ascii.encode(label),
    info,
  ]),
  length,
);

Uint8List _nonceFor(List<int> base, int sequence) {
  final nonce = Uint8List.fromList(base);
  final counter = beBytes(sequence, 8);
  for (var i = 0; i < 8; i++) {
    nonce[4 + i] ^= counter[i];
  }
  return nonce;
}

/// The sender side of an HPKE context.
class HpkeSender {
  HpkeSender._(this.enc, this._key, this._baseNonce, this._exporterSecret);

  /// The encapsulated key to send to the recipient.
  final Uint8List enc;
  final Uint8List _key, _baseNonce, _exporterSecret;
  var _sequence = 0;

  /// [ephemeralSeed] exists for the RFC 9180 test vectors.
  static Future<HpkeSender> setup(
    List<int> recipientKey,
    List<int> info, {
    List<int>? ephemeralSeed,
  }) async {
    if (recipientKey.length != 32) {
      throw const FormatException('bad HPKE public key');
    }
    final x25519 = cg.X25519();
    final ephemeral = ephemeralSeed == null
        ? await x25519.newKeyPair()
        : await x25519.newKeyPairFromSeed(ephemeralSeed);
    final enc = Uint8List.fromList((await ephemeral.extractPublicKey()).bytes);
    final dh = await (await x25519.sharedSecretKey(
      keyPair: ephemeral,
      remotePublicKey: cg.SimplePublicKey(
        recipientKey,
        type: cg.KeyPairType.x25519,
      ),
    )).extractBytes();
    // A low-order public key would give a secret everybody knows.
    if (dh.every((b) => b == 0)) {
      throw const FormatException('non-contributory HPKE key');
    }
    final eae = await _labeledExtract(_kemSuite, const [], 'eae_prk', dh);
    final shared = await _labeledExpand(
      _kemSuite,
      eae,
      'shared_secret',
      concat([enc, recipientKey]),
      32,
    );

    final context = concat([
      [0], // mode_base
      await _labeledExtract(_hpkeSuite, const [], 'psk_id_hash', const []),
      await _labeledExtract(_hpkeSuite, const [], 'info_hash', info),
    ]);
    final secret = await _labeledExtract(
      _hpkeSuite,
      shared,
      'secret',
      const [],
    );
    return HpkeSender._(
      enc,
      await _labeledExpand(_hpkeSuite, secret, 'key', context, 32),
      await _labeledExpand(_hpkeSuite, secret, 'base_nonce', context, 12),
      await _labeledExpand(_hpkeSuite, secret, 'exp', context, 32),
    );
  }

  Future<Uint8List> seal(List<int> plain, [List<int> aad = const []]) =>
      gcmSeal(_key, _nonceFor(_baseNonce, _sequence++), plain, aad);

  Future<Uint8List> export(List<int> context, int length) =>
      _labeledExpand(_hpkeSuite, _exporterSecret, 'sec', context, length);
}

/// `u32 length || ciphertext` for each plaintext chunk.
Future<Uint8List> ehbpSealBody(HpkeSender sender, Uint8List body) async {
  final out = BytesBuilder();
  for (var i = 0; i < body.length; i += _requestChunk) {
    final end = i + _requestChunk < body.length
        ? i + _requestChunk
        : body.length;
    final sealed = await sender.seal(Uint8List.sublistView(body, i, end));
    out
      ..add(beBytes(sealed.length, 4))
      ..add(sealed);
  }
  return out.takeBytes();
}

/// Response key and base nonce (OHTTP derivation).
Future<(Uint8List, Uint8List)> ehbpResponseKeys(
  List<int> exported,
  List<int> enc,
  List<int> responseNonce,
) async {
  final prk = await hkdfExtract(concat([enc, responseNonce]), exported);
  return (
    await hkdfExpand(prk, utf8.encode('key'), 32),
    await hkdfExpand(prk, utf8.encode('nonce'), 12),
  );
}

/// Opens the response frames. The end of the connection does not prove the
/// reply is complete: whoever reads the plaintext must check that.
class EhbpDecoder extends ChunkDecoder {
  EhbpDecoder(this._key, this._baseNonce);
  final Uint8List _key, _baseNonce;
  var _buffer = Uint8List(0);
  var _sequence = 0;

  @override
  Future<void> add(List<int> chunk, Emit emit) async {
    final data = _buffer.isEmpty
        ? Uint8List.fromList(chunk)
        : concat([_buffer, chunk]);
    var offset = 0;
    while (data.length - offset >= 4) {
      final length = readBe(data, offset, 4);
      if (length > _maxChunk) {
        throw ConfidentialException(tr('A part of the reply is too large'));
      }
      if (data.length - offset - 4 < length) break;
      if (length > 0) {
        final sealed = Uint8List.sublistView(
          data,
          offset + 4,
          offset + 4 + length,
        );
        emit(await gcmOpen(_key, _nonceFor(_baseNonce, _sequence), sealed));
        _sequence++;
      }
      offset += 4 + length;
    }
    _buffer = data.sublist(offset);
  }

  @override
  Future<void> close(Emit emit) async {
    if (_buffer.isNotEmpty || _sequence == 0) {
      throw ConfidentialException(tr('The reply was cut off'));
    }
  }
}
