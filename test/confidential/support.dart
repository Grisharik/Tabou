// A throwaway "Intel" PKI and in-process providers for end-to-end tests. The
// quotes it builds go through the production verifier; only the root differs.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' as cg;
import 'package:http/http.dart' as http;
import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/ecc/api.dart';
import 'package:pointycastle/signers/ecdsa_signer.dart';
import 'package:pointycastle/random/fortuna_random.dart';
import 'package:pointycastle/api.dart';
import 'package:pqcrypto/pqcrypto.dart' show PqcKem;
import 'package:tabou/confidential/anchors.dart';
import 'package:tabou/confidential/crypto.dart';
import 'package:tabou/confidential/enclave42.dart';
import 'package:tabou/confidential/near.dart';
import 'package:tabou/confidential/prem.dart';
import 'package:tabou/confidential/tinfoil.dart';
import 'package:tabou/confidential/venice.dart';

// ------------------------------------------------------------------ DER / PKI

class P256Key {
  P256Key() {
    final n = domainOf(Curve.p256).n;
    do {
      d = bigFromBytes(randomBytes(32));
    } while (d == BigInt.zero || d >= n);
  }
  late final BigInt d;
  late final Uint8List point = (domainOf(Curve.p256).G * d)!.getEncoded(false);

  (BigInt, BigInt) _sign(List<int> message) {
    final signer = ECDSASigner(SHA256Digest())
      ..init(
        true,
        ParametersWithRandom(
          PrivateKeyParameter<ECPrivateKey>(
            ECPrivateKey(d, domainOf(Curve.p256)),
          ),
          FortunaRandom()..seed(KeyParameter(randomBytes(32))),
        ),
      );
    final s =
        signer.generateSignature(Uint8List.fromList(message)) as ECSignature;
    return (s.r, s.s);
  }

  Uint8List signRaw(List<int> message) {
    final (r, s) = _sign(message);
    return concat([bigToBytes(r, 32), bigToBytes(s, 32)]);
  }

  Uint8List signDer(List<int> message) {
    final (r, s) = _sign(message);
    return _seq([_int(r), _int(s)]);
  }
}

Uint8List _tlv(int tag, List<int> value) {
  final n = value.length;
  return concat([
    [tag],
    if (n < 128) [n] else if (n < 256) [0x81, n] else [0x82, n >> 8, n & 0xff],
    value,
  ]);
}

Uint8List _seq(List<List<int>> items) => _tlv(0x30, concat(items));
Uint8List _int(BigInt v) {
  final bytes = <int>[];
  var x = v;
  do {
    bytes.insert(0, (x & BigInt.from(0xff)).toInt());
    x >>= 8;
  } while (x > BigInt.zero);
  if (bytes.first >= 0x80) bytes.insert(0, 0);
  return _tlv(0x02, bytes);
}

Uint8List _name(String cn) => _seq([
  _tlv(
    0x31,
    _seq([
      _tlv(0x06, [0x55, 0x04, 0x03]),
      _tlv(0x0c, utf8.encode(cn)),
    ]),
  ),
]);

const _ecPublicKey = [0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01];
const _prime256v1 = [0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07];
const _ecdsaSha256 = [0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02];

String _pem(
  String subject,
  P256Key key,
  String issuer,
  P256Key signer, {
  required bool ca,
}) {
  final algorithm = _seq([_tlv(0x06, _ecdsaSha256)]);
  final tbs = _seq([
    _tlv(0xa0, _int(BigInt.two)),
    _int(BigInt.from(1 + DateTime.now().microsecond)),
    algorithm,
    _name(issuer),
    _seq([
      _tlv(0x17, ascii.encode('200101000000Z')),
      _tlv(0x17, ascii.encode('400101000000Z')),
    ]),
    _name(subject),
    _seq([
      _seq([_tlv(0x06, _ecPublicKey), _tlv(0x06, _prime256v1)]),
      _tlv(0x03, [0, ...key.point]),
    ]),
    if (ca)
      _tlv(
        0xa3,
        _seq([
          _seq([
            _tlv(0x06, [0x55, 0x1d, 0x13]),
            _tlv(
              0x04,
              _seq([
                _tlv(0x01, [0xff]),
              ]),
            ),
          ]),
        ]),
      ),
  ]);
  final der = _seq([
    tbs,
    algorithm,
    _tlv(0x03, [0, ...signer.signDer(tbs)]),
  ]);
  return '-----BEGIN CERTIFICATE-----\n${base64.encode(der)}\n'
      '-----END CERTIFICATE-----\n';
}

