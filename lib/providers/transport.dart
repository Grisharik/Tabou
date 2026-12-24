import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../core/contracts.dart';
import '../l10n/l10n.dart';
import 'url.dart';

http.Client defaultHttpClient() => IOClient(HttpClient()
  ..connectionTimeout = const Duration(seconds: 30)
  // The default names the Dart version.
  ..userAgent = 'Mozilla/5.0'
  // A proxy would see a plain-HTTP request, key included, and LAN servers are
  // not reachable through one anyway.
  ..findProxy = (uri) => uri.scheme == 'http'
      ? 'DIRECT'
      : HttpClient.findProxyFromEnvironment(uri));

/// Applies the URL policy to every request, including the ones made by the
/// confidential layer, and never follows redirects: a redirect would carry the
/// API key to another host.
class GuardedClient extends http.BaseClient {
  GuardedClient(this._inner);
  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (!isAllowedUrl(request.url)) {
      throw ProviderException(
          tr('Unsafe address: external servers need https://'));
    }
    request.followRedirects = false;
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}
