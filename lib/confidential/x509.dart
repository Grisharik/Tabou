/// Just enough DER, X.509 and CRL parsing and signature verification for the
/// Intel PCK and AMD VCEK chains.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/api.dart';
import 'package:pointycastle/asymmetric/api.dart';
import 'package:pointycastle/asymmetric/rsa.dart';
import 'package:pointycastle/digests/sha384.dart';
import 'package:pointycastle/ecc/api.dart';
import 'package:pointycastle/random/fortuna_random.dart';
import 'package:pointycastle/signers/ecdsa_signer.dart';
import 'package:pointycastle/signers/pss_signer.dart';
import 'package:pointycastle/digests/sha256.dart';

import 'crypto.dart';

const _oidEcKey = '1.2.840.10045.2.1';
const _oidP256 = '1.2.840.10045.3.1.7';
const _oidP384 = '1.3.132.0.34';
const _oidRsa = '1.2.840.113549.1.1.1';
const _oidRsaPss = '1.2.840.113549.1.1.10';
const _oidEcdsaSha256 = '1.2.840.10045.4.3.2';
const _oidEcdsaSha384 = '1.2.840.10045.4.3.3';
const _oidCommonName = '2.5.4.3';
const _oidBasicConstraints = '2.5.29.19';

Never _bad(String what) => throw FormatException('DER: $what');

/// One definite-length TLV.
class Der {
  Der(this.tag, this.value, this.raw);

  final int tag;
  final Uint8List value;

  /// The whole element including tag and length.
  final Uint8List raw;

  /// Parses exactly one element with nothing after it.
  factory Der.parse(Uint8List bytes) {
    final (element, end) = _read(bytes, 0);
    if (end != bytes.length) _bad('trailing data');
    return element;
  }

  static (Der, int) _read(Uint8List b, int start) {
    if (start + 2 > b.length) _bad('truncated');
    final tag = b[start];
    if (tag & 0x1f == 0x1f) _bad('long tag');
    var i = start + 1;
    var length = b[i++];
    if (length >= 0x80) {
      final n = length & 0x7f;
      if (n == 0 || n > 3 || i + n > b.length) _bad('length');
      length = readBe(b, i, n);
      i += n;
    }
    final end = i + length;
    if (end > b.length) _bad('truncated');
    return (
      Der(
        tag,
        Uint8List.sublistView(b, i, end),
        Uint8List.sublistView(b, start, end),
      ),
      end,
    );
  }

  List<Der> get children {
    if (tag & 0x20 == 0) _bad('not constructed');
    final out = <Der>[];
    var i = 0;
    while (i < value.length) {
      final (element, end) = _read(value, i);
      out.add(element);
      i = end;
    }
    return out;
  }

  String get oid {
    if (tag != 0x06 || value.isEmpty) _bad('not an OID');
    final parts = <int>[];
    var v = 0;
    for (final byte in value) {
      v = (v << 7) | (byte & 0x7f);
      if (v > 0xffffffff) _bad('OID arc too large');
      if (byte & 0x80 == 0) {
        if (parts.isEmpty) {
          final first = v < 80 ? v ~/ 40 : 2;
          parts.addAll([first, v - 40 * first]);
        } else {
          parts.add(v);
        }
        v = 0;
      }
    }
    return parts.join('.');
  }

  BigInt get integer {
    if (tag != 0x02 || value.isEmpty || value[0] >= 0x80) _bad('integer');
    return bigFromBytes(value);
  }

  Uint8List get bits {
    if (tag != 0x03 || value.isEmpty || value[0] != 0) _bad('bit string');
    return Uint8List.sublistView(value, 1);
  }

  DateTime get time {
    final s = ascii.decode(value);
    final long = switch (tag) {
      0x17 when s.length == 13 =>
        '${int.parse(s.substring(0, 2)) < 50 ? '20' : '19'}$s',
      0x18 when s.length == 15 => s,
      _ => _bad('time'),
    };
    if (!RegExp(r'^\d{14}Z$').hasMatch(long)) _bad('time');
    return DateTime.parse('${long.substring(0, 8)}T${long.substring(8, 14)}Z');
  }
}

