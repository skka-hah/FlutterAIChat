import 'dart:convert';

import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/default_tool_adapters.dart';
import 'package:ai_chat/services/web_search/web_search_adapters.dart';
import 'package:ai_chat/services/web_search/web_search_types.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import '../../testing/testing.dart';

void main() {
  group('web search adapters', () {
    test('Exa sends structured payload and maps highlights cleanly', () async {
      late http.Request captured;
      final client = FakeHttpClient(streamedHandler: (request) async {
        captured = request as http.Request;
        return _jsonResponse(request, {
          'results': [
            {
              'title': 'Attention Is All You Need',
              'url': 'https://arxiv.org/abs/1706.03762',
              'publishedDate': '2017-06-12T00:00:00.000Z',
              'score': 0.94,
              'highlights': [
                'We propose a new simple network architecture, the Transformer.',
                'Dispensing with recurrence and convolutions entirely.',
              ],
            },
          ],
        });
      });

      final search = buildExaWebSearcher(
        client: client,
        nowProvider: () => DateTime.utc(2026, 12, 31),
      );
      final result = await search(
        query: 'transformer architecture',
        apiKey: 'exa-secret',
        maxResults: 4,
        options: const WebSearchOptions(
          topic: WebSearchTopic.academic,
          timeRange: WebSearchTimeRange.year,
          includeDomains: ['arxiv.org'],
          excludeDomains: ['spam.example'],
        ),
      );

      expect(captured.url.toString(), 'https://api.exa.ai/search');
      expect(captured.headers['x-api-key'], 'exa-secret');
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['type'], 'auto');
      expect(body['numResults'], 4);
      expect(body['category'], 'research paper');
      expect(body['includeDomains'], ['arxiv.org']);
      expect(body['excludeDomains'], ['spam.example']);
      expect(body['startPublishedDate'], '2025-12-31T00:00:00.000Z');

      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['provider'], 'exa');
      final hit = (result.data['results'] as List).single as Map;
      expect(hit['title'], 'Attention Is All You Need');
      expect(hit['source'], 'arxiv.org');
      expect(hit['snippet'], contains('Transformer'));
      expect(hit['publishedDate'], '2017-06-12T00:00:00.000Z');
    });

    test('Tavily forwards topic, timeRange and domain filters when set',
        () async {
      late http.Request captured;
      final client = FakeHttpClient(streamedHandler: (request) async {
        captured = request as http.Request;
        return _jsonResponse(request, {'results': []});
      });

      final search = buildTavilyWebSearcher(client: client);
      final result = await search(
        query: 'Dart release',
        apiKey: 'tvly-key',
        options: const WebSearchOptions(
          topic: WebSearchTopic.news,
          timeRange: WebSearchTimeRange.week,
          includeDomains: ['dart.dev'],
        ),
      );

      expect(result.status, ToolExecutionStatus.success);
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['topic'], 'news');
      expect(body['time_range'], 'week');
      expect(body['include_domains'], ['dart.dev']);
    });

    test('Brave sends subscription header, freshness and domain query',
        () async {
      late http.BaseRequest captured;
      final client = FakeHttpClient(streamedHandler: (request) async {
        captured = request;
        return _jsonResponse(request, {
          'web': {
            'results': [
              {
                'title': 'Flutter Docs',
                'url': 'https://docs.flutter.dev/get-started',
                'description': 'Install Flutter and get started.',
                'page_age': '2026-12-01',
              },
            ],
          },
        });
      });

      final result = await buildBraveWebSearcher(client: client)(
        query: 'install flutter',
        apiKey: 'brave-token',
        maxResults: 3,
        options: const WebSearchOptions(
          timeRange: WebSearchTimeRange.month,
          includeDomains: ['docs.flutter.dev'],
        ),
      );

      expect(captured.method, 'GET');
      expect(captured.headers['X-Subscription-Token'], 'brave-token');
      expect(captured.url.queryParameters['freshness'], 'pm');
      expect(
        captured.url.queryParameters['q'],
        'install flutter site:docs.flutter.dev',
      );
      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['provider'], 'brave');
      expect(
        ((result.data['results'] as List).single as Map)['source'],
        'docs.flutter.dev',
      );
    });

    test('Serper uses /news endpoint for news topic and maps results',
        () async {
      late http.Request captured;
      final client = FakeHttpClient(streamedHandler: (request) async {
        captured = request as http.Request;
        return _jsonResponse(request, {
          'news': [
            {
              'title': 'Breaking tech update',
              'link': 'https://news.example.com/story',
              'snippet': 'Summary of today update.',
              'date': '2 hours ago',
            },
          ],
        });
      });

      final result = await buildSerperWebSearcher(client: client)(
        query: 'AI chips',
        apiKey: 'serper-key',
        options: const WebSearchOptions(
          topic: WebSearchTopic.news,
          timeRange: WebSearchTimeRange.day,
        ),
      );

      expect(captured.url.toString(), 'https://google.serper.dev/news');
      expect(captured.headers['X-API-KEY'], 'serper-key');
      expect(jsonDecode(captured.body)['tbs'], 'qdr:d');
      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['provider'], 'serper');
      final hit = (result.data['results'] as List).single as Map;
      expect(hit['url'], 'https://news.example.com/story');
      expect(hit['publishedDate'], '2 hours ago');
    });

    test('SearXNG appends /search when root URL is given and maps category',
        () async {
      late http.BaseRequest captured;
      final client = FakeHttpClient(streamedHandler: (request) async {
        captured = request;
        return _jsonResponse(request, {
          'results': [
            {
              'title': 'Dart language tour',
              'url': 'https://dart.dev/language',
              'content': 'Overview of Dart syntax.',
              'score': 2.5,
            },
          ],
        });
      });

      final result = await buildSearxngWebSearcher(client: client)(
        query: 'dart patterns',
        baseUrl: 'https://search.myhost.example',
        apiKey: 'optional-bearer',
        options: const WebSearchOptions(
          topic: WebSearchTopic.code,
          timeRange: WebSearchTimeRange.year,
        ),
      );

      expect(captured.url.path, '/search');
      expect(captured.url.queryParameters['format'], 'json');
      expect(captured.url.queryParameters['categories'], 'it');
      expect(captured.url.queryParameters['time_range'], 'year');
      expect(captured.headers['Authorization'], 'Bearer optional-bearer');
      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['provider'], 'searxng');
    });

    test('OpenAlex reconstructs inverted-index abstracts without an API key',
        () async {
      late http.BaseRequest captured;
      final client = FakeHttpClient(streamedHandler: (request) async {
        captured = request;
        return _jsonResponse(request, {
          'results': [
            {
              'id': 'https://openalex.org/W123',
              'display_name': 'Efficient Retrieval Augmented Generation',
              'publication_date': '2026-05-10',
              'cited_by_count': 42,
              'primary_location': {
                'landing_page_url': 'https://papers.example.org/rag',
                'source': {'display_name': 'ICML'},
              },
              'authorships': [
                {
                  'author': {'display_name': 'Ada Lovelace'}
                },
              ],
              'abstract_inverted_index': {
                'Retrieval': [0],
                'improves': [1],
                'accuracy.': [2],
              },
            },
          ],
        });
      });

      final result = await buildOpenAlexWebSearcher(client: client)(
        query: 'retrieval augmented generation',
      );

      expect(captured.url.host, 'api.openalex.org');
      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['provider'], 'openalex');
      final hit = (result.data['results'] as List).single as Map;
      expect(hit['url'], 'https://papers.example.org/rag');
      expect(hit['snippet'], contains('Ada Lovelace'));
      expect(hit['snippet'], contains('Citations: 42'));
      expect(hit['snippet'], contains('Retrieval improves accuracy.'));
    });

    test('Wikimedia Commons extracts described public raster photos', () async {
      final client = FakeHttpClient(streamedHandler: (request) async {
        return _jsonResponse(request, {
          'query': {
            'pages': {
              '10': {
                'index': 1,
                'title': 'File:Golden_Gate_Bridge.jpg',
                'imageinfo': [
                  {
                    'mime': 'image/jpeg',
                    'thumburl':
                        'https://upload.wikimedia.org/wikipedia/commons/thumb/bridge.jpg',
                    'extmetadata': {
                      'ImageDescription': {
                        'value': '<p>Golden Gate Bridge at <b>sunset</b></p>',
                      },
                    },
                  },
                ],
              },
              '11': {
                'index': 2,
                'title': 'File:Vector_icon.svg',
                'imageinfo': [
                  {
                    'mime': 'image/svg+xml',
                    'url': 'https://upload.wikimedia.org/icon.svg',
                  },
                ],
              },
            },
          },
        });
      });

      final result = await buildWikimediaImageSearcher(client: client)(
        query: 'Golden Gate Bridge',
        includeImages: true,
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['provider'], 'wikimedia');
      final images = result.data['images'] as List;
      expect(images, hasLength(1));
      expect(images.single, {
        'url': 'https://upload.wikimedia.org/wikipedia/commons/thumb/bridge.jpg',
        'description': 'Golden Gate Bridge at sunset',
      });
    });
  });
}

http.StreamedResponse _jsonResponse(
  http.BaseRequest request,
  Map<String, dynamic> body, {
  int statusCode = 200,
}) {
  final bytes = utf8.encode(jsonEncode(body));
  return http.StreamedResponse(
    Stream<List<int>>.value(bytes),
    statusCode,
    request: request,
    headers: const {'content-type': 'application/json; charset=utf-8'},
  );
}
