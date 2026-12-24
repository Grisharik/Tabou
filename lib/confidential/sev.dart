/// AMD SEV-SNP attestation report verification (VCEK -> ASK -> pinned ARK).
library;

import 'dart:typed_data';

import '../core/models.dart';
import '../l10n/l10n.dart';
import 'amd_roots.dart';
import 'anchors.dart';
import 'checks.dart';
import 'crypto.dart';
import 'session.dart';
import 'x509.dart';

const _reportLength = 1184;
const _signatureOffset = 0x2a0;
const _oidHwId = '1.3.6.1.4.1.3704.1.4';

/// The certificate names every firmware part of the TCB it was issued for.
const _oidTcb = {
  'bl': '1.3.6.1.4.1.3704.1.3.1',
  'tee': '1.3.6.1.4.1.3704.1.3.2',
  'snp': '1.3.6.1.4.1.3704.1.3.3',
  'ucode': '1.3.6.1.4.1.3704.1.3.8',
  'fmc': '1.3.6.1.4.1.3704.1.3.9',
};

const _kds = 'https://kdsintf.amd.com/vcek/v1';

class SnpReport {
  const SnpReport({
    required this.reportData,
    required this.measurement,
    required this.hostData,
  });
  final Uint8List reportData, measurement, hostData;
}

/// The processor generations that AMD has separate roots for.
enum AmdProduct {
  milan('Milan', milanChain),
  genoa('Genoa', genoaChain),
  turin('Turin', turinChain);

  const AmdProduct(this.kdsName, this.chain);
  final String kdsName;

  /// ASK and ARK, PEM.
  final String chain;

  /// From a report of version 3 or later; earlier ones do not name the CPU.
  static AmdProduct of(Uint8List report) {
    if (report[0] < 3) throw const FormatException('no CPU id in report');
    return switch ((report[0x188], report[0x189])) {
      (0x19, <= 0x0f) => milan,
      (0x19, (>= 0x10 && <= 0x1f) || (>= 0xa0 && <= 0xaf)) => genoa,
      (0x1a, <= 0x11) => turin,
      _ => throw const FormatException('unknown AMD CPU'),
    };
  }
}

/// The firmware versions packed into the 8 bytes at [offset].
Map<String, int> _tcb(Uint8List report, int offset, {required bool turin}) => {
  if (turin) ...{
    'fmc': report[offset],
    'bl': report[offset + 1],
    'tee': report[offset + 2],
    'snp': report[offset + 3],
  } else ...{
    'bl': report[offset],
    'tee': report[offset + 1],
    'snp': report[offset + 6],
  },
  'ucode': report[offset + 7],
};

/// AMD's address of the certificate for the processor that made [report].
Uri amdVcekUrl(Uint8List report) {
  final product = AmdProduct.of(report);
  final turin = product == AmdProduct.turin;
  final tcb = _tcb(report, 0x180, turin: turin);
  final chip = report.sublist(0x1a0, 0x1a0 + (turin ? 8 : 64));
  return Uri.parse('$_kds/${product.kdsName}/${hex(chip)}').replace(
    queryParameters: {
      for (final part in ['bl', 'tee', 'snp', 'ucode', if (turin) 'fmc'])
        '${part}SPL': '${tcb[part]}'.padLeft(2, '0'),
    },
  );
}

/// Verifies a report whose certificates come with it ([ask] and [vcek]) or,
/// when it has none, from AMD.
Future<SnpReport> verifySnpWithAmd(
  Env env,
  Checks checks,
  Uint8List report, {
  Uint8List? ask,
  Uint8List? vcek,
}) async {
  final format = tr('Format of the AMD SEV-SNP report');
  if (report.length != _reportLength) {
    checks.fail(format, tr('Unknown report size.'));
  }
  final (product, url) = checks.guard(
    format,
    () => (AmdProduct.of(report), amdVcekUrl(report)),
  );
  if (vcek == null) {
    try {
      final reply = await env.ask(
        CheckSource.amd,
        url,
        keep: const Duration(days: 1),
      );
      vcek = reply.bytes;
    } on SourceUnavailable catch (e) {
      checks.fail(
        tr('AMD processor certificate (VCEK)'),
        tr('The report cannot be checked without it. {0}', [e.message]),
      );
    }
  }
  Uint8List? crl;
  String? noCrl = env.turnedOff(CheckSource.amd);
  if (noCrl == null) {
    try {
      final reply = await env.ask(
        CheckSource.amd,
        Uri.parse('$_kds/${product.kdsName}/crl'),
        keep: const Duration(hours: 6),
      );
      crl = reply.bytes;
    } on SourceUnavailable catch (e) {
      checks.unmet(_crlTitle, e.message);
      noCrl = e.message;
    }
  }
  var chain = product.chain;
  if (ask != null) {
    final root = pemCertificates(product.chain).last;
    chain = [ask, root].map(pemOf).join();
  }
  return verifySnpReport(
    report: report,
    vcekDer: vcek,
    chainPem: chain,
    crlDer: crl,
    noCrl: noCrl,
    anchors: env.anchors,
    checks: checks,
  );
}

