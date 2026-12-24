import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:tabou/confidential/anchors.dart';
import 'package:tabou/confidential/crypto.dart';
import 'package:tabou/confidential/gateway.dart';
import 'package:tabou/confidential/prem.dart';
import 'package:tabou/core/contracts.dart';
import 'package:tabou/core/models.dart';

import 'support.dart';

const _secret = 'СЕКРЕТНЫЙ ВОПРОС';
const _history = 'СЕКРЕТНЫЙ ОТВЕТ';

final _intel = FakeIntel();
var _time = DateTime.utc(2026, 12, 1);

/// Prem's protocol is tied to its own hosts.
String _base(PrivacyMode mode) => mode == PrivacyMode.premE2ee
    ? 'https://gateway.prem.io/rvenc'
    : 'https://provider.example/v1';

ProviderConfig _provider(PrivacyMode mode) => ProviderConfig(
  id: 'p',
  name: 'p',
  kind: ApiKind.openai,
  baseUrl: _base(mode),
  apiKey: 'sk-test',
  privacy: mode,
);

DefaultConfidentialGateway _gateway() =>
    DefaultConfidentialGateway.forTesting(_intel.anchors, () => _time);

http.Request _request([
  Map<String, Object?> extra = const {},
  PrivacyMode mode = PrivacyMode.nearE2ee,
]) => http.Request('POST', Uri.parse('${_base(mode)}/chat/completions'))
  ..headers['authorization'] = 'Bearer sk-test'
  ..headers['content-type'] = 'application/json'
  ..body = jsonEncode({
    'model': 'm',
    'stream': true,
    'messages': [
      {'role': 'system', 'content': 'система'},
      {'role': 'user', 'content': _secret},
      {'role': 'assistant', 'content': _history},
      {'role': 'user', 'content': _secret},
    ],
    ...extra,
  });

class _Run {
  _Run(this.server, this.mode, [DefaultConfidentialGateway? gateway])
    : reports = [] {
    client = (gateway ?? _gateway()).wrap(
      _provider(mode),
      server,
      onAttestation: reports.add,
    );
  }
  final FakeProvider server;
  final PrivacyMode mode;
  final List<AttestationReport> reports;
  late final http.Client client;

  Future<String> call([http.Request? request]) async {
    final response = await client.send(request ?? _request(const {}, mode));
    final body = await utf8.decodeStream(response.stream);
    if (response.statusCode != 200) return 'HTTP ${response.statusCode}';
    final out = StringBuffer();
    for (final line in const LineSplitter().convert(body)) {
      if (!line.startsWith('data: ') || line == 'data: [DONE]') continue;
      final choices = jsonDecode(line.substring(6))['choices'] as List;
      for (final choice in choices) {
        out.write(choice['delta']['content'] ?? '');
      }
    }
    expect(body, contains('data: [DONE]'));
    return out.toString();
  }
}

Matcher _refused([String? failedCheck]) => throwsA(
  isA<ConfidentialException>().having(
    (e) =>
        failedCheck == null ||
        (e.report?.checks.any(
              (c) =>
                  c.status == CheckStatus.failed &&
                  c.title.contains(failedCheck),
            ) ??
            false),
    'failed check ${failedCheck ?? ''}',
    isTrue,
  ),
);

String _join(List<String> events) => events.map((e) => 'data: $e\n\n').join();

/// Flips one hex digit near the end of an event's ciphertext.
String _corrupt(String event) {
  final at = event.lastIndexOf(RegExp('[0-9a-f]{8}')) + 3;
  return event.replaceRange(at, at + 1, event[at] == '0' ? '1' : '0');
}

