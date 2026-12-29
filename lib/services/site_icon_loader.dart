import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'web_search_images.dart';
import 'webpage_text.dart';

/// Only use the destination host. Never send a page URL to a favicon proxy.
Uri? siteIconUri(String host, {Uri? preferred}) {
  final root = Uri.tryParse('https://$host/favicon.ico');
  if (root == null || root.host != host || !isPublicImageUrl(root.toString())) {
    return null;
  }
  return sameOriginWebpageIcon(root, preferred?.toString()) ?? root;
}

/// Allow public unicast addresses only. DNS names alone cannot exclude LANs.
bool isPublicIconAddress(InternetAddress address) {
  final b = address.rawAddress;
  if (address.type == InternetAddressType.IPv6) {
    // Global unicast, excluding transition, special and documentation ranges.
    return (b[0] & 0xe0) == 0x20 &&
        !(b[0] == 0x20 && b[1] == 0x01 && b[2] < 2) &&
        !(b[0] == 0x20 && b[1] == 1 && b[2] == 0x0d && b[3] == 0xb8) &&
        !(b[0] == 0x20 && b[1] == 2) &&
        !(b[0] == 0x3f && b[1] == 0xff && b[2] < 16);
  }
  if (address.type != InternetAddressType.IPv4) return false;
  return switch (b[0]) {
    0 || 10 || 127 || >= 224 => false,
    100 => b[1] < 64 || b[1] >= 128,
    169 => b[1] != 254,
    172 => b[1] < 16 || b[1] >= 32,
    192 => b[1] != 168 && b[1] != 0 && !(b[1] == 88 && b[2] == 99),
    198 => b[1] != 18 && b[1] != 19 && !(b[1] == 51 && b[2] == 100),
    203 => !(b[1] == 0 && b[2] == 113),
    _ => true,
  };
}

http.Client _iconClient() {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
  client.findProxy = (_) => 'DIRECT';
  client.connectionFactory = (uri, _, __) async {
    final addresses = await InternetAddress.lookup(uri.host)
        .timeout(const Duration(seconds: 2));
    if (addresses.isEmpty || !addresses.every(isPublicIconAddress)) {
      throw const SocketException('Non-public icon destination');
    }
    // Pin the checked address, retaining its original hostname for TLS.
    return SecureSocket.startConnect(addresses.first, uri.port);
  };
  return IOClient(client);
}

/// Fetch one bounded raster icon. Browsers cannot pin the resolved address.
/// A supplied client is scoped to this request and closed even on timeout.
Future<Uint8List?> loadSiteIcon(
  Uri uri, {
  http.Client? client,
  Duration timeout = const Duration(seconds: 4),
}) async {
  try {
    if (!const bool.fromEnvironment('dart.library.io') ||
        !isPublicImageUrl(uri.toString())) {
      return null;
    }
    client ??= _iconClient();
    return await _readIcon(client, uri).timeout(timeout);
  } on Exception {
    return null;
  } finally {
    client?.close();
  }
}

Future<Uint8List?> _readIcon(http.Client client, Uri uri) async {
  const maxBytes = 256 * 1024;
  final request = http.Request('GET', uri)..followRedirects = false;
  final response = await client.send(request);
  final type =
      response.headers['content-type']?.split(';').first.trim().toLowerCase();
  if (response.statusCode != 200 ||
      (response.contentLength ?? 0) > maxBytes ||
      !const {
        'image/png',
        'image/jpeg',
        'image/gif',
        'image/webp',
        'image/x-icon',
        'image/vnd.microsoft.icon',
        'image/ico',
        'image/bmp',
      }.contains(type)) {
    return null;
  }
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in response.stream) {
    if (bytes.length + chunk.length > maxBytes) return null;
    bytes.add(chunk);
  }
  return bytes.isEmpty ? null : bytes.takeBytes();
}