Uint8List _le(int v, int n) =>
    Uint8List.fromList([for (var i = 0; i < n; i++) (v >> (8 * i)) & 0xff]);

class FakeIntel {
  final _root = P256Key(), _ca = P256Key(), _leaf = P256Key();

  TrustAnchors get anchors =>
      TrustAnchors(intelRootKey: _root.point, amdRootHashes: const {});

  late final String _chain = [
    _pem(
      'Intel SGX PCK Certificate',
      _leaf,
      'Intel SGX PCK Platform CA',
      _ca,
      ca: false,
    ),
    _pem(
      'Intel SGX PCK Platform CA',
      _ca,
      'Intel SGX Root CA',
      _root,
      ca: true,
    ),
    _pem('Intel SGX Root CA', _root, 'Intel SGX Root CA', _root, ca: true),
  ].join();

  Uint8List quote(
    List<int> reportData, {
    List<int>? mrConfigId,
    bool debug = false,
    String mrSigner =
        'dc9e2a7c6f948f17474e34a7fc43ed030f7c1563f1babddf6340c82e0e54a8c5',
  }) {
    final header = Uint8List(48)
      ..setAll(0, _le(4, 2))
      ..setAll(2, _le(2, 2))
      ..setAll(4, _le(0x81, 4));
    final body = Uint8List(584)
      ..setAll(120, _le((1 << 28) | (debug ? 1 : 0), 8))
      ..setAll(184, mrConfigId ?? const [])
      ..setAll(520, reportData);
    final attestation = P256Key();
    final authData = randomBytes(32);
    final attestationKey = attestation.point.sublist(1);
    final qeReport = Uint8List(384)
      ..setAll(128, unhex(mrSigner))
      ..setAll(256, _le(2, 2))
      ..setAll(320, sha256(concat([attestationKey, authData])));
    final chain = ascii.encode(_chain);
    final qe = concat([
      qeReport,
      _leaf.signRaw(qeReport),
      _le(32, 2),
      authData,
      _le(5, 2),
      _le(chain.length, 4),
      chain,
    ]);
    final signed = concat([header, body]);
    final data = concat([
      attestation.signRaw(signed),
      attestationKey,
      _le(6, 2),
      _le(qe.length, 4),
      qe,
    ]);
    return concat([signed, _le(data.length, 4), data]);
  }
}

// ------------------------------------------------------------------ providers

typedef Mutate = String Function(List<String> events);

String _events(List<String> events) => events.map((e) => 'data: $e\n\n').join();

/// Unreachable in these tests; what they say is tested in sources_test.dart.
const _thirdParties = {
  'api.trustedservices.intel.com',
  'certificates.trustedservices.intel.com',
  'kdsintf.amd.com',
  'nras.attestation.nvidia.com',
  'registry-1.docker.io',
  'auth.docker.io',
};

/// Knobs shared by all fake providers.
abstract class FakeProvider extends http.BaseClient {
  FakeProvider(this.intel);
  final FakeIntel intel;
  final requests = <http.BaseRequest>[];

  /// Requests to anyone but the provider.
  final asked = <Uri>[];
  final posts = <Uint8List>[];
  var attestations = 0;

  /// What the server understood of the last request.
  Map<String, dynamic>? received;

  List<String> reply = ['При', 'вет', '!'];

  /// Attacks.
  List<int>? forcedNonce;
  var wrongKeyBinding = false;
  var debugTd = false;
  String Function(List<String> events)? tamper;
  var status = 200;
  var refuseOnce = false;

