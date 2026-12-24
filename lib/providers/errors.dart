import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../core/contracts.dart';
import '../l10n/l10n.dart';
import 'sse.dart';

/// An error object sent by the provider inside a successful response.
class ServerError implements Exception {
  const ServerError(this.message);
  final String message;
}

String get interruptedMessage => tr('The connection was lost: the reply is '
    'incomplete');
String get badResponseMessage => tr('Invalid server response');

/// The provider's own error text: redacted first, so that cutting it to length
/// can never leave a part of the key behind.
String cleanServerMessage(String text, String apiKey) {
  var s = text.trim();
  if (apiKey.length >= 4) s = s.replaceAll(apiKey, '***');
  if (s.length > 300) s = '${s.substring(0, 300)}…';
  return s;
}

/// Finds the message in the usual error shapes; empty when there is none.
String errorText(Object? json) {
  if (json is String) return json;
  if (json is List && json.isNotEmpty) return errorText(json.first);
  if (json is Map) {
    for (final key in const ['error', 'message', 'detail']) {
      final found = errorText(json[key]);
      if (found.isNotEmpty) return found;
    }
  }
  return '';
}

String _bodyMessage(String body) {
  try {
    return errorText(jsonDecode(body));
  } on FormatException {
    // HTML error pages are noise for the user.
    return body.trimLeft().startsWith('<') ? '' : body;
  }
}

/// [subscription] when a signed-in account is used instead of an API key.
ProviderException httpError(int status, String body, String apiKey,
    {bool subscription = false}) {
  if (body.contains('model_requires_confidential_pipeline')) {
    return ProviderException(
      tr('This model accepts only encrypted requests: choose the Enclave42 '
          'E2EE protection in the provider settings (HTTP {0})',
          [status]),
      statusCode: status,
    );
  }
  final what = switch (status) {
    >= 300 && < 400 =>
      tr('The server redirects the request to another address: enter the '
          'final address in the settings'),
    400 => tr('The server rejected the request'),
    401 when subscription =>
      tr('xAI did not accept the sign-in: sign out and in again in the '
          'provider settings'),
    402 || 403 when subscription =>
      tr('xAI did not give access with the subscription: it is not active, '
          'the limit is used up, or the plan does not cover third-party apps'),
    401 || 403 => tr('Access denied: check the API key'),
    402 => tr('Not enough money on the provider account'),
    404 => tr('Not found: check the server address and the model name'),
    408 => tr('Timed out'),
    413 => tr('The request is too large'),
    429 => tr('Too many requests, try again later'),
    >= 500 => tr('Error on the server’s side'),
    _ => tr('Server error'),
  };
  final detail = cleanServerMessage(_bodyMessage(body), apiKey);
  return ProviderException(
    '$what (HTTP $status)${detail.isEmpty ? '' : ': $detail'}',
    statusCode: status,
  );
}

/// Turns anything thrown while talking to a provider into a user-facing error.
/// Exception texts are not forwarded: they may quote headers or the body.
ProviderException mapError(Object error, String apiKey) {
  if (error is ProviderException) return error;
  return ProviderException(switch (error) {
    ServerError(:final message) =>
      tr('Provider error: {0}', [cleanServerMessage(message, apiKey)]),
    TimeoutException() => tr('Timed out waiting for the reply'),
    TlsException() || CertificateException() =>
      tr('TLS error: could not establish a secure connection'),
    SocketException(:final message) when message.contains('host lookup') =>
      tr('Server not found: check the address and the internet connection '
          '(DNS)'),
    SocketException(:final message) when message.contains('timed out') =>
      tr('The server does not respond: the connection timed out'),
    SocketException() =>
      tr('Could not connect to the server, or the connection was lost'),
    http.ClientException() || HttpException() => interruptedMessage,
    SseOverflowException() => tr('The server’s response is too large'),
    FormatException() || TypeError() => badResponseMessage,
    _ => tr('Could not complete the request'),
  });
}