sealed class PublicKeyInfo {}

class EcKeyInfo extends PublicKeyInfo {
  EcKeyInfo(this.curve, this.point);
  final Curve curve;
  final Uint8List point;
}

class RsaKeyInfo extends PublicKeyInfo {
  RsaKeyInfo(this.modulus, this.exponent);
  final BigInt modulus, exponent;
}

PublicKeyInfo _publicKey(Der spki) {
  final [algorithm, key] = spki.children;
  final alg = algorithm.children;
  switch (alg.first.oid) {
    case _oidEcKey:
      final curve = switch (alg[1].oid) {
        _oidP256 => Curve.p256,
        _oidP384 => Curve.p384,
        _ => _bad('unsupported curve'),
      };
      return EcKeyInfo(curve, key.bits);
    case _oidRsa || _oidRsaPss:
      final [n, e] = Der.parse(key.bits).children;
      return RsaKeyInfo(n.integer, e.integer);
    default:
      return _bad('unsupported key type');
  }
}

/// ECDSA over a message that is hashed here (SHA-256 or SHA-384 by curve).
/// [signature] is fixed-width `r || s`.
bool verifyEcdsa(
  Curve curve,
  List<int> publicPoint,
  List<int> message,
  List<int> signature,
) {
  final n = fieldLength(curve);
  if (signature.length != 2 * n) return false;
  final digest = curve == Curve.p384 ? SHA384Digest() : SHA256Digest();
  final signer = ECDSASigner(digest)
    ..init(
      false,
      PublicKeyParameter<ECPublicKey>(
        ECPublicKey(decodePoint(curve, publicPoint), domainOf(curve)),
      ),
    );
  return signer.verifySignature(
    Uint8List.fromList(message),
    ECSignature(
      bigFromBytes(signature.sublist(0, n)),
      bigFromBytes(signature.sublist(n)),
    ),
  );
}

/// The same with a DER-encoded signature.
bool verifyEcdsaDer(EcKeyInfo key, List<int> message, Uint8List signature) {
  final n = fieldLength(key.curve);
  final [r, s] = Der.parse(signature).children;
  return verifyEcdsa(
    key.curve,
    key.point,
    message,
    concat([bigToBytes(r.integer, n), bigToBytes(s.integer, n)]),
  );
}

/// RSASSA-PSS with SHA-384, MGF1-SHA-384 and a 48-byte salt (AMD's choice).
bool verifyRsaPss(RsaKeyInfo key, List<int> message, List<int> signature) {
  final signer = PSSSigner(RSAEngine(), SHA384Digest(), SHA384Digest())
    ..init(
      false,
      ParametersWithSaltConfiguration(
        PublicKeyParameter<RSAPublicKey>(
          RSAPublicKey(key.modulus, key.exponent),
        ),
        FortunaRandom(), // unused when verifying
        48,
      ),
    );
  try {
    return signer.verifySignature(
      Uint8List.fromList(message),
      PSSSignature(Uint8List.fromList(signature)),
    );
  } catch (_) {
    return false;
  }
}

/// Verifies an X.509 or CRL signature. The hash is fixed by the key type and
/// must match what the signature algorithm says.
bool _verifySigned(
  Uint8List tbs,
  String algorithm,
  Uint8List signature,
  PublicKeyInfo key,
) {
  switch (key) {
    case EcKeyInfo():
      final expected = key.curve == Curve.p384
          ? _oidEcdsaSha384
          : _oidEcdsaSha256;
      if (algorithm != expected) return false;
      return verifyEcdsaDer(key, tbs, signature);
    case RsaKeyInfo():
      return algorithm == _oidRsaPss && verifyRsaPss(key, tbs, signature);
  }
}

class Certificate {
  Certificate._(
    this._tbs,
    this._algorithm,
    this._signature,
    this.serial,
    this.issuer,
    this.subject,
    this.notBefore,
    this.notAfter,
    this.spki,
    this.publicKey,
    this.commonName,
    this.isCa,
    this.extensions,
  );