  Future<(Map<String, String>, String)> answer(
    http.BaseRequest request,
    Uint8List body,
  );

  Object attestation(Uri url);
  Map<String, String> get attestationHeaders => const {};

  /// The document for a POST that belongs to attestation, or null.
  Object? attestationPost(http.BaseRequest request, Uint8List body) => null;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (_thirdParties.contains(request.url.host)) {
      asked.add(request.url);
      return http.StreamedResponse(const Stream.empty(), 503);
    }
    requests.add(request);
    final body = await request.finalize().toBytes();
    http.StreamedResponse respond(
      String text, {
      int code = 200,
      Map<String, String> headers = const {},
    }) => http.StreamedResponse(
      Stream.fromIterable(_split(utf8.encode(text))),
      code,
      headers: headers,
    );
    if (request.method == 'GET') {
      if (request.url.path.endsWith('/models')) return respond('{"data":[]}');
      attestations++;
      return respond(
        jsonEncode(attestation(request.url)),
        headers: attestationHeaders,
      );
    }
    if (attestationPost(request, body) case final document?) {
      attestations++;
      return respond(jsonEncode(document));
    }
    posts.add(body);
    if (refuseOnce) {
      refuseOnce = false;
      return respond('{"error":"unknown key"}', code: 400);
    }
    if (status != 200) return respond('{"error":"boom"}', code: status);
    final (headers, text) = await answer(request, body);
    if (headers.containsKey('x-binary')) {
      return http.StreamedResponse(
        Stream.fromIterable(_split(base64.decode(text))),
        int.parse(headers['x-status']!),
        headers: headers,
      );
    }
    return respond(text, headers: headers);
  }

  static List<List<int>> _split(List<int> bytes) => [
    for (var i = 0; i < bytes.length; i += 7)
      bytes.sublist(i, i + 7 > bytes.length ? bytes.length : i + 7),
  ];

  List<int> nonceOf(Uri url) =>
      forcedNonce ?? unhex(url.queryParameters['nonce']!);
}

class FakeVenice extends FakeProvider {
  FakeVenice(super.intel);
  final model = K1KeyPair.generate();

  @override
  Object attestation(Uri url) {
    final bound = wrongKeyBinding ? K1KeyPair.generate() : model;
    final data = Uint8List(64)
      ..setAll(0, ethAddress(bound.publicKey))
      ..setAll(32, nonceOf(url));
    return {
      'model': url.queryParameters['model'],
      'verified': true,
      'signing_key': hex(model.publicKey),
      'intel_quote': hex(intel.quote(data, debug: debugTd)),
    };
  }

  Future<String> seal(List<int> client, String text) async {
    final ephemeral = K1KeyPair.generate();
    final key = await hkdf(
      ephemeral.agree(client),
      const [],
      utf8.encode('ecdsa_encryption'),
      32,
    );
    return veniceEncrypt(key, ephemeral.publicKey, text);
  }

  @override
  Future<(Map<String, String>, String)> answer(
    http.BaseRequest request,
    Uint8List body,
  ) async {
    final json = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
    final client = unhex(request.headers['X-Venice-TEE-Client-Pub-Key']!);
    received = {
      ...json,
      'messages': [
        for (final m in json['messages'] as List)
          {
            'role': m['role'],
            'content': await veniceDecrypt(model, m['content'] as String),
          },
      ],
    };
    final events = [
      for (final part in reply)
        jsonEncode({
          'choices': [
            {
              'delta': {'content': await seal(client, part)},
            },
          ],
        }),
      '[DONE]',
    ];
    return (<String, String>{}, tamper?.call(events) ?? _events(events));
  }
}

class FakeNear extends FakeProvider {
  FakeNear(super.intel);
  final model = K1KeyPair.generate();

