/// NVIDIA GPU attestation: the signature is checked here, the firmware by
/// NVIDIA's Remote Attestation Service (NRAS).
library;

import 'dart:convert';
import 'dart:typed_data';

import '../core/models.dart';
import '../l10n/l10n.dart';
import 'checks.dart';
import 'crypto.dart';
import 'session.dart';
import 'x509.dart';

const _nras = 'https://nras.attestation.nvidia.com';
String get _localTitle => tr('Signature of the NVIDIA GPUs');
String get _nrasTitle => tr('Firmware of the NVIDIA GPUs (NRAS)');
const _maxGpus = 32;

/// Length of the ECDSA P-384 signature that ends a report.
const _signatureLength = 96;

/// Checks the `nvidia_payload` of a dstack-style report.
Future<void> checkGpu(
  Env env,
  Checks checks,
  Object? payload,
  List<int> nonce,
) async {
  if (payload == null || payload == '') {
    checks.unmet(_localTitle, tr('The provider sent no data about its GPUs.'));
    return;
  }
  final Map<String, dynamic> json;
  final List<({List<Uint8List> chain, Uint8List report})> evidence;
  try {
    json =
        (payload is String ? jsonDecode(payload) : payload)
            as Map<String, dynamic>;
    evidence = [
      for (final e in ((json['evidence_list'] as List?) ?? const [])
          .take(_maxGpus)
          .cast<Map<String, dynamic>>())
        (
          chain: pemCertificates(
            latin1.decode(base64.decode(e['certificate'] as String)),
          ),
          report: base64.decode(e['evidence'] as String),
        ),
    ];
  } catch (_) {
    checks.unmet(_localTitle, tr('The GPU data has an unknown format.'));
    return;
  }
  if (evidence.isEmpty) {
    checks.unmet(_localTitle, tr('The provider sent no data about its GPUs.'));
    return;
  }
  if ('${json['nonce']}'.toLowerCase() != hex(nonce) ||
      evidence.any((e) => !_answers(e.report, nonce))) {
    checks.unmet(_localTitle, tr('The GPU report was made for another '
        'request.'));
    return;
  }

  checks.require(
    checks.guard(
      _localTitle,
      () =>
          evidence.every(
            (e) => verifyGpuReport(
              e.chain,
              e.report,
              env.anchors.nvidiaRootHash,
              checks.now,
            ),
          ) &&
          evidence.map((e) => hex(e.chain.first)).toSet().length ==
              evidence.length,
    ),
    _localTitle,
    tr('The signature does not lead to the pinned NVIDIA key, or one GPU '
        'is passed off as several.'),
    tr('Genuine GPUs: {0}. The report was made for this request.',
        [evidence.length]),
  );
  checks.hardware('NVIDIA CC');
  checks.skip(
    tr('The GPU is in this same server'),
    tr('The hardware does not vouch for this: the code inside the '
        'protected machine does.'),
  );

  if (env.turnedOff(CheckSource.nvidia) case final reason?) {
    checks.skip(_nrasTitle, reason);
    return;
  }
  try {
    final reply = await env.ask(
      CheckSource.nvidia,
      Uri.parse('$_nras/v3/attest/gpu'),
      // Only what NVIDIA needs, whatever else the provider put in.
      post: {
        'nonce': hex(nonce),
        'arch': json['arch'],
        'evidence_list': [
          for (final e in json['evidence_list'] as List)
            {'certificate': e['certificate'], 'evidence': e['evidence']},
        ],
      },
    );
    final keys = await env.ask(
      CheckSource.nvidia,
      Uri.parse('$_nras/.well-known/jwks.json'),
      keep: const Duration(hours: 1),
    );
    final ({bool ok, int gpus, String detail}) verdict;
    try {
      verdict = readNrasReply(
        jsonDecode(utf8.decode(reply.bytes)) as List,
        jsonDecode(utf8.decode(keys.bytes)) as Map<String, dynamic>,
        hex(nonce),
        checks.now,
      );
    } catch (_) {
      checks.unmet(_nrasTitle, tr('The signature under NVIDIA’s answer '
          'does not match.'));
      return;
    }
    checks.require(
      verdict.ok && verdict.gpus == evidence.length,
      _nrasTitle,
      tr('NVIDIA did not confirm the GPUs. {0}', [verdict.detail]),
      verdict.detail,
    );
  } on SourceUnavailable catch (e) {
    checks.unmet(_nrasTitle, e.message);
  }
}

/// The report starts with the request it answers (SPDM GET_MEASUREMENTS).
bool _answers(Uint8List report, List<int> nonce) =>
    report.length > 37 + _signatureLength &&
    report[0] == 0x11 &&
    report[1] == 0xe0 &&
    bytesEqual(report.sublist(4, 36), nonce);

