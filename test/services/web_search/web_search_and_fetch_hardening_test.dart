@Tags(['unit'])
library;

import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/default_tool_adapters.dart';
import 'package:ai_chat/services/web_search/web_search_adapters.dart';
import 'package:ai_chat/services/web_search/web_search_router.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import '../../testing/testing.dart';

void main() {
  group('WebSearch hardening', () {
    test('WebSearchRouter.close() does not close caller-injected client', () {
      final injected = FakeHttpClient();
      final router = WebSearchRouter(
        loadAdditionalConfig: () async => const {},
        client: injected,
      );
      router.close();
      expect(injected.isClosed, isFalse);
      injected.close();
    });

    test('credentialed search adapters disable redirects and bound response size',
        () async {
      final client = FakeHttpClient(
        streamedHandler: (request) async {
          expect(request.followRedirects, isFalse);
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({
              'results': [
                {'title': 'Hit', 'url': 'https://example.com', 'content': 'ok'},
              ],
              'web': {
                'results': [
                  {'title': 'Hit', 'url': 'https://example.com', 'description': 'ok'},
                ],
              },
              'organic': [
                {'title': 'Hit', 'link': 'https://example.com', 'snippet': 'ok'},
              ],
            }))),
            200,
          );
        },
      );

      for (final searcher in [
        buildExaWebSearcher(client: client),
        buildBraveWebSearcher(client: client),
        buildSerperWebSearcher(client: client),
        buildSearxngWebSearcher(client: client),
      ]) {
        final result = await searcher(
          query: 'flutter',
          apiKey: 'secret-key',
          baseUrl: 'https://search.example.com/search',
        );
        expect(result.status, ToolExecutionStatus.success);
      }
      final tavily = buildTavilyWebSearcher(client: client);
      final tavilyResult = await tavily(query: 'flutter', apiKey: 'secret-key');
      expect(tavilyResult.status, ToolExecutionStatus.success);
      expect(client.recordedRequests, hasLength(5));

      // Oversized body (> 4 MB) fails cleanly as invalid_response.
      final oversizedClient = FakeHttpClient(
        streamedHandler: (_) async => http.StreamedResponse(
          Stream.fromIterable([
            List<int>.filled(2 * 1024 * 1024 + 10, 65),
            List<int>.filled(2 * 1024 * 1024 + 10, 65),
          ]),
          200,
        ),
      );
      final oversizedResult = await buildExaWebSearcher(client: oversizedClient)(
        query: 'huge',
        apiKey: 'secret-key',
      );
      expect(oversizedResult.status, ToolExecutionStatus.failure);
      expect(oversizedResult.errorMessage, 'invalid_response');
    });

    test('Wikimedia adapter decodes lt/gt and numeric entities without double-unescaping',
        () async {
      final client = FakeHttpClient(
        streamedHandler: (_) async => http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode({
            'query': {
              'pages': {
                '1': {
                  'index': 1,
                  'title': 'File:Bridge.jpg',
                  'imageinfo': [
                    {
                      'mime': 'image/jpeg',
                      'thumburl': 'https://upload.wikimedia.org/bridge.jpg',
                      'extmetadata': {
                        'ImageDescription': {
                          'value':
                              '<p>A &lt;b&gt;bridge&lt;/b&gt; &#8212; 1920&#x2013;1930 &amp;lt;safe&amp;gt;</p>',
                        },
                      },
                    },
                  ],
                },
              },
            },
          }))),
          200,
        ),
      );

      final result = await buildWikimediaImageSearcher(client: client)(
        query: 'bridge',
      );
      expect(result.status, ToolExecutionStatus.success);
      final images = result.data['images'] as List;
      expect(images, hasLength(1));
      expect(
        (images.single as Map)['description'],
        'A <b>bridge</b> — 1920–1930 &lt;safe&gt;',
      );
    });
  });

  group('Webpage fetch & image gen hardening', () {
    test('blocks private, loopback, and link-local initial targets and redirects',
        () async {
      for (final blockedUrl in [
        'http://127.0.0.1/secret',
        'http://localhost:8080/admin',
        'http://[::1]/secret',
        'http://169.254.169.254/latest/meta-data/',
        'http://10.0.0.1/internal',
        'http://192.168.1.1/router',
      ]) {
        final client = FakeHttpClient(
          streamedHandler: (_) async => fail('Should not send to $blockedUrl'),
        );
        final fetcher = buildDefaultWebpageFetcher(client: client);
        final result = await fetcher(
          groupId: 1,
          url: blockedUrl,
          prompt: 'read',
        );
        expect(result.status, ToolExecutionStatus.failure, reason: blockedUrl);
        expect(client.recordedRequests, isEmpty, reason: blockedUrl);
      }

      // Redirect to link-local metadata endpoint must also be blocked.
      final redirectClient = FakeHttpClient(
        streamedHandler: (request) async {
          if (request.url.host == 'public.example.com') {
            return http.StreamedResponse(
              const Stream.empty(),
              302,
              headers: const {
                'location': 'http://169.254.169.254/latest/meta-data/',
              },
            );
          }
          fail('Redirect target ${request.url} should have been blocked');
        },
      );
      final result = await buildDefaultWebpageFetcher(client: redirectClient)(
        groupId: 1,
        url: 'https://public.example.com/start',
        prompt: 'read',
      );
      expect(result.status, ToolExecutionStatus.failure);
      expect(redirectClient.recordedRequests, hasLength(1));
    });

    test('buildDefaultWebpageFetcher rejects oversized response bodies',
        () async {
      final client = FakeHttpClient(
        streamedHandler: (_) async => http.StreamedResponse(
          Stream.fromIterable([
            List<int>.filled(2 * 1024 * 1024 + 10, 65),
            List<int>.filled(2 * 1024 * 1024 + 10, 65),
          ]),
          200,
          headers: const {'content-type': 'text/html'},
        ),
      );
      final result = await buildDefaultWebpageFetcher(client: client)(
        groupId: 1,
        url: 'https://public.example.com/huge',
        prompt: 'read',
      );
      expect(result.status, ToolExecutionStatus.failure);
    });

    test('buildOpenAIImageGenerator applies timeout and does not hang forever',
        () async {
      final hung = Completer<http.StreamedResponse>();
      final client = FakeHttpClient(
        streamedHandler: (_) => hung.future,
      );
      final generator = buildOpenAIImageGenerator(
        storage: null,
        client: client,
        timeout: const Duration(milliseconds: 25),
      );

      final result = await generator(
        prompt: 'a cat',
        model: 'gpt-image-2',
        size: '1024x1024',
        quality: 'medium',
        apiKey: 'sk-test',
      );

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'timeout');
    });
  });
}
