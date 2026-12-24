/// Prem: the request is encrypted (X-Wing + XChaCha20-Poly1305) to a key that
/// Prem publishes over TLS, and the model's backend is attested separately.
/// Nothing in the protocol ties the two together, which the report says.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../core/contracts.dart';
import '../core/models.dart';
import '../l10n/l10n.dart';
import 'checks.dart';
import 'crypto.dart';
import 'intel.dart';
import 'session.dart';
import 'sev.dart';
import 'stream.dart';
import 'tdx.dart';

const _gateway = 'gateway.prem.io';
final _engineKey = Uri.parse('https://conf-engine.prem.io/publicKey');
const _amdCache = 'https://kcds.prem.io/vcek/v1';

const _maxReport = 4 * 1024 * 1024;
const _maxCollateral = 256 * 1024;

/// What the hardware signs: SHA-512 over the nonce and the postcard encoding
/// of the workload manifest. Servers matching the published SDK (0.6) have no
/// GPU count in the manifest; the newer open source code signs it too.
Uint8List premBinding(List<int> nonce, Map<String, dynamic> manifest) {
  List<int> varint(int value) {
    if (value < 0) throw const FormatException('negative');
    final out = <int>[];
    while (value >= 0x80) {
      out.add((value & 0x7f) | 0x80);
      value >>= 7;
    }
    return out..add(value);
  }

  List<int> text(Object? value) {
    final bytes = utf8.encode(value as String);
    return [...varint(bytes.length), ...bytes];
  }

  return sha512(
    concat([
      nonce,
      text(manifest['podvm_version']),
      if (manifest['init_data'] case final init?)
        varint((init as Map)['gpus'] as int),
      text(manifest['workload_id']),
    ]),
  );
}

/// An AMD processor generation and how it lays out TCB versions and chip ids.
enum _Amd {
  milan('Milan'),
  genoa('Genoa'),
  turin('Turin');

  const _Amd(this.name);
  final String name;
  bool get isTurin => this == turin;

  static _Amd of(int family, int model) => switch ((family, model)) {
    (0x19, <= 0x0f) => milan,
    (0x19, >= 0x10 && <= 0x1f || >= 0xa0 && <= 0xaf) => genoa,
    (0x1a, <= 0x11) => turin,
    _ => throw const FormatException('unknown processor'),
  };
}

/// Prem sends the SEV-SNP report as parsed fields. The signature covers the
/// original bytes, so they are put back in place; any mistake here or change
/// on the way makes the signature check fail.
Uint8List premSnpReport(Map<String, dynamic> r) {
  final out = Uint8List(1184);
  void le(int offset, Object? value, int length) {
    var v = value as int;
    for (var i = 0; i < length; i++) {
      out[offset + i] = v & 0xff;
      v >>= 8;
    }
  }

  void raw(int offset, Object? value, int length) {
    final bytes = (value as List).cast<int>();
    if (bytes.length != length || bytes.any((b) => b < 0 || b > 255)) {
      throw const FormatException('field length');
    }
    out.setAll(offset, bytes);
  }

  final version = r['version'] as int;
  final amd = _Amd.of(r['cpuid_fam_id'] as int, r['cpuid_mod_id'] as int);
  void tcb(int offset, Object? value) {
    final t = value as Map;
    raw(
      offset,
      amd.isTurin
          ? [
              t['fmc'] ?? 0,
              t['bootloader'],
              t['tee'],
              t['snp'],
              0,
              0,
              0,
              t['microcode'],
            ]
          : [t['bootloader'], t['tee'], 0, 0, 0, 0, t['snp'], t['microcode']],
      8,
    );
  }

  void firmware(int offset, Object? value) {
    final v = value as Map;
    raw(offset, [v['build'], v['minor'], v['major']], 3);
  }

  le(0x00, version, 4);
  le(0x04, r['guest_svn'], 4);
  le(0x08, r['policy'], 8);
  raw(0x10, r['family_id'], 16);
  raw(0x20, r['image_id'], 16);
  le(0x30, r['vmpl'], 4);
  le(0x34, r['sig_algo'], 4);
  tcb(0x38, r['current_tcb']);
  le(0x40, r['plat_info'], 8);
  le(0x48, r['key_info'], 4);
  raw(0x50, r['report_data'], 64);
  raw(0x90, r['measurement'], 48);
  raw(0xc0, r['host_data'], 32);
  raw(0xe0, r['id_key_digest'], 48);
  raw(0x110, r['author_key_digest'], 48);
  raw(0x140, r['report_id'], 32);
  raw(0x160, r['report_id_ma'], 32);
  tcb(0x180, r['reported_tcb']);
  le(0x188, r['cpuid_fam_id'], 1);
  le(0x189, r['cpuid_mod_id'], 1);
  le(0x18a, r['cpuid_step'], 1);
  raw(0x1a0, r['chip_id'], 64);
  tcb(0x1e0, r['committed_tcb']);
  firmware(0x1e8, r['current']);
  firmware(0x1ec, r['committed']);
  tcb(0x1f0, r['launch_tcb']);
  if (version >= 5) {
    le(0x1f8, r['launch_mit_vector'], 8);
    le(0x200, r['current_mit_vector'], 8);
  }
  final signature = r['signature'] as Map;
  raw(0x2a0, signature['r'], 72);
  raw(0x2a0 + 72, signature['s'], 72);
  return out;
}