void main() {
  setUp(() => _time = DateTime.utc(2026, 12, 1));

  final servers = <PrivacyMode, Future<FakeProvider> Function()>{
    PrivacyMode.veniceE2ee: () async => FakeVenice(_intel),
    PrivacyMode.nearE2ee: () async => FakeNear(_intel),
    PrivacyMode.tinfoilE2ee: () async {
      final server = FakeTinfoil(_intel);
      await server.start();
      return server;
    },
    PrivacyMode.enclave42E2ee: () async => FakeEnclave42(_intel),
    PrivacyMode.premE2ee: () async {
      final server = FakePrem(_intel);
      await server.start();
      return server;
    },
    PrivacyMode.teeAttested: () async => FakeTee(_intel),
  };

  for (final MapEntry(key: mode, value: create) in servers.entries) {
    final e2ee = mode.isEndToEnd;
    group(mode.name, () {
      test('round trip', () async {
        final server = await create();
        final run = _Run(server, mode);
        expect(await run.call(), e2ee ? 'Привет!' : '');
        final messages = server.received!['messages'] as List;
        expect(messages.map((m) => m['content']), [
          'система',
          _secret,
          _history,
          _secret,
        ]);
        final report = run.reports.single;
        expect(report.ok, isTrue);
        expect(report.hardware, 'Intel TDX');
        expect(
          report.checks.any((c) => c.status == CheckStatus.skipped),
          isTrue,
        );
        final wire = utf8.decode(server.posts.single, allowMalformed: true);
        expect(wire.contains(_secret), !e2ee);
        expect(wire.contains(_history), !e2ee);
        expect(server.requests.every((r) => !r.followRedirects), isTrue);
        expect(
          server.requests.every(
            (r) =>
                r.url.host == Uri.parse(_base(mode)).host ||
                (mode == PrivacyMode.premE2ee &&
                    r.url.host == 'conf-engine.prem.io' &&
                    !r.headers.containsKey('authorization')),
          ),
          isTrue,
        );
        if (mode == PrivacyMode.teeAttested) {
          expect(
            report.checks
                .singleWhere(
                  (c) => c.title == 'Сквозное шифрование тела запроса',
                )
                .status,
            CheckStatus.skipped,
          );
          expect(report.keyFingerprint, isEmpty);
        } else {
          expect(report.keyFingerprint, hasLength(64));
        }
      });

      if (const {
        PrivacyMode.enclave42E2ee,
        PrivacyMode.premE2ee,
      }.contains(mode)) {
        test('every request is attested anew', () async {
          final server = await create();
          final run = _Run(server, mode);
          await run.call();
          await run.call();
          expect(server.attestations, 2);
          expect(
            run.reports.map((r) => r.keyFingerprint).toSet(),
            hasLength(mode == PrivacyMode.premE2ee ? 1 : 2),
          );
        });
      } else {
        test('session is reused for twelve hours, then re-attested', () async {
          final server = await create();
          final run = _Run(server, mode);
          await run.call();
          _time = _time.add(const Duration(hours: 11));
          await run.call();
          expect(server.attestations, 1);
          _time = _time.add(const Duration(hours: 2));
          await run.call();
          expect(server.attestations, 2);
          expect(run.reports, hasLength(3));
          _time = _time.subtract(const Duration(hours: 1));
          await run.call();
          expect(server.attestations, 3);
        });
      }

      test('wrong nonce: nothing is sent', () async {
        final server = await create()
          ..forcedNonce = randomBytes(32);
        await expectLater(_Run(server, mode).call(), _refused());
        expect(server.posts, isEmpty);
      });

      test('debug enclave: nothing is sent', () async {
        final server = await create()
          ..debugTd = true;
        await expectLater(_Run(server, mode).call(), _refused('Атрибуты TD'));
        expect(server.posts, isEmpty);
      });

      test('quote from an unknown root: nothing is sent', () async {
        final server = await create();
        final run = _Run(
          server,
          mode,
          DefaultConfidentialGateway.forTesting(
            FakeIntel().anchors,
            () => _time,
          ),
        );
        await expectLater(run.call(), _refused('Цепочка'));
        expect(server.posts, isEmpty);
      });

      test('the production gateway rejects the test root', () async {
        final server = await create();
        await expectLater(
          DefaultConfidentialGateway().verify(_provider(mode), 'm', server),
          _refused('Цепочка'),
        );
      });

      test('HTTP errors pass through; limits keep the session', () async {
        final perRequest = const {
          PrivacyMode.enclave42E2ee,
          PrivacyMode.premE2ee,
        }.contains(mode);
        for (final (status, attestations) in [(429, 1), (503, 2), (400, 2)]) {
          final server = await create()
            ..status = status;
          final run = _Run(server, mode);
          expect(await run.call(), 'HTTP $status');
          server.status = 200;
          await run.call();
          expect(server.attestations, perRequest ? 2 : attestations);
        }
      });

      test('a key refused later is checked again and the message sent once '
          'more', () async {
        final server = await create();
        final run = _Run(server, mode);
        await run.call();
        _time = _time.add(const Duration(hours: 1));
        server.refuseOnce = true;
        final perRequest = const {
          PrivacyMode.enclave42E2ee,
          PrivacyMode.premE2ee,
        }.contains(mode);
        final reply = await run.call();
        expect(reply, perRequest ? 'HTTP 400' : isNot('HTTP 400'));
        expect(server.attestations, 2);
        expect(server.posts, hasLength(perRequest ? 2 : 3));
      });

      test('redirect is refused', () async {
        final server = await create()
          ..status = 307;
        await expectLater(_Run(server, mode).call(), _refused());
      });

      if (mode != PrivacyMode.teeAttested && mode != PrivacyMode.premE2ee) {
        test('wrong key binding: nothing is sent', () async {
          final server = await create();
          if (server is FakeTinfoil) {
            server.swapKeyAfterQuote = true;
          } else {
            server.wrongKeyBinding = true;
          }
          await expectLater(_Run(server, mode).call(), _refused());
          expect(server.posts, isEmpty);
        });
      }
    });
  }

  group('tampered replies', () {
    test('Venice', () async {
      final attacks = <String, String Function(List<String>)>{
        'modified ciphertext': (e) => _join([_corrupt(e[0]), ...e.skip(1)]),
        'plaintext content': (e) =>
            _join(['{"choices":[{"delta":{"content":"подмена"}}]}', ...e]),
        'plaintext reasoning': (e) => _join([
          '{"choices":[{"delta":{"reasoning_content":"подмена"}}]}',
          ...e,
        ]),
        'plaintext tool call': (e) => _join([
          '{"choices":[{"delta":{"tool_calls":[{"id":"1"}]}}]}',
          ...e,
        ]),
        'plaintext message': (e) =>
            _join(['{"choices":[{"message":{"content":"подмена"}}]}', ...e]),
        'missing DONE': (e) => _join(e.sublist(0, e.length - 1)),
        'not SSE': (e) => '{"choices":[]}\n',
        'error event': (e) => _join(['{"error":{"message":"x"}}', ...e]),
      };
      for (final MapEntry(:key, :value) in attacks.entries) {
        final server = FakeVenice(_intel)..tamper = value;
        await expectLater(
          _Run(server, PrivacyMode.veniceE2ee).call(),
          _refused(),
          reason: key,
        );
      }
    });

    test('Venice cannot detect a dropped chunk, and says so', () async {
      final server = FakeVenice(_intel)..tamper = (e) => _join(e.sublist(1));
      final run = _Run(server, PrivacyMode.veniceE2ee);
      expect(await run.call(), 'вет!');
      expect(
        run.reports.single.checks.map((c) => c.title),
        containsAll(['Подлинность ответа', 'Целостность переписки и потока']),
      );
    });

    test('Venice refuses fields that would travel in plaintext', () async {
      final server = FakeVenice(_intel);
      await expectLater(
        _Run(
          server,
          PrivacyMode.veniceE2ee,
        ).call(_request({'tools': <Object>[]})),
        _refused(),
      );
      expect(server.posts, isEmpty);
    });

    test('NEAR', () async {
      final attacks = <String, String Function(List<String>)>{
        'modified ciphertext': (e) => _join([_corrupt(e[0]), ...e.skip(1)]),
        'dropped chunk': (e) => _join([e[0], ...e.skip(2)]),
        'missing end frame': (e) => _join([...e.take(3), '[DONE]']),
        'cut before DONE': (e) => _join(e.sublist(0, 4)),
        'injected plaintext': (e) => _join([
          e[0],
          '{"choices":[{"delta":{"content":"x"}}]}',
          ...e.skip(1),
        ]),
      };
      for (final MapEntry(:key, :value) in attacks.entries) {
        final server = FakeNear(_intel)..tamper = value;
        final run = _Run(server, PrivacyMode.nearE2ee);
        await expectLater(run.call(), _refused(), reason: key);
      }
    });

    test('Tinfoil', () async {
      final attacks = <String, void Function(FakeTinfoil)>{
        'modified ciphertext': (s) => s.tamperFrames = (f) => f..[0][9] ^= 1,
        'dropped chunk': (s) => s.tamperFrames = (f) => f..removeAt(1),
        'cut at a frame boundary': (s) =>
            s.tamperFrames = (f) => f..removeLast(),
        'injected plaintext': (s) => s.tamperFrames = (f) {
          final text = utf8.encode('data: {"choices":[]}\n\n');
          return f..insert(1, concat([beBytes(text.length, 4), text]));
        },
        'plaintext reply': (s) => s.plaintextReply = true,
      };
      for (final MapEntry(:key, :value) in attacks.entries) {
        final server = FakeTinfoil(_intel);
        await server.start();
        value(server);
        await expectLater(
          _Run(server, PrivacyMode.tinfoilE2ee).call(),
          _refused(),
          reason: key,
        );
      }
    });

    test('Tinfoil: an encrypted non-200 success code is refused', () async {
      final server = FakeTinfoil(_intel)..encryptedStatus = 201;
      await server.start();
      await expectLater(
        _Run(server, PrivacyMode.tinfoilE2ee).call(),
        _refused(),
      );
    });

    test('Tinfoil on SEV-SNP: genuine AMD evidence that does not bind these '
        'keys is refused', () async {
      const dir = 'test/confidential/fixtures';
      final vcek = File('$dir/snp_vcek.pem').readAsStringSync();
      final server = FakeTinfoil(_intel)
        ..otherHardware = () => {
          'collateral': [
            {
              'role': 'endorsement',
              'format': 'https://tinfoil.sh/collateral/amd-vcek/v1',
              'subjects': ['cpu'],
              'data': {
                'vcek_der_base64': vcek.replaceAll(
                  RegExp(r'-----[A-Z ]+-----|\s'),
                  '',
                ),
                'cert_chain_pem': File('$dir/snp_chain.pem').readAsStringSync(),
              },
            },
            {
              'role': 'endorsement',
              'format': 'https://tinfoil.sh/collateral/amd-crl/v1',
              'subjects': ['cpu'],
              'data': {
                'crl_der_base64': base64.encode(
                  File('$dir/snp_milan.crl').readAsBytesSync(),
                ),
              },
            },
          ],
        };
      await server.start();
      final gateway = DefaultConfidentialGateway.forTesting(
        TrustAnchors.production(),
        () => DateTime.utc(2026, 11, 15),
      );
      await expectLater(
        _Run(server, PrivacyMode.tinfoilE2ee, gateway).call(),
        throwsA(
          isA<ConfidentialException>().having(
            (e) => [
              for (final c in e.report!.checks)
                if (c.status != CheckStatus.skipped) (c.title, c.status),
            ],
            'checks',
            containsAllInOrder([
              ('Подпись отчёта SEV-SNP ключом VCEK', CheckStatus.passed),
              ('Отзыв сертификатов AMD (CRL)', CheckStatus.passed),
              (
                'Ключ шифрования и свежесть привязаны к цитате (report_data)',
                CheckStatus.failed,
              ),
            ]),
          ),
        ),
      );
      expect(server.posts, isEmpty);
    });

    test('Enclave42', () async {
      final fake = base64.encode(
        utf8.encode('data: {"choices":[{"delta":{"content":"x"}}]}\n\n'),
      );
      final attacks =
          <String, List<(String, Object)> Function(List<(String, Object)>)>{
            'modified ciphertext': (e) {
              final raw = base64.decode(
                (e[1].$2 as Map)['ciphertext_base64'] as String,
              );
              raw[20] ^= 1;
              e[1] = ('chunk', {'ciphertext_base64': base64.encode(raw)});
              return e;
            },
            'no init': (e) => e..removeAt(0),
            'second init': (e) => e..insert(1, e[0]),
            'init for another key': (e) => e
              ..[0] = (
                'init',
                {'ciphertext_base64': base64.encode(randomBytes(1088))},
              ),
            'last chunk dropped': (e) => e..removeAt(e.length - 3),
            'no done': (e) => e..removeLast(),
            'plaintext chunk': (e) =>
                e..insert(1, ('chunk', {'ciphertext_base64': fake})),
            'plaintext event': (e) => e
              ..insert(1, (
                'message',
                {
                  'choices': [
                    {
                      'delta': {'content': 'x'},
                    },
                  ],
                },
              )),
            'error': (e) =>
                e..insert(1, ('error', {'code': 'upstream', 'message': 'x'})),
          };
      for (final MapEntry(:key, :value) in attacks.entries) {
        final server = FakeEnclave42(_intel)..tamperEvents = value;
        await expectLater(
          _Run(server, PrivacyMode.enclave42E2ee).call(),
          _refused(),
          reason: key,
        );
      }
      final cut = FakeEnclave42(_intel)..innerDone = false;
      await expectLater(
        _Run(cut, PrivacyMode.enclave42E2ee).call(),
        _refused(),
      );
    });

    test('Enclave42: bad session or evidence, nothing is sent', () async {
      final attacks = <String, void Function(FakeEnclave42)>{
        'other suite': (s) => s.tamperSession = (d) => d['crypto_suite'] = 'x',
        'no execution model': (s) =>
            s.tamperSession = (d) => d.remove('execution_model'),
        'path in the id': (s) =>
            s.tamperSession = (d) => d['session_id'] = '../../x',
        'short key': (s) =>
            s.tamperSession = (d) => d['public_key_material'] = 'AAAA',
        'key swapped in the session': (s) =>
            s.tamperSession = (d) =>
                d['public_key_material'] = base64.encode(Uint8List(1184)),
        'other key in the evidence': (s) =>
            s.tamperEvidence = (d) => d['public_key_material_used'] = 'AAAA',
        'no quote': (s) =>
            s.tamperEvidence = (d) => d['provider_evidence'] = {},
      };
      for (final MapEntry(:key, :value) in attacks.entries) {
        final server = FakeEnclave42(_intel);
        value(server);
        await expectLater(
          _Run(server, PrivacyMode.enclave42E2ee).call(),
          _refused(),
          reason: key,
        );
        expect(server.posts, isEmpty, reason: key);
      }
    });

    test('Enclave42 sends the name the enclave knows the model by', () async {
      final server = FakeEnclave42(_intel);
      await _Run(server, PrivacyMode.enclave42E2ee).call();
      expect(server.received!['model'], 'org/Real-Model');
    });

    test('Prem', () async {
      Future<FakePrem> create() async {
        final server = FakePrem(_intel);
        await server.start();
        return server;
      }

      String all(List<String> e) => e.map((e) => '$e\n\n').join();
      final attacks = <String, void Function(FakePrem)>{
        'modified ciphertext': (s) =>
            s.tamper = (e) => all([e[0], _corrupt(e[1]), ...e.skip(2)]),
        'end dropped': (s) => s.tamper = (e) => all([...e.take(3), e.last]),
        'no DONE': (s) => s.tamper = (e) => all(e.sublist(0, e.length - 1)),
        'no finish reason': (s) => s.finishReason = false,
        'plaintext chunk': (s) =>
            s.tamper = (e) =>
                all(['data: {"choices":[{"delta":{"content":"x"}}]}', ...e]),
        'error': (s) =>
            s.tamper = (e) =>
                all([e[0], 'event: error\ndata: {"error":"x"}', ...e.skip(1)]),
        'request nonce used again': (s) => s.legacyFormat = true,
      };
      for (final MapEntry(:key, :value) in attacks.entries) {
        final server = await create();
        value(server);
        await expectLater(
          _Run(server, PrivacyMode.premE2ee).call(),
          _refused(),
          reason: key,
        );
      }

      final evidence = <String, void Function(FakePrem)>{
        'no session id': (s) => s.sessionId = '',
        'other manifest': (s) =>
            s.otherManifest = {...s.manifest, 'workload_id': 'x'},
        'GPU count removed': (s) {
          s.otherManifest = s.manifest;
          s.manifest = {...s.manifest, 'init_data': {'gpus': 1}};
        },
        'unsupported hardware': (s) => s.otherCpu = {'Azr': <String, Object>{}},
        'nothing at all': (s) => s.otherCpu = {},
      };
      for (final MapEntry(:key, :value) in evidence.entries) {
        final server = await create();
        value(server);
        await expectLater(
          _Run(server, PrivacyMode.premE2ee).call(),
          _refused(),
          reason: key,
        );
        expect(server.posts, isEmpty, reason: key);
      }

      final server = await create();
      final run = _Run(server, PrivacyMode.premE2ee);
      await run.call();
      expect(
        run.reports.single.checks
            .singleWhere(
              (c) => c.title == 'Ключ шифрования принадлежит анклаву',
            )
            .status,
        CheckStatus.skipped,
      );
    });

    test('Prem: manifests with and without a GPU count', () async {
      final server = FakePrem(_intel);
      await server.start();
      server.manifest = {...server.manifest, 'init_data': {'gpus': 300}};
      expect(await _Run(server, PrivacyMode.premE2ee).call(), 'Привет!');

      // Postcard: a length before each string, a varint for the number.
      final manifest = {'podvm_version': '0.3', 'workload_id': 'ab'};
      expect(
        premBinding([9], manifest),
        sha512([9, 3, 0x30, 0x2e, 0x33, 2, 0x61, 0x62]),
      );
      expect(
        premBinding([9], {...manifest, 'init_data': {'gpus': 300}}),
        sha512([9, 3, 0x30, 0x2e, 0x33, 0xac, 0x02, 2, 0x61, 0x62]),
      );
    });

    test('a changed format is named without quoting the data', () async {
      final server = FakePrem(_intel);
      await server.start();
      server.otherManifest = {'secret': 'value'};
      await expectLater(
        _Run(server, PrivacyMode.premE2ee).call(),
        throwsA(
          isA<ConfidentialException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('неожиданный формат (type'),
              isNot(contains('value')),
            ),
          ),
        ),
      );
    });

    test('Prem on SEV-SNP: genuine AMD evidence is rebuilt and verified, but '
        'refused for another request', () async {
      const dir = 'test/confidential/fixtures';
      final server = FakePrem(_intel);
      await server.start();
      final vcek = File('${Directory.systemTemp.createTempSync().path}/vcek')
        ..writeAsBytesSync(
          base64.decode(
            File('$dir/snp_vcek.pem')
                .readAsStringSync()
                .replaceAll(RegExp(r'-----[A-Z ]+-----|\s'), ''),
          ),
        );
      addTearDown(() => vcek.parent.deleteSync(recursive: true));
      server
        ..otherCpu = {
          'Sev': {
            'cpu_fam_id': 0x19,
            'cpu_mod_id': 1,
            'report': snpReportJson(
              File('$dir/snp_report.bin').readAsBytesSync(),
            ),
          },
        }
        ..collateral = {
          'vcek': vcek.path,
          'cert_chain': '$dir/snp_chain.pem',
          'crl': '$dir/snp_milan.crl',
        };
      final gateway = DefaultConfidentialGateway.forTesting(
        TrustAnchors.production(),
        () => DateTime.utc(2026, 11, 15),
      );
      await expectLater(
        _Run(server, PrivacyMode.premE2ee, gateway).call(),
        throwsA(
          isA<ConfidentialException>().having(
            (e) => [
              for (final c in e.report!.checks)
                if (c.status != CheckStatus.skipped) (c.title, c.status),
            ],
            'checks',
            containsAllInOrder([
              ('Подпись отчёта SEV-SNP ключом VCEK', CheckStatus.passed),
              ('Отзыв сертификатов AMD (CRL)', CheckStatus.passed),
              (
                'Свежесть и описание сервера привязаны к цитате (report_data)',
                CheckStatus.failed,
              ),
            ]),
          ),
        ),
      );
      expect(server.posts, isEmpty);
      final asked = server.requests.where((r) => r.url.host == 'kcds.prem.io');
      expect(asked, hasLength(3));
      expect(asked.any((r) => r.headers.containsKey('authorization')), false);
      expect(
        asked.first.url.toString(),
        matches(
          r'^https://kcds\.prem\.io/vcek/v1/Milan/[0-9a-f]{128}'
          r'\?blSPL=04&teeSPL=00&snpSPL=23&ucodeSPL=213$',
        ),
      );
    });

    test('a failure mid-stream carries the report and re-attests', () async {
      final server = FakeNear(_intel)..tamper = (e) => _join(e.sublist(0, 2));
      final run = _Run(server, PrivacyMode.nearE2ee);
      await expectLater(
        run.call(),
        throwsA(
          isA<ConfidentialException>().having(
            (e) => e.report,
            'report',
            isNotNull,
          ),
        ),
      );
      server.tamper = null;
      await run.call();
      expect(server.attestations, 2);
    });
  });

  group('gateway', () {
    test('attestation requests carry the key only where needed', () async {
      final tinfoil = FakeTinfoil(_intel);
      await tinfoil.start();
      await _Run(tinfoil, PrivacyMode.tinfoilE2ee).call();
      expect(tinfoil.requests.first.headers['authorization'], isNull);
      expect(
        tinfoil.requests.first.url.path,
        '/.well-known/tinfoil-attestation',
      );
    });

    test('GET /models passes through, other requests are refused', () async {
      final server = FakeNear(_intel);
      final run = _Run(server, PrivacyMode.nearE2ee);
      final models = await run.client.get(
        Uri.parse('https://provider.example/v1/models'),
      );
      expect(models.statusCode, 200);
      expect(server.attestations, 0);
      for (final request in [
        http.Request('POST', Uri.parse('https://provider.example/v1/messages')),
        http.Request(
          'POST',
          Uri.parse('https://evil.example/v1/chat/completions'),
        ),
        http.Request('GET', Uri.parse('https://provider.example/v1/files')),
        _request({'stream': false}),
      ]) {
        await expectLater(run.client.send(request), _refused());
      }
      expect(server.posts, isEmpty);
    });

    test('a base URL with a trailing slash still matches', () async {
      final server = FakeNear(_intel);
      final client = _gateway().wrap(
        _provider(PrivacyMode.nearE2ee)
            .copyWith(baseUrl: ' https://provider.example/v1/ '),
        server,
        onAttestation: (_) {},
      );
      expect((await client.send(_request())).statusCode, 200);
    });

    test('plain http and non-confidential providers are refused', () async {
      final server = FakeNear(_intel);
      for (final provider in [
        _provider(PrivacyMode.standard),
        _provider(PrivacyMode.nearE2ee)
            .copyWith(baseUrl: 'http://provider.example/v1'),
        _provider(PrivacyMode.nearE2ee).copyWith(kind: ApiKind.anthropic),
      ]) {
        await expectLater(_gateway().verify(provider, 'm', server), _refused());
      }
      expect(server.requests, isEmpty);
    });

    test('verify returns a report without sending a message', () async {
      final server = FakeNear(_intel);
      final report = await _gateway().verify(
        _provider(PrivacyMode.nearE2ee),
        'm',
        server,
      );
      expect(report.ok, isTrue);
      expect(server.posts, isEmpty);
    });

    test('cancelling the reply cancels the connection', () async {
      final cancelled = Completer<void>();
      final server = _Hanging(_intel, cancelled);
      final client = _gateway().wrap(
        _provider(PrivacyMode.nearE2ee),
        server,
        onAttestation: (_) {},
      );
      final response = await client.send(_request());
      final subscription = response.stream.listen((_) {});
      await Future<void>.delayed(Duration.zero);
      await subscription.cancel();
      await cancelled.future.timeout(const Duration(seconds: 1));
    });
  });
}

/// Accepts the request and then never says anything.
class _Hanging extends FakeNear {
  _Hanging(super.intel, this.cancelled);
  final Completer<void> cancelled;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.method == 'GET') return super.send(request);
    return http.StreamedResponse(
      StreamController<List<int>>(onCancel: cancelled.complete).stream,
      200,
    );
  }
}