  @override
  Object attestation(Uri url) {
    final nonce = nonceOf(url);
    final address = ethAddress(
      (wrongKeyBinding ? K1KeyPair.generate() : model).publicKey,
    );
    final data = Uint8List(64)
      ..setAll(0, address)
      ..setAll(32, nonce);
    final gateway = Uint8List(64)..setAll(32, nonce);
    return {
      'gateway_attestation': {'intel_quote': hex(intel.quote(gateway))},
      'model_attestations': [
        {
          'signing_algo': 'ecdsa',
          'signing_public_key': hex(model.publicKey.sublist(1)),
          'signing_address': '0x${hex(address)}',
          'request_nonce': hex(nonce),
          'intel_quote': hex(intel.quote(data, debug: debugTd)),
          'nvidia_payload': '{}',
        },
      ],
    };
  }

  @override
  Future<(Map<String, String>, String)> answer(
    http.BaseRequest request,
    Uint8List body,
  ) async {
    final outer = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
    expectHeader(request, 'X-Encryption-Version', '4');
    expectHeader(request, 'X-Model-Pub-Key', hex(model.publicKey.sublist(1)));
    final replyKey = normalizeK1PublicKey(request.headers['X-Client-Pub-Key']!);
    final blob = unhex(outer['encrypted_request'] as String);
    final shared = model.agree(blob.sublist(0, 65));
    final frame = await gcmOpen(
      await nearRequestKey(shared),
      blob.sublist(65, 77),
      blob.sublist(77),
      nearRequestAad(
        replyKey,
        outer['model'] as String,
        outer['stream'] as bool,
      ),
    );
    final nonce = frame.sublist(9, 25);
    received = jsonDecode(
      utf8.decode(frame.sublist(29, 29 + readBe(frame, 25, 4))),
    ) as Map<String, dynamic>;
    final salt = randomBytes(16);
    final key = await nearResponseKey(shared, salt, replyKey, nonce);
    Future<String> seal(NearFrame kind, int seq, Object value) async {
      final json = utf8.encode(jsonEncode(value));
      final padded = Uint8List(paddedLength(4 + json.length, 64))
        ..setAll(0, beBytes(json.length, 4))
        ..setAll(4, json);
      final iv = randomBytes(12);
      final sealed = await gcmSeal(
        key,
        iv,
        padded,
        nearResponseAad(replyKey, nonce, salt, true, kind, seq),
      );
      final field = switch (kind) {
        NearFrame.event => 'encrypted_event',
        NearFrame.end => 'encrypted_end',
        _ => 'encrypted_abort',
      };
      return jsonEncode({
        'id': 'x',
        field: hex(concat([salt, iv, sealed])),
      });
    }

    final events = [
      for (final (i, part) in reply.indexed)
        await seal(NearFrame.event, i, {
          'choices': [
            {
              'delta': {'content': part},
            },
          ],
        }),
      await seal(NearFrame.end, reply.length, {'chunk_count': reply.length}),
      '[DONE]',
    ];
    return (<String, String>{}, tamper?.call(events) ?? _events(events));
  }

  static void expectHeader(http.BaseRequest r, String name, String value) {
    if (r.headers[name] != value) throw StateError('header $name');
  }
}

class FakeTee extends FakeNear {
  FakeTee(super.intel);

  @override
  Future<(Map<String, String>, String)> answer(
    http.BaseRequest request,
    Uint8List body,
  ) async {
    received = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
    return (<String, String>{}, 'data: {"choices":[]}\n\ndata: [DONE]\n\n');
  }
}

class FakeTinfoil extends FakeProvider {
  FakeTinfoil(super.intel);

  /// Changes the EHBP frames of the reply.
  List<Uint8List> Function(List<Uint8List> frames)? tamperFrames;
  var plaintextReply = false;
  var encryptedStatus = 200;

  /// Replaces the CPU evidence and collateral of the document.
  Map<String, Object?> Function()? otherHardware;
  var swapKeyAfterQuote = false;

  final _seed = randomBytes(32);
  Future<cg.SimpleKeyPair> get _pair => cg.X25519().newKeyPairFromSeed(_seed);
  Uint8List? publicKey;

  Future<void> start() async => publicKey = Uint8List.fromList(
    (await (await _pair).extractPublicKey()).bytes,
  );

