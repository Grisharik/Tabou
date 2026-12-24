/// Enclave42 E2EE: a fresh attested ML-KEM-768 key for every request,
/// HKDF-SHA256 and ChaCha20-Poly1305 over the whole body.
library;

import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:pqcrypto/pqcrypto.dart' show PqcKem;

import '../core/contracts.dart';
import '../core/models.dart';
import '../l10n/l10n.dart';
import 'crypto.dart';
import 'intel.dart';
import 'session.dart';
import 'stream.dart';
import 'tdx.dart';

const enclave42Suite = 'ml-kem-768-hkdf-sha256-chacha20-poly1305-v1';
const enclave42Protocol = 'confidential-e2ee-v1';
const enclave42Verification = 'tdx-gpu-attestation-v1';

const _maxSession = 256 * 1024;
const _maxEvidence = 16 * 1024 * 1024;
const _kemCiphertext = 1088;
const _publicKeyLength = 1184;

enum Enclave42Key {
  request('e2e-req-v1'),
  stream('e2e-stream-v1');

  const Enclave42Key(this.info);
  final String info;
}

Future<Uint8List> enclave42Key(
  List<int> sharedSecret,
  List<int> kemCiphertext,
  Enclave42Key purpose,
) => hkdf(
  sharedSecret,
  kemCiphertext.sublist(0, 16),
  utf8.encode(purpose.info),
  32,
);

/// The quote covers the texts as sent, not the bytes they stand for.
Uint8List enclave42Binding(String nonceHex, String publicKeyBase64) =>
    sha256(utf8.encode('$nonceHex$publicKeyBase64'));

class Enclave42Session extends Session {
  Enclave42Session._(super.report, this._id, this._model, this._key);

  final String _id;

  /// The name the enclave itself knows the model by.
  final String _model;
  final Uint8List _key;

  @override
  bool get reusable => false;

  static Future<Enclave42Session> attest(Env env, String modelId) async {
    final checks = env.checks(PrivacyMode.enclave42E2ee, modelId);
    final root = '${env.provider.baseUrl}/confidential/session';

    final session = env.json(
      await env.fetch(
        Uri.parse(root),
        checks,
        withKey: true,
        maxBytes: _maxSession,
        post: {'model': modelId, 'stream': true},
      ),
      checks,
    );

    final protocolTitle = tr('Encryption protocol');
    checks.require(
      session['crypto_suite'] == enclave42Suite &&
          session['protocol_profile'] == enclave42Protocol &&
          session['verification_profile'] == enclave42Verification,
      protocolTitle,
      tr('The server offers a protocol the app does not support.'),
      'ML-KEM-768, ChaCha20-Poly1305',
    );
    final (id, executionModel, keyText, key) = checks.guard(
      tr('Session parameters'),
      () {
        final id = session['session_id'] as String;
        final model = session['execution_model'] as String;
        final text = session['public_key_material'] as String;
        final key = base64.decode(text);
        if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9._:~-]{0,199}$').hasMatch(id) ||
            model.isEmpty ||
            key.length != _publicKeyLength) {
          throw const FormatException('session');
        }
        return (id, model, text, key);
      },
    );

    // The server picks the nonce of a session and ignores any other. Without
    // one, this device's own is used.
    final (nonce, ownNonce) = checks.guard(tr('One-time number'), () {
      final challenge = session['session_attestation_challenge'];
      if (challenge == null) return (hex(randomBytes(32)), true);
      final nonce = (challenge as Map)['nonce_hex'] as String;
      if (!isHex(nonce) || nonce.length < 32) {
        throw const FormatException('nonce');
      }
      return (nonce, false);
    });

    final evidence = env.json(
      await env.fetch(
        Uri.parse('$root/$id/evidence'),
        checks,
        withKey: true,
        maxBytes: _maxEvidence,
        post: {'challenge': nonce},
      ),
      checks,
    );
    checks.require(
      evidence['freshness_challenge'] == nonce,
      tr('One-time number in the reply'),
      tr('The attestation was issued for another session.'),
    );
    if (evidence['public_key_material_used'] case final used?) {
      checks.require(
        used == keyText,
        tr('The session key and the key in the attestation match'),
        tr('The attestation was issued for another key.'),
      );
    }

    final quoteTitle = tr('Intel TDX quote');
    final documents = evidence['provider_evidence'];
    final quoteText = documents is Map ? documents['quote'] : null;
    if (quoteText is! String || quoteText.isEmpty) {
      checks.fail(
        quoteTitle,
        tr('The reply does not contain it, so the protected environment '
            'cannot be checked.'),
      );
    }
    final quote = verifyTdxQuote(
      checks.guard(quoteTitle, () => hexOrBase64(quoteText)),
      env.anchors,
      checks,
    );
    await checkIntelPlatform(env, checks, quote);
    checks.require(
      bytesEqual(
        quote.reportData.sublist(0, 32),
        enclave42Binding(nonce, keyText),
      ),
      tr('The encryption key is bound to the quote (report_data)'),
      tr('The key is not the one the hardware vouched for.'),
    );

    if (!ownNonce) {
      checks.skip(
        tr('Freshness of the quote'),
        tr('The Enclave42 server picks the one-time number, so the device '
            'cannot prove that the quote was made just now.'),
      );
    }
    checks
      ..skip(
        tr('NVIDIA GPU attestation'),
        tr('Not checked: the app does not know how Enclave42 passes this '
            'data.'),
      )
      ..skip(
        tr('Model name'),
        tr('The hardware does not vouch for it: the server itself says '
            'which model replies.'),
      )
      ..skip(
        tr('Integrity of the stream'),
        tr('The parts of the reply are not numbered: the server can skip, '
            'reorder or repeat them unnoticed.'),
      )
      ..skip(
        tr('Open data'),
        tr('Enclave42 sees the model name, the request size and the token '
            'usage.'),
      )
      ..enclaveKey(key);
    return Enclave42Session._(checks.report(), id, executionModel, key);
  }

  @override
  Future<http.StreamedResponse> send(Env env, ChatCall call) async {
    final kem = PqcKem.kyber768;
    final (replyKey, replySecret) = kem.generateKeyPair();
    final (kemCiphertext, shared) = kem.encapsulate(_key);
    final body = gzip.encode(
      utf8.encode(
        jsonEncode({
          ...call.json,
          'model': _model,
          'e2e_response_pk': base64.encode(replyKey),
        }),
      ),
    );
    final nonce = randomBytes(12);
    final sealed = await chachaSeal(
      await enclave42Key(shared, kemCiphertext, Enclave42Key.request),
      nonce,
      body,
    );

    final response = await env.inner.send(
      call.outgoing(concat([kemCiphertext, nonce, sealed]), {
        'content-type': 'application/octet-stream',
        'X-Confidential-Session-Id': _id,
        'Idempotency-Key': hex(randomBytes(16)),
      }),
    );
    return passError(response) ??
        rebody(
          response,
          decodeStream(response.stream, _Enclave42Decoder(replySecret)),
          contentType: 'text/event-stream',
        );
  }
}

