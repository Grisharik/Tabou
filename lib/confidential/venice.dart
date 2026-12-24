/// Venice per-message E2EE (secp256k1 ECDH + HKDF-SHA256 + AES-256-GCM).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../core/contracts.dart';
import '../core/models.dart';
import '../l10n/l10n.dart';
import 'crypto.dart';
import 'gpu.dart';
import 'intel.dart';
import 'session.dart';
import 'stream.dart';
import 'tdx.dart';

const _maxAttestation = 4 * 1024 * 1024;
final _info = utf8.encode('ecdsa_encryption');

/// Request fields that carry no conversation content and may stay readable.
const _plainFields = {
  'model',
  'messages',
  'stream',
  'stream_options',
  'temperature',
  'top_p',
  'max_tokens',
  'max_completion_tokens',
  'frequency_penalty',
  'presence_penalty',
  'seed',
  'reasoning_effort',
  'venice_parameters',
};

Future<Uint8List> _messageKey(K1KeyPair mine, List<int> theirs) =>
    hkdf(mine.agree(theirs), const [], _info, 32);

/// `ephemeral public key (65) || iv (12) || ciphertext || tag`, hex.
Future<String> veniceEncrypt(
  List<int> aesKey,
  List<int> senderPublicKey,
  String text,
) async {
  final iv = randomBytes(12);
  return hex(
    concat([senderPublicKey, iv, await gcmSeal(aesKey, iv, utf8.encode(text))]),
  );
}

/// Decrypts a response fragment. Unencrypted text is an error, except
/// whitespace, which Venice sends outside the encryption.
Future<String> veniceDecrypt(
  K1KeyPair client,
  String chunk, [
  Map<String, Uint8List>? keys,
]) async {
  if (chunk.trim().isEmpty) return chunk;
  if (chunk.length < 186 || !chunk.startsWith('04') || !isHex(chunk)) {
    throw ConfidentialException(
      tr('The provider sent unencrypted text: the reply was rejected'),
    );
  }
  final raw = unhex(chunk);
  final sender = chunk.substring(0, 130);
  final key = keys?[sender] ?? await _messageKey(client, raw.sublist(0, 65));
  keys?[sender] = key;
  return utf8.decode(await gcmOpen(key, raw.sublist(65, 77), raw.sublist(77)));
}

class VeniceSession extends Session {
  VeniceSession._(super.report, this._modelKey);
  final Uint8List _modelKey;

  static Future<VeniceSession> attest(Env env, String modelId) async {
    final checks = env.checks(PrivacyMode.veniceE2ee, modelId);
    final nonce = randomBytes(32);
    final uri = Uri.parse('${env.provider.baseUrl}/tee/attestation')
        .replace(queryParameters: {'model': modelId, 'nonce': hex(nonce)});
    final json = env.json(
      await env.fetch(uri, checks, withKey: true, maxBytes: _maxAttestation),
      checks,
    );

    checks.require(
      json['model'] == modelId,
      tr('The model in the attestation is the requested one'),
      tr('The attestation was issued for another model.'),
    );
    if (json['nonce'] case final echoed? when echoed != '') {
      checks.require(
        '$echoed'.toLowerCase() == hex(nonce),
        tr('One-time number in the reply'),
        tr('The server returned a different one-time number.'),
      );
    }
    if (json['verified'] == false) {
      checks.fail(
        tr('Check on Venice’s side'),
        tr('The provider itself reports that the attestation failed.'),
      );
    }

    final keyTitle = tr('Public key of the model');
    final key = checks.guard(
      keyTitle,
      () => normalizeK1PublicKey(
        (json['signing_key'] ?? json['signing_public_key']) as String,
      ),
    );

    final quoteTitle = tr('Intel TDX quote');
    if (json['intel_quote'] is! String || json['intel_quote'] == '') {
      checks.fail(
        quoteTitle,
        tr('The reply does not contain it, so the protected environment '
            'cannot be checked.'),
      );
    }
    final quote = verifyTdxQuote(
      checks.guard(
        quoteTitle,
        () => hexOrBase64(json['intel_quote'] as String),
      ),
      env.anchors,
      checks,
    );

    await checkIntelPlatform(env, checks, quote);

    final address = ethAddress(key);
    var bound = bytesEqual(quote.reportData.sublist(0, 20), address);
    if (json['signing_address'] case final claimed?) {
      bound =
          bound &&
          '$claimed'.toLowerCase().replaceFirst('0x', '') == hex(address);
    }
    checks.require(
      bound,
      tr('The model key is bound to the quote (report_data)'),
      tr('The key is not the one the hardware vouched for.'),
    );

    final inReport = quote.reportData.sublist(32, 64);
    checks.require(
      bytesEqual(inReport, nonce) || bytesEqual(inReport, sha256(nonce)),
      tr('Freshness: one-time number in the quote'),
      tr('The quote was not made for this request.'),
    );

    await checkGpu(env, checks, json['nvidia_payload'], nonce);
    checks
      ..skip(
        tr('Authenticity of the reply'),
        tr('The Venice protocol does not prove that the enclave made the '
            'reply: anyone who sees the client’s public key (Venice included) '
            'can replace the reply. Signatures of replies are not checked.'),
      )
      ..skip(
        tr('Integrity of the chat and the stream'),
        tr('Each message and part is encrypted separately: the server can '
            'skip, reorder, repeat or add them unnoticed.'),
      )
      ..skip(
        tr('Request parameters'),
        tr('The model name, message roles and settings are sent in the open.'),
      )
      ..enclaveKey(key);
    return VeniceSession._(checks.report(), key);
  }

