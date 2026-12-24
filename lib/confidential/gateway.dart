import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../core/contracts.dart';
import '../core/models.dart';
import '../l10n/l10n.dart';
import '../providers/url.dart';
import 'anchors.dart';
import 'enclave42.dart';
import 'near.dart';
import 'prem.dart';
import 'session.dart';
import 'tee.dart';
import 'tinfoil.dart';
import 'venice.dart';

const _maxRequest = 32 * 1024 * 1024;

/// Attests confidential providers and protects request and response bodies.
/// Every failure is a [ConfidentialException]; nothing is ever downgraded.
class DefaultConfidentialGateway implements ConfidentialGateway {
  DefaultConfidentialGateway({Future<VerifyPolicy> Function()? policy})
    : _anchors = TrustAnchors.production(),
      _now = DateTime.now,
      _policy = policy ?? _defaultPolicy;

  @visibleForTesting
  DefaultConfidentialGateway.forTesting(
    this._anchors,
    this._now, [
    this._policy = _defaultPolicy,
  ]);

  static Future<VerifyPolicy> _defaultPolicy() async => const VerifyPolicy();

  /// Read again for every request, so that a change applies at once.
  final Future<VerifyPolicy> Function() _policy;
  final _sources = SourceCache();

  final TrustAnchors _anchors;
  final DateTime Function() _now;
  final _sessions = <String, Session>{};

  @override
  http.Client wrap(
    ProviderConfig provider,
    http.Client inner, {
    required void Function(AttestationReport report) onAttestation,
  }) => _ConfidentialClient(this, _normalized(provider), inner, onAttestation);

  @override
  Future<AttestationReport> verify(
    ProviderConfig provider,
    String modelId,
    http.Client inner,
  ) async {
    final normalized = _normalized(provider);
    _checkProvider(normalized);
    final session = await _attest(
      normalized,
      modelId,
      inner,
      await _currentPolicy(),
    );
    return session.report;
  }

  /// The same spelling of the base URL that the API adapters build on.
  static ProviderConfig _normalized(ProviderConfig p) =>
      p.copyWith(baseUrl: normalizeBaseUrl(p.baseUrl));

  static void _checkProvider(ProviderConfig p) {
    final uri = Uri.tryParse(p.baseUrl);
    final loopback = const {
      'localhost',
      '127.0.0.1',
      '::1',
    }.contains(uri?.host);
    if (p.privacy == PrivacyMode.standard ||
        p.kind != ApiKind.openai ||
        uri == null ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        !(uri.scheme == 'https' || (uri.scheme == 'http' && loopback))) {
      throw ConfidentialException(
        tr('The protected mode needs an OpenAI-compatible provider with an '
            'https:// address'),
      );
    }
  }

  Future<VerifyPolicy> _currentPolicy() async {
    try {
      return await _policy();
    } catch (_) {
      throw ConfidentialException(
        tr('Could not read the settings of the protection check'),
      );
    }
  }

  String _cacheKey(ProviderConfig p, String modelId, VerifyPolicy policy) =>
      jsonEncode([
        p.id,
        p.privacy.name,
        p.baseUrl,
        modelId,
        policy.strict,
        for (final s in CheckSource.values) policy.allows(s),
      ]);

  Future<Session> _attest(
    ProviderConfig provider,
    String modelId,
    http.Client inner,
    VerifyPolicy policy,
  ) async {
    final env = Env(
      provider,
      inner,
      _anchors,
      _now,
      policy: policy,
      cache: _sources,
    );
    final key = _cacheKey(provider, modelId, policy);
    _sessions.remove(key);
    try {
      final session = switch (provider.privacy) {
        PrivacyMode.teeAttested => await TeeSession.attest(env, modelId),
        PrivacyMode.veniceE2ee => await VeniceSession.attest(env, modelId),
        PrivacyMode.nearE2ee => await NearSession.attest(env, modelId),
        PrivacyMode.tinfoilE2ee => await TinfoilSession.attest(env, modelId),
        PrivacyMode.enclave42E2ee => await Enclave42Session.attest(
          env,
          modelId,
        ),
        PrivacyMode.premE2ee => await PremSession.attest(env, modelId),
        PrivacyMode.standard => throw ConfidentialException(
          tr('The provider is not a protected one'),
        ),
      };
      if (session.reusable) _sessions[key] = session;
      return session;
    } on ConfidentialException {
      rethrow;
    } catch (_) {
      throw ConfidentialException(
        tr('Could not check the protected environment'),
      );
    }
  }