/// Where Prem caches AMD's certificate for the processor in [report].
Uri premVcekUrl(Map<String, dynamic> report) {
  final amd = _Amd.of(
    report['cpuid_fam_id'] as int,
    report['cpuid_mod_id'] as int,
  );
  final chip = (report['chip_id'] as List).cast<int>();
  final tcb = report['reported_tcb'] as Map;
  String two(Object? v) => (v as int).toString().padLeft(2, '0');
  return Uri.parse(
    '$_amdCache/${amd.name}/${hex(amd.isTurin ? chip.sublist(0, 8) : chip)}',
  ).replace(
    queryParameters: {
      'blSPL': two(tcb['bootloader']),
      'teeSPL': two(tcb['tee']),
      'snpSPL': two(tcb['snp']),
      'ucodeSPL': two(tcb['microcode']),
      if (tcb['fmc'] != null) 'fmcSPL': two(tcb['fmc']),
    },
  );
}

class PremSession extends Session {
  PremSession._(super.report, this._id, this._key);

  /// Routes the request to the backend that was attested.
  final String _id;
  final Uint8List _key;

  @override
  bool get reusable => false;

  static Future<PremSession> attest(Env env, String modelId) async {
    final checks = env.checks(PrivacyMode.premE2ee, modelId);
    final base = Uri.parse(env.provider.baseUrl);
    if (base.host != _gateway) {
      checks.fail(
        tr('Server address'),
        tr('Prem mode works only with https://{0}/rvenc.', [_gateway]),
      );
    }

    final nonce = randomBytes(64);
    var id = '';
    final document = env.json(
      await env.fetch(
        base.replace(
          path: '/attestation/attest',
          queryParameters: {'model': modelId, 'nonce': hex(nonce)},
        ),
        checks,
        withKey: true,
        maxBytes: _maxReport,
        onHeaders: (headers) => id = headers['x-session-id'] ?? '',
      ),
      checks,
    );
    checks.require(
      RegExp(r'^[\x21-\x7e]{1,512}$').hasMatch(id),
      tr('Number of the checked session'),
      tr('The server did not send it: the request could have gone to an '
          'unchecked server.'),
    );

    final (cpu, expected) = checks.guard(tr('Reading the attestation'), () {
      final cpu = document['cpu'] as Map<String, dynamic>;
      if (cpu.length != 1) throw const FormatException('cpu');
      final manifest = document['manifest'] as Map<String, dynamic>;
      return (cpu.entries.single, premBinding(nonce, manifest));
    });
    final Uint8List reportData;
    switch (cpu.key) {
      case 'Tdx':
        final quote = verifyTdxQuote(
          checks.guard(
            tr('Intel TDX quote'),
            () => base64.decode(cpu.value as String),
          ),
          env.anchors,
          checks,
        );
        await checkIntelPlatform(env, checks, quote);
        reportData = quote.reportData;
      case 'Sev':
        reportData = await _verifySnp(env, checks, cpu.value);
      default:
        checks.fail(
          tr('Type of hardware'),
          tr('The app can check Intel TDX and AMD SEV-SNP, but the server '
              'of this model sent other evidence.'),
        );
    }
    checks.require(
      bytesEqual(reportData, expected),
      tr('Freshness and the server description are bound to the quote '
          '(report_data)'),
      tr('The quote was not made for this request.'),
    );

    final published = env.json(
      await env.fetch(
        _engineKey,
        checks,
        withKey: false,
        maxBytes: _maxCollateral,
      ),
      checks,
    );
    final key = checks.guard(tr('Encryption key'), () {
      final key = unhex(published['publicKey'] as String);
      if (key.length != xwingPublicKeyLength) {
        throw const FormatException('key length');
      }
      return key;
    });

    checks
      ..skip(
        tr('The encryption key belongs to the enclave'),
        tr('Prem does not prove this: the key comes separately, over TLS '
            'from {0}. If Prem swaps the key, the app will not notice.',
            [_engineKey.host]),
      )
      ..skip(tr('NVIDIA GPU attestation'), tr('Not checked on the device.'))
      ..skip(
        tr('Integrity of the stream'),
        tr('The parts of the reply are not numbered: the server can skip, '
            'reorder or repeat them unnoticed.'),
      )
      ..skip(tr('Open data'), tr('Prem sees the model name and the '
          'request size.'))
      ..enclaveKey(key);
    return PremSession._(checks.report(), id, key);
  }

