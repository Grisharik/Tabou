/// What every protocol gets and returns.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../core/contracts.dart';
import '../core/models.dart';
import '../l10n/l10n.dart';
import 'anchors.dart';
import 'checks.dart';

const _attestationTimeout = Duration(seconds: 30);
const _sourceTimeout = Duration(seconds: 15);
const _maxSourceReply = 4 * 1024 * 1024;

Map<CheckSource, String> get _sourceNames => {
  CheckSource.intel: 'Intel',
  CheckSource.amd: 'AMD',
  CheckSource.nvidia: 'NVIDIA',
  CheckSource.registries: tr('Docker Hub and GHCR'),
};

/// A third party did not give what a check needs.
class SourceUnavailable implements Exception {
  const SourceUnavailable(this.message, [this.status]);

  /// The HTTP status, if there was an answer.
  final int? status;

  /// Translated, user-facing.
  final String message;
}

typedef SourceReply = ({Uint8List bytes, Map<String, String> headers});

/// Public, signed documents of third parties, kept in memory so that they are
/// not asked again with every check.
class SourceCache {
  final _replies = <Uri, (DateTime, SourceReply)>{};

  /// What is known about a container image, by `name@digest`. The digest fixes
  /// the image, so an answer stays true.
  final images = <String, String?>{};
}

class Env {
  Env(
    this.provider,
    this.inner,
    this.anchors,
    this.now, {
    this.policy = const VerifyPolicy(),
    SourceCache? cache,
  }) : cache = cache ?? SourceCache();
  final ProviderConfig provider;
  final http.Client inner;
  final TrustAnchors anchors;
  final DateTime Function() now;
  final VerifyPolicy policy;
  final SourceCache cache;

  Checks checks(PrivacyMode mode, String modelId) =>
      Checks(mode, modelId, now(), strict: policy.strict);

  /// Why the steps that need [source] are skipped, or null if it may be asked.
  String? turnedOff(CheckSource source) => policy.allows(source)
      ? null
      : tr('Requests to {0} are turned off in the “Network security” '
          'settings.', [_sourceNames[source]]);

  /// Asks a third party. Nothing that identifies the user, the provider or
  /// the conversation goes along. Throws only [SourceUnavailable].
  Future<SourceReply> ask(
    CheckSource source,
    Uri uri, {
    Object? post,
    Map<String, String> headers = const {},
    Duration? keep,
    int redirects = 0,
  }) async {
    if (turnedOff(source) case final reason?) throw SourceUnavailable(reason);
    if (uri.scheme != 'https') {
      throw SourceUnavailable(tr('Unsafe address.'));
    }
    if (cache._replies[uri] case (final time, final reply)? when keep != null) {
      final age = now().difference(time);
      if (!age.isNegative && age < keep) return reply;
    }
    final abort = Completer<void>();
    final request =
        http.AbortableRequest(
            post == null ? 'GET' : 'POST',
            uri,
            abortTrigger: abort.future,
          )
          ..followRedirects = false
          ..headers.addAll(headers);
    if (post != null) {
      request
        ..headers['content-type'] = 'application/json'
        ..bodyBytes = utf8.encode(jsonEncode(post));
    }
    final (int, SourceReply) result;
    try {
      result = await () async {
        final response = await inner.send(request);
        final body = BytesBuilder(copy: false);
        await for (final chunk in response.stream) {
          body.add(chunk);
          if (body.length > _maxSourceReply) throw const FormatException();
        }
        return (
          response.statusCode,
          (bytes: body.takeBytes(), headers: response.headers),
        );
      }().timeout(_sourceTimeout);
    } catch (_) {
      if (!abort.isCompleted) abort.complete();
      throw SourceUnavailable(tr('{0} does not respond.', [uri.host]));
    }
    final (status, reply) = result;
    final location = reply.headers['location'];
    if (redirects > 0 && status >= 300 && status < 400 && location != null) {
      final target = Uri.tryParse(location);
      if (target != null) {
        // The new address carries its own permission; tokens stay behind.
        return ask(source, uri.resolveUri(target), redirects: redirects - 1);
      }
    }
    if (status != 200) {
      throw SourceUnavailable(tr('{0} answered with code {1}.',
          [uri.host, status]), status);
    }
    if (keep != null) cache._replies[uri] = (now(), reply);
    return reply;
  }