  @override
  Object attestation(Uri url) {
    final nonce = nonceOf(url);
    List<int> material(List<int> key) => utf8.encode(
      jsonEncode({
        'format': tinfoilCryptoMaterial,
        'items': [
          {'id': 'hpke', 'format': tinfoilHpkeKey, 'data': hex(key)},
        ],
      }),
    );
    final cm = material(publicKey!);
    final de = utf8.encode('{"items":[]}');
    final data = concat([
      sha256(
        concat([
          utf8.encode(tinfoilReportDataV1),
          nonce,
          sha256(cm),
          sha256(de),
        ]),
      ),
      Uint8List(32),
    ]);
    var sent = cm;
    var hash = sha256(cm);
    if (swapKeyAfterQuote) {
      sent = material(randomBytes(32));
      hash = sha256(sent);
    }
    return {
      'format': tinfoilFormat,
      'challenge': {
        'nonce': hex(nonce),
        'report_data': hex(data),
        'report_data_algorithm': tinfoilReportDataV1,
      },
      'cpu_evidence': {
        'format': otherHardware == null ? tinfoilTdx : tinfoilSnp,
        'report_base64': base64.encode(
          otherHardware == null
              ? intel.quote(data, debug: debugTd)
              : File('test/confidential/fixtures/snp_report.bin')
                    .readAsBytesSync(),
        ),
        'endorsed': {
          'crypto_material_hash': hex(hash),
          'device_evidence_hash': hex(sha256(de)),
        },
      },
      'crypto_material': base64.encode(sent),
      'device_evidence': base64.encode(de),
      'collateral': [],
      ...?otherHardware?.call(),
    };
  }

  @override
  Future<(Map<String, String>, String)> answer(
    http.BaseRequest request,
    Uint8List body,
  ) async {
    final enc = unhex(request.headers['Ehbp-Encapsulated-Key']!);
    final context = await _Receiver.setup(await _pair, publicKey!, enc);
    final plain = <int>[];
    for (var i = 0, seq = 0; i < body.length; seq++) {
      final n = readBe(body, i, 4);
      plain.addAll(
        await gcmOpen(
          context.key,
          _xor(context.nonce, seq),
          body.sublist(i + 4, i + 4 + n),
        ),
      );
      i += 4 + n;
    }
    received = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;

    final events = [
      for (final part in reply)
        jsonEncode({
          'choices': [
            {
              'delta': {'content': part},
            },
          ],
        }),
      '[DONE]',
    ];
    if (plaintextReply) return (<String, String>{}, _events(events));

    final responseNonce = randomBytes(32);
    final prk = await hkdfExtract(
      concat([enc, responseNonce]),
      await context.export(utf8.encode('ehbp response'), 32),
    );
    final key = await hkdfExpand(prk, utf8.encode('key'), 32);
    final base = await hkdfExpand(prk, utf8.encode('nonce'), 12);
    var frames = <Uint8List>[];
    for (final (i, event) in events.indexed) {
      final sealed = await gcmSeal(
        key,
        _xor(base, i),
        utf8.encode('data: $event\n\n'),
      );
      frames.add(concat([beBytes(sealed.length, 4), sealed]));
    }
    frames = tamperFrames?.call(frames) ?? frames;
    return (
      {
        'ehbp-response-nonce': hex(responseNonce),
        'x-binary': '1',
        'x-status': '$encryptedStatus',
      },
      base64.encode(concat(frames)),
    );
  }
}

class FakeEnclave42 extends FakeProvider {
  FakeEnclave42(super.intel);

  /// Changes the outer `(event, data)` pairs of the reply.
  List<(String, Object)> Function(List<(String, Object)> events)? tamperEvents;

  /// Changes the session and evidence documents.
  void Function(Map<String, Object?> session)? tamperSession;
  void Function(Map<String, Object?> evidence)? tamperEvidence;
  var innerDone = true;

  static final _kem = PqcKem.kyber768;
  final _keys = <String, (Uint8List, Uint8List)>{};
  final _nonces = <String, String>{};

  @override
  Object attestation(Uri url) => throw StateError('GET $url');

