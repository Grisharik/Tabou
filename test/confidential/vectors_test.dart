// Tests against evidence and vectors produced by other implementations.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart' show X25519;
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/digests/shake.dart';
import 'package:tabou/confidential/anchors.dart';
import 'package:tabou/confidential/checks.dart';
import 'package:pqcrypto/pqcrypto.dart' show PqcKem;
import 'package:tabou/confidential/crypto.dart';
import 'package:tabou/confidential/enclave42.dart';
import 'package:tabou/confidential/ehbp.dart';
import 'package:tabou/confidential/near.dart';
import 'package:tabou/confidential/sev.dart';
import 'package:tabou/confidential/stream.dart';
import 'package:tabou/confidential/tdx.dart';
import 'package:tabou/confidential/venice.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';

import 'support.dart';

const _dir = 'test/confidential/fixtures';
Uint8List _bytes(String name) => File('$_dir/$name').readAsBytesSync();
Map<String, dynamic> _json(String name) =>
    jsonDecode(File('$_dir/$name').readAsStringSync()) as Map<String, dynamic>;

final _now = DateTime.utc(2026, 11, 15);
Checks _checks([DateTime? now]) =>
    Checks(PrivacyMode.teeAttested, 'm', now ?? _now);

Uint8List _quote(String name) => name.endsWith('.hex')
    ? hexOrBase64(File('$_dir/$name').readAsStringSync())
    : _bytes(name);

final _rejected = throwsA(isA<ConfidentialException>());

