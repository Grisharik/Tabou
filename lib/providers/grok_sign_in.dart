import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/contracts.dart';
import '../core/models.dart';
import '../l10n/l10n.dart';
import 'errors.dart';
import 'transport.dart';

/// Where the user confirms a sign-in, and the code the page shows or asks for.
class DeviceCode {
  const DeviceCode({
    required this.page,
    required this.userCode,
    required this.secret,
    required this.interval,
    required this.lifetime,
  });
  final Uri page;
  final String userCode;

  /// Exchanged for the tokens; never shown.
  final String secret;
  final Duration interval;
  final Duration lifetime;
}

/// The refresh token no longer works: only a new sign-in helps.
class SignInExpiredException extends ProviderException {
  SignInExpiredException()
    : super(
        tr('The xAI sign-in has expired: sign in again in the provider '
            'settings'),
      );
}

/// Signs in to xAI with a Grok subscription: the OAuth device flow (RFC 8628)
/// on the client that xAI shares with other programs, as OpenCode does. Tabou
/// gives its own name in every request.
class GrokSignIn {
  GrokSignIn({
    http.Client Function()? clientFactory,
    Future<void> Function(Duration)? sleep,
  }) : _newClient = clientFactory ?? defaultHttpClient,
       _sleep = sleep ?? Future<void>.delayed;

  final http.Client Function() _newClient;
  final Future<void> Function(Duration) _sleep;

  static const _clientId = 'b1a00492-073a-47ea-816f-4c329264a828';
  static const _scope =
      'openid profile email offline_access grok-cli:access api:access';
  static final _codeUrl = Uri.parse('https://auth.x.ai/oauth2/device/code');
  static final _tokenUrl = Uri.parse('https://auth.x.ai/oauth2/token');
  static const _timeout = Duration(seconds: 30);

  /// The user is away in the browser, confirming a sign-in.
  bool get isWaiting => _waiting;
  bool _waiting = false;

  Future<DeviceCode> begin() async {
    final (status, json) = await _post(_codeUrl, {
      'client_id': _clientId,
      'scope': _scope,
      'referrer': 'tabou',
    });
    if (status != 200) throw _error(status, json);
    final page = Uri.tryParse(
      '${json['verification_uri_complete'] ?? json['verification_uri']}',
    );
    if (json
        case {
          'device_code': final String secret,
          'user_code': final String userCode,
        }
        when page != null && _isXai(page)) {
      return DeviceCode(
        page: page,
        userCode: userCode,
        secret: secret,
        interval: _seconds(json['interval'], 5),
        lifetime: _seconds(json['expires_in'], 300),
      );
    }
    throw ProviderException(badResponseMessage);
  }

  /// Waits until the user has confirmed [code] in the browser. Returns null
  /// when [cancelled] turns true.
  Future<Account?> wait(DeviceCode code, bool Function() cancelled) async {
    final elapsed = Stopwatch()..start();
    var interval = code.interval;
    _waiting = true;
    try {
      while (elapsed.elapsed < code.lifetime) {
        await _sleep(interval);
        if (cancelled()) return null;
        final int status;
        final Map<String, Object?> json;
        try {
          (status, json) = await _post(_tokenUrl, {
            'grant_type': 'urn:ietf:params:oauth:grant-type:device_code',
            'client_id': _clientId,
            'device_code': code.secret,
          });
        } on ProviderException {
          // Android may cut the network while the browser is in front.
          continue;
        }
        if (cancelled()) return null;
        if (status == 200) return _account(json);
        switch (json['error']) {
          case 'authorization_pending':
            break;
          case 'slow_down':
            interval += const Duration(seconds: 5);
          case 'access_denied' || 'authorization_denied':
            throw ProviderException(tr('The sign-in was declined on '
                'the xAI page'));
          case 'expired_token':
            throw ProviderException(_expired);
          default:
            if (status < 500) throw _error(status, json);
        }
      }
      throw ProviderException(_expired);
    } finally {
      _waiting = false;
    }
  }

  static String get _expired => tr('The time to sign in ran out, try again');

  /// A refresh token works once, so the answer must be saved.
  Future<Account> refresh(Account account) async {
    final (status, json) = await _post(_tokenUrl, {
      'grant_type': 'refresh_token',
      'client_id': _clientId,
      'refresh_token': account.refreshToken,
    });
    if (status == 200) return _account(json, account.refreshToken);
    if (json['error'] == 'invalid_grant' || status == 401) {
      throw SignInExpiredException();
    }
    throw _error(status, json);
  }

  Account _account(Map<String, Object?> json, [String? oldRefresh]) {
    final access = json['access_token'];
    final refresh = json['refresh_token'] ?? oldRefresh;
    if (access is! String ||
        access.isEmpty ||
        refresh is! String ||
        refresh.isEmpty) {
      throw ProviderException(badResponseMessage);
    }
    return Account(
      accessToken: access,
      refreshToken: refresh,
      expiresAt: DateTime.now().add(_seconds(json['expires_in'], 3600)),
    );
  }

  Future<(int, Map<String, Object?>)> _post(
    Uri uri,
    Map<String, String> form,
  ) async {
    final client = GuardedClient(_newClient());
    try {
      final request = http.Request('POST', uri)
        ..headers.addAll({'accept': 'application/json', 'user-agent': 'Tabou'})
        ..bodyFields = form;
      final response = await http.Response.fromStream(
        await client.send(request),
      ).timeout(_timeout);
      Object? json;
      try {
        json = jsonDecode(utf8.decode(response.bodyBytes));
      } on FormatException {
        // An error page of a proxy: the status says enough.
      }
      return (
        response.statusCode,
        json is Map ? json.cast<String, Object?>() : const <String, Object?>{},
      );
    } catch (e) {
      throw mapError(e, '');
    } finally {
      client.close();
    }
  }

  static ProviderException _error(int status, Map<String, Object?> json) {
    final detail = cleanServerMessage(
      '${json['error_description'] ?? json['error'] ?? ''}',
      '',
    );
    return ProviderException(
      tr('xAI did not accept the sign-in request (HTTP {0}){1}',
          [status, detail.isEmpty ? '' : ': $detail']),
      statusCode: status,
    );
  }

  static Duration _seconds(Object? value, int fallback) {
    final n = switch (value) {
      num() => value.toInt(),
      String() => int.tryParse(value) ?? 0,
      _ => 0,
    };
    return Duration(seconds: n > 0 ? n : fallback);
  }

  /// The page opens in the browser, so its address must really be xAI's.
  static bool _isXai(Uri uri) =>
      uri.scheme == 'https' &&
      uri.userInfo.isEmpty &&
      const [
        'x.ai',
        'grok.com',
      ].any((d) => uri.host == d || uri.host.endsWith('.$d'));
}