  @override
  Object? attestationPost(http.BaseRequest request, Uint8List body) {
    final path = request.url.pathSegments;
    if (path[1] != 'confidential') return null;
    final json = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
    if (path.length == 3) {
      if (json['stream'] != true) throw StateError('stream');
      final id = 'cs_${_keys.length}';
      _keys[id] = _kem.generateKeyPair();
      _nonces[id] = hex(randomBytes(32));
      final session = <String, Object?>{
        'session_id': id,
        'model': json['model'],
        'execution_model': 'org/Real-Model',
        'crypto_suite': enclave42Suite,
        'protocol_profile': enclave42Protocol,
        'verification_profile': enclave42Verification,
        'public_key_material': base64.encode(_keys[id]!.$1),
        'session_attestation_challenge': {
          'nonce_hex': _nonces[id],
          'byte_length': 32,
        },
      };
      tamperSession?.call(session);
      return session;
    }
    attestations--; // Session and evidence are one attestation.
    final id = path[3];
    final nonce = forcedNonce == null
        ? json['challenge'] as String
        : hex(forcedNonce!);
    final bound = wrongKeyBinding ? _kem.generateKeyPair().$1 : _keys[id]!.$1;
    final data = Uint8List(64)
      ..setAll(0, enclave42Binding(nonce, base64.encode(bound)));
    final evidence = <String, Object?>{
      'freshness_challenge': nonce,
      'public_key_material_used': base64.encode(_keys[id]!.$1),
      'provider_evidence': {
        'quote': base64.encode(intel.quote(data, debug: debugTd)),
        'gpu_evidence': <Object>[],
      },
    };
    tamperEvidence?.call(evidence);
    return evidence;
  }

  @override
  Future<(Map<String, String>, String)> answer(
    http.BaseRequest request,
    Uint8List body,
  ) async {
    FakeNear.expectHeader(request, 'content-type', 'application/octet-stream');
    final keys = _keys.remove(request.headers['X-Confidential-Session-Id'])!;
    final kemCiphertext = body.sublist(0, 1088);
    final plain = await chachaOpen(
      await enclave42Key(
        _kem.decapsulate(keys.$2, kemCiphertext),
        kemCiphertext,
        Enclave42Key.request,
      ),
      body.sublist(1088, 1100),
      body.sublist(1100),
    );
    received =
        jsonDecode(utf8.decode(gzip.decode(plain))) as Map<String, dynamic>;
    final (init, shared) = _kem.encapsulate(
      base64.decode(received!['e2e_response_pk'] as String),
    );
    final key = await enclave42Key(shared, init, Enclave42Key.stream);
    final inner = utf8.encode(
      _events([
        for (final part in reply)
          jsonEncode({
            'choices': [
              {
                'delta': {'content': part},
              },
            ],
          }),
        if (innerDone) '[DONE]',
      ]),
    );
    var events = <(String, Object)>[
      ('init', {'ciphertext_base64': base64.encode(init)}),
    ];
    // Boundaries fall inside lines and inside UTF-8 characters.
    for (var i = 0; i < inner.length; i += 47) {
      final nonce = randomBytes(12);
      final sealed = await chachaSeal(
        key,
        nonce,
        inner.sublist(i, i + 47 > inner.length ? inner.length : i + 47),
      );
      events.add((
        'chunk',
        {
          'ciphertext_base64': base64.encode(concat([nonce, sealed])),
        },
      ));
    }
    events
      ..add(('usage', {'input_tokens': 1, 'output_tokens': 2}))
      ..add(('done', {'receipt_id': 'r'}));
    events = tamperEvents?.call(events) ?? events;
    return (
      <String, String>{},
      events.map((e) => 'event: ${e.$1}\ndata: ${jsonEncode(e.$2)}\n\n').join(),
    );
  }
}