bool verifyGpuReport(
  List<Uint8List> chain,
  Uint8List report,
  String rootHash,
  DateTime now,
) {
  final certificates = chain.map(Certificate.parse).toList();
  if (certificates.length < 2 || certificates.length > 6) return false;
  final root = certificates.last;
  if (hex(sha256(root.spki)) != rootHash || !root.issuedBy(root)) return false;
  for (var i = 0; i < certificates.length - 1; i++) {
    if (!certificates[i].issuedBy(certificates[i + 1])) return false;
  }
  final key = certificates.first.publicKey;
  final signed = report.length - _signatureLength;
  return certificates.every((c) => c.validAt(now)) &&
      key is EcKeyInfo &&
      key.curve == Curve.p384 &&
      verifyEcdsa(
        Curve.p384,
        key.point,
        report.sublist(0, signed),
        report.sublist(signed),
      );
}

/// NRAS answers `[["JWT", overall], {"GPU-0": jwt, …}]`; the overall token
/// lists the digests of the others. Throws if any token is not genuine.
({bool ok, int gpus, String detail}) readNrasReply(
  List<Object?> reply,
  Map<String, dynamic> jwks,
  String nonce,
  DateTime now,
) {
  final [head as List, tokens as Map] = reply;
  if (head.length != 2 || head.first != 'JWT') {
    throw const FormatException('reply');
  }
  final overall = _token(head.last as String, jwks, now);
  if ('${overall['eat_nonce']}'.toLowerCase() != nonce) {
    throw const FormatException('nonce');
  }
  final digests = overall['submods'] as Map<String, dynamic>;
  if (tokens.isEmpty || digests.length != tokens.length) {
    throw const FormatException('GPU count');
  }
  var ok = overall['x-nvidia-overall-att-result'] == true;
  final problems = <String>{};
  final about = <String>{};
  for (final MapEntry(key: name, value: jwt) in tokens.entries) {
    final [kind, [algorithm, digest]] = digests[name] as List;
    if (kind != 'DIGEST' ||
        algorithm != 'SHA-256' ||
        '$digest'.toLowerCase() !=
            hex(sha256(utf8.encode(jwt as String)))) {
      throw const FormatException('GPU token digest');
    }
    final gpu = _token(jwt, jwks, now);
    if (gpu['eat_nonce'] case final n? when '$n'.toLowerCase() != nonce) {
      throw const FormatException('GPU nonce');
    }
    if (gpu['secboot'] == false) problems.add(tr('secure boot is off'));
    if (gpu['dbgstat'] case final d? when d != 'disabled') {
      problems.add(tr('debugging is on'));
    }
    if (gpu['measres'] case final m? when m != 'success' && m != 'comparison-successful') {
      problems.add(tr('the firmware does not match the reference'));
    }
    about.add(
      [
        gpu['hwmodel'],
        if (gpu['x-nvidia-gpu-driver-version'] case final v?) tr('driver '
            '{0}', [v]),
        if (gpu['x-nvidia-gpu-vbios-version'] case final v?) 'VBIOS $v',
      ].nonNulls.join(', '),
    );
  }
  if (problems.isNotEmpty) ok = false;
  return (
    ok: ok,
    gpus: tokens.length,
    detail: [
      ...about.where((a) => a.isNotEmpty),
      ...problems,
    ].join('; '),
  );
}

Map<String, dynamic> _token(
  String jwt,
  Map<String, dynamic> jwks,
  DateTime now,
) {
  Uint8List part(String s) => base64Url.decode(base64Url.normalize(s));
  final [head, body, signature] = jwt.split('.');
  final header = jsonDecode(utf8.decode(part(head))) as Map;
  final key = (jwks['keys'] as List).cast<Map<String, dynamic>>().firstWhere(
    (k) => k['kid'] == header['kid'],
  );
  if (header['alg'] != 'ES384' || key['crv'] != 'P-384') {
    throw const FormatException('token algorithm');
  }
  if (!verifyEcdsa(
    Curve.p384,
    concat([
      [4],
      part(key['x'] as String),
      part(key['y'] as String),
    ]),
    ascii.encode('$head.$body'),
    part(signature),
  )) {
    throw const FormatException('token signature');
  }
  final claims = jsonDecode(utf8.decode(part(body))) as Map<String, dynamic>;
  final seconds = now.millisecondsSinceEpoch ~/ 1000;
  // Clocks of phones are not exact.
  const leeway = 120;
  if (claims['iss'] != _nras ||
      seconds > (claims['exp'] as int) + leeway ||
      seconds < (claims['nbf'] as int) - leeway) {
    throw const FormatException('token expired');
  }
  return claims;
}
