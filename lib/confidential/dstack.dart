/// dstack-style attestation reports (NEAR AI Cloud, Phala, RedPill).
library;

import 'dart:convert';
import 'dart:typed_data';

import '../l10n/l10n.dart';
import 'checks.dart';
import 'crypto.dart';
import 'dstack_snp.dart';
import 'gpu.dart';
import 'intel.dart';
import 'provenance.dart';
import 'session.dart';
import 'tdx.dart';

/// Reports carry event logs and one entry per backend.
const _maxReport = 8 * 1024 * 1024;

Future<Map<String, dynamic>> fetchDstackReport(
  Env env,
  Checks checks,
  String modelId,
  Uint8List nonce,
) async {
  final uri = Uri.parse('${env.provider.baseUrl}/attestation/report').replace(
    queryParameters: {
      'model': modelId,
      'nonce': hex(nonce),
      'signing_algo': 'ecdsa',
    },
  );
  return env.json(
    await env.fetch(uri, checks, withKey: true, maxBytes: _maxReport),
    checks,
  );
}

/// The first model backend in a report: gateways wrap them in
/// `model_attestations`, a model proxy answers with the attestation itself.
Map<String, dynamic>? modelAttestation(
  Map<String, dynamic> report,
  Checks checks,
) {
  final list = report['model_attestations'];
  if (list == null) {
    return report.containsKey('intel_quote') ||
            report.containsKey('dstack_attestation')
        ? report
        : null;
  }
  return checks.guard(tr('Reading the attestation'), () {
    final all = (list as List).cast<Map<String, dynamic>>();
    return all.isEmpty ? null : all.first;
  });
}

/// Verifies one attestation: hardware evidence, nonce and, when the attestation
/// names one, the signing address in report_data. [gpu] is false for machines
/// that only pass data on.
Future<void> checkDstackAttestation(
  Env env,
  Checks checks,
  Map<String, dynamic> a,
  Uint8List nonce, {
  List<int>? signingAddress,
  bool gpu = true,
}) async {
  if (a['request_nonce'] case final echoed?) {
    checks.require(
      '$echoed'.toLowerCase() == hex(nonce),
      tr('One-time number in the report'),
      tr('The report was made for another request.'),
    );
  }

  final Uint8List reportData;
  final TdxQuote? quote;
  final Uint8List? composeHash;
  final intel = a['intel_quote'];
  final other = a['dstack_attestation'];
  if (intel is String && intel.isNotEmpty) {
    quote = verifyTdxQuote(
      checks.guard(tr('Intel TDX quote'), () => hexOrBase64(intel)),
      env.anchors,
      checks,
    );
    await checkIntelPlatform(env, checks, quote);
    reportData = quote.reportData;
    composeHash = null;
  } else if (other is String && other.isNotEmpty) {
    quote = null;
    (:reportData, :composeHash) = await verifyDstackSnp(env, checks, other);
  } else {
    checks.fail(
      tr('Processor report'),
      tr('The attestation has neither an Intel TDX quote nor an AMD '
          'SEV-SNP report.'),
    );
  }

  checks.require(
    bytesEqual(reportData.sublist(32, 64), nonce),
    tr('Freshness: one-time number in the quote'),
    tr('The quote was not made for this request.'),
  );

  var address = signingAddress;
  if (a['signing_address'] case final String claimed when claimed.isNotEmpty) {
    final parsed = checks.guard(
      tr('Address of the signing key'),
      () => unhex(claimed.replaceFirst('0x', '')),
    );
    if (address != null && !bytesEqual(address, parsed)) {
      checks.fail(
        tr('Address of the signing key'),
        tr('The address in the report does not match the public key.'),
      );
    }
    address ??= parsed;
  }
  if (address != null) {
    final Uint8List expected;
    if (a['tls_cert_fingerprint'] case final String fingerprint) {
      expected = sha256(
        concat([
          address,
          checks.guard(tr('TLS fingerprint'), () => unhex(fingerprint)),
        ]),
      );
    } else {
      expected = Uint8List(32)
        ..setRange(0, address.length.clamp(0, 32), address);
    }
    checks.require(
      bytesEqual(reportData.sublist(0, 32), expected),
      tr('The signing key is bound to the quote (report_data)'),
      tr('The key is not the one the hardware vouched for.'),
    );
  }
  await _checkCode(env, checks, a, quote, composeHash);
  if (gpu) await checkGpu(env, checks, a['nvidia_payload'], nonce);
}

