/// Who built a container image: GitHub's build provenance, signed through
/// Sigstore and stored next to the image in its registry.
library;

import 'dart:convert';

import '../core/models.dart';
import '../l10n/l10n.dart';
import 'checks.dart';
import 'crypto.dart';
import 'session.dart';
import 'x509.dart';

const _maxImages = 16;
const _bundleType = 'application/vnd.dev.sigstore.bundle.v0.3+json';
const _githubIssuer = 'https://token.actions.githubusercontent.com';

/// Sigstore's intermediate CA and transparency log key, from its trusted root.
const _fulcio =
    'MIICGjCCAaGgAwIBAgIUALnViVfnU0brJasmRkHrn/UnfaQwCgYIKoZIzj0EAwMwKjEVMBMG'
    'A1UEChMMc2lnc3RvcmUuZGV2MREwDwYDVQQDEwhzaWdzdG9yZTAeFw0yMjA0MTMyMDA2MTVa'
    'Fw0zMTEwMDUxMzU2NThaMDcxFTATBgNVBAoTDHNpZ3N0b3JlLmRldjEeMBwGA1UEAxMVc2ln'
    'c3RvcmUtaW50ZXJtZWRpYXRlMHYwEAYHKoZIzj0CAQYFK4EEACIDYgAE8RVS/ysH+NOvuDZy'
    'PIZtilgUF9NlarYpAd9HP1vBBH1U5CV77LSS7s0ZiH4nE7Hv7ptS6LvvR/STk798LVgMzLlJ'
    '4HeIfF3tHSaexLcYpSASr1kS0N/RgBJz/9jWCiXno3sweTAOBgNVHQ8BAf8EBAMCAQYwEwYD'
    'VR0lBAwwCgYIKwYBBQUHAwMwEgYDVR0TAQH/BAgwBgEB/wIBADAdBgNVHQ4EFgQU39Ppz1Yk'
    'EZb5qNjpKFWixi4YZD8wHwYDVR0jBBgwFoAUWMAeX5FFpWapesyQoZMi0CrFxfowCgYIKoZI'
    'zj0EAwMDZwAwZAIwPCsQK4DYiZYDPIaDi5HFKnfxXx6ASSVmERfsynYBiX2X6SJRnZU84/9D'
    'ZdnFvvxmAjBOt6QpBlc4J/0DxvkTCqpclvziL6BCCPnjdlIB3Pu3BxsPmygUY7Ii2zbdCdli'
    'iow=';
const _rekorKey =
    '04d86d98fb6b5a6dd4d5e41706881231d1af5f005c2b9016e62d21ad92ce0bdea5fac986'
    '34cee7c19e10bc52bfe2cb9e468563fff40fdb6362e10b7d0cf7e458b7';
const _rekorId =
    'c0d23d6ad406973f9559f3ba2d1ca01f84147d8ffc5b8445c224f98b9591801d';

typedef ImageRef = ({String host, String name, String digest});

/// Images named by a compose file, in order and without repeats.
List<String> composeImages(String compose) => {
  for (final m in RegExp(
    r'''^[ \t]*(?:-[ \t]+)?["']?image["']?[ \t]*:[ \t]*["']?([^\s"'#]+)''',
    multiLine: true,
  ).allMatches(compose))
    m[1]!,
}.toList();

/// Null unless the image is fixed by its digest.
ImageRef? pinnedImage(String image) {
  final m = RegExp(
    r'^([a-z0-9][a-z0-9._/:-]*?)(?::[\w][\w.-]*)?@sha256:([0-9a-f]{64})$',
  ).firstMatch(image);
  if (m == null) return null;
  var name = m[1]!;
  var host = 'docker.io';
  final first = name.split('/').first;
  if (name.contains('/') &&
      (first.contains('.') || first.contains(':') || first == 'localhost')) {
    host = first;
    name = name.substring(first.length + 1);
  }
  if (host == 'docker.io' && !name.contains('/')) name = 'library/$name';
  return (host: host, name: name, digest: 'sha256:${m[2]}');
}