/// The recipient side of X-Wing.
Future<Uint8List> xwingDecapsulate(
  Uint8List mlkemSecretKey,
  cg.SimpleKeyPair x25519,
  Uint8List ciphertext,
) async {
  final ephemeral = ciphertext.sublist(1088);
  final shared = await cg.X25519().sharedSecretKey(
    keyPair: x25519,
    remotePublicKey: cg.SimplePublicKey(ephemeral, type: cg.KeyPairType.x25519),
  );
  return xwingCombine(
    PqcKem.kyber768.decapsulate(mlkemSecretKey, ciphertext.sublist(0, 1088)),
    await shared.extractBytes(),
    ephemeral,
    (await x25519.extractPublicKey()).bytes,
  );
}

/// The gateway, the encryption engine and the AMD certificate cache of Prem.
class FakePrem extends FakeProvider {
  FakePrem(super.intel);

  final _mlkem = PqcKem.kyber768.generateKeyPair();
  final _seed = randomBytes(32);
  Future<cg.SimpleKeyPair> get _pair => cg.X25519().newKeyPairFromSeed(_seed);
  late final Uint8List publicKey;

  Map<String, Object?> manifest = {
    'podvm_version': '0.3.13',
    'workload_id': 'модель',
  };

  /// Replaces the signed manifest after the quote was made.
  Map<String, Object?>? otherManifest;
  Map<String, Object?>? otherCpu;
  Map<String, String> collateral = {};
  var sessionId = 'session-1';
  var finishReason = true;
  var legacyFormat = false;

  Future<void> start() async => publicKey = concat([
    _mlkem.$1,
    (await (await _pair).extractPublicKey()).bytes,
  ]);

  @override
  Map<String, String> get attestationHeaders => {
    if (sessionId.isNotEmpty) 'x-session-id': sessionId,
  };

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.host == 'kcds.prem.io') {
      requests.add(request);
      final name = request.url.pathSegments.last;
      return http.StreamedResponse(
        Stream.value(
          File(collateral[name] ?? collateral['vcek']!).readAsBytesSync(),
        ),
        200,
      );
    }
    return super.send(request);
  }

  @override
  Object attestation(Uri url) {
    if (url.host == 'conf-engine.prem.io') {
      attestations--; // Not an attestation.
      return {'publicKey': hex(publicKey)};
    }
    final data = premBinding(nonceOf(url), manifest);
    return {
      'manifest': otherManifest ?? manifest,
      'cpu':
          otherCpu ?? {'Tdx': base64.encode(intel.quote(data, debug: debugTd))},
      'gpu': 'Absent',
    };
  }

  @override
  Future<(Map<String, String>, String)> answer(
    http.BaseRequest request,
    Uint8List body,
  ) async {
    FakeNear.expectHeader(request, 'X-Session-Id', sessionId);
    final outer = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
    final secret = await xwingDecapsulate(
      _mlkem.$2,
      await _pair,
      unhex(outer['cipherText'] as String),
    );
    final requestNonce = unhex(outer['nonce'] as String);
    received = jsonDecode(
      utf8.decode(
        await chachaOpen(
          secret,
          requestNonce,
          unhex(outer['encryptedInference'] as String),
        ),
      ),
    ) as Map<String, dynamic>;
    final events = <String>['event: heartbeat\ndata: {"message":"wait"}'];
    for (final (i, part) in reply.indexed) {
      final plain = utf8.encode(
        jsonEncode({
          'choices': [
            {
              'index': 0,
              'delta': {'content': part},
              'finish_reason': finishReason && i == reply.length - 1
                  ? 'stop'
                  : null,
            },
          ],
        }),
      );
      final nonce = legacyFormat ? requestNonce : randomBytes(24);
      final sealed = hex(await chachaSeal(secret, nonce, plain));
      events.add(
        'event: data\ndata: '
        '${legacyFormat ? sealed : jsonEncode({'nonce': hex(nonce), 'data': sealed})}',
      );
    }
    events.add('event: done\ndata: [DONE]');
    return (
      <String, String>{},
      tamper?.call(events) ?? events.map((e) => '$e\n\n').join(),
    );
  }
}

Uint8List _xor(List<int> base, int seq) {
  final out = Uint8List.fromList(base);
  out[11] ^= seq;
  return out;
}

