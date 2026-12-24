/// Tinfoil: v3 attestation document, then EHBP to the attested HPKE key.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../core/contracts.dart';
import '../core/models.dart';
import '../l10n/l10n.dart';
import 'crypto.dart';
import 'ehbp.dart';
import 'intel.dart';
import 'session.dart';
import 'sev.dart';
import 'stream.dart';
import 'tdx.dart';

const _maxDocument = 32 * 1024 * 1024;

const _base = 'https://tinfoil.sh';
const tinfoilFormat = '$_base/predicate/attestation/v3';
const tinfoilReportDataV1 = '$_base/report-data/v1';
const tinfoilCryptoMaterial = '$_base/crypto-material/v1';
const tinfoilTdx = '$_base/format/tdx-quote/v1';
const tinfoilSnp = '$_base/format/sev-snp-report/v1';
const tinfoilHpkeKey = '$_base/key/x25519-hpke/v1';
const _amdVcek = '$_base/collateral/amd-vcek/v1';
const _amdCrl = '$_base/collateral/amd-crl/v1';

class TinfoilSession extends Session {
  TinfoilSession._(super.report, this._hpkeKey);
  final Uint8List _hpkeKey;

  static Future<TinfoilSession> attest(Env env, String modelId) async {
    final checks = env.checks(PrivacyMode.tinfoilE2ee, modelId);
    final nonce = randomBytes(32);
    final uri = Uri.parse(env.provider.baseUrl).replace(
      path: '/.well-known/tinfoil-attestation',
      queryParameters: {'nonce': hex(nonce)},
    );
    final doc = env.json(
      await env.fetch(uri, checks, withKey: false, maxBytes: _maxDocument),
      checks,
    );

    final parse = tr('Reading the attestation document');
    final d = checks.guard(parse, () {
      final challenge = doc['challenge'] as Map;
      final cpu = doc['cpu_evidence'] as Map;
      final endorsed = cpu['endorsed'] as Map;
      return (
        format: doc['format'] as String,
        algorithm: challenge['report_data_algorithm'] as String,
        nonce: challenge['nonce'] as String,
        reportData: challenge['report_data'] as String,
        cpuFormat: cpu['format'] as String,
        report: base64.decode(cpu['report_base64'] as String),
        materialHash: endorsed['crypto_material_hash'] as String,
        deviceHash: endorsed['device_evidence_hash'] as String,
        material: base64.decode(doc['crypto_material'] as String),
        devices: base64.decode(doc['device_evidence'] as String),
      );
    });
    checks.require(
      d.format == tinfoilFormat && d.algorithm == tinfoilReportDataV1,
      tr('Version of the attestation document'),
      tr('Unsupported format.'),
    );
    checks.require(
      d.nonce == hex(nonce),
      tr('One-time number in the document'),
      tr('The document was made for another request.'),
    );

    final materialHash = sha256(d.material);
    final deviceHash = sha256(d.devices);
    final expected = concat([
      sha256(
        concat([utf8.encode(d.algorithm), nonce, materialHash, deviceHash]),
      ),
      Uint8List(32),
    ]);
    checks.require(
      hex(materialHash) == d.materialHash &&
          hex(deviceHash) == d.deviceHash &&
          hex(expected) == d.reportData,
      tr('Integrity of the keys and evidence in the document'),
      tr('The hashes do not match.'),
    );

    final Uint8List reportData;
    switch (d.cpuFormat) {
      case tinfoilTdx:
        final quote = verifyTdxQuote(d.report, env.anchors, checks);
        await checkIntelPlatform(env, checks, quote);
        reportData = quote.reportData;
      case tinfoilSnp:
        final collateral = checks.guard(tr('AMD certificates in the '
            'document'), () {
          Map<String, dynamic>? find(String format) {
            for (final e in doc['collateral'] as List) {
              if (e['format'] == format &&
                  e['role'] == 'endorsement' &&
                  (e['subjects'] as List).contains('cpu')) {
                return e['data'] as Map<String, dynamic>;
              }
            }
            return null;
          }

          final vcek = find(_amdVcek)!;
          final crl = find(_amdCrl);
          return (
            vcek: base64.decode(vcek['vcek_der_base64'] as String),
            chain: vcek['cert_chain_pem'] as String,
            crl: crl == null
                ? null
                : base64.decode(crl['crl_der_base64'] as String),
          );
        });
        reportData = verifySnpReport(
          report: d.report,
          vcekDer: collateral.vcek,
          chainPem: collateral.chain,
          crlDer: collateral.crl,
          anchors: env.anchors,
          checks: checks,
        ).reportData;
      default:
        checks.fail(tr('Type of hardware'), tr('Unknown format of the '
            'evidence.'));
    }
    checks.require(
      bytesEqual(reportData, expected),
      tr('The encryption key and freshness are bound to the quote '
          '(report_data)'),
      tr('The hardware did not vouch for these keys and this one-time number.'),
    );

    final keyTitle = tr('HPKE key from the attested document');
    final key = checks.guard(keyTitle, () {
      final material =
          jsonDecode(utf8.decode(d.material)) as Map<String, dynamic>;
      if (material['format'] != tinfoilCryptoMaterial) return null;
      final items = (material['items'] as List)
          .where((i) => i['id'] == 'hpke')
          .toList();
      if (items.length != 1 || items.single['format'] != tinfoilHpkeKey) {
        return null;
      }
      final bytes = unhex(items.single['data'] as String);
      return bytes.length == 32 ? bytes : null;
    });
    checks.require(key != null, keyTitle, tr('The document has no X25519 '
        'key.'));

    checks
      ..skip(
        tr('Origin of the code (Sigstore)'),
        tr('Not checked: there is no proof that the enclave runs the code '
            'Tinfoil published.'),
      )
      ..skip(tr('NVIDIA GPU attestation'), tr('Not checked.'))
      ..skip(
        tr('Request headers'),
        tr('Only the body is encrypted; the headers and the API key go '
            'over TLS.'),
      )
      ..enclaveKey(key!);
    return TinfoilSession._(checks.report(), key);
  }

