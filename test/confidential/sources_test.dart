// Checks that need third parties, against real evidence from Intel, AMD,
// NVIDIA and Sigstore. See fixtures/README.md.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pointycastle/api.dart';
import 'package:pointycastle/digests/sha384.dart';
import 'package:pointycastle/ecc/api.dart';
import 'package:pointycastle/random/fortuna_random.dart';
import 'package:pointycastle/signers/ecdsa_signer.dart';
import 'package:tabou/confidential/anchors.dart';
import 'package:tabou/confidential/checks.dart';
import 'package:tabou/confidential/crypto.dart';
import 'package:tabou/confidential/dstack.dart';
import 'package:tabou/confidential/dstack_snp.dart';
import 'package:tabou/confidential/gateway.dart';
import 'package:tabou/confidential/gpu.dart';
import 'package:tabou/confidential/intel.dart';
import 'package:tabou/confidential/provenance.dart';
import 'package:tabou/confidential/session.dart';
import 'package:tabou/confidential/sev.dart';
import 'package:tabou/confidential/tdx.dart';
import 'package:tabou/confidential/x509.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';

import 'support.dart';

const _dir = 'test/confidential/fixtures';
Uint8List _bytes(String name) => File('$_dir/$name').readAsBytesSync();
String _text(String name) => File('$_dir/$name').readAsStringSync();

const _provider = ProviderConfig(
  id: 'p',
  name: 'p',
  kind: ApiKind.openai,
  baseUrl: 'https://provider.example/v1',
  apiKey: 'sk-secret',
  privacy: PrivacyMode.teeAttested,
);

Env _env(
  Future<http.Response> Function(http.Request) answer, {
  VerifyPolicy policy = const VerifyPolicy(),
  DateTime? now,
}) => Env(
  _provider,
  MockClient(answer),
  TrustAnchors.production(),
  () => now ?? DateTime.utc(2026, 12, 10),
  policy: policy,
);

Future<http.Response> _offline(http.Request _) async => http.Response('', 503);

Checks _checks(DateTime now, {bool strict = false}) =>
    Checks(PrivacyMode.teeAttested, 'm', now, strict: strict);

CheckStatus? _status(Checks checks, String title) => checks
    .report()
    .checks
    .where((c) => c.title.startsWith(title))
    .firstOrNull
    ?.status;

String _detail(Checks checks, String title) =>
    checks.report().checks.firstWhere((c) => c.title.startsWith(title)).detail;

Matcher _refused([String? text]) => throwsA(
  isA<ConfidentialException>().having(
    (e) => e.message,
    'message',
    contains(text ?? ''),
  ),
);

/// The one entry NRAS and this test need: a P-384 key that signs tokens.
class _Signer {
  _Signer() {
    d = bigFromBytes(randomBytes(47)) + BigInt.one;
  }
  late final BigInt d;
  late final Uint8List point = (domainOf(Curve.p384).G * d)!.getEncoded(false);

  static String _b64(List<int> b) => base64Url.encode(b).replaceAll('=', '');

  Map<String, dynamic> get jwks => {
    'keys': [
      {
        'kid': 'k',
        'kty': 'EC',
        'crv': 'P-384',
        'x': _b64(point.sublist(1, 49)),
        'y': _b64(point.sublist(49)),
      },
    ],
  };

  String token(Map<String, Object?> claims) {
    final text = [
      {'alg': 'ES384', 'kid': 'k'},
      {
        'iss': 'https://nras.attestation.nvidia.com',
        'exp': DateTime.utc(2026, 12, 11).millisecondsSinceEpoch ~/ 1000,
        'nbf': DateTime.utc(2026, 11, 30).millisecondsSinceEpoch ~/ 1000,
        ...claims,
      },
    ].map((p) => _b64(utf8.encode(jsonEncode(p)))).join('.');
    final signer = ECDSASigner(SHA384Digest())
      ..init(
        true,
        ParametersWithRandom(
          PrivateKeyParameter<ECPrivateKey>(
            ECPrivateKey(d, domainOf(Curve.p384)),
          ),
          FortunaRandom()..seed(KeyParameter(randomBytes(32))),
        ),
      );
    final s = signer.generateSignature(ascii.encode(text)) as ECSignature;
    return '$text.${_b64([...bigToBytes(s.r, 48), ...bigToBytes(s.s, 48)])}';
  }

