/// Exact web origins for browser credentials. Paths and fragments in saved
/// URLs do not form part of the origin. Bare domains require an explicit URL.
String? browserOrigin(String raw) {
  final authority = RegExp(
    r'^https?://([^/?#]+)',
    caseSensitive: false,
  ).firstMatch(raw)?.group(1);
  if (authority == null ||
      authority.contains('@') ||
      authority.contains('\\')) {
    return null;
  }
  final uri = Uri.tryParse(raw);
  if (uri == null ||
      (uri.scheme != 'https' && uri.scheme != 'http') ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.port < 1 ||
      uri.port > 65535) {
    return null;
  }
  final host = uri.host.toLowerCase();
  if (!RegExp(r'^[a-z0-9.:-]+$').hasMatch(host)) return null;
  return '${uri.scheme}://${host.contains(':') ? '[$host]' : host}:${uri.port}';
}

bool matchesBrowserOrigin(String savedUrls, String origin) => savedUrls
    .split(RegExp(r'[;\r\n]'))
    .any((part) => browserOrigin(part.trim()) == origin);
