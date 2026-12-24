/// NEAR AI Cloud E2EE v4, ECDSA suite: the whole request and every response
/// event are sealed with AES-256-GCM.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../core/contracts.dart';
import '../core/models.dart';
import '../l10n/l10n.dart';
import 'crypto.dart';
import 'dstack.dart';
import 'session.dart';
import 'stream.dart';

const nearSuite = 0x01;

/// Canonical path bound into the AAD, whatever the base URL looks like.
const nearPath = '/v1/chat/completions';

const _maxInner = 32 * 1024 * 1024;

int padmeLength(int length) {
  if (length <= 1) return length;
  final e = length.bitLength - 1;
  final z = e - e.bitLength;
  if (z <= 0) return length;
  final mask = (1 << z) - 1;
  return (length + mask) & ~mask;
}

int paddedLength(int unpadded, int block) {
  final padded = padmeLength(unpadded) < block ? block : padmeLength(unpadded);
  final rest = padded % block;
  return rest == 0 ? padded : padded + block - rest;
}

/// `04 || unix seconds || nonce || length || JSON || zeros`.
Uint8List nearRequestFrame(int unixSeconds, List<int> nonce, List<int> json) {
  final head = concat([
    [4],
    beBytes(unixSeconds, 8),
    nonce,
    beBytes(json.length, 4),
  ]);
  return Uint8List(paddedLength(head.length + json.length, 256))
    ..setAll(0, head)
    ..setAll(head.length, json);
}

Uint8List nearRequestAad(List<int> replyKey, String model, bool stream) =>
    concat([
      utf8.encode('nearai-e2ee-request-v4'),
      [nearSuite],
      replyKey,
      [0],
      utf8.encode(nearPath),
      [0],
      utf8.encode(model),
      [0, stream ? 1 : 0],
    ]);

Future<Uint8List> nearRequestKey(List<int> sharedSecret) =>
    hkdf(sharedSecret, const [], utf8.encode('ecdsa_encryption'), 32);

Future<Uint8List> nearResponseKey(
  List<int> sharedSecret,
  List<int> salt,
  List<int> replyKey,
  List<int> nonce,
) => hkdf(
  sharedSecret,
  salt,
  concat([
    utf8.encode('nearai-e2ee-response-key-v4'),
    [nearSuite],
    replyKey,
    [0],
    nonce,
  ]),
  32,
);

enum NearFrame { response, event, end, abort }

Uint8List nearResponseAad(
  List<int> replyKey,
  List<int> nonce,
  List<int> salt,
  bool stream,
  NearFrame kind,
  int sequence,
) => concat([
  utf8.encode('nearai-e2ee-response-v4'),
  [nearSuite],
  replyKey,
  [0],
  nonce,
  [0],
  salt,
  [0],
  utf8.encode(nearPath),
  [0, stream ? 1 : 0, 0, kind.index + 1, 0],
  beBytes(sequence, 8),
  [kind == NearFrame.event ? 0 : 1],
]);

/// The JSON inside a padded response frame; the padding must be canonical.
Uint8List nearUnpadResponse(Uint8List frame) {
  if (frame.length < 4) throw const FormatException('short frame');
  final length = readBe(frame, 0, 4);
  if (length > frame.length - 4 ||
      frame.length != paddedLength(4 + length, 64) ||
      frame.skip(4 + length).any((b) => b != 0)) {
    throw const FormatException('bad padding');
  }
  return Uint8List.sublistView(frame, 4, 4 + length);
}

class NearSession extends Session {
  NearSession._(super.report, this._modelKey);
  final Uint8List _modelKey;

  static Future<NearSession> attest(Env env, String modelId) async {
    final checks = env.checks(PrivacyMode.nearE2ee, modelId);
    final nonce = randomBytes(32);
    final report = await fetchDstackReport(env, checks, modelId, nonce);
    final model = modelAttestation(report, checks);
    if (model == null) {
      checks.fail(tr('Attestation of the model’s node'), tr('The provider did not send '
          'it.'));
    }
    checks.require(
      model['signing_algo'] == 'ecdsa' &&
          (model['key_mode'] == null) &&
          (model['model_name'] == null || model['model_name'] == modelId),
      tr('The model and the key type are the requested ones'),
      tr('The report was issued for another model or another key.'),
    );
    final key = checks.guard(
      tr('Public key of the model'),
      () => normalizeK1PublicKey(model['signing_public_key'] as String),
    );
    await checkDstackAttestation(
      env,
      checks,
      model,
      nonce,
      signingAddress: ethAddress(key),
    );
    checks
      ..skip(
        tr('Metadata'),
        tr('The server sees the model name, the size (with padding), the '
            'time and the token counters.'),
      )
      ..enclaveKey(key);
    return NearSession._(checks.report(), key);
  }