  /// A full answer for one GPU.
  List<Object?> reply(
    String nonce, {
    bool result = true,
    Map<String, Object?> gpu = const {},
  }) {
    final detail = token({
      'eat_nonce': nonce,
      'hwmodel': 'GH100',
      'secboot': true,
      'dbgstat': 'disabled',
      'measres': 'success',
      ...gpu,
    });
    return [
      [
        'JWT',
        token({
          'eat_nonce': nonce,
          'x-nvidia-overall-att-result': result,
          'submods': {
            'GPU-0': [
              'DIGEST',
              ['SHA-256', hex(sha256(utf8.encode(detail)))],
            ],
          },
        }),
      ],
      {'GPU-0': detail},
    ];
  }
}

void main() {
  final anchors = TrustAnchors.production();

  group('Intel collateral', () {
    final now = DateTime.utc(2025, 7, 1);
    final c = jsonDecode(_text('tdx_dstack_collateral.json')) as Map;
    TdxQuote quote() =>
        verifyTdxQuote(_bytes('tdx_dstack_quote.bin'), anchors, _checks(now));
    SignedDocument tcb() => (
      text: c['tcb_info'] as String,
      signature: c['tcb_info_signature'] as String,
      chain: c['tcb_info_issuer_chain'] as String,
    );
    SignedDocument qe() => (
      text: c['qe_identity'] as String,
      signature: c['qe_identity_signature'] as String,
      chain: c['qe_identity_issuer_chain'] as String,
    );
    final pckCrl = unhex(c['pck_crl'] as String);
    final rootCrl = unhex(c['root_ca_crl'] as String);

    test('an up-to-date platform passes even the strict mode', () {
      final checks = _checks(now, strict: true);
      final q = quote();
      checkTcbInfo(checks, anchors, q, tcb());
      checkQeIdentity(checks, anchors, q, qe());
      checkIntelRevocation(checks, q, pckCrl, rootCrl);
      expect(
        checks.report().checks.map((c) => c.status),
        List.filled(3, CheckStatus.passed),
      );
    });

    test('the service is asked for this platform and nothing else', () async {
      final asked = <http.Request>[];
      http.Response signed(String field, SignedDocument d, String header) =>
          http.Response(
            '{"$field":${d.text},"signature":"${d.signature}"}',
            200,
            headers: {header: Uri.encodeComponent(d.chain)},
          );
      final env = _env((r) async {
        asked.add(r);
        return switch (r.url.pathSegments.last) {
          'tcb' => signed('tcbInfo', tcb(), 'tcb-info-issuer-chain'),
          'identity' => signed(
            'enclaveIdentity',
            qe(),
            'sgx-enclave-identity-issuer-chain',
          ),
          'pckcrl' => http.Response.bytes(pckCrl, 200),
          _ => http.Response.bytes(rootCrl, 200),
        };
      }, now: now);
      for (var i = 0; i < 2; i++) {
        final checks = _checks(now, strict: true);
        await checkIntelPlatform(env, checks, quote());
        expect(checks.report().checks, hasLength(3));
      }
      expect(asked, hasLength(4), reason: 'kept in memory');
      expect(asked.first.url.query, 'fmspc=b0c06f000000');
      for (final r in asked) {
        expect('${r.url} ${r.headers}', isNot(contains('sk-secret')));
      }
    });

    test('changed or expired data proves nothing', () {
      final d = tcb();
      final forged = (
        text: d.text.replaceFirst('OutOfDate', 'UpToDate '),
        signature: d.signature,
        chain: d.chain,
      );
      final q = quote();
      final normal = _checks(now);
      checkTcbInfo(normal, anchors, q, forged);
      expect(_status(normal, 'Прошивка платформы'), CheckStatus.skipped);
      expect(
        () => checkTcbInfo(_checks(now, strict: true), anchors, q, forged),
        _refused('Подпись Intel'),
      );
      final late = DateTime.utc(2026, 1, 1);
      expect(
        () => checkTcbInfo(_checks(late, strict: true), anchors, q, d),
        _refused('просрочены'),
      );
      expect(
        () => checkIntelRevocation(
          _checks(late, strict: true),
          q,
          pckCrl,
          rootCrl,
        ),
        _refused('просрочен'),
      );
      expect(
        () => checkIntelRevocation(
          _checks(now, strict: true),
          q,
          Uint8List.fromList(pckCrl)..[200] ^= 1,
          rootCrl,
        ),
        _refused('Подпись Intel'),
      );
    });

    test('outdated firmware is a warning, refused only when strict', () {
      final good = quote();
      final old = TdxQuote(
        reportData: good.reportData,
        mrTd: good.mrTd,
        mrConfigId: good.mrConfigId,
        rtmrs: good.rtmrs,
        teeTcbSvn: Uint8List(16),
        mrSignerSeam: good.mrSignerSeam,
        seamAttributes: good.seamAttributes,
        qeReport: good.qeReport,
        pck: good.pck,
        pckCa: good.pckCa,
        root: good.root,
      );
      final checks = _checks(now);
      checkTcbInfo(checks, anchors, old, tcb());
      expect(_status(checks, 'Прошивка платформы'), CheckStatus.skipped);
      expect(
        () => checkTcbInfo(_checks(now, strict: true), anchors, old, tcb()),
        _refused(),
      );
    });
  });

  group('dstack on AMD SEV-SNP, real Turin evidence', () {
    final now = DateTime.utc(2026, 12, 10);
    final encoded = hex(_bytes('dstack_snp_turin.bin'));
    final vcek = pemCertificates(_text('dstack_snp_turin_vcek.pem')).single;
    Future<http.Response> amd(http.Request r) async =>
        r.url.path.endsWith('/crl')
        ? http.Response('', 503)
        : http.Response.bytes(vcek, 200);

    test('verifies with the certificate AMD publishes', () async {
      final asked = <Uri>[];
      final checks = _checks(now);
      final result = await verifyDstackSnp(
        _env((r) {
          asked.add(r.url);
          return amd(r);
        }),
        checks,
        encoded,
        requireKms: false,
      );
      expect(result.composeHash, hasLength(32));
      expect(asked.first.host, 'kdsintf.amd.com');
      expect(asked.first.path, matches(r'^/vcek/v1/Turin/[0-9a-f]{16}$'));
      expect(asked.first.queryParameters, {
        'blSPL': '03',
        'teeSPL': '03',
        'snpSPL': '08',
        'ucodeSPL': '118',
        'fmcSPL': '01',
      });
      expect(_status(checks, 'Прошивка платформы AMD'), CheckStatus.passed);
      expect(checks.report().hardware, 'AMD SEV-SNP');
    });

    test('a machine without the key service is refused', () => expectLater(
      verifyDstackSnp(_env(amd), _checks(now), encoded),
      _refused('служб'),
    ));

    test('changed evidence is refused', () async {
      final evidence = decodeDstackSnp(encoded);
      final raw = _bytes('dstack_snp_turin.bin');
      int at(List<int> part) {
        for (var i = 0; ; i++) {
          if (bytesEqual(raw.sublist(i, i + part.length), part)) return i;
        }
      }

      final places = {
        'report': at(evidence.report.sublist(0, 64)) + 0x50,
        'signature': at(evidence.report.sublist(0x2a0, 0x2e0)),
        'launch document': at(utf8.encode('"version"')) + 1,
      };
      for (final MapEntry(key: name, value: offset) in places.entries) {
        final bad = Uint8List.fromList(raw)..[offset] ^= 1;
        await expectLater(
          verifyDstackSnp(
            _env(amd),
            _checks(now),
            hex(bad),
            requireKms: false,
          ),
          _refused(),
          reason: name,
        );
      }
      for (final length in [0, 1, 2, 100, raw.length - 1]) {
        await expectLater(
          verifyDstackSnp(
            _env(amd),
            _checks(now),
            hex(raw.sublist(0, length)),
            requireKms: false,
          ),
          _refused(),
          reason: 'cut to $length',
        );
      }
    });

    test('MessagePack with certificates inside needs no request', () async {
      final e = decodeDstackSnp(encoded);
      List<int> bin(List<int> b) => [0xc5, b.length >> 8, b.length & 255, ...b];
      List<int> str(String s) {
        final b = utf8.encode(s);
        return [0xda, b.length >> 8, b.length & 255, ...b];
      }

      List<int> map(Map<String, List<int>> m) => [
        0x80 | m.length,
        for (final x in m.entries) ...[...str(x.key), ...x.value],
      ];
      final ask = pemCertificates(AmdProduct.turin.chain).first;
      final packed = map({
        'version': [1],
        'platform': map({
          'kind': str('sev-snp'),
          'data': map({
            'report': bin(e.report),
            'cert_chain': [0x92, ...bin(ask), ...bin(vcek)],
            'mr_config': str(e.mrConfig),
          }),
        }),
        'stack': map({
          'kind': str('dstack'),
          'data': map({'report_data': bin(e.reportData)}),
        }),
      });
      final checks = _checks(now, strict: true);
      await verifyDstackSnp(
        _env(
          (_) => fail('asked'),
          policy: const VerifyPolicy(
            strict: true,
            disabled: {CheckSource.amd},
          ),
        ),
        checks,
        hex(packed),
        requireKms: false,
      );
      expect(_detail(checks, 'Отзыв сертификатов AMD'), contains('выключены'));
    });

    test('no certificate, no trust', () async {
      await expectLater(
        verifyDstackSnp(_env(_offline), _checks(now), encoded),
        _refused('VCEK'),
      );
      await expectLater(
        verifyDstackSnp(
          _env(
            (_) => fail('asked'),
            policy: const VerifyPolicy(disabled: {CheckSource.amd}),
          ),
          _checks(now),
          encoded,
        ),
        _refused('выключены'),
      );
    });
  });

  group('NVIDIA GPUs, real Hopper evidence', () {
    final now = DateTime.utc(2026, 12, 10);
    final report = unhex(_text('nvidia_report.hex').trim());
    final nonce = report.sublist(4, 36);
    String payload([Uint8List? r]) => jsonEncode({
      'nonce': hex(nonce),
      'arch': 'HOPPER',
      'evidence_list': [
        {
          'arch': 'HOPPER',
          'certificate': base64.encode(utf8.encode(_text('nvidia_chain.pem'))),
          'evidence': base64.encode(r ?? report),
        },
      ],
    });
    const offline = VerifyPolicy(disabled: {CheckSource.nvidia});

    test('the signature leads to the pinned NVIDIA root', () async {
      final checks = _checks(now);
      await checkGpu(
        _env((_) => fail('asked'), policy: offline),
        checks,
        payload(),
        nonce,
      );
      expect(_status(checks, 'Подпись видеокарт'), CheckStatus.passed);
      expect(_status(checks, 'Прошивка видеокарт'), CheckStatus.skipped);
    });

    test('a changed report is refused in every mode', () => expectLater(
      checkGpu(
        _env(_offline, policy: offline),
        _checks(now),
        payload(Uint8List.fromList(report)..[100] ^= 1),
        nonce,
      ),
      _refused('Подпись видеокарт'),
    ));

    test('a missing or old report is refused when strict', () async {
      final other = randomBytes(32);
      for (final (p, n) in [
        (null, nonce),
        ('{}', nonce),
        ('[', nonce),
        (payload(), other),
      ]) {
        final checks = _checks(now);
        await checkGpu(_env(_offline), checks, p, n);
        expect(_status(checks, 'Подпись видеокарт'), CheckStatus.skipped);
        await expectLater(
          checkGpu(_env(_offline), _checks(now, strict: true), p, n),
          _refused(),
        );
      }
    });

    test('NVIDIA confirms or refuses the firmware', () async {
      final signer = _Signer();
      Future<Checks> run(List<Object?> reply, {bool strict = true}) async {
        final checks = _checks(now, strict: strict);
        await checkGpu(
          _env((r) async {
            expect('${r.headers} ${r.body}', isNot(contains('sk-secret')));
            return http.Response(
              jsonEncode(r.method == 'POST' ? reply : signer.jwks),
              200,
            );
          }),
          checks,
          payload(),
          nonce,
        );
        return checks;
      }

      final ok = await run(signer.reply(hex(nonce)));
      expect(_status(ok, 'Прошивка видеокарт'), CheckStatus.passed);
      expect(_detail(ok, 'Прошивка видеокарт'), contains('GH100'));
      for (final bad in [
        signer.reply(hex(nonce), result: false),
        signer.reply(hex(nonce), gpu: {'dbgstat': 'enabled'}),
      ]) {
        await expectLater(run(bad, strict: false), _refused('NVIDIA'));
      }
      // Not signed by NVIDIA's key, or an answer to something else.
      for (final fake in [
        _Signer().reply(hex(nonce)),
        signer.reply(hex(randomBytes(32))),
      ]) {
        await expectLater(run(fake), _refused('Подпись под ответом'));
        final checks = await run(fake, strict: false);
        expect(_status(checks, 'Прошивка видеокарт'), CheckStatus.skipped);
      }
    });
  });

  group('containers', () {
    test('images of a compose file', () {
      const digest =
          'da494a7dc83f9e686d1f0d5b3d4fdf493d58e4a9bc8d7a442c74d3635c273a90';
      final images = composeImages('''
services:
  a:
    image: nearaidev/vllm-proxy-rs@sha256:$digest # proxy
  b:
    image: "ghcr.io/x/y:v1@sha256:$digest"
  c: 
    image: redis:7
  d:
    image: \${IMAGE}
''');
      expect(images, hasLength(4));
      expect(images.map((i) => pinnedImage(i)?.host), [
        'docker.io',
        'ghcr.io',
        null,
        null,
      ]);
      expect(pinnedImage(images[1])!.name, 'x/y');
      expect(pinnedImage('redis@sha256:$digest')!.name, 'library/redis');
    });

    test('real Sigstore provenance of a NEAR image', () {
      const digest =
          'sha256:'
          'da494a7dc83f9e686d1f0d5b3d4fdf493d58e4a9bc8d7a442c74d3635c273a90';
      Map<String, dynamic> bundle() =>
          jsonDecode(_text('sigstore_provenance.json')) as Map<String, dynamic>;
      expect(
        verifyProvenance(bundle(), digest),
        contains('https://github.com/nearai/inference-proxy, коммит 90369069c1'),
      );
      expect(verifyProvenance(bundle(), 'sha256:${'0' * 64}'), isNull);

      final payload = bundle();
      final envelope = payload['dsseEnvelope'] as Map;
      envelope['payload'] = base64.encode(
        base64.decode(envelope['payload'] as String)..[30] ^= 1,
      );
      expect(() => verifyProvenance(payload, digest), throwsFormatException);

      final log = bundle();
      ((log['verificationMaterial'] as Map)['tlogEntries'] as List)
              .single['integratedTime'] =
          '1797610985';
      expect(() => verifyProvenance(log, digest), throwsFormatException);
    });

    test('RTMR3 replay', () {
      Map<String, Object?> event(String name, String payload) => {
        'imr': 3,
        'event_type': 0x08000001,
        'digest': '',
        'event': name,
        'event_payload': payload,
      };
      final log = [
        {'imr': 0, 'event_type': 1, 'event': '', 'event_payload': ''},
        event('compose-hash', 'aa' * 32),
        event('system-ready', ''),
        event('compose-hash', 'bb' * 32),
      ];
      var register = Uint8List(48);
      for (final e in log.skip(1)) {
        register = sha384([
          ...register,
          ...sha384([
            1, 0, 0, 8, //
            ...utf8.encode(':${e['event']}:'),
            ...unhex(e['event_payload']! as String),
          ]),
        ]);
      }
      expect(
        hex(replayRtmr3(jsonEncode(log), register)['compose-hash']!),
        'aa' * 32,
      );
      expect(
        () => replayRtmr3(log, Uint8List.fromList(register)..[0] ^= 1),
        throwsFormatException,
      );
    });
  });

  group('policy', () {
    final intel = FakeIntel();
    const provider = ProviderConfig(
      id: 'p',
      name: 'p',
      kind: ApiKind.openai,
      baseUrl: 'https://provider.example/v1',
      apiKey: 'sk-test',
      privacy: PrivacyMode.nearE2ee,
    );
    Future<AttestationReport> verify(FakeProvider server, VerifyPolicy policy) =>
        DefaultConfidentialGateway.forTesting(
          intel.anchors,
          () => DateTime.utc(2026, 12, 10),
          () async => policy,
        ).verify(provider, 'm', server);

    test('unreachable third parties stop only the strict mode', () async {
      final server = FakeNear(intel);
      expect((await verify(server, const VerifyPolicy())).ok, isTrue);
      expect(server.asked, isNotEmpty);
      await expectLater(
        verify(server, const VerifyPolicy(strict: true)),
        _refused('Прошивка платформы Intel'),
      );
    });

    test('a source that is off is never asked', () async {
      final server = FakeNear(intel);
      final report = await verify(
        server,
        VerifyPolicy(disabled: CheckSource.values.toSet()),
      );
      expect(server.asked, isEmpty);
      expect(
        report.checks.where((c) => c.detail.contains('выключены')),
        isNotEmpty,
      );
    });

    test('is kept in the settings', () {
      const policy = VerifyPolicy(strict: true, disabled: {CheckSource.nvidia});
      final json = jsonDecode(
        jsonEncode(const AppSettings(verify: policy).toJson()),
      ) as Map<String, Object?>;
      final read = AppSettings.fromJson(json).verify;
      expect(read.strict, isTrue);
      expect(read.disabled, {CheckSource.nvidia});
      final old = AppSettings.fromJson(const {'theme': 'dark'}).verify;
      expect(old.strict, isFalse);
      expect(old.disabled, isEmpty);
    });
  });
}
