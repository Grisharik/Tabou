import 'dart:io';

import '../l10n/l10n.dart';

/// Endpoint paths people paste together with the base URL.
final _endpointSuffix =
    RegExp(r'/(chat/completions|completions|messages|models)$', caseSensitive: false);

/// Trims, drops trailing slashes and pasted endpoint suffixes.
String normalizeBaseUrl(String input) {
  final url = input.trim();
  // Only the path is rewritten, so that a host called "models" survives.
  final m = RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*://[^/?#]*)(.*)$').firstMatch(url);
  if (m == null) return url;
  var path = m[2]!;
  while (true) {
    final next = path
        .replaceFirst(RegExp(r'/+$'), '')
        .replaceFirst(_endpointSuffix, '');
    if (next == path) return '${m[1]}$path';
    path = next;
  }
}

/// Null when [input] is usable as a base URL, otherwise an explanation.
String? validateBaseUrl(String input) {
  final url = normalizeBaseUrl(input);
  if (url.isEmpty) return tr('Enter the server address');
  if (url.contains(RegExp(r'\s'))) {
    return tr('The address must not contain spaces');
  }
  if (!url.contains('://')) {
    return tr('The address must start with https://');
  }
  final uri = Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty || uri.port < 1 || uri.port > 65535) {
    return tr('Invalid address');
  }
  if (uri.scheme != 'https' && uri.scheme != 'http') {
    return tr('Only https:// and http:// are supported');
  }
  if (uri.userInfo.isNotEmpty) {
    return tr('Do not put a login and password in the address');
  }
  if (uri.hasQuery || uri.hasFragment) {
    return tr('The address must not have parameters after ? or #');
  }
  if (!isAllowedUrl(uri)) {
    return tr('Without encryption (http) you can connect only to this '
        'device or the local network: use https://');
  }
  return null;
}

/// HTTPS anywhere; plain HTTP only inside the device or the local network.
bool isAllowedUrl(Uri uri) {
  if (uri.userInfo.isNotEmpty || uri.host.isEmpty) return false;
  if (uri.scheme == 'https') return true;
  return uri.scheme == 'http' && _isLocalHost(uri.host.toLowerCase());
}

bool _isLocalHost(String host) {
  final ip = InternetAddress.tryParse(host);
  if (ip != null) {
    final b = ip.rawAddress;
    if (ip.isLoopback || ip.isLinkLocal) return true;
    if (ip.type == InternetAddressType.IPv6) return (b[0] & 0xfe) == 0xfc;
    return b[0] == 10 ||
        (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
        (b[0] == 192 && b[1] == 168);
  }
  if (RegExp(r'^[a-z0-9_-]+(\.[a-z0-9_-]+)*\.(local|localhost)$').hasMatch(host)) {
    return true;
  }
  // A bare LAN name. Numeric forms such as 134744072 or 0x08080808 resolve to
  // public addresses, so a letter is required and hex is refused.
  return RegExp(r'^[a-z0-9_-]+$').hasMatch(host) &&
      host.contains(RegExp('[a-z]')) &&
      !host.startsWith('0x');
}
