/// Intel TDX quote (v4/v5) verification. What needs data from Intel's service
/// is in `intel.dart`.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../l10n/l10n.dart';
import 'anchors.dart';
import 'checks.dart';
import 'crypto.dart';
import 'x509.dart';

const _headerLength = 48;
const _teeTdx = 0x81;
const _maxQuote = 64 * 1024;

/// The TD quoting enclave as published in Intel's QE Identity.
const _tdQeMrSigner =
    'dc9e2a7c6f948f17474e34a7fc43ed030f7c1563f1babddf6340c82e0e54a8c5';
const _tdQeProdId = 2;

class TdxQuote {
  const TdxQuote({
    required this.reportData,
    required this.mrTd,
    required this.mrConfigId,
    required this.rtmrs,
    required this.teeTcbSvn,
    required this.mrSignerSeam,
    required this.seamAttributes,
    required this.qeReport,
    required this.pck,
    required this.pckCa,
    required this.root,
  });
  final Uint8List reportData, mrTd, mrConfigId;

  /// What Intel's collateral is compared with, see `intel.dart`.
  final Uint8List teeTcbSvn, mrSignerSeam, seamAttributes, qeReport;
  final Certificate pck, pckCa, root;
  final List<Uint8List> rtmrs;
}

int _le(Uint8List b, int offset, int length) {
  var v = 0;
  for (var i = length - 1; i >= 0; i--) {
    v = (v << 8) | b[offset + i];
  }
  return v;
}

class _Reader {
  _Reader(this.bytes);
  final Uint8List bytes;
  int offset = 0;

  Uint8List take(int n) {
    if (n < 0 || offset + n > bytes.length) {
      throw const FormatException('truncated quote');
    }
    return Uint8List.sublistView(bytes, offset, offset += n);
  }

  int uint(int n) => _le(take(n), 0, n);
}