/// The recipient side of RFC 9180, written separately from the sender.
class _Receiver {
  _Receiver(this.key, this.nonce, this._exporter);
  final Uint8List key, nonce, _exporter;

  static final _suite = concat([
    utf8.encode('HPKE'),
    [0, 0x20, 0, 1, 0, 2],
  ]);

  static Future<Uint8List> _extract(
    List<int> suite,
    List<int> salt,
    String label,
    List<int> ikm,
  ) => hkdfExtract(
    salt,
    concat([utf8.encode('HPKE-v1'), suite, utf8.encode(label), ikm]),
  );

  static Future<Uint8List> _expand(
    List<int> suite,
    List<int> prk,
    String label,
    List<int> info,
    int n,
  ) => hkdfExpand(
    prk,
    concat([
      [0, n],
      utf8.encode('HPKE-v1'),
      suite,
      utf8.encode(label),
      info,
    ]),
    n,
  );

  static Future<_Receiver> setup(
    cg.SimpleKeyPair pair,
    Uint8List publicKey,
    Uint8List enc,
  ) async {
    final dh = await (await cg.X25519().sharedSecretKey(
      keyPair: pair,
      remotePublicKey: cg.SimplePublicKey(enc, type: cg.KeyPairType.x25519),
    )).extractBytes();
    final kem = concat([
      utf8.encode('KEM'),
      [0, 0x20],
    ]);
    final shared = await _expand(
      kem,
      await _extract(kem, const [], 'eae_prk', dh),
      'shared_secret',
      concat([enc, publicKey]),
      32,
    );
    final context = concat([
      [0],
      await _extract(_suite, const [], 'psk_id_hash', const []),
      await _extract(
        _suite,
        const [],
        'info_hash',
        utf8.encode('ehbp request'),
      ),
    ]);
    final secret = await _extract(_suite, shared, 'secret', const []);
    return _Receiver(
      await _expand(_suite, secret, 'key', context, 32),
      await _expand(_suite, secret, 'base_nonce', context, 12),
      await _expand(_suite, secret, 'exp', context, 32),
    );
  }

  Future<Uint8List> export(List<int> context, int n) =>
      _expand(_suite, _exporter, 'sec', context, n);
}

/// The fields of a Milan or Genoa SEV-SNP report as Prem's server names them.
Map<String, Object?> snpReportJson(Uint8List b) {
  int le(int at, int n) {
    var v = 0;
    for (var i = n - 1; i >= 0; i--) {
      v = v << 8 | b[at + i];
    }
    return v;
  }

  List<int> raw(int at, int n) => b.sublist(at, at + n);
  Map<String, int?> tcb(int at) => {
    'fmc': null,
    'bootloader': b[at],
    'tee': b[at + 1],
    'snp': b[at + 6],
    'microcode': b[at + 7],
  };
  Map<String, int> version(int at) => {
    'major': b[at + 2],
    'minor': b[at + 1],
    'build': b[at],
  };
  return {
    'version': le(0, 4),
    'guest_svn': le(4, 4),
    'policy': le(8, 8),
    'family_id': raw(16, 16),
    'image_id': raw(32, 16),
    'vmpl': le(48, 4),
    'sig_algo': le(52, 4),
    'current_tcb': tcb(56),
    'plat_info': le(64, 8),
    'key_info': le(72, 4),
    'report_data': raw(80, 64),
    'measurement': raw(144, 48),
    'host_data': raw(192, 32),
    'id_key_digest': raw(224, 48),
    'author_key_digest': raw(272, 48),
    'report_id': raw(320, 32),
    'report_id_ma': raw(352, 32),
    'reported_tcb': tcb(384),
    'cpuid_fam_id': b[392],
    'cpuid_mod_id': b[393],
    'cpuid_step': b[394],
    'chip_id': raw(416, 64),
    'committed_tcb': tcb(480),
    'current': version(488),
    'committed': version(492),
    'launch_tcb': tcb(496),
    'launch_mit_vector': null,
    'current_mit_vector': null,
    'signature': {'r': raw(672, 72), 's': raw(744, 72)},
  };
}