/// The decrypted fragments, joined, are the model server's own SSE stream.
class _Enclave42Decoder extends SseEventDecoder {
  _Enclave42Decoder(this._secret);
  final Uint8List _secret;
  Uint8List? _key;

  /// The end of the decrypted text so far, to see the inner `[DONE]`. The
  /// outer end marker is not encrypted and proves nothing.
  var _tail = '';
  static final _innerDone = RegExp(r'(^|\n)data: ?\[DONE\]\s*$');

  @override
  bool get namedEvents => true;

  @override
  Future<void> onData(String data, Emit emit) async {
    final json = jsonDecode(data) as Map<String, dynamic>;
    switch (event) {
      case 'init':
        if (_key != null) _broken(tr('the reply started twice'));
        final kemCiphertext = _bytes(json);
        if (kemCiphertext.length != _kemCiphertext) {
          _broken(tr('wrong reply key'));
        }
        _key = await enclave42Key(
          PqcKem.kyber768.decapsulate(_secret, kemCiphertext),
          kemCiphertext,
          Enclave42Key.stream,
        );
      case 'chunk':
        final key = _key;
        if (key == null) _broken(tr('a part before the start of the reply'));
        final raw = _bytes(json);
        final plain = await chachaOpen(
          key,
          raw.sublist(0, 12),
          raw.sublist(12),
        );
        final text = _tail + latin1.decode(plain);
        _tail = text.length > 64 ? text.substring(text.length - 64) : text;
        emit(plain);
      case 'usage':
        break; // Not encrypted, so not shown.
      case 'error':
        final code = json['code'];
        final known =
            code is String && RegExp(r'^[a-z0-9_]{1,64}$').hasMatch(code);
        throw ConfidentialException(
          tr('Enclave42 ended the reply with an error{0}',
              [known ? ' ($code)' : '']),
        );
      case 'done':
        if (!_innerDone.hasMatch(_tail)) _broken(tr('the reply was cut off'));
        done = true;
      default:
        _broken(tr('unprotected data'));
    }
  }

  static Uint8List _bytes(Map<String, dynamic> json) =>
      base64.decode(json['ciphertext_base64'] as String);

  static Never _broken(String what) =>
      throw ConfidentialException(tr('The reply was rejected: {0}', [what]));
}