void main() {
  final anchors = TrustAnchors.production();

  group('TDX, real Intel quotes', () {
    for (final (name, at) in [
      ('tdx-quote.hex', _now),
      ('tdx_quote', _now),
      ('tdx_quote_outdated', _now), // v5, TD 1.5 body
      ('tdx_quote_td15ex', _now), // v5, TD 1.5ex body
    ]) {
      test('$name verifies against the pinned Intel root', () {
        final checks = _checks(at);
        final quote = verifyTdxQuote(_quote(name), anchors, checks);
        expect(quote.reportData, hasLength(64));
        final report = checks.report();
        expect(report.ok, isTrue);
        expect(report.hardware, 'Intel TDX');
        expect(
          report.checks
              .where((c) => c.status == CheckStatus.skipped)
              .map((c) => c.title),
          ['Измерения кода (MRTD, RTMR)'],
        );
      });
    }

    test('a v5 quote with a flipped body byte is rejected', () {
      for (final name in ['tdx_quote_outdated', 'tdx_quote_td15ex']) {
        for (final offset in [48, 50, 54 + 120, 54 + 520]) {
          final bad = Uint8List.fromList(_quote(name))..[offset] ^= 1;
          expect(
            () => verifyTdxQuote(bad, anchors, _checks()),
            _rejected,
            reason: '$name $offset',
          );
        }
      }
    });

    test('a flipped byte in any signed or chained region is rejected', () {
      final good = _quote('tdx_quote');
      final signatureData = 48 + 584 + 4;
      final certData = signatureData + 128 + 6;
      final authData = certData + 384 + 64;
      final pemStart = authData + 2 + 32 + 6;
      final offsets = <String, int>{
        'header version': 0,
        'header att key type': 2,
        'header tee type': 4,
        'header qe svn': 8,
        'header user data': 30,
        'body tee_tcb_svn': 48,
        'body td attributes': 48 + 120,
        'body mrtd': 48 + 136,
        'body rtmr3': 48 + 472,
        'body report_data first': 48 + 520,
        'body report_data last': 48 + 583,
        'signature length': 48 + 584,
        'quote signature r': signatureData,
        'quote signature s': signatureData + 63,
        'attestation key': signatureData + 64,
        'certification type': signatureData + 128,
        'qe report cpu_svn': certData,
        'qe report mrsigner': certData + 128,
        'qe report data': certData + 320,
        'qe report signature': certData + 384,
        'qe auth data': authData + 2,
        'pck leaf certificate': pemStart + 100,
        'pck leaf signature': pemStart + 1500,
      };
      for (final MapEntry(:key, :value) in offsets.entries) {
        final bad = Uint8List.fromList(good)..[value] ^= 1;
        expect(
          () => verifyTdxQuote(bad, anchors, _checks()),
          _rejected,
          reason: key,
        );
      }
    });

    test('every byte of header, body and signature data matters', () {
      final good = _quote('tdx_quote');
      // Sampled with a prime step to keep the test quick.
      for (var i = 0; i < 48 + 584 + 4 + 128 + 6 + 450 + 34; i += 13) {
        final bad = Uint8List.fromList(good)..[i] ^= 0x80;
        expect(
          () => verifyTdxQuote(bad, anchors, _checks()),
          _rejected,
          reason: 'byte $i',
        );
      }
    });

    test('truncated, foreign root and expired chain are rejected', () {
      final good = _quote('tdx_quote');
      for (final cut in [0, 47, 600, 700, 1200, 3000]) {
        expect(
          () => verifyTdxQuote(
            Uint8List.sublistView(good, 0, cut),
            anchors,
            _checks(),
          ),
          _rejected,
        );
      }
      final other = TrustAnchors(
        intelRootKey: Uint8List.fromList(anchors.intelRootKey)..[10] ^= 1,
        amdRootHashes: anchors.amdRootHashes,
      );
      expect(() => verifyTdxQuote(good, other, _checks()), _rejected);
      expect(
        () => verifyTdxQuote(good, anchors, _checks(DateTime.utc(2040))),
        _rejected,
      );
      expect(
        () => verifyTdxQuote(good, anchors, _checks(DateTime.utc(2020))),
        _rejected,
      );
    });
  });

  group('SEV-SNP, real AMD Milan evidence', () {
    final report = _bytes('snp_report.bin');
    final vcek = pemCertificateBytes(
      File('$_dir/snp_vcek.pem').readAsStringSync(),
    );
    final chain = File('$_dir/snp_chain.pem').readAsStringSync();
    final crl = _bytes('snp_milan.crl');

    SnpReportResult run({
      Uint8List? r,
      Uint8List? v,
      Uint8List? c,
      TrustAnchors? a,
      DateTime? now,
    }) {
      final checks = _checks(now);
      final out = verifySnpReport(
        report: r ?? report,
        vcekDer: v ?? vcek,
        chainPem: chain,
        crlDer: c ?? crl,
        anchors: a ?? anchors,
        checks: checks,
      );
      return SnpReportResult(out.reportData, checks.report());
    }

    test('verifies report, chain and revocation list', () {
      final result = run();
      expect(result.report.ok, isTrue);
      expect(utf8.decode(result.reportData.sublist(0, 12)), 'attest-test-');
    });

    test('tampering and wrong anchors are rejected', () {
      for (final offset in [0x08, 0x50, 0x90, 0x1a0, 0x2a0, 0x2a0 + 72]) {
        final bad = Uint8List.fromList(report)..[offset] ^= 1;
        expect(() => run(r: bad), _rejected, reason: 'report $offset');
      }
      expect(() => run(v: Uint8List.fromList(vcek)..[200] ^= 1), _rejected);
      expect(
        () => run(c: Uint8List.fromList(crl)..[crl.length - 1] ^= 1),
        _rejected,
      );
      expect(
        () => run(
          a: TrustAnchors(
            intelRootKey: anchors.intelRootKey,
            amdRootHashes: const {},
          ),
        ),
        _rejected,
      );
      expect(
        () => run(now: DateTime.utc(2027)),
        _rejected,
        reason: 'stale CRL',
      );
    });
  });

  group('NEAR E2EE v4 vectors (ecdsa)', () {
    final vectors = _json('near_e2ee_v4.json');
    final suite = (vectors['suites'] as Map)['ecdsa'] as Map<String, dynamic>;
    final replyKey = unhex(suite['canonical_reply_public_key_hex'] as String);
    final nonce = unhex(suite['request_nonce_hex'] as String);
    final salt = unhex(suite['response_salt_hex'] as String);
    final model = K1KeyPair(
      bigFromBytes(unhex(suite['model_private_key_hex'] as String)),
    );

    test('keys', () {
      expect(hex(model.publicKey.sublist(1)), suite['model_public_key_hex']);
    });

    test('Padme buckets', () {
      for (final c in (vectors['padme_cases'] as List).cast<Map>()) {
        final n = c['input'] as int;
        expect(padmeLength(n), c['padme'], reason: '$n');
        expect(paddedLength(n, 256), c['req_padded'], reason: '$n');
        expect(paddedLength(n, 64), c['resp_padded'], reason: '$n');
      }
    });

    for (final name in ['request', 'stream_request']) {
      test(
        '$name: ECDH, AAD, framing and ciphertext match both ways',
        () async {
          final v = suite[name] as Map<String, dynamic>;
          final stream = v['stream'] as bool;
          final blob = unhex(v['ciphertext_hex'] as String);
          final shared = model.agree(blob.sublist(0, 65));
          expect(hex(shared), v['shared_secret_hex']);
          final aad = nearRequestAad(
            replyKey,
            suite['model'] as String,
            stream,
          );
          expect(hex(aad), v['aad_hex']);
          final key = await nearRequestKey(shared);
          final iv = blob.sublist(65, 77);
          final frame = await gcmOpen(key, iv, blob.sublist(77), aad);
          final length = readBe(frame, 25, 4);
          final inner = frame.sublist(29, 29 + length);
          expect(jsonDecode(utf8.decode(inner)), v['inner_json']);
          final rebuilt = nearRequestFrame(
            suite['unix_secs'] as int,
            nonce,
            inner,
          );
          expect(rebuilt, frame);
          expect(await gcmSeal(key, iv, rebuilt, aad), blob.sublist(77));
        },
      );
    }

    test('non-streaming response: key, AAD and frame', () async {
      final v = suite['json_response'] as Map<String, dynamic>;
      final shared = unhex(
        (suite['request'] as Map)['shared_secret_hex'] as String,
      );
      final key = await nearResponseKey(shared, salt, replyKey, nonce);
      expect(hex(key), v['response_key_hex']);
      final aad = nearResponseAad(
        replyKey,
        nonce,
        salt,
        false,
        NearFrame.response,
        0,
      );
      expect(hex(aad), v['aad_hex']);
      final blob = unhex(v['ciphertext_hex'] as String);
      final frame = await gcmOpen(
        key,
        blob.sublist(16, 28),
        blob.sublist(28),
        aad,
      );
      expect(jsonDecode(utf8.decode(nearUnpadResponse(frame))), v['plaintext']);
    });

    final sse = suite['sse'] as Map<String, dynamic>;
    final shared = unhex(
      (suite['stream_request'] as Map)['shared_secret_hex'] as String,
    );
    String line(String field, Object v) =>
        'data: ${jsonEncode({field: (v as Map)['ciphertext_hex']})}\n\n';
    final events = (sse['events'] as List).cast<Map>();
    final first = line('encrypted_event', events[0]);
    final second = line('encrypted_event', events[1]);
    final end = line('encrypted_end', sse['end'] as Map);
    final abort = line('encrypted_abort', sse['abort'] as Map);
    const finished = 'data: [DONE]\n\n';

    Future<String> decode(String input) => utf8.decodeStream(
      decodeStream(
        Stream.fromIterable(utf8.encode(input).map((b) => [b])),
        NearDecoder(shared, replyKey, nonce),
      ),
    );

    test('SSE stream decodes', () async {
      for (final (i, event) in events.indexed) {
        expect(
          hex(nearResponseAad(replyKey, nonce, salt, true, NearFrame.event, i)),
          event['aad_hex'],
        );
      }
      final out = await decode('$first$second$end$finished');
      final data = [
        for (final l in const LineSplitter().convert(out))
          if (l.startsWith('data: ')) l.substring(6),
      ];
      expect(data.last, '[DONE]');
      expect(jsonDecode(data[0]), events[0]['plaintext']);
      expect(jsonDecode(data[1]), events[1]['plaintext']);
    });

    test(
      'dropped, reordered, truncated, aborted and injected streams fail',
      () async {
        final cases = {
          'dropped first': '$second$end$finished',
          'dropped middle': '$first$end$finished',
          'reordered': '$second$first$end$finished',
          'repeated': '$first$first$second$end$finished',
          'no end frame': '$first$second$finished',
          'no DONE': '$first$second$end',
          'data after end': '$first$second$end$first$finished',
          'abort': '$first$abort$finished',
          'plaintext choices':
              '${first}data: {"choices":[{"delta":{"content":"x"}}]}\n\n'
              '$second$end$finished',
          'plaintext DONE only': finished,
          'error event': '${first}event: error\ndata: {}\n\n$finished',
          'flipped ciphertext': '$first$second$end$finished'.replaceFirst(
            '67179089',
            '67179088',
          ),
        };
        for (final MapEntry(:key, :value) in cases.entries) {
          await expectLater(decode(value), _rejected, reason: key);
        }
      },
    );

    test('abort frame authenticates and reports its chunk count', () async {
      final v = sse['abort'] as Map;
      final key = await nearResponseKey(shared, salt, replyKey, nonce);
      expect(hex(key), sse['response_key_hex']);
      final blob = unhex(v['ciphertext_hex'] as String);
      final frame = await gcmOpen(
        key,
        blob.sublist(16, 28),
        blob.sublist(28),
        nearResponseAad(replyKey, nonce, salt, true, NearFrame.abort, 1),
      );
      expect(jsonDecode(utf8.decode(nearUnpadResponse(frame))), v['plaintext']);
    });
  });

  group('Venice crypto fixture', () {
    final v = _json('venice_secp256k1.json');
    final client = K1KeyPair(bigFromBytes(unhex(v['key'] as String)));

    test('public key, address and ciphertext', () async {
      expect(hex(client.publicKey), v['publicKey']);
      expect('0x${hex(ethAddress(client.publicKey))}', v['address']);
      expect(await veniceDecrypt(client, v['cipher'] as String), v['text']);
    });

    test(
      'plaintext and tampered chunks are rejected, whitespace is not',
      () async {
        expect(await veniceDecrypt(client, ' \n'), ' \n');
        await expectLater(veniceDecrypt(client, 'Hello'), _rejected);
        await expectLater(veniceDecrypt(client, 'ab' * 100), _rejected);
        final cipher = v['cipher'] as String;
        final last = cipher.endsWith('2') ? '3' : '2';
        await expectLater(
          veniceDecrypt(client, cipher.substring(0, cipher.length - 1) + last),
          throwsA(anything),
        );
      },
    );

    test('points off the curve are refused', () {
      final off = Uint8List.fromList(client.publicKey)..[64] ^= 1;
      expect(() => client.agree(off), throwsFormatException);
    });
  });

  group('HPKE and EHBP vectors', () {
    test('RFC 9180: Base, X25519, HKDF-SHA256, AES-256-GCM', () async {
      final v = _json('rfc9180_x25519_aes256gcm.json');
      final sender = await HpkeSender.setup(
        unhex(v['pkRm'] as String),
        unhex(v['info'] as String),
        ephemeralSeed: unhex(v['skEm'] as String),
      );
      expect(hex(sender.enc), v['enc']);
      for (final e in (v['encryptions'] as List).cast<Map>()) {
        expect(
          hex(
            await sender.seal(
              unhex(e['pt'] as String),
              unhex(e['aad'] as String),
            ),
          ),
          e['ct'],
        );
      }
      for (final e in (v['exports'] as List).cast<Map>()) {
        expect(
          hex(
            await sender.export(
              unhex(e['exporter_context'] as String),
              e['L'] as int,
            ),
          ),
          e['exported_value'],
        );
      }
    });

    test('response key derivation', () async {
      final v = _json('ehbp_derive.json');
      final (key, nonce) = await ehbpResponseKeys(
        unhex(v['exportedSecret'] as String),
        unhex(v['requestEnc'] as String),
        unhex(v['responseNonce'] as String),
      );
      expect(hex(key), v['derivedKey']);
      expect(hex(nonce), v['derivedNonceBase']);
    });

    test('response decryption and framing failures', () async {
      final v = _json('ehbp_response.json');
      final (key, nonce) = await ehbpResponseKeys(
        unhex(v['exportedSecret'] as String),
        unhex(v['requestEnc'] as String),
        unhex(v['responseNonce'] as String),
      );
      final body = unhex(v['encryptedResponse'] as String);
      Future<List<int>> open(List<List<int>> chunks) => decodeStream(
        Stream.fromIterable(chunks),
        EhbpDecoder(key, nonce),
      ).fold<List<int>>([], (all, c) => all..addAll(c));

      final plain = unhex(v['plaintext'] as String);
      expect(await open([body]), plain);
      expect(
        await open([
          for (final b in body) [b],
        ]),
        plain,
      );
      expect(
        await open([
          [0, 0, 0, 0],
          body,
        ]),
        plain,
      );
      await expectLater(open([]), _rejected);
      await expectLater(open([body.sublist(0, body.length - 1)]), _rejected);
      await expectLater(
        open([
          body,
          [0, 0],
        ]),
        _rejected,
      );
      await expectLater(open([body, body]), _rejected, reason: 'replay');
      await expectLater(open([Uint8List.fromList(body)..[10] ^= 1]), _rejected);
      await expectLater(
        open([
          [0x7f, 0xff, 0xff, 0xff],
        ]),
        _rejected,
      );
    });
  });

  test(
    'Prem: X-Wing and XChaCha20-Poly1305 match the libraries of its SDK',
    () async {
      final v = _json('prem.json');
      // SHAKE-256 expands the seed into the ML-KEM and X25519 seeds.
      final expanded = Uint8List(96);
      (SHAKEDigest(
        256,
      )..update(unhex(v['seed'] as String), 0, 32)).doOutput(expanded, 0, 96);
      final (public, secret) = PqcKem.kyber768.generateKeyPair(
        expanded.sublist(0, 64),
      );
      final pair = await X25519().newKeyPairFromSeed(expanded.sublist(64));
      expect(
        hex([...public, ...(await pair.extractPublicKey()).bytes]),
        v['public_key'],
      );
      final shared = await xwingDecapsulate(
        secret,
        pair,
        unhex(v['cipher_text'] as String),
      );
      expect(hex(shared), v['shared_secret']);
      final nonce = unhex(v['nonce'] as String);
      expect(
        hex(await chachaSeal(shared, nonce, utf8.encode(v['plain'] as String))),
        v['sealed'],
      );
      // A fresh encapsulation must be readable by the owner of the key.
      final own = await xwingEncapsulate(unhex(v['public_key'] as String));
      expect(await xwingDecapsulate(secret, pair, own.ciphertext), own.secret);
    },
  );

  test(
    'Enclave42: ML-KEM-768, key derivation and binding match OpenSSL',
    () async {
      final v = jsonDecode(
        File('test/confidential/fixtures/enclave42.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final (public, secret) = PqcKem.kyber768.generateKeyPair(
        base64.decode(v['seed'] as String),
      );
      expect(base64.encode(public), v['public_key']);
      expect(
        hex(
          enclave42Binding(v['nonce_hex'] as String, v['public_key'] as String),
        ),
        v['report_data'],
      );
      for (final purpose in Enclave42Key.values) {
        final part = v[purpose.name] as Map<String, dynamic>;
        final ct = base64.decode(part['kem_ciphertext'] as String);
        final sealed = base64.decode(part['sealed'] as String);
        final plain = await chachaOpen(
          await enclave42Key(
            PqcKem.kyber768.decapsulate(secret, ct),
            ct,
            purpose,
          ),
          sealed.sublist(0, 12),
          sealed.sublist(12),
        );
        expect(utf8.decode(plain), part['plain']);
      }
    },
  );
}

class SnpReportResult {
  SnpReportResult(this.reportData, this.report);
  final Uint8List reportData;
  final AttestationReport report;
}

Uint8List pemCertificateBytes(String pem) =>
    base64.decode(pem.replaceAll(RegExp(r'-----[A-Z ]+-----|\s'), ''));