  factory Certificate.parse(Uint8List der) {
    final [tbs, algorithm, signature] = Der.parse(der).children;
    final f = tbs.children;
    var i = f.first.tag == 0xa0 ? 1 : 0;
    final serial = f[i++].integer;
    i++; // signature algorithm, repeated outside
    final issuer = f[i++];
    final [notBefore, notAfter] = f[i++].children;
    final subject = f[i++];
    final spki = f[i++];
    final extensions = <String, Uint8List>{};
    for (final extra in f.skip(i)) {
      if (extra.tag != 0xa3) continue;
      for (final ext in extra.children.single.children) {
        final parts = ext.children;
        final id = parts.first.oid;
        if (extensions.containsKey(id)) _bad('duplicate extension');
        if (parts.last.tag != 0x04) _bad('extension value');
        extensions[id] = parts.last.value;
      }
    }
    var isCa = false;
    if (extensions[_oidBasicConstraints] case final constraints?) {
      final parts = Der.parse(constraints).children;
      isCa =
          parts.isNotEmpty &&
          parts.first.tag == 0x01 &&
          parts.first.value.single != 0;
    }
    String? commonName;
    for (final rdn in subject.children) {
      for (final attribute in rdn.children) {
        final [type, value] = attribute.children;
        if (type.oid == _oidCommonName) commonName = utf8.decode(value.value);
      }
    }
    return Certificate._(
      tbs.raw,
      algorithm.children.first.oid,
      signature.bits,
      serial,
      issuer.raw,
      subject.raw,
      notBefore.time,
      notAfter.time,
      spki.raw,
      _publicKey(spki),
      commonName,
      isCa,
      extensions,
    );
  }

  final Uint8List _tbs, _signature;
  final String _algorithm;
  final BigInt serial;
  final Uint8List issuer, subject, spki;
  final DateTime notBefore, notAfter;
  final PublicKeyInfo publicKey;
  final String? commonName;
  final bool isCa;
  final Map<String, Uint8List> extensions;

  bool validAt(DateTime t) => !t.isBefore(notBefore) && !t.isAfter(notAfter);

  bool signedBy(PublicKeyInfo key) =>
      _verifySigned(_tbs, _algorithm, _signature, key);

  /// Name chaining, CA flag of the issuer, and the signature.
  bool issuedBy(Certificate ca) =>
      ca.isCa && bytesEqual(issuer, ca.subject) && signedBy(ca.publicKey);
}

class RevocationList {
  RevocationList._(
    this._tbs,
    this._algorithm,
    this._signature,
    this.issuer,
    this.thisUpdate,
    this.nextUpdate,
    this.revoked,
  );

  factory RevocationList.parse(Uint8List der) {
    final [tbs, algorithm, signature] = Der.parse(der).children;
    final f = tbs.children;
    var i = f.first.tag == 0x02 ? 1 : 0;
    i++; // signature algorithm
    final issuer = f[i++];
    final thisUpdate = f[i++].time;
    final nextUpdate = f[i++].time;
    final revoked = <BigInt>{
      if (i < f.length && f[i].tag == 0x30)
        for (final entry in f[i].children) entry.children.first.integer,
    };
    return RevocationList._(
      tbs.raw,
      algorithm.children.first.oid,
      signature.bits,
      issuer.raw,
      thisUpdate,
      nextUpdate,
      revoked,
    );
  }

  final Uint8List _tbs, _signature;
  final String _algorithm;
  final Uint8List issuer;
  final DateTime thisUpdate, nextUpdate;
  final Set<BigInt> revoked;

  bool issuedBy(Certificate ca) =>
      bytesEqual(issuer, ca.subject) &&
      _verifySigned(_tbs, _algorithm, _signature, ca.publicKey);
}

/// The DER blocks of every `CERTIFICATE` in a PEM bundle.
List<Uint8List> pemCertificates(String pem) => [
  for (final m in RegExp(
    r'-----BEGIN CERTIFICATE-----([A-Za-z0-9+/=\s]+)-----END CERTIFICATE-----',
  ).allMatches(pem))
    base64.decode(m[1]!.replaceAll(RegExp(r'\s'), '')),
];

String pemOf(Uint8List der) =>
    '-----BEGIN CERTIFICATE-----\n${base64.encode(der)}\n'
    '-----END CERTIFICATE-----\n';
