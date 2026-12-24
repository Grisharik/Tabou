/// Byte helpers and the primitives shared by the confidential protocols.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' as cg;
import 'package:pointycastle/digests/keccak.dart';
import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/digests/sha3.dart';
import 'package:pointycastle/digests/sha384.dart';
import 'package:pointycastle/digests/sha512.dart';
import 'package:pointycastle/ecc/api.dart';
import 'package:pointycastle/ecc/curves/prime256v1.dart';
import 'package:pointycastle/ecc/curves/secp256k1.dart';
import 'package:pointycastle/ecc/curves/secp384r1.dart';
import 'package:pointycastle/ecc/ecc_fp.dart' as fp;
import 'package:pqcrypto/pqcrypto.dart' show PqcKem;

final _random = Random.secure();

Uint8List randomBytes(int n) =>
    Uint8List.fromList(List.generate(n, (_) => _random.nextInt(256)));

String hex(List<int> b) =>
    b.map((v) => v.toRadixString(16).padLeft(2, '0')).join();

final _hexPattern = RegExp(r'^[0-9a-fA-F]*$');
bool isHex(String s) => s.length.isEven && _hexPattern.hasMatch(s);

/// Throws [FormatException] on anything but an even number of hex digits.
Uint8List unhex(String s) {
  if (!isHex(s)) throw const FormatException('not hex');
  return Uint8List.fromList([
    for (var i = 0; i < s.length; i += 2)
      int.parse(s.substring(i, i + 2), radix: 16),
  ]);
}

/// Hex (optionally `0x`-prefixed) or base64, as attestation APIs use both.
Uint8List hexOrBase64(String s) {
  var t = s.trim();
  final bare = t.startsWith('0x') ? t.substring(2) : t;
  if (bare.isNotEmpty && isHex(bare)) return unhex(bare);
  t = t.replaceAll(RegExp(r'\s'), '');
  return base64.decode(base64.normalize(t));
}

Uint8List concat(List<List<int>> parts) {
  final out = BytesBuilder(copy: false);
  for (final p in parts) {
    out.add(p);
  }
  return out.takeBytes();
}

/// Comparison whose running time does not depend on where the inputs differ.
bool bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

Uint8List beBytes(int value, int length) {
  final out = Uint8List(length);
  var v = value;
  for (var i = length - 1; i >= 0; i--) {
    out[i] = v & 0xff;
    v >>= 8;
  }
  return out;
}

int readBe(List<int> b, int offset, int length) {
  var v = 0;
  for (var i = 0; i < length; i++) {
    v = (v << 8) | b[offset + i];
  }
  return v;
}

Uint8List sha256(List<int> data) =>
    SHA256Digest().process(Uint8List.fromList(data));

Uint8List sha384(List<int> data) =>
    SHA384Digest().process(Uint8List.fromList(data));

Uint8List sha512(List<int> data) =>
    SHA512Digest().process(Uint8List.fromList(data));

Uint8List keccak256(List<int> data) =>
    KeccakDigest(256).process(Uint8List.fromList(data));

Future<Uint8List> hmacSha256(List<int> key, List<int> data) async {
  // cryptography refuses empty HMAC keys; a zero block is the same key.
  final mac = await cg.Hmac.sha256().calculateMac(
    data,
    secretKey: cg.SecretKey(key.isEmpty ? Uint8List(32) : key),
  );
  return Uint8List.fromList(mac.bytes);
}

Future<Uint8List> hkdfExtract(List<int> salt, List<int> ikm) =>
    hmacSha256(salt, ikm);

Future<Uint8List> hkdfExpand(List<int> prk, List<int> info, int length) async {
  final out = BytesBuilder();
  var block = Uint8List(0);
  for (var i = 1; out.length < length; i++) {
    block = await hmacSha256(
      prk,
      concat([
        block,
        info,
        [i],
      ]),
    );
    out.add(block);
  }
  return out.takeBytes().sublist(0, length);
}