/// Lists what is known about every image. Many images are simply not signed,
/// so a missing signature is reported but never refused.
Future<void> checkProvenance(
  Env env,
  Checks checks,
  Iterable<ImageRef> images,
) async {
  final title = tr('Who built the containers');
  if (images.isEmpty) return;
  if (env.turnedOff(CheckSource.registries) case final reason?) {
    checks.skip(title, reason);
    return;
  }
  final results = await Future.wait([
    for (final image in images.take(_maxImages))
      () async {
        try {
          return (image, await _provenance(env, image), null);
        } on SourceUnavailable catch (e) {
          return (image, null, e.message);
        }
      }(),
  ]);
  for (final (image, origin, problem) in results) {
    final name = tr('Build of {0}', [image.name]);
    if (origin != null) {
      checks.pass(name, origin);
    } else {
      checks.skip(
        name,
        problem ?? tr('There is no build signature that can be checked: '
            'who built the image is unknown.'),
      );
    }
  }
  if (images.length > _maxImages) {
    checks.skip(title, tr('Only the first {0} were checked.', [_maxImages]));
  }
}

Future<String?> _provenance(Env env, ImageRef image) async {
  final id = '${image.host}/${image.name}@${image.digest}';
  if (env.cache.images.containsKey(id)) return env.cache.images[id];
  final (api, auth) = switch (image.host) {
    'docker.io' => (
      'https://registry-1.docker.io',
      'https://auth.docker.io/token?service=registry.docker.io',
    ),
    'ghcr.io' => ('https://ghcr.io', 'https://ghcr.io/token?service=ghcr.io'),
    _ => throw SourceUnavailable(
      tr('The app asks only Docker Hub and GHCR.'),
    ),
  };
  Future<Map<String, dynamic>> get(
    String url, [
    Map<String, String> headers = const {},
  ]) async {
    final reply = await env.ask(
      CheckSource.registries,
      Uri.parse(url),
      headers: headers,
      redirects: 2,
    );
    try {
      return jsonDecode(utf8.decode(reply.bytes)) as Map<String, dynamic>;
    } catch (_) {
      throw SourceUnavailable(tr('The image registry sent an answer '
          'that makes no sense.'));
    }
  }

  final token = (await get(
    '$auth&scope=repository:${image.name}:pull',
  ))['token'];
  final headers = {
    'authorization': 'Bearer $token',
    'accept':
        'application/vnd.oci.image.index.v1+json, '
        'application/vnd.oci.image.manifest.v1+json',
  };
  final repository = '$api/v2/${image.name}';
  Map<String, dynamic> index;
  try {
    index = await get('$repository/referrers/${image.digest}', headers);
  } on SourceUnavailable catch (e) {
    if (e.status != 404) rethrow;
    // GHCR has no referrers API; the standard keeps the same list in a tag.
    try {
      final tag = image.digest.replaceFirst(':', '-');
      index = await get('$repository/manifests/$tag', headers);
    } on SourceUnavailable catch (e) {
      if (e.status != 404) rethrow;
      index = const {};
    }
  }
  String? found;
  for (final entry in ((index['manifests'] as List?) ?? const []).take(10)) {
    try {
      final about = (entry as Map)['annotations'];
      if (about is Map &&
          !'${about['dev.sigstore.bundle.predicateType'] ?? 'slsa.dev/provenance'}'
              .contains('slsa.dev/provenance')) {
        continue;
      }
      final manifest = await get(
        '$repository/manifests/${entry['digest']}',
        headers,
      );
      final layer = (manifest['layers'] as List).single as Map;
      if (layer['mediaType'] != _bundleType) continue;
      final bundle = await get(
        '$repository/blobs/${layer['digest']}',
        headers,
      );
      found = verifyProvenance(bundle, image.digest);
      if (found != null) break;
    } on SourceUnavailable {
      rethrow;
    } catch (_) {
      // Anyone who may push can attach things; only a genuine one counts.
      continue;
    }
  }
  env.cache.images[id] = found;
  return found;
}

