import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:ai_chat/services/site_icon_loader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  const host = 'docs.example.org';
  final root = Uri.https(host, '/favicon.ico');
  final logo = Uri.https(host, '/brand.png');

  test('prefers a same-host HTTPS icon and never uses a third-party URL', () {
    expect(siteIconUri(host, preferred: logo), logo);
    expect(siteIconUri(host), root);
    for (final candidate in [
      'https://example.org/brand.png',
      'http://docs.example.org/logo.png',
      'https://docs.example.org:8443/logo.png',
      'https://docs.example.org/brand.png?token=123',
      'https://user@docs.example.org/logo.png',
    ]) {
      expect(siteIconUri(host, preferred: Uri.parse(candidate)), root);
    }
    for (final host in [
      'localhost',
      'router.local',
      '127.0.0.1',
      '::1',
      'example.org/private',
      'user@example.org',
      'example.org:8443'
    ]) {
      expect(siteIconUri(host), isNull);
    }
  });

  test('a public-looking hostname must resolve to a public address', () {
    for (final ip in [
      '0.0.0.0',
      '10.0.1.1',
      '127.0.0.1',
      '100.72.0.2',
      '169.254.169.254',
      '172.16.0.1',
      '192.168.1.1',
      '198.18.0.3',
      '224.0.0.1',
      '255.255.255.255',
      '::1',
      '::ffff:127.0.0.1',
      'fe80::1',
      'fc00::1',
      '2001:db8::1',
      '2002:c0a8:0101::1',
      'ff02::1'
    ]) {
      expect(isPublicIconAddress(InternetAddress(ip)), isFalse, reason: ip);
    }
    for (final ip in ['1.1.1.1', '2606:4700:4700::1111']) {
      expect(isPublicIconAddress(InternetAddress(ip)), isTrue);
    }
  });

  test('fetches the icon alone, with no redirects or referring page', () async {
    final bytes = Uint8List.fromList([0, 0, 1, 0, 1, 0]);
    final result = await loadSiteIcon(root, client: MockClient((request) async {
      expect(request.url, root);
      expect(request.followRedirects, isFalse);
      expect(request.headers.containsKey('referer'), isFalse);
      return http.Response.bytes(bytes, 200,
          headers: {'content-type': 'image/x-icon'});
    }));
    expect(result, bytes);
  });

  test('rejects redirects, non-images, oversized streams and slow responses',
      () async {
    for (final (status, type) in [
      (302, 'image/png'),
      (200, 'text/html'),
      (200, 'image/svg+xml')
    ]) {
      expect(
          await loadSiteIcon(logo,
              client: MockClient((_) async => http.Response('body', status,
                  headers: {'content-type': type}))),
          isNull);
    }
    final overflow =
        MockClient.streaming((request, _) async => http.StreamedResponse(
              Stream.fromIterable([
                Uint8List(256 * 1024),
                [1]
              ]),
              200,
              headers: {'content-type': 'image/png'},
            ));
    expect(await loadSiteIcon(logo, client: overflow), isNull);
    final slow = MockClient((_) => Completer<http.Response>().future);
    expect(
        await loadSiteIcon(logo,
            client: slow, timeout: const Duration(milliseconds: 10)),
        isNull);
  });
}