Future<Uint8List> hkdf(
  List<int> ikm,
  List<int> salt,
  List<int> info,
  int length,
) async => hkdfExpand(await hkdfExtract(salt, ikm), info, length);

final _gcm = cg.AesGcm.with256bits();

/// Returns ciphertext followed by the 16-byte tag.
Future<Uint8List> gcmSeal(
  List<int> key,
  List<int> nonce,
  List<int> plain, [
  List<int> aad = const [],
]) async {
  final box = await _gcm.encrypt(
    plain,
    secretKey: cg.SecretKey(key),
    nonce: nonce,
    aad: aad,
  );
  return concat([box.cipherText, box.mac.bytes]);
}

/// Throws when the tag does not authenticate.
Future<Uint8List> gcmOpen(
  List<int> key,
  List<int> nonce,
  List<int> sealed, [
  List<int> aad = const [],
]) async {
  if (sealed.length < 16) throw const FormatException('ciphertext too short');
  final cut = sealed.length - 16;
  final plain = await _gcm.decrypt(
    cg.SecretBox(
      sealed.sublist(0, cut),
      nonce: nonce,
      mac: cg.Mac(sealed.sublist(cut)),
    ),
    secretKey: cg.SecretKey(key),
    aad: aad,
  );
  return Uint8List.fromList(plain);
}

final _chacha = cg.Chacha20.poly1305Aead();
final _xchacha = cg.Xchacha20.poly1305Aead();

/// Returns ciphertext followed by the 16-byte tag. A 24-byte nonce selects
/// XChaCha20-Poly1305.
Future<Uint8List> chachaSeal(
  List<int> key,
  List<int> nonce,
  List<int> plain,
) async {
  final cipher = nonce.length == 24 ? _xchacha : _chacha;
  final box = await cipher.encrypt(
    plain,
    secretKey: cg.SecretKey(key),
    nonce: nonce,
  );
  return concat([box.cipherText, box.mac.bytes]);
}

/// Throws when the tag does not authenticate.
Future<Uint8List> chachaOpen(
  List<int> key,
  List<int> nonce,
  List<int> sealed,
) async {
  if (sealed.length < 16) throw const FormatException('ciphertext too short');
  final cut = sealed.length - 16;
  final cipher = nonce.length == 24 ? _xchacha : _chacha;
  final plain = await cipher.decrypt(
    cg.SecretBox(
      sealed.sublist(0, cut),
      nonce: nonce,
      mac: cg.Mac(sealed.sublist(cut)),
    ),
    secretKey: cg.SecretKey(key),
  );
  return Uint8List.fromList(plain);
}

// --------------------------------------------------------------------- X-Wing

const xwingPublicKeyLength = 1184 + 32;

