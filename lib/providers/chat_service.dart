import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/contracts.dart';
import '../core/models.dart';
import '../l10n/l10n.dart';
import 'anthropic.dart';
import 'api.dart';
import 'errors.dart';
import 'openai.dart';
import 'sse.dart';
import 'transport.dart';
import 'url.dart';

const _maxBodyBytes = 16 * 1024 * 1024;
const _maxErrorBytes = 64 * 1024;
const _modelsTimeout = Duration(seconds: 60);
final _enclave42Catalog = Uri.parse('https://enclave42.com/api/public/catalog');

/// [ChatService] over HTTP. Every call gets its own client, closed when the
/// call ends or its subscription is cancelled.
class HttpChatService implements ChatService {
  HttpChatService({
    required this.gateway,
    http.Client Function()? clientFactory,
    this.idleTimeout = const Duration(minutes: 5),
  }) : _newClient = clientFactory ?? defaultHttpClient;

  final ConfidentialGateway gateway;
  final http.Client Function() _newClient;

  /// Longest silence tolerated while waiting for headers or the next chunk.
  /// Generous: reasoning models can think without sending anything.
  final Duration idleTimeout;

  @override
  Stream<ChatEvent> send(ProviderConfig provider, ChatRequest request) {
    late final StreamController<ChatEvent> out;
    StreamSubscription<ChatEvent>? events;
    final clients = <http.Client>[];
    void closeClients() {
      for (final c in clients.reversed) {
        c.close();
      }
    }

    out = StreamController<ChatEvent>(
      onListen: () {
        events = _reply(provider, request, clients, out.add).listen(
          out.add,
          onError: (Object e, StackTrace s) =>
              out.addError(mapError(e, provider.apiKey.trim()), s),
          onDone: () {
            closeClients();
            out.close();
          },
          cancelOnError: false,
        );
      },
      onPause: () => events?.pause(),
      onResume: () => events?.resume(),
      onCancel: () {
        // Closing first tears down the socket, which is what wakes up a
        // generator still waiting for headers or data. Its cancellation is not
        // awaited: a pending connect may never resolve.
        closeClients();
        events?.cancel().ignore();
      },
    );
    return out.stream;
  }

  Stream<ChatEvent> _reply(
    ProviderConfig provider,
    ChatRequest request,
    List<http.Client> clients,
    void Function(ChatEvent) emitNow,
  ) async* {
    final confidential = provider.privacy.isConfidential;
    _checkConfidentialKind(provider);
    final base = _baseUrl(provider);
    final key = _apiKey(provider);

    var client = _open(clients);
    AttestationReport? report;
    if (confidential) {
      client = gateway.wrap(provider, client, onAttestation: (r) {
        if (identical(report, r)) return;
        report = r;
        emitNow(AttestationEvent(r));
      });
      clients.add(client);
    }

    final openAi = provider.kind == ApiKind.openai;
    final httpRequest = openAi
        ? openAiChatRequest(base, key, request)
        : anthropicChatRequest(base, key, request);
    if (provider.grokSubscription) httpRequest.headers.addAll(_ownName);
    final response = await client.send(httpRequest).timeout(idleTimeout);
    final body = response.stream.timeout(idleTimeout);

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw httpError(response.statusCode, await _errorBody(body), key,
          subscription: provider.grokSubscription);
    }
    // Fail closed: nothing is shown as protected without a passing report.
    if (confidential && !(report?.ok ?? false)) {
      throw ConfidentialException(
          tr('The check of the protected environment failed, the reply was '
              'rejected'),
          report: report);
    }

    final ids = callIds(request.messages);
    final parser =
        openAi ? OpenAiReplyParser(ids) : AnthropicReplyParser(ids);
    final type = (response.headers['content-type'] ?? '').toLowerCase();
    if (type.contains('text/html')) {
      throw ProviderException(
          tr('The server returned a web page instead of an API response: '
              'check the address'));
    }
    if (type.contains('application/json')) {
      final json = jsonDecode(utf8.decode(await _collect(body, _maxBodyBytes)));
      for (final event in parser.addMessage(json)) {
        yield event;
      }
      return;
    }