  @override
  Future<http.StreamedResponse> send(Env env, ChatCall call) async {
    final client = K1KeyPair.generate();
    final body = await _encryptBody(call.json, client);
    final response = await env.inner.send(
      call.outgoing(body, {
        'X-Venice-TEE-Client-Pub-Key': hex(client.publicKey),
        'X-Venice-TEE-Model-Pub-Key': hex(_modelKey),
        'X-Venice-TEE-Signing-Algo': 'ecdsa',
      }),
    );
    return passError(response) ??
        rebody(
          response,
          decodeStream(response.stream, _VeniceDecoder(client)),
          contentType: 'text/event-stream',
        );
  }

  /// Every message is encrypted, assistant history included: the enclave
  /// rejects plaintext content, and it must not reach Venice anyway.
  Future<Uint8List> _encryptBody(
    Map<String, dynamic> json,
    K1KeyPair client,
  ) async {
    if (json.containsKey('tools')) {
      throw ConfidentialException(
        tr('Venice E2EE cannot pass tools: turn them off or choose another '
            'provider'),
      );
    }
    if ((json['messages'] as List).any(
      (m) => (m as Map)['role'] == 'tool' || m.containsKey('tool_calls'),
    )) {
      throw ConfidentialException(
        tr('Venice E2EE cannot pass tools, and this chat has already used '
            'them: start a new chat or choose another provider'),
      );
    }
    for (final field in json.keys) {
      if (!_plainFields.contains(field)) {
        throw ConfidentialException(
          tr('The field “{0}” would have gone unencrypted: the request was '
              'not sent', [field]),
        );
      }
    }
    final key = await _messageKey(client, _modelKey);
    final messages = <Map<String, String>>[];
    for (final message in json['messages'] as List) {
      final m = message as Map<String, dynamic>;
      final role = m['role'];
      if (!const {'system', 'user', 'assistant'}.contains(role) ||
          m.keys.any((k) => k != 'role' && k != 'content')) {
        throw ConfidentialException(
          tr('Such a message cannot be encrypted: the request was not sent'),
        );
      }
      messages.add({
        'role': role as String,
        'content': await veniceEncrypt(
          key,
          client.publicKey,
          _text(m['content']),
        ),
      });
    }
    return utf8.encode(
      jsonEncode({
        ...json,
        'messages': messages,
        'venice_parameters': {'enable_e2ee': true},
      }),
    );
  }

  static String _text(Object? content) {
    if (content is String) return content;
    if (content is List &&
        content.every((p) => p is Map && p['type'] == 'text')) {
      return content.map((p) => (p as Map)['text'] as String).join();
    }
    throw ConfidentialException(
      tr('Venice E2EE encrypts only text, so the photos were not sent. '
          'Delete the messages with photos or choose another provider'),
    );
  }
}

/// Rebuilds each chunk from the fields it understands, so that no unexamined
/// plaintext reaches the caller.
class _VeniceDecoder extends SseEventDecoder {
  _VeniceDecoder(this._client);
  final K1KeyPair _client;
  final _keys = <String, Uint8List>{};

  static const _encrypted = ['content', 'reasoning_content', 'reasoning'];

  @override
  Future<void> onData(String data, Emit emit) async {
    if (data == '[DONE]') {
      emit(sseData(data));
      done = true;
      return;
    }
    final event = jsonDecode(data) as Map<String, dynamic>;
    if (event['error'] != null) {
      throw ConfidentialException(tr('The provider ended the reply '
          'with an error'));
    }
    final choices = <Map<String, Object?>>[];
    for (final choice in (event['choices'] as List? ?? const [])) {
      final c = choice as Map<String, dynamic>;
      if (c['message'] != null || c['text'] != null) _unexpected();
      final out = <String, Object?>{};
      final delta = c['delta'] as Map<String, dynamic>? ?? const {};
      for (final MapEntry(:key, :value) in delta.entries) {
        if (key == 'role') {
          out[key] = 'assistant';
        } else if (value == null || value == '' || _isEmptyList(value)) {
          continue;
        } else if (_encrypted.contains(key)) {
          out[key] = await veniceDecrypt(_client, value as String, _keys);
        } else {
          _unexpected();
        }
      }
      final finish = c['finish_reason'];
      choices.add({
        'index': c['index'] is int ? c['index'] : 0,
        'delta': out,
        'finish_reason':
            const {'stop', 'length', 'content_filter', 'error'}.contains(finish)
            ? finish
            : (finish == null ? null : 'stop'),
      });
    }
    emit(
      sseData(
        jsonEncode({'object': 'chat.completion.chunk', 'choices': choices}),
      ),
    );
  }

  static bool _isEmptyList(Object? v) => v is List && v.isEmpty;

  Never _unexpected() => throw ConfidentialException(
    tr('The reply contains unencrypted data: the reply was rejected'),
  );
}