  static Future<Uint8List> _verifySnp(
    Env env,
    Checks checks,
    Object? evidence,
  ) async {
    final (bytes, vcekUrl) = checks.guard(tr('Format of the AMD SEV-SNP '
        'report'), () {
      final report = (evidence as Map)['report'] as Map<String, dynamic>;
      return (premSnpReport(report), premVcekUrl(report));
    });
    Future<Uint8List> collateral(Uri uri) =>
        env.fetch(uri, checks, withKey: false, maxBytes: _maxCollateral);
    final product = '$_amdCache/${vcekUrl.pathSegments[2]}';
    final [vcek, chain, crl] = await Future.wait([
      collateral(vcekUrl),
      collateral(Uri.parse('$product/cert_chain')),
      collateral(Uri.parse('$product/crl')),
    ]);
    return verifySnpReport(
      report: bytes,
      vcekDer: vcek,
      chainPem: latin1.decode(chain),
      crlDer: crl,
      anchors: env.anchors,
      checks: checks,
      // Prem's guests ask for the report from VMPL 1; what runs at VMPL 0 is
      // part of the launch measurement.
      maxVmpl: 1,
    ).reportData;
  }

  @override
  Future<http.StreamedResponse> send(Env env, ChatCall call) async {
    final (:ciphertext, :secret) = await xwingEncapsulate(_key);
    final nonce = randomBytes(24);
    // v2 asks for a fresh nonce in every fragment of the reply.
    final sealed = await chachaSeal(
      secret,
      nonce,
      utf8.encode(jsonEncode({...call.json, 'encryptedFormat': 'v2'})),
    );
    final response = await env.inner.send(
      call.outgoing(
        utf8.encode(
          jsonEncode({
            'cipherText': hex(ciphertext),
            'encryptedInference': hex(sealed),
            'nonce': hex(nonce),
            'model': call.json['model'],
            'stream': true,
          }),
        ),
        {'accept': 'text/event-stream', 'X-Session-Id': _id},
      ),
    );
    return passError(response) ??
        rebody(
          response,
          decodeStream(response.stream, _PremDecoder(secret)),
          contentType: 'text/event-stream',
        );
  }
}

class _PremDecoder extends SseEventDecoder {
  _PremDecoder(this._secret);
  final Uint8List _secret;

  /// Set by a decrypted chunk. The outer `[DONE]` is not encrypted and proves
  /// nothing.
  var _finished = false;

  @override
  bool get namedEvents => true;

  @override
  Future<void> onData(String data, Emit emit) async {
    switch (event) {
      case 'error':
        throw ConfidentialException(_problem(data));
      case 'inferenceOutcome':
        final outcome = jsonDecode(data);
        if (outcome is Map && outcome['status'] == 'failed') {
          throw ConfidentialException(_problem(data));
        }
        return;
      case '' || 'message' || 'data' || 'done':
        break;
      default:
        return; // Heartbeats and the like; never shown.
    }
    if (data == '[DONE]') {
      if (!_finished) {
        throw ConfidentialException(tr('The reply was rejected: it '
            'was cut off'));
      }
      emit(sseData(data));
      done = true;
      return;
    }
    if (event == 'done' || data.isEmpty) return;
    if (!data.startsWith('{')) {
      // The old format repeats the nonce of the request, which would let
      // anyone on the path work out both texts.
      throw ConfidentialException(
        tr('The reply was rejected: the Prem server uses an old, unsafe '
            'encryption format'),
      );
    }
    final wrapped = jsonDecode(data) as Map<String, dynamic>;
    if (wrapped['error'] != null) throw ConfidentialException(_problem(data));
    final nonce = unhex(wrapped['nonce'] as String);
    if (nonce.length != 24) throw const FormatException('nonce');
    final chunk = jsonDecode(
      utf8.decode(
        await chachaOpen(_secret, nonce, unhex(wrapped['data'] as String)),
      ),
    ) as Map<String, dynamic>;
    for (final choice in chunk['choices'] as List? ?? const []) {
      if ((choice as Map)['finish_reason'] case final String reason
          when reason.isNotEmpty) {
        _finished = true;
      }
    }
    emit(sseData(jsonEncode(chunk)));
  }

  static String _problem(String data) {
    Object? text;
    try {
      final json = jsonDecode(data) as Map;
      final error = json['error'];
      text = error is Map ? error['message'] : error ?? json['message'];
    } catch (_) {
      // Shown without details.
    }
    if (text is! String || text.trim().isEmpty) {
      return tr('Prem ended the reply with an error');
    }
    final short = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return tr('Prem ended the reply with an error: {0}',
        [short.length > 200 ? short.substring(0, 200) : short]);
  }
}