/// Adds its steps to [checks] and throws if any of them fails.
TdxQuote verifyTdxQuote(Uint8List quote, TrustAnchors anchors, Checks checks) {
  final format = tr('Format of the Intel TDX quote');
  if (quote.length > _maxQuote) {
    checks.fail(format, tr('The quote is too large.'));
  }

  final parsed = checks.guard(format, () {
    final r = _Reader(quote);
    final header = r.take(_headerLength);
    final version = _le(header, 0, 2);
    if (_le(header, 2, 2) != 2 || _le(header, 4, 4) != _teeTdx) {
      throw const FormatException('not an ECDSA-P256 TDX quote');
    }
    var bodyType = 2;
    var bodyLength = 584;
    if (version == 5) {
      bodyType = r.uint(2);
      bodyLength = r.uint(4);
      final expected = const {2: 584, 3: 648, 4: 885}[bodyType];
      if (bodyLength != expected) throw const FormatException('body size');
    } else if (version != 4) {
      throw const FormatException('unsupported quote version');
    }
    final body = r.take(bodyLength);
    final signed = Uint8List.sublistView(quote, 0, r.offset);

    final data = _Reader(r.take(r.uint(4)));
    final signature = data.take(64);
    final attestationKey = data.take(64);
    if (data.uint(2) != 6) throw const FormatException('certification data');
    final qe = _Reader(data.take(data.uint(4)));
    if (data.offset != data.bytes.length) {
      throw const FormatException('unexpected signature data');
    }
    final qeReport = qe.take(384);
    final qeSignature = qe.take(64);
    final authData = qe.take(qe.uint(2));
    if (qe.uint(2) != 5) throw const FormatException('no PCK chain');
    final pem = qe.take(qe.uint(4));
    if (qe.offset != qe.bytes.length) {
      throw const FormatException('unexpected certification data');
    }
    return (
      version: version,
      bodyType: bodyType,
      body: body,
      signed: signed,
      signature: signature,
      attestationKey: attestationKey,
      qeReport: qeReport,
      qeSignature: qeSignature,
      authData: authData,
      chain: pemCertificates(latin1.decode(pem)),
    );
  });
  checks.pass(format, tr('Version {0}.', [parsed.version]));

  final chainTitle = tr('PCK certificate chain to the Intel SGX root key');
  final chain = checks.guard(chainTitle, () {
    if (parsed.chain.length != 3) throw const FormatException('chain length');
    final [leaf, ca, root] = parsed.chain.map(Certificate.parse).toList();
    final rootKey = root.publicKey;
    final pinned = EcKeyInfo(Curve.p256, anchors.intelRootKey);
    final ok =
        rootKey is EcKeyInfo &&
        bytesEqual(rootKey.point, anchors.intelRootKey) &&
        root.isCa &&
        bytesEqual(ca.issuer, root.subject) &&
        ca.isCa &&
        ca.signedBy(pinned) &&
        leaf.issuedBy(ca) &&
        !leaf.isCa &&
        leaf.commonName == 'Intel SGX PCK Certificate' &&
        [leaf, ca, root].every((c) => c.validAt(checks.now));
    return ok ? (leaf: leaf, ca: ca, root: root) : null;
  });
  checks.require(
    chain != null,
    chainTitle,
    tr('The chain does not lead to the pinned Intel key, or a certificate '
        'has expired.'),
  );

  final qeSignatureTitle = tr('Signature of the Quoting Enclave report by '
      'the PCK key');
  checks.require(
    checks.guard(qeSignatureTitle, () {
      final key = chain!.leaf.publicKey;
      return key is EcKeyInfo &&
          key.curve == Curve.p256 &&
          verifyEcdsa(
            Curve.p256,
            key.point,
            parsed.qeReport,
            parsed.qeSignature,
          );
    }),
    qeSignatureTitle,
    tr('The signature is not valid.'),
  );

  final qeReport = parsed.qeReport;
  final binding = sha256(concat([parsed.attestationKey, parsed.authData]));
  checks.require(
    bytesEqual(qeReport.sublist(320, 384), concat([binding, Uint8List(32)])),
    tr('The attestation key is bound to the Quoting Enclave'),
    tr('The Quoting Enclave report does not contain the hash of the '
        'attestation key.'),
  );

  checks.require(
    bytesEqual(qeReport.sublist(128, 160), unhex(_tdQeMrSigner)) &&
        _le(qeReport, 256, 2) == _tdQeProdId &&
        qeReport[48] & 0x02 == 0,
    tr('The Quoting Enclave is signed by Intel (MRSIGNER)'),
    tr('The attestation key was not made by Intel’s quoting enclave, or '
        'the enclave is in debug mode.'),
  );

  final quoteSignatureTitle = tr('Signature of the quote by the '
      'attestation key');
  checks.require(
    checks.guard(
      quoteSignatureTitle,
      () => verifyEcdsa(
        Curve.p256,
        concat([
          [4],
          parsed.attestationKey,
        ]),
        parsed.signed,
        parsed.signature,
      ),
    ),
    quoteSignatureTitle,
    tr('The signature is not valid: the quote was changed.'),
  );

  final body = parsed.body;
  final attributes = _le(body, 120, 8);
  // Low byte: debug and profiling. Then reserved bits, migration (29) and
  // service TD (17) must be off and SEPT_VE_DISABLE (28) on.
  var forbidden = 0xff | (1 << 17) | (1 << 29);
  for (final (from, to) in [(7, 15), (23, 26), (32, 61)]) {
    for (var bit = from; bit <= to; bit++) {
      forbidden |= 1 << bit;
    }
  }
  checks.require(
    attributes & forbidden == 0 &&
        attributes & (1 << 28) != 0 &&
        (parsed.bodyType == 2 || body.sublist(600, 648).every((b) => b == 0)),
    tr('TD attributes: debugging and migration are off'),
    tr('The virtual machine is in debug mode or has unsafe attributes: the '
        'host can read its memory.'),
  );

  Uint8List field(int offset, int length) =>
      Uint8List.fromList(body.sublist(offset, offset + length));
  final result = TdxQuote(
    reportData: field(520, 64),
    mrTd: field(136, 48),
    mrConfigId: field(184, 48),
    rtmrs: [for (var i = 0; i < 4; i++) field(328 + 48 * i, 48)],
    teeTcbSvn: field(0, 16),
    mrSignerSeam: field(64, 48),
    seamAttributes: field(112, 8),
    qeReport: Uint8List.fromList(qeReport),
    pck: chain!.leaf,
    pckCa: chain.ca,
    root: chain.root,
  );
  checks.hardware('Intel TDX');
  checks.skip(
    tr('Code measurements (MRTD, RTMR)'),
    tr('Not compared with a reference: this proves that it is TDX on Intel '
        'hardware, but not which code runs in it. MRTD {0}; {1}',
        [hex(result.mrTd), [for (var i = 0; i < 4; i++) 'RTMR$i ${hex(result.rtmrs[i])}'].join('; ')]),
  );
  return result;
}
