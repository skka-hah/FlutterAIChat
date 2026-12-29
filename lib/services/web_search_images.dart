import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Tools that supply described photo references for this turn.
bool providesWebPhotos(String? toolName) =>
    toolName == 'image_search' ||
    toolName == 'fetch_webpage' ||
    toolName == 'web_search';

/// Stable short reference for matching a photo to this turn's search results.
String webSearchPhotoId(String url) =>
    sha256.convert(utf8.encode(url)).toString().substring(0, 12);

final _hostLabel = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
final _domainSuffix = RegExp(r'^(?:[a-z]{2,63}|xn--[a-z0-9-]+)$');
const _privateSuffixes = {
  'localhost',
  'local',
  'localdomain',
  'internal',
  'lan',
  'home',
  'corp',
  'onion',
  'arpa',
  'invalid',
  'test',
  'example',
};
final _credentialKey = RegExp(
  r'(?:^|[-_])(?:authorization|auth|token|accesstoken|secret|password|passwd|'
  r'credential|signature|sig|key|apikey|session|sessionid)$',
  caseSensitive: false,
);

/// Filters URL syntax only. Require HTTPS and a public-looking DNS name,
/// excluding literal IP addresses and credentials. Does not resolve DNS.
bool isPublicImageUrl(String url) {
  if (url.length > 512 || RegExp(r'[\s\x00-\x1f\x7f<>"\\]').hasMatch(url)) {
    return false;
  }
  final uri = Uri.tryParse(url);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      uri.host.length > 253 ||
      uri.port != 443) {
    return false;
  }
  final labels = uri.host.split('.');
  if (labels.length < 2 ||
      !_domainSuffix.hasMatch(labels.last) ||
      _privateSuffixes.contains(labels.last) ||
      !labels.every(_hostLabel.hasMatch)) {
    return false;
  }
  try {
    return !uri.queryParameters.keys.any(_credentialKey.hasMatch);
  } on FormatException {
    return false;
  }
}

/// Keeps up to three unique described image candidates, in provider order.
/// Apply the same limits when replaying a stored result into model context.
List<Map<String, String>> normalizeWebSearchImages(Object? raw) {
  final images = <Map<String, String>>[];
  if (raw is! List) return images;
  final seen = <String>{};
  for (final candidate in raw) {
    if (candidate is! Map) continue;
    final rawUrl = candidate['url'];
    final rawDescription = candidate['description'];
    if (rawUrl is! String || rawDescription is! String) continue;
    final url = rawUrl.trim();
    if (!isPublicImageUrl(url)) continue;
    final description = rawDescription.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (description.isEmpty || !seen.add(url)) continue;
    final short = String.fromCharCodes(description.runes.take(96));
    images.add({
      'url': url,
      'description': short.length < description.length ? '$short…' : short,
    });
    if (images.length == 3) break;
  }
  return images;
}