  @override
  Future<http.StreamedResponse> send(Env env, ChatCall call) async {
    final model = call.json['model'] as String;
    final inner = call.body;
    if (inner.length > _maxInner) {
      throw ConfidentialException(tr('The request is too large'));
    }
    // The client key only identifies the reply; the ciphertext uses its own
    // ephemeral key, from whose shared secret the response key is derived.
    final replyKey = K1KeyPair.generate().publicKey;
    final ephemeral = K1KeyPair.generate();
    final shared = ephemeral.agree(_modelKey);
    final nonce = randomBytes(16);
    final iv = randomBytes(12);
    final sealed = await gcmSeal(
      await nearRequestKey(shared),
      iv,
      nearRequestFrame(env.now().millisecondsSinceEpoch ~/ 1000, nonce, inner),
      nearRequestAad(replyKey, model, true),
    );

    final response = await env.inner.send(
      call.outgoing(
        utf8.encode(
          jsonEncode({
            'model': model,
            'encrypted_request': hex(concat([ephemeral.publicKey, iv, sealed])),
            'stream': true,
          }),
        ),
        {
          'X-Encryption-Version': '4',
          'X-Signing-Algo': 'ecdsa',
          'X-Client-Pub-Key': hex(replyKey.sublist(1)),
          'X-Model-Pub-Key': hex(_modelKey.sublist(1)),
        },
      ),
    );
    return passError(response) ??
        rebody(
          response,
          decodeStream(response.stream, NearDecoder(shared, replyKey, nonce)),
          contentType: 'text/event-stream',
        );
  }
}

class NearDecoder extends SseEventDecoder {
  NearDecoder(this._shared, this._replyKey, this._nonce);
  final Uint8List _shared, _replyKey, _nonce;

  Uint8List? _salt, _key;
  var _sequence = 0;
  var _ended = false;

  @override
  Future<void> onData(String data, Emit emit) async {
    if (data == '[DONE]') {
      if (!_ended) {
        throw ConfidentialException(
          tr('The reply was cut off: the stream has no confirmed end'),
        );
      }
      emit(sseData(data));
      done = true;
      return;
    }
    final event = jsonDecode(data) as Map<String, dynamic>;
    final fields = {
      'encrypted_event': NearFrame.event,
      'encrypted_end': NearFrame.end,
      'encrypted_abort': NearFrame.abort,
    }.entries.where((f) => event.containsKey(f.key)).toList();
    if (_ended ||
        fields.length != 1 ||
        event.containsKey('choices') ||
        event.containsKey('error')) {
      throw ConfidentialException(
        tr('Unexpected unprotected data in the reply'),
      );
    }
    final kind = fields.single.value;
    final blob = unhex(event[fields.single.key] as String);
    if (blob.length < 16 + 12 + 16) throw const FormatException('short');
    final salt = blob.sublist(0, 16);
    if (_salt == null) {
      _salt = salt;
      _key = await nearResponseKey(_shared, salt, _replyKey, _nonce);
    } else if (!bytesEqual(_salt!, salt)) {
      throw ConfidentialException(tr('The reply key changed in the '
          'middle of the stream'));
    }
    // The sequence number is in the AAD: a dropped, repeated or reordered
    // event fails to authenticate.
    final plain = jsonDecode(
      utf8.decode(
        nearUnpadResponse(
          await gcmOpen(
            _key!,
            blob.sublist(16, 28),
            blob.sublist(28),
            nearResponseAad(_replyKey, _nonce, salt, true, kind, _sequence),
          ),
        ),
      ),
    ) as Map;
    if (kind == NearFrame.event) {
      _sequence++;
      emit(sseData(jsonEncode(plain)));
      return;
    }
    if (plain['chunk_count'] != _sequence) {
      throw ConfidentialException(tr('A part of the reply is missing'));
    }
    if (kind == NearFrame.abort) {
      throw ConfidentialException(
        tr('The protected environment ended the reply because of an error'),
      );
    }
    _ended = true;
  }
}
