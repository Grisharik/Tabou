/// What the address field and `browser_open` make of a typed string: a web
/// address, a search, or null for a scheme the browser does not open.
String? browserAddress(String input) {
  // Chromium reads a backslash as a slash; so must whoever shows the host.
  var text = input.trim().replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '');
  if (text.isEmpty) return null;
  if (text == 'about:blank') return text;
  if (RegExp(r'^https?:', caseSensitive: false).hasMatch(text)) {
    text = text.replaceAll(r'\', '/').replaceAll(' ', '%20');
    final uri = Uri.tryParse(text);
    return uri == null || uri.host.isEmpty ? null : text;
  }
  String search() =>
      'https://duckduckgo.com/?q=${Uri.encodeQueryComponent(text)}';
  if (text.contains(RegExp(r'\s'))) return search();
  final authority = text.split(RegExp(r'[/?#\\]')).first;
  final host = authority.replaceFirst(RegExp(r':\d+$'), '');
  final local = host == 'localhost' ||
      RegExp(r'^(127|10)(\.\d+){3}$|^192\.168(\.\d+){2}$|'
              r'^172\.(1[6-9]|2\d|3[01])(\.\d+){2}$')
          .hasMatch(host);
  final web = local ||
      RegExp(r'^\d+(\.\d+){3}$|^\[[0-9a-fA-F:.]+\]$').hasMatch(host) ||
      (!host.contains('@') &&
          RegExp(r'^[^.:]+(\.[^.:]+)*\.(\p{L}{2,}|xn--[a-z0-9-]+)\.?$',
                  unicode: true)
              .hasMatch(host));
  if (web) {
    return '${local ? 'http' : 'https'}://${text.replaceAll(r'\', '/')}';
  }
  return RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:(?!\d)').hasMatch(text)
      ? null
      : search();
}

/// The host to show to people; the address itself when it has none.
String browserHost(String url) {
  final host = Uri.tryParse(url)?.host ?? '';
  if (host.isEmpty) return url;
  try {
    return Uri.decodeComponent(host);
  } on ArgumentError {
    return host;
  }
}