String get _crlTitle => tr('AMD certificate revocation (CRL)');
String get _tcbTitle => tr('AMD platform firmware (TCB)');

/// The lowest firmware without known holes, by exact CPU (family, model,
/// stepping). From nearai/cloud-api: AMD-SB-3019, 3025 and 3027.
const _tcbFloor = {
  (0x1a, 0x02, 0x01): {
    'fmc': 1,
    'bl': 3,
    'tee': 3,
    'snp': 8,
    'ucode': 118,
  },
};

void _checkTcb(Checks checks, Uint8List report, bool turin) {
  final floor = report[0] < 3
      ? null
      : _tcbFloor[(report[0x188], report[0x189], report[0x18a])];
  final reported = _tcb(report, 0x180, turin: turin);
  final text = reported.entries.map((e) => '${e.key} ${e.value}').join(', ');
  if (floor == null) {
    checks.skip(
      _tcbTitle,
      tr('The app has no reference for this processor. Versions: {0}.', [text]),
    );
    return;
  }
  // Reported, committed and launch versions.
  final ok = [0x180, 0x1e0, 0x1f0].every((offset) {
    final tcb = _tcb(report, offset, turin: turin);
    return floor.entries.every((e) => tcb[e.key]! >= e.value);
  });
  ok
      ? checks.pass(_tcbTitle, tr('Not older than the fixed version: {0}.',
          [text]))
      : checks.unmet(_tcbTitle, tr('Old firmware with known holes: {0}.',
          [text]));
}