/// What a genuine bundle says about the image [digest]; null if it is not
/// about this image or is not a GitHub build. Throws if it is not genuine.
String? verifyProvenance(Map<String, dynamic> bundle, String digest) {
  final material = bundle['verificationMaterial'] as Map<String, dynamic>;
  final envelope = bundle['dsseEnvelope'] as Map<String, dynamic>;
  final payload = base64.decode(envelope['payload'] as String);
  final type = envelope['payloadType'] as String;
  final signature =
      ((envelope['signatures'] as List).single as Map)['sig'] as String;
  final der = base64.decode(
    (material['certificate'] as Map)['rawBytes'] as String,
  );
  final leaf = Certificate.parse(der);
  final key = leaf.publicKey;

  Never bad(String what) => throw FormatException('provenance: $what');
  if (!leaf.issuedBy(Certificate.parse(base64.decode(_fulcio)))) bad('issuer');
  if (key is! EcKeyInfo ||
      !verifyEcdsaDer(
        key,
        concat([
          utf8.encode('DSSEv1 ${type.length} $type ${payload.length} '),
          payload,
        ]),
        base64.decode(signature),
      )) {
    bad('signature');
  }

  // The certificate lives ten minutes; the log proves when it was used.
  final entry = (material['tlogEntries'] as List).single as Map;
  final logged = entry['canonicalizedBody'] as String;
  final time = int.parse('${entry['integratedTime']}');
  final promise = (entry['inclusionPromise'] as Map)['signedEntryTimestamp'];
  if (!verifyEcdsaDer(
    EcKeyInfo(Curve.p256, unhex(_rekorKey)),
    utf8.encode(
      jsonEncode({
        'body': logged,
        'integratedTime': time,
        'logID': _rekorId,
        'logIndex': int.parse('${entry['logIndex']}'),
      }),
    ),
    base64.decode(promise as String),
  )) {
    bad('log');
  }
  if (!leaf.validAt(
    DateTime.fromMillisecondsSinceEpoch(time * 1000, isUtc: true),
  )) {
    bad('time');
  }
  final body = jsonDecode(utf8.decode(base64.decode(logged))) as Map;
  final spec = body['spec'] as Map;
  final logEntry = (spec['signatures'] as List).single as Map;
  if (body['kind'] != 'dsse' ||
      (spec['payloadHash'] as Map)['value'] != hex(sha256(payload)) ||
      logEntry['signature'] != signature ||
      !bytesEqual(
        pemCertificates(
          utf8.decode(base64.decode(logEntry['verifier'] as String)),
        ).single,
        der,
      )) {
    bad('log entry');
  }

  final statement = jsonDecode(utf8.decode(payload)) as Map<String, dynamic>;
  final about = (statement['subject'] as List).any(
    (s) => 'sha256:${((s as Map)['digest'] as Map)['sha256']}' == digest,
  );
  // Fulcio's own words, not the statement's: the builder could write anything.
  String? claim(int n) {
    final raw = leaf.extensions['1.3.6.1.4.1.57264.1.$n'];
    return raw == null ? null : utf8.decode(Der.parse(raw).value);
  }

  final repository = claim(12);
  final commit = claim(13);
  if (!about ||
      claim(8) != _githubIssuer ||
      repository == null ||
      commit == null ||
      !'${statement['predicateType']}'.startsWith(
        'https://slsa.dev/provenance/',
      )) {
    return null;
  }
  return tr('GitHub Actions of {0}, commit {1}. The Sigstore signature is '
      'valid.',
      [repository, commit.length > 10 ? commit.substring(0, 10) : commit]);
}