/// The application manifest, if the provider publishes it.
String? _manifest(Map<String, dynamic> a) {
  try {
    var info = (a['info'] as Map?)?['tcb_info'];
    if (info is String) info = jsonDecode(info);
    return (info as Map?)?['app_compose'] as String?;
  } catch (_) {
    return null;
  }
}

/// Which containers run: the hardware vouches for the hash of the manifest,
/// the manifest names the images by digest, and the registry may know who
/// built them.
Future<void> _checkCode(
  Env env,
  Checks checks,
  Map<String, dynamic> a,
  TdxQuote? quote,
  Uint8List? composeHash,
) async {
  final title = tr('The container list is bound to the processor report');
  final pinned = tr('Containers are pinned by hash');
  var hash = composeHash;
  if (quote != null) {
    // dstack puts `01 || SHA-256(app_compose)` into MRCONFIGID, or records
    // the hash as an event that is measured into RTMR3.
    if (quote.mrConfigId[0] == 1) hash = quote.mrConfigId.sublist(1, 33);
    try {
      final boot = replayRtmr3(a['event_log'], quote.rtmrs[3]);
      hash ??= boot['compose-hash'];
      if (boot['os-image-hash'] case final os?) {
        checks.skip(
          tr('dstack system image'),
          tr('Measured by the processor, the app has no reference value: '
              '{0}', [hex(os)]),
        );
      }
    } catch (_) {
      if (a['event_log'] != null) {
        checks.unmet(
          tr('Boot log (RTMR3)'),
          tr('Does not match the processor’s measurement.'),
        );
      }
    }
  }
  final manifest = _manifest(a);
  if (manifest == null || hash == null) {
    checks.unmet(
      title,
      hash == null
          ? tr('No data to check.')
          : tr('The provider did not show the list itself. Its hash: {0}',
              [hex(hash)]),
    );
  } else {
    checks.require(
      bytesEqual(hash, sha256(utf8.encode(manifest))),
      title,
      tr('This is not the list the machine was started with.'),
    );
    var images = const <String>[];
    try {
      final json = jsonDecode(manifest) as Map<String, dynamic>;
      images = composeImages('${json['docker_compose_file'] ?? ''}');
    } catch (_) {
      // Reported below as a list without images.
    }
    final refs = images.map(pinnedImage).toList();
    final loose = [
      for (final (i, image) in images.indexed)
        if (refs[i] == null) image,
    ];
    if (images.isEmpty) {
      checks.unmet(pinned, tr('The list has no images in it.'));
    } else if (loose.isNotEmpty) {
      checks.unmet(
        pinned,
        tr('These images can be replaced without a trace: {0}',
            [loose.join(', ')]),
      );
    } else {
      checks.pass(pinned, tr('Images: {0}.', [images.length]));
    }
    await checkProvenance(env, checks, refs.nonNulls);
  }
  checks.skip(
    tr('Model weights'),
    tr('The hardware vouches for the programs, not for which weights they '
        'loaded.'),
  );
}

const _runtimeEvent = 0x08000001;

/// Payloads of the events measured into RTMR3 before the workload started.
/// Throws unless the log leads exactly to [rtmr3].
Map<String, Uint8List> replayRtmr3(Object? log, Uint8List rtmr3) {
  final events =
      ((log is String ? jsonDecode(log) : log) as List)
          .cast<Map<String, dynamic>>()
          .where((e) => e['imr'] == 3);
  var register = Uint8List(48);
  final boot = <String, Uint8List>{};
  var ready = false;
  for (final event in events) {
    if (event['event_type'] != _runtimeEvent) {
      throw const FormatException('unexpected event');
    }
    final name = event['event'] as String;
    final payload = unhex(event['event_payload'] as String);
    final digest = sha384(
      concat([
        [0x01, 0x00, 0x00, 0x08],
        utf8.encode(':$name:'),
        payload,
      ]),
    );
    register = sha384(concat([register, digest]));
    ready = ready || name == 'system-ready';
    if (ready) continue;
    if (boot.containsKey(name) &&
        (name == 'compose-hash' || name == 'os-image-hash')) {
      throw const FormatException('duplicate event');
    }
    boot[name] = payload;
  }
  if (!bytesEqual(register, rtmr3)) throw const FormatException('RTMR3');
  return boot;
}