/// The X-Wing combiner over the ML-KEM-768 and X25519 parts.
Uint8List xwingCombine(
  List<int> mlkemSecret,
  List<int> x25519Secret,
  List<int> x25519Ciphertext,
  List<int> x25519PublicKey,
) => SHA3Digest(256).process(
  concat([
    mlkemSecret,
    x25519Secret,
    x25519Ciphertext,
    x25519PublicKey,
    ascii.encode(r'\.//^\'),
  ]),
);

/// Encapsulates a fresh 32-byte secret to an X-Wing public key.
Future<({Uint8List ciphertext, Uint8List secret})> xwingEncapsulate(
  Uint8List publicKey,
) async {
  if (publicKey.length != xwingPublicKeyLength) {
    throw const FormatException('not an X-Wing public key');
  }
  final mlkemKey = publicKey.sublist(0, 1184);
  final x25519Key = publicKey.sublist(1184);
  final (mlkemCiphertext, mlkemSecret) = PqcKem.kyber768.encapsulate(mlkemKey);
  final x25519 = cg.X25519();
  final pair = await x25519.newKeyPair();
  final ephemeral = (await pair.extractPublicKey()).bytes;
  final shared = await x25519.sharedSecretKey(
    keyPair: pair,
    remotePublicKey: cg.SimplePublicKey(x25519Key, type: cg.KeyPairType.x25519),
  );
  return (
    ciphertext: concat([mlkemCiphertext, ephemeral]),
    secret: xwingCombine(
      mlkemSecret,
      await shared.extractBytes(),
      ephemeral,
      x25519Key,
    ),
  );
}

// ------------------------------------------------------------ elliptic curves

enum Curve { p256, p384, secp256k1 }

final _domains = <Curve, ECDomainParameters>{
  Curve.p256: ECCurve_prime256v1(),
  Curve.p384: ECCurve_secp384r1(),
  Curve.secp256k1: ECCurve_secp256k1(),
};

ECDomainParameters domainOf(Curve c) => _domains[c]!;

int fieldLength(Curve c) => c == Curve.p384 ? 48 : 32;

BigInt bigFromBytes(List<int> b) =>
    b.fold(BigInt.zero, (v, x) => (v << 8) | BigInt.from(x));

Uint8List bigToBytes(BigInt v, int length) {
  final out = Uint8List(length);
  var x = v;
  for (var i = length - 1; i >= 0; i--) {
    out[i] = (x & BigInt.from(0xff)).toInt();
    x >>= 8;
  }
  if (x != BigInt.zero) throw const FormatException('integer too large');
  return out;
}

/// Decodes an uncompressed point and checks that it is on the curve.
/// pointycastle does not check, which would allow invalid-curve attacks.
ECPoint decodePoint(Curve curve, List<int> encoded) {
  final n = fieldLength(curve);
  if (encoded.length != 2 * n + 1 || encoded[0] != 4) {
    throw const FormatException('not an uncompressed curve point');
  }
  final domain = domainOf(curve);
  final c = domain.curve as fp.ECCurve;
  final p = c.q!;
  final x = bigFromBytes(encoded.sublist(1, n + 1));
  final y = bigFromBytes(encoded.sublist(n + 1));
  final rhs = (x * x * x + c.a!.toBigInteger()! * x + c.b!.toBigInteger()!) % p;
  if (x >= p || y >= p || (y * y) % p != rhs) {
    throw const FormatException('point is not on the curve');
  }
  return c.createPoint(x, y);
}

/// A secp256k1 key pair used for one request.
class K1KeyPair {
  K1KeyPair(this.privateKey)
    : publicKey = (domainOf(Curve.secp256k1).G * privateKey)!.getEncoded(false);

  factory K1KeyPair.generate() {
    final n = domainOf(Curve.secp256k1).n;
    while (true) {
      final d = bigFromBytes(randomBytes(32));
      if (d > BigInt.zero && d < n) return K1KeyPair(d);
    }
  }

  final BigInt privateKey;

  /// 65 bytes, starting with 0x04.
  final Uint8List publicKey;

  /// The x coordinate of the shared point.
  Uint8List agree(List<int> peerPublicKey) {
    final point = decodePoint(Curve.secp256k1, peerPublicKey) * privateKey;
    if (point == null || point.isInfinity) {
      throw const FormatException('degenerate shared point');
    }
    return bigToBytes(point.x!.toBigInteger()!, 32);
  }
}

/// Accepts a 64-byte `X || Y` or 65-byte `04 || X || Y` key.
Uint8List normalizeK1PublicKey(String s) {
  var t = s.trim();
  if (t.startsWith('0x')) t = t.substring(2);
  if (t.length == 128) t = '04$t';
  final key = unhex(t);
  decodePoint(Curve.secp256k1, key);
  return key;
}

/// Ethereum-style address of a 65-byte public key.
Uint8List ethAddress(List<int> publicKey) =>
    keccak256(publicKey.sublist(1)).sublist(12);