/// Adds its steps to [checks] and throws if any of them fails. [chainPem]
/// carries ASK and ARK; it is trusted only through the pinned ARK key.
SnpReport verifySnpReport({
  required Uint8List report,
  required Uint8List vcekDer,
  required String chainPem,
  Uint8List? crlDer,
  required TrustAnchors anchors,
  required Checks checks,
  int maxVmpl = 0,

  /// Why there is no [crlDer], when the user or the caller already knows.
  String? noCrl,
}) {
  final format = tr('Format of the AMD SEV-SNP report');
  int le(int offset, int length) {
    var v = 0;
    for (var i = length - 1; i >= 0; i--) {
      v = (v << 8) | report[offset + i];
    }
    return v;
  }

  checks.require(
    report.length == _reportLength &&
        le(0, 4) >= 2 &&
        le(0, 4) <= 5 &&
        le(0x34, 4) == 1,
    format,
    tr('Unknown version, size or signature algorithm of the report.'),
  );

  final chainTitle = tr('VCEK chain to the AMD root key');
  final chain = checks.guard(chainTitle, () {
    final blocks = pemCertificates(chainPem);
    if (blocks.length != 2) throw const FormatException('chain length');
    final ask = Certificate.parse(blocks[0]);
    final ark = Certificate.parse(blocks[1]);
    final vcek = Certificate.parse(vcekDer);
    final ok =
        anchors.amdRootHashes.contains(hex(sha256(ark.spki))) &&
        ark.issuedBy(ark) &&
        ask.issuedBy(ark) &&
        vcek.issuedBy(ask) &&
        !vcek.isCa &&
        vcek.commonName == 'SEV-VCEK' &&
        [vcek, ask, ark].every((c) => c.validAt(checks.now));
    return ok ? (vcek: vcek, ask: ask, ark: ark) : null;
  });
  checks.require(
    chain != null,
    chainTitle,
    tr('The chain does not lead to the pinned AMD key, or a certificate '
        'has expired.'),
  );
  final vcek = chain!.vcek;

  final signatureTitle = tr('Signature of the SEV-SNP report by the VCEK key');
  checks.require(
    checks.guard(signatureTitle, () {
      final key = vcek.publicKey;
      if (key is! EcKeyInfo || key.curve != Curve.p384) return false;
      // r and s are little-endian in 72-byte fields.
      final signature = <int>[];
      for (final start in [_signatureOffset, _signatureOffset + 72]) {
        if (report.sublist(start + 48, start + 72).any((b) => b != 0)) {
          return false;
        }
        signature.addAll(report.sublist(start, start + 48).reversed);
      }
      return verifyEcdsa(
        Curve.p384,
        key.point,
        report.sublist(0, _signatureOffset),
        signature,
      );
    }),
    signatureTitle,
    tr('The signature is not valid: the report was changed.'),
  );

  checks.require(
    checks.guard(tr('VCEK is bound to the processor'), () {
      var id = vcek.extensions[_oidHwId]!;
      if (id.length != 64 && id.length != 8) id = Der.parse(id).value;
      return (id.length == 64 || id.length == 8) &&
          bytesEqual(id, report.sublist(0x1a0, 0x1a0 + id.length));
    }),
    tr('VCEK is bound to the processor'),
    tr('The certificate was issued to another processor.'),
  );

  final turin = chain.ask.commonName == 'SEV-Turin';
  checks.require(
    checks.guard(tr('VCEK is bound to the firmware version'), () {
      final tcb = _tcb(report, 0x180, turin: turin);
      return tcb.entries.every(
        (e) =>
            Der.parse(vcek.extensions[_oidTcb[e.key]]!).integer.toInt() ==
            e.value,
      );
    }),
    tr('VCEK is bound to the firmware version'),
    tr('The certificate was issued for other firmware.'),
  );

  final policy = le(0x08, 8);
  final signer = le(0x48, 4);
  checks.require(
    policy & (1 << 17) != 0 &&
        policy & (1 << 18) == 0 &&
        policy & (1 << 19) == 0 &&
        le(0x30, 4) <= maxVmpl &&
        (signer >> 2) & 7 == 0 &&
        signer & 2 == 0,
    tr('Guest policy: debugging and migration are off, VMPL {0}', [le(0x30, 4)]),
    tr('The virtual machine is in debug mode or has an unsafe policy.'),
  );

  final platform = le(0x40, 8);
  checks.require(
    // SMT only if the guest allows it; RAPL off and ciphertext hiding on if
    // the guest demands them.
    (platform & 1 == 0 || policy & (1 << 16) != 0) &&
        (policy & (1 << 23) == 0 || platform & (1 << 3) != 0) &&
        (policy & (1 << 24) == 0 || platform & (1 << 4) != 0),
    tr('The processor settings match the guest policy'),
    tr('The server does not run the way the virtual machine requires.'),
  );

  if (crlDer == null) {
    noCrl == null
        ? checks.unmet(_crlTitle, tr('The revocation list was not received.'))
        : checks.skip(_crlTitle, noCrl);
  } else {
    final crlTitle = _crlTitle;
    checks.require(
      checks.guard(crlTitle, () {
        final crl = RevocationList.parse(crlDer);
        return crl.issuedBy(chain.ark) &&
            !checks.now.isBefore(crl.thisUpdate) &&
            !checks.now.isAfter(crl.nextUpdate) &&
            !crl.revoked.contains(chain.ask.serial) &&
            !crl.revoked.contains(vcek.serial);
      }),
      crlTitle,
      tr('The revocation list is not valid or out of date, or the '
          'certificate is revoked.'),
    );
  }

  final result = SnpReport(
    reportData: Uint8List.fromList(report.sublist(0x50, 0x90)),
    measurement: Uint8List.fromList(report.sublist(0x90, 0xc0)),
    hostData: Uint8List.fromList(report.sublist(0xc0, 0xe0)),
  );
  checks.hardware('AMD SEV-SNP');
  _checkTcb(checks, report, turin);
  checks.skip(
    tr('Code measurements (launch measurement)'),
    tr('Not compared with a reference: this proves that it is SEV-SNP on '
        'AMD hardware, but not which code runs in it. {0}',
        [hex(result.measurement)]),
  );
  return result;
}