    final sse = SseDecoder();
    await for (final chunk
        in body.transform(const Utf8Decoder(allowMalformed: true))) {
      for (final message in sse.add(chunk)) {
        for (final event in parser.add(message)) {
          yield event;
        }
        if (parser.done) return;
      }
    }
    try {
      for (final message in sse.close()) {
        for (final event in parser.add(message)) {
          yield event;
        }
      }
    } on FormatException {
      throw ProviderException(interruptedMessage);
    }
    if (!parser.complete) throw ProviderException(interruptedMessage);
  }

  @override
  Future<List<ModelInfo>> fetchModels(ProviderConfig provider) async {
    final clients = <http.Client>[];
    var key = '';
    try {
      final base = _baseUrl(provider);
      key = _apiKey(provider);
      final client = _open(clients);
      if (provider.kind == ApiKind.openai) {
        if (provider.privacy == PrivacyMode.premE2ee) {
          return parsePremModels(await _getJson(client,
              Uri.parse('$base/models?type=CHAT'), openAiHeaders(key), key));
        }
        if (Uri.parse(base).host == 'api.x.ai') {
          final subscription = provider.grokSubscription;
          return parseGrokModels(await _getJson(
              client,
              Uri.parse('$base/models'),
              {...openAiHeaders(key), if (subscription) ..._ownName},
              key,
              subscription: subscription));
        }
        try {
          return parseOpenAiModels(await _getJson(
              client, Uri.parse('$base/models'), openAiHeaders(key), key));
        } on Object catch (e) {
          final badKey = e is ProviderException && e.statusCode == 401;
          if (Uri.parse(base).host != 'api.enclave42.com' || badKey) rethrow;
          // Enclave42 documents only its public catalogue; no key is sent.
          return parseOpenAiModels(
              await _getJson(client, _enclave42Catalog, const {}, key));
        }
      }
      final models = <ModelInfo>[];
      final seen = <String>{};
      String? after;
      do {
        final uri = Uri.parse('$base/models').replace(
            queryParameters: {'limit': '1000', 'after_id': ?after});
        final page = parseAnthropicModels(
            await _getJson(client, uri, anthropicHeaders(key), key));
        models.addAll(page.models);
        after = page.nextAfterId;
        // A server that repeats a cursor would loop forever.
      } while (after != null && seen.add(after) && seen.length < 50);
      return sortedModels(models);
    } catch (e) {
      throw mapError(e, key);
    } finally {
      for (final c in clients) {
        c.close();
      }
    }
  }

  @override
  Future<AttestationReport> verify(
      ProviderConfig provider, String modelId) async {
    final clients = <http.Client>[];
    try {
      _checkConfidentialKind(provider);
      _baseUrl(provider);
      return await gateway.verify(provider, modelId, _open(clients));
    } catch (e) {
      throw mapError(e, provider.apiKey.trim());
    } finally {
      for (final c in clients) {
        c.close();
      }
    }
  }

  http.Client _open(List<http.Client> clients) {
    final client = GuardedClient(_newClient());
    clients.add(client);
    return client;
  }

  Future<Object?> _getJson(http.Client client, Uri uri,
      Map<String, String> headers, String key,
      {bool subscription = false}) async {
    final request = http.Request('GET', uri)
      ..headers.addAll({'accept': 'application/json', ...headers});
    final response = await client.send(request).timeout(_modelsTimeout);
    final body = response.stream.timeout(_modelsTimeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw httpError(response.statusCode, await _errorBody(body), key,
          subscription: subscription);
    }
    return jsonDecode(utf8.decode(await _collect(body, _maxBodyBytes)));
  }

  /// xAI decides which programs may use a subscription, so it is told which
  /// one this is.
  static const _ownName = {'user-agent': 'Tabou'};

  static void _checkConfidentialKind(ProviderConfig p) {
    if (p.privacy.isConfidential && p.kind == ApiKind.anthropic) {
      throw ConfidentialException(
          tr('E2EE and TEE are supported only for OpenAI-compatible '
              'providers'));
    }
  }

  static String _baseUrl(ProviderConfig p) {
    final problem = validateBaseUrl(p.baseUrl);
    if (problem != null) throw ProviderException(problem);
    return normalizeBaseUrl(p.baseUrl);
  }

  static String _apiKey(ProviderConfig p) {
    final key = p.apiKey.trim();
    // dart:io would reject these with an exception that quotes the header.
    if (key.codeUnits.any((c) => c < 0x20 || c > 0x7e)) {
      throw ProviderException(tr('The API key contains characters '
          'that are not allowed'));
    }
    return key;
  }

  static Future<List<int>> _collect(Stream<List<int>> body, int limit) async {
    final bytes = <int>[];
    await for (final chunk in body) {
      if (bytes.length + chunk.length > limit) {
        throw const SseOverflowException();
      }
      bytes.addAll(chunk);
    }
    return bytes;
  }

  /// Best effort: the status code matters more than a broken error body.
  static Future<String> _errorBody(Stream<List<int>> body) async {
    final bytes = <int>[];
    try {
      await for (final chunk in body) {
        bytes.addAll(chunk);
        if (bytes.length >= _maxErrorBytes) break;
      }
    } on Exception {
      // Keep what arrived.
    }
    return utf8.decode(bytes, allowMalformed: true);
  }
}