  @override
  Future<http.StreamedResponse> send(Env env, ChatCall call) async {
    final sender = await HpkeSender.setup(
      _hpkeKey,
      utf8.encode('ehbp request'),
    );
    final exported = await sender.export(utf8.encode('ehbp response'), 32);
    final response = await env.inner.send(
      call.outgoing(await ehbpSealBody(sender, call.body), {
        'Ehbp-Encapsulated-Key': hex(sender.enc),
      }),
    );

    final nonce = response.headers['ehbp-response-nonce'];
    if (nonce == null) {
      final error = passError(response);
      if (error != null) return error;
      response.stream.listen(null).cancel().ignore();
      throw ConfidentialException(
        tr('The server replied without encryption: the reply was rejected'),
      );
    }
    if (nonce.length != 64 ||
        !isHex(nonce) ||
        (response.statusCode != 200 && response.statusCode < 400)) {
      response.stream.listen(null).cancel().ignore();
      throw ConfidentialException(tr('Invalid reply of the protected server'));
    }
    final (key, baseNonce) = await ehbpResponseKeys(
      exported,
      sender.enc,
      unhex(nonce),
    );
    var body = decodeStream(response.stream, EhbpDecoder(key, baseNonce));
    if (response.statusCode == 200) {
      body = decodeStream(body, _RequireDone());
      return rebody(response, body, contentType: 'text/event-stream');
    }
    return rebody(response, body, contentType: 'application/json');
  }
}

/// EHBP cannot tell a reply cut between frames from a complete one.
class _RequireDone extends SseEventDecoder {
  @override
  Future<void> onData(String data, Emit emit) async {
    emit(sseData(data));
    if (data == '[DONE]') done = true;
  }
}