  /// Downloads an attestation document, or creates one when [post] holds a
  /// JSON body to send: no redirects, bounded size. The API
  /// key is attached only when [withKey] is set, and only to the base URL's
  /// own origin; other origins are only for public collateral and keys.
  Future<Uint8List> fetch(
    Uri uri,
    Checks checks, {
    required bool withKey,
    required int maxBytes,
    Object? post,
    void Function(Map<String, String> headers)? onHeaders,
  }) async {
    final title = tr('Getting the attestation');
    final base = Uri.parse(provider.baseUrl);
    if (withKey && uri.origin != base.origin) {
      throw ArgumentError('the key belongs to another origin');
    }
    final abort = Completer<void>();
    final request =
        http.AbortableRequest(
            post == null ? 'GET' : 'POST',
            uri,
            abortTrigger: abort.future,
          )
          ..followRedirects = false
          ..headers['accept'] = 'application/json';
    if (post != null) {
      request
        ..headers['content-type'] = 'application/json'
        ..bodyBytes = utf8.encode(jsonEncode(post));
    }
    if (withKey && provider.apiKey.trim().isNotEmpty) {
      request.headers['authorization'] = 'Bearer ${provider.apiKey.trim()}';
    }
    final (int, List<int>?) result;
    try {
      result = await () async {
        final response = await inner.send(request);
        onHeaders?.call(response.headers);
        final body = BytesBuilder(copy: false);
        await for (final chunk in response.stream) {
          body.add(chunk);
          if (body.length > maxBytes) return (response.statusCode, null);
        }
        return (response.statusCode, body.takeBytes());
      }().timeout(_attestationTimeout);
    } catch (_) {
      if (!abort.isCompleted) abort.complete();
      checks.fail(title, tr('No connection to the provider’s server.'));
    }
    final (status, body) = result;
    if (status != 200 && !(post != null && status == 201)) {
      checks.fail(title, switch (status) {
        401 => tr('The provider did not accept the API key (code 401).'),
        402 => tr('Not enough money on the provider account (code 402).'),
        _ => tr('The server answered with code {0}.', [status]),
      });
    }
    if (body == null) checks.fail(title, tr('The document is too large.'));
    return Uint8List.fromList(body);
  }

  Map<String, dynamic> json(Uint8List bytes, Checks checks) => checks.guard(
    tr('Reading the attestation'),
    () => jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
  );
}

/// The plaintext `POST {baseUrl}/chat/completions` made by the caller.
class ChatCall {
  ChatCall(this.original, this.body, this.json);
  final http.BaseRequest original;
  final Uint8List body;
  final Map<String, dynamic> json;

  /// The same request with a protected body. Only headers that cannot carry
  /// conversation content are copied.
  http.Request outgoing(
    Uint8List bytes, [
    Map<String, String> extra = const {},
  ]) {
    final abort = switch (original) {
      http.Abortable(:final abortTrigger) => abortTrigger,
      _ => null,
    };
    final request = abort == null
        ? http.Request('POST', original.url)
        : http.AbortableRequest('POST', original.url, abortTrigger: abort);
    for (final MapEntry(:key, :value) in original.headers.entries) {
      if (const {
        'authorization',
        'accept',
        'content-type',
        'user-agent',
      }.contains(key.toLowerCase())) {
        request.headers[key] = value;
      }
    }
    request
      ..headers.addAll(extra)
      ..followRedirects = false
      ..bodyBytes = bytes;
    return request;
  }
}

/// A verified enclave that requests can be protected for.
abstract class Session {
  Session(this.report);
  final AttestationReport report;

  /// False when the provider issues a new key for every request.
  bool get reusable => true;

  Future<http.StreamedResponse> send(Env env, ChatCall call);
}

/// [response] with its body replaced by decrypted data.
http.StreamedResponse rebody(
  http.StreamedResponse response,
  Stream<List<int>> body, {
  String? contentType,
}) => http.StreamedResponse(
  body,
  response.statusCode,
  request: response.request,
  headers: contentType == null
      ? response.headers
      : {'content-type': contentType},
  reasonPhrase: response.reasonPhrase,
);

/// Error responses come from whatever sits on the path and are only shown as
/// errors, never as a reply. Anything else that is not a 200 is refused.
/// Returns null when the body must be decrypted.
http.StreamedResponse? passError(http.StreamedResponse response) {
  if (response.statusCode == 200) return null;
  if (response.statusCode >= 400) {
    var left = 64 * 1024;
    return rebody(
      response,
      response.stream.map((chunk) {
        final part = chunk.length > left ? chunk.sublist(0, left) : chunk;
        left -= part.length;
        return part;
      }),
    );
  }
  response.stream.listen(null).cancel().ignore();
  throw ConfidentialException(
    tr('Unexpected response code {0}: the reply was rejected',
        [response.statusCode]),
  );
}
