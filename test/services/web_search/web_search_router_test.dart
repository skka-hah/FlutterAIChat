import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/services/web_search/web_search_cache.dart';
import 'package:ai_chat/services/web_search/web_search_router.dart';
import 'package:ai_chat/services/web_search/web_search_types.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('WebSearchRouter', () {
    ToolResult ok(String provider, String url) => ToolResult(
          toolName: 'web_search',
          status: ToolExecutionStatus.success,
          summary: '已执行联网搜索',
          data: {
            'query': 'q',
            'provider': provider,
            'results': [
              {'title': 'Hit', 'url': url, 'snippet': 'info', 'source': 'ex.com'}
            ],
          },
        );

    ToolResult fail(String provider, String reason) => ToolResult(
          toolName: 'web_search',
          status: ToolExecutionStatus.failure,
          summary: '联网搜索失败',
          data: {'query': 'q', 'provider': provider, 'reason': reason},
          errorMessage: reason,
        );

    test('fails over on 429 quota error and cools down exhausted provider',
        () async {
      var now = DateTime(2026, 12, 31, 12, 0);
      final calls = <String>[];
      final cache = WebSearchCache(nowProvider: () => now);
      final router = WebSearchRouter(
        loadAdditionalConfig: () async => const {
          'web_search.provider': 'exa',
          'web_search.exa_api_key': 'exa-k',
          'web_search.tavily_api_key': 'tavily-k',
        },
        cache: cache,
        nowProvider: () => now,
        customAdapters: {
          WebSearchProviderId.exa: ({
            required query,
            apiKey,
            baseUrl,
            maxResults,
            includeImages = false,
            options,
          }) async {
            calls.add('exa:$query');
            return fail('exa', 'http_429');
          },
          WebSearchProviderId.tavily: ({
            required query,
            apiKey,
            baseUrl,
            maxResults,
            includeImages = false,
            options,
          }) async {
            calls.add('tavily:$query');
            return ok('tavily', 'https://example.com/$query');
          },
        },
      );

      final first = await router.search(query: 'alpha');
      expect(first.status, ToolExecutionStatus.success);
      expect(first.data['provider'], 'tavily');
      expect(first.data['attemptedProviders'], ['exa', 'tavily']);
      expect(calls, ['exa:alpha', 'tavily:alpha']);

      // Second query skips cooled-down Exa and hits Tavily directly.
      final second = await router.search(query: 'beta');
      expect(second.status, ToolExecutionStatus.success);
      expect(second.data['provider'], 'tavily');
      expect(calls, ['exa:alpha', 'tavily:alpha', 'tavily:beta']);

      // After cooldown expires, Exa is tried again.
      now = now.add(const Duration(minutes: 6));
      await router.search(query: 'gamma');
      expect(calls.sublist(3), ['exa:gamma', 'tavily:gamma']);
    });

    test('caches identical queries within TTL and invalidates on config change',
        () async {
      var now = DateTime(2026, 12, 31, 12, 0);
      var config = <String, dynamic>{
        'web_search.provider': 'exa',
        'web_search.exa_api_key': 'exa-k',
      };
      var hits = 0;
      final router = WebSearchRouter(
        loadAdditionalConfig: () async => config,
        cache: WebSearchCache(nowProvider: () => now),
        nowProvider: () => now,
        customAdapters: {
          WebSearchProviderId.exa: ({
            required query,
            apiKey,
            baseUrl,
            maxResults,
            includeImages = false,
            options,
          }) async {
            hits++;
            return ok('exa', 'https://example.com/$hits');
          },
          WebSearchProviderId.tavily: ({
            required query,
            apiKey,
            baseUrl,
            maxResults,
            includeImages = false,
            options,
          }) async {
            hits++;
            return ok('tavily', 'https://example.com/$hits');
          },
        },
      );

      await router.search(query: '  Flutter  3.35 ');
      await router.search(query: 'flutter 3.35');
      expect(hits, 1);

      // Expired TTL triggers a fresh request.
      now = now.add(const Duration(minutes: 20));
      await router.search(query: 'flutter 3.35');
      expect(hits, 2);

      // Switching primary provider invalidates cache via routingFingerprint.
      config = {
        'web_search.provider': 'tavily',
        'web_search.tavily_api_key': 'tavily-k',
      };
      final switched = await router.search(query: 'flutter 3.35');
      expect(switched.data['provider'], 'tavily');
      expect(hits, 3);
    });

    test('routes academic topic to OpenAlex first and falls back when empty',
        () async {
      final calls = <String>[];
      final router = WebSearchRouter(
        loadAdditionalConfig: () async => const {
          'web_search.provider': 'exa',
          'web_search.exa_api_key': 'exa-k',
          'web_search.openalex_enabled': 'true',
        },
        customAdapters: {
          WebSearchProviderId.openalex: ({
            required query,
            apiKey,
            baseUrl,
            maxResults,
            includeImages = false,
            options,
          }) async {
            calls.add('openalex:$query');
            if (query == 'obscure-term') {
              return const ToolResult(
                toolName: 'web_search',
                status: ToolExecutionStatus.success,
                data: {'query': 'obscure-term', 'provider': 'openalex', 'results': []},
              );
            }
            return ok('openalex', 'https://openalex.org/W1');
          },
          WebSearchProviderId.exa: ({
            required query,
            apiKey,
            baseUrl,
            maxResults,
            includeImages = false,
            options,
          }) async {
            calls.add('exa:$query');
            return ok('exa', 'https://arxiv.org/abs/9999');
          },
        },
      );

      final direct = await router.search(
        query: 'attention mechanism',
        options: const WebSearchOptions(topic: WebSearchTopic.academic),
      );
      expect(direct.data['provider'], 'openalex');
      expect(calls, ['openalex:attention mechanism']);

      final fellBack = await router.search(
        query: 'obscure-term',
        options: const WebSearchOptions(topic: WebSearchTopic.academic),
      );
      expect(fellBack.data['provider'], 'exa');
      expect(calls, [
        'openalex:attention mechanism',
        'openalex:obscure-term',
        'exa:obscure-term',
      ]);
    });

    test('routes image search to Wikimedia Commons when Tavily is absent',
        () async {
      final router = WebSearchRouter(
        loadAdditionalConfig: () async => const {
          'web_search.provider': 'exa',
          'web_search.exa_api_key': 'exa-k',
          'web_search.wikimedia_images_enabled': 'true',
        },
        customAdapters: {
          WebSearchProviderId.wikimedia: ({
            required query,
            apiKey,
            baseUrl,
            maxResults,
            includeImages = false,
            options,
          }) async {
            expect(includeImages, isTrue);
            return const ToolResult(
              toolName: 'web_search',
              status: ToolExecutionStatus.success,
              data: {
                'query': 'Fuji',
                'provider': 'wikimedia',
                'images': [
                  {
                    'url': 'https://upload.wikimedia.org/fuji.jpg',
                    'description': 'Mount Fuji',
                  },
                ],
              },
            );
          },
        },
      );

      final result = await router.search(query: 'Fuji', includeImages: true);
      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['provider'], 'wikimedia');
      expect((result.data['images'] as List), hasLength(1));
    });

    test('stops immediately without failover when run is cancelled', () async {
      var active = true;
      final calls = <String>[];
      final router = WebSearchRouter(
        loadAdditionalConfig: () async => const {
          'web_search.provider': 'exa',
          'web_search.exa_api_key': 'exa-k',
          'web_search.tavily_api_key': 'tavily-k',
        },
        canStartRequest: () => active,
        customAdapters: {
          WebSearchProviderId.exa: ({
            required query,
            apiKey,
            baseUrl,
            maxResults,
            includeImages = false,
            options,
          }) async {
            calls.add('exa');
            active = false;
            return fail('exa', 'search_timeout');
          },
          WebSearchProviderId.tavily: ({
            required query,
            apiKey,
            baseUrl,
            maxResults,
            includeImages = false,
            options,
          }) async {
            calls.add('tavily');
            return ok('tavily', 'https://example.com');
          },
        },
      );

      final result = await router.search(query: 'cancelled');
      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'tool_cancelled');
      expect(calls, ['exa']);
    });
  });
}