  Future<Session> _session(
    ProviderConfig provider,
    String modelId,
    http.Client inner,
    VerifyPolicy policy,
  ) async {
    final cached = _sessions[_cacheKey(provider, modelId, policy)];
    if (cached != null) {
      final age = _now().difference(cached.report.verifiedAt);
      // A clock set backwards must not extend the lifetime.
      if (!age.isNegative && age < policy.reuse) return cached;
    }
    return _attest(provider, modelId, inner, policy);
  }
}

class _ConfidentialClient extends http.BaseClient {
  _ConfidentialClient(
    this._gateway,
    this._provider,
    this._inner,
    this._onAttestation,
  );
  final DefaultConfidentialGateway _gateway;
  final ProviderConfig _provider;
  final http.Client _inner;
  final void Function(AttestationReport) _onAttestation;

  @override
  void close() => _inner.close();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    DefaultConfidentialGateway._checkProvider(_provider);
    final base = _provider.baseUrl;
    final url = request.url;
    if (request.method == 'GET' &&
        url.replace(query: '').toString() ==
            Uri.parse('$base/models').replace(query: '').toString()) {
      request.followRedirects = false;
      return _inner.send(request);
    }
    if (request.method != 'POST' ||
        url != Uri.parse('$base/chat/completions')) {
      throw ConfidentialException(
        tr('This request cannot be protected, so it was not sent'),
      );
    }

    final body = await request.finalize().toBytes();
    final ChatCall call;
    final String model;
    try {
      if (body.length > _maxRequest) throw const FormatException('too large');
      final json = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
      model = json['model'] as String;
      if (json['stream'] != true) throw const FormatException('not streaming');
      call = ChatCall(request, body, json);
    } catch (_) {
      throw ConfidentialException(
        tr('Such a request cannot be protected, so it was not sent'),
      );
    }

    final policy = await _gateway._currentPolicy();
    final key = _gateway._cacheKey(_provider, model, policy);
    var session = await _gateway._session(_provider, model, _inner, policy);
    _onAttestation(session.report);

    ConfidentialException failed(ConfidentialException e) {
      // The enclave may have restarted with a new key: attest again next time.
      _gateway._sessions.remove(key);
      return ConfidentialException(
        e.message,
        report: e.report ?? session.report,
      );
    }

    final env = Env(_provider, _inner, _gateway._anchors, _gateway._now);
    // Checked just now, or some time ago for an earlier message?
    final reused =
        _gateway._now().difference(session.report.verifiedAt) >
        const Duration(minutes: 1);
    http.StreamedResponse response;
    try {
      response = await session.send(env, call);
      if (reused && _keyRefused(response.statusCode)) {
        // The server has probably restarted and has another key. It refused
        // the message, so sending it again does not repeat anything.
        response.stream.listen(null).cancel().ignore();
        session = await _gateway._attest(_provider, model, _inner, policy);
        _onAttestation(session.report);
        response = await session.send(env, call);
      }
    } on ConfidentialException catch (e) {
      throw failed(e);
    } on http.ClientException {
      rethrow;
    } catch (_) {
      throw failed(
        ConfidentialException(
          tr('Could not protect the request or read the reply'),
        ),
      );
    }
    if (_keyRefused(response.statusCode) || response.statusCode >= 500) {
      _gateway._sessions.remove(key);
    }
    return rebody(
      response,
      response.stream.handleError(
        (Object e) => throw failed(e as ConfidentialException),
        test: (e) => e is ConfidentialException,
      ),
    );
  }
}

/// Whether an answer may mean that the server no longer has the checked key,
/// rather than a problem with the account or its limits.
bool _keyRefused(int status) =>
    status >= 400 &&
    status < 500 &&
    !const {401, 402, 403, 408, 413, 429}.contains(status);
