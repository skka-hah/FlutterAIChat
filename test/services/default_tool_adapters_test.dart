import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/attachments/chat_attachment_storage_service.dart';
import 'package:ai_chat/tools/handlers/web_search_batch.dart';

import 'package:ai_chat/services/default_tool_adapters.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_result_context_projector.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/planner_tool_option.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  group('default tool adapters', () {
    const projector = ToolResultContextProjector();
    test('web search adapter maps tavily results into stable payload',
        () async {
      final searcher = buildTavilyWebSearcher(
        client: _FakeHttpClient(
          responses: {
            'https://api.tavily.com/search': http.Response(
              jsonEncode({
                'query': 'OpenAI 最新消息',
                'results': [
                  {
                    'title': 'OpenAI launches new feature',
                    'url': 'https://example.com/openai',
                    'content': 'Latest OpenAI update.',
                    'score': 0.92,
                    'published_date': '2026-04-12',
                  },
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            ),
          },
        ),
      );

      final result = await searcher(
        query: 'OpenAI 最新消息',
        apiKey: 'tavily-key',
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '已执行联网搜索');
      expect(result.data['provider'], 'tavily');
      expect(result.data['query'], 'OpenAI 最新消息');
      expect((result.data['results'] as List).single, {
        'title': 'OpenAI launches new feature',
        'url': 'https://example.com/openai',
        'snippet': 'Latest OpenAI update.',
        'source': 'example.com',
        'score': 0.92,
        'publishedDate': '2026-04-12',
      });
      expect(projector.projectToContextText(result),
          contains('publishedDate: 2026-04-12'));
    });

    test('stopped runs cannot dispatch queued queries or borrow a later run',
        () async {
      final client = _FakeHttpClient(responses: {
        'https://api.tavily.com/search': http.Response('{"results":[]}', 200),
      });
      addTearDown(client.close);
      final manager = AgentRunManager();
      late ProviderWebSearcher stale;
      final first = manager.start(
          groupId: 1,
          execute: (run) async {
            stale = buildTavilyWebSearcher(
              client: client,
              canStartRequest: () => run.phase == AgentRunPhase.running,
            );
            final batch = WebSearchBatch(
              ({
                required query,
                maxResults,
                includeImages = false,
                options,
              }) =>
                  stale(
                    query: query,
                    apiKey: 'key',
                    maxResults: maxResults,
                    options: options,
                  ),
            );
            final queries =
                List.generate(WebSearchBatch.maxQueries, (i) => 'q$i');
            final sending = batch.run(queries, maxResults: 5);
            final queued = batch.run(['queued'], maxResults: 5);
            expect(client.requests, hasLength(queries.length));
            expect(manager.cancel(run.runId), isTrue);
            expect((await sending).status, ToolExecutionStatus.success);
            final skipped = await queued;
            expect(skipped.status, ToolExecutionStatus.failure);
            expect(skipped.errorMessage, 'tool_cancelled');
            expect(skipped.data, isNot(contains('results')));
            expect(client.requests, hasLength(queries.length));
            return AgentRunOutcome.cancelled;
          })!;
      expect(await first.done, AgentRunOutcome.cancelled);

      final next = manager.start(
          groupId: 1,
          execute: (run) async {
            final search = buildTavilyWebSearcher(
              client: client,
              canStartRequest: () => run.phase == AgentRunPhase.running,
            );
            final latePhoto =
                await stale(query: 'old', apiKey: 'key', includeImages: true);
            expect(latePhoto.errorMessage, 'tool_cancelled');
            expect((await search(query: 'new', apiKey: 'key')).status,
                ToolExecutionStatus.success);
            return AgentRunOutcome.completed;
          })!;
      expect(await next.done, AgentRunOutcome.completed);
      expect(client.requests, hasLength(WebSearchBatch.maxQueries + 1));
      expect(jsonDecode(client.requests.last.body)['query'], 'new');
    });

    testWidgets('search timeouts cover both headers and response body',
        (tester) async {
      final client = _StallingSearchClient();
      addTearDown(client.close);
      final search = buildTavilyWebSearcher(
        client: client,
        searchTimeout: const Duration(seconds: 3),
        imageSearchTimeout: const Duration(seconds: 7),
      );
      Future<ToolResult> lookup(String path, {bool images = false}) => search(
            query: 'lake',
            apiKey: 'test-key',
            baseUrl: 'https://example.org/$path',
            includeImages: images,
          );

      final headers = lookup('headers');
      final body = lookup('body', images: true);
      final ready = lookup('ready');
      await tester.pump(const Duration(seconds: 2));
      expect(client.aborted, isEmpty);
      expect((await ready).status, ToolExecutionStatus.success);
      await tester.pump(const Duration(seconds: 1));
      expect(client.aborted, ['/headers']);
      final timeout = await headers;
      expect(timeout.status, ToolExecutionStatus.failure);
      expect(timeout.data, {
        'query': 'lake',
        'provider': 'tavily',
        'reason': 'search_timeout',
      });
      expect(projector.projectToContextText(timeout),
          'web_search failed: search_timeout');

      // Photo descriptions have more time, including the wait for headers.
      await tester.pump(const Duration(seconds: 3));
      expect(client.aborted, ['/headers']);
      await tester.pump(const Duration(seconds: 1));
      expect(client.aborted, ['/headers', '/body']);
      final imageTimeout = await body;
      expect(imageTimeout.status, ToolExecutionStatus.failure);
      expect(imageTimeout.errorMessage, 'search_timeout');
      expect(imageTimeout.data, isNot(contains('images')));
      expect(client.closed, isFalse);
      expect((await lookup('ready')).status, ToolExecutionStatus.success);
    });

    test('search HTTP and network failures keep their distinct reasons',
        () async {
      final client = _StallingSearchClient();
      addTearDown(client.close);
      final search = buildTavilyWebSearcher(client: client);
      for (final reason in ['http_503', 'network_error']) {
        final result = await search(
          query: 'river',
          apiKey: 'test-key',
          baseUrl: 'https://example.org/$reason',
        );
        expect(result.status, ToolExecutionStatus.failure);
        expect(result.data['reason'], reason);
        expect(projector.projectToContextText(result),
            'web_search failed: $reason');
      }
      expect(client.aborted, isEmpty);
    });

    test('malformed web responses do not turn into negative search results',
        () async {
      Future<ToolResult> search(Map<String, dynamic> body,
              {bool images = false}) =>
          buildTavilyWebSearcher(
            client: _FakeHttpClient(responses: {
              'https://api.tavily.com/search':
                  http.Response(jsonEncode(body), 200),
            }),
          )(query: 'journal', apiKey: 'key', includeImages: images);
      final missing = await search({'message': 'upstream error'});
      expect(missing.status, ToolExecutionStatus.failure);
      expect(missing.errorMessage, 'invalid_response');
      expect(projector.projectToContextText(missing),
          'web_search failed: invalid_response');
      final empty = await search({'results': []});
      expect(empty.status, ToolExecutionStatus.success);
      expect(projector.projectToContextText(empty), contains('results: empty'));
      final photo = await search({
        'images': [
          {'url': 'https://example.org/photo.jpg', 'description': 'page'}
        ],
      }, images: true);
      expect(photo.status, ToolExecutionStatus.success);
      expect(projector.projectToContextText(photo), contains('photoId='));
      expect(projector.projectToContextText(photo),
          isNot(contains('results: empty')));
    });

    test('web search opts in to described Tavily photos only on request',
        () async {
      final client = _FakeHttpClient(
        responses: {
          'https://api.tavily.com/search': http.Response(
            jsonEncode({
              'results': [],
              'images': [
                'https://cdn.example.com/no-caption.jpg',
                for (final url in [
                  'http://cdn.example.com/1.jpg',
                  'https://user:password@cdn.example.com/2.jpg',
                  'https://cdn.example.com/3.jpg?X-Amz-Signature=secret',
                  'https://cdn.example.com/4.jpg?access_token=secret',
                  'https://localhost/5.jpg',
                  'https://host.local/6.jpg',
                  'https://127.0.0.1/7.jpg',
                  'https://192.168.1.10/8.jpg',
                  'https://[::1]/9.jpg',
                  'https://cdn.example.com/${'a' * 520}.jpg',
                ])
                  {'url': url, 'description': 'rejected'},
                {
                  'url': 'https://cdn.example.com/empty.jpg',
                  'description': ' ',
                },
                {
                  'url': 'https://cdn.example.com/a.jpg?w=480',
                  'description': '  湖畔\n晨光  ',
                  'irrelevant': 'omitted',
                },
                {
                  'url': 'https://cdn.example.com/a.jpg?w=480',
                  'description': 'duplicate',
                },
                for (final id in ['b', 'c', 'd'])
                  {
                    'url': 'https://cdn.example.com/$id.jpg',
                    'description': '🌲' * 120,
                  },
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          ),
        },
      );
      final search = buildTavilyWebSearcher(client: client);
      final plain = await search(query: '湖畔晨光', apiKey: 'tavily-key');
      expect(client.requests.single.method, 'POST');
      expect(
          client.requests.single.headers['Content-Type'], 'application/json');
      expect(client.singleJsonBody, {
        'query': '湖畔晨光',
        'api_key': 'tavily-key',
        'max_results': 5,
      });
      expect(plain.data, isNot(contains('images')));
      final withPhotos = await search(
        query: '湖畔晨光',
        apiKey: 'tavily-key',
        includeImages: true,
        maxResults: 2,
      );
      expect(jsonDecode(client.requests.last.body), {
        'query': '湖畔晨光',
        'api_key': 'tavily-key',
        'max_results': 2,
        'include_images': true,
        'include_image_descriptions': true,
        'safe_search': true,
      });
      expect(withPhotos.data['images'], [
        {'url': 'https://cdn.example.com/a.jpg?w=480', 'description': '湖畔 晨光'},
        for (final id in ['b', 'c'])
          {
            'url': 'https://cdn.example.com/$id.jpg',
            'description': '${'🌲' * 96}…',
          },
      ]);
    });

    test('page reading projects captioned photos with no extra requests',
        () async {
      const url = 'https://example.com/facts';
      final client = _FakeHttpClient(responses: {
        url: http.Response(
            '<article><p>A construction detail</p>'
            '<figure><img src="/join.jpg"><figcaption>柱头结构</figcaption></figure></article>',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'}),
      });
      final result = await buildDefaultWebpageFetcher(client: client)(
          groupId: 1, url: url, prompt: 'Describe the structure');
      expect(client.requests, hasLength(1));
      expect(result.data['images'], [
        {'url': 'https://example.com/join.jpg', 'description': '柱头结构'}
      ]);
      final text =
          const ToolResultContextProjector().projectToContextText(result)!;
      expect(text, contains('A construction detail'));
      expect(text, contains('photoId='));
      expect(text, contains('example.com - 柱头结构'));
      expect(text, isNot(contains('/join.jpg')));
    });

    test('webpage fetcher extracts readable text from html response', () async {
      final fetcher = buildDefaultWebpageFetcher(
        client: _FakeHttpClient(
          responses: {
            'https://example.com/article': http.Response(
              '''
              <html>
                <head>
                  <title>Example Article</title>
                  <style>.hidden { display:none; }</style>
                </head>
                <body>
                  <h1>Example Heading</h1>
                  <p>First paragraph.</p>
                  <script>console.log("skip");</script>
                  <p>Second paragraph.</p>
                </body>
              </html>
              ''',
              200,
              headers: {'content-type': 'text/html; charset=utf-8'},
            ),
          },
        ),
      );

      final result = await fetcher(
        groupId: 1,
        url: 'https://example.com/article',
        prompt: '提取页面核心内容',
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '已返回网页处理结果');
      expect(result.data['title'], 'Example Article');
      expect(result.data['prompt'], '提取页面核心内容');
      expect(result.data['processedContent'], contains('Example Heading'));
      expect(result.data['processedContent'], contains('First paragraph.'));
      expect(
        result.data['processedContent'],
        isNot(contains('console.log')),
      );
    });

    test('a complete readable page reaches the planner without a side request',
        () async {
      const url = 'https://example.org/guide';
      final content = '${'🌲' * 2999}尾';
      final model = _CapturingRuntimeConfigurableLlm();
      final fetch = buildDefaultWebpageFetcher(
        client: _FakeHttpClient(responses: {
          url: http.Response(
            '<link rel="icon" href="/icon.png"><script>${'x' * 5000}</script>'
            '<p>$content</p><img src="/tree.jpg" alt="林中树木">',
            200,
            headers: {'content-type': 'text/html; charset=utf-8'},
          ),
        }),
        sideModelLlm: model,
      );
      final result = await fetch(groupId: 1, url: url, prompt: '核对末段');
      expect(result.status, ToolExecutionStatus.success);
      expect(model.capturedConfig, isNull);
      expect(result.data['processedContent'], content);
      expect(result.data['processedByModel'], isFalse);
      expect(result.data.containsKey('inputTruncated'), isFalse);
      expect(result.data['finalUrl'], url);
      expect(result.data['iconUrl'], 'https://example.org/icon.png');
      expect(result.data['images'], [
        {'url': 'https://example.org/tree.jpg', 'description': '林中树木'},
      ]);
      final text = projector.projectToContextText(result)!;
      expect(text, contains('readable text:\n$content'));
      expect(text, isNot(contains('[page content truncated]')));
    });

    test('a direct long read stays bounded without asking the side model',
        () async {
      const url = 'https://example.org/document';
      final content = 'source' * 2100;
      final model = _CapturingRuntimeConfigurableLlm();
      final fetch = buildDefaultWebpageFetcher(
          client: _FakeHttpClient(
              responses: {url: http.Response('<p>$content</p>', 200)}),
          sideModelLlm: model);
      final page = await fetch(groupId: 1, url: url, prompt: '');
      expect(model.capturedPage, isNull);
      expect(page.data['processedByModel'], isFalse);
      final text = projector.projectToContextText(page)!;
      expect(text, contains('source' * 500));
      expect(text, isNot(contains('source' * 501)));
      expect(text, contains('[page content truncated]'));
    });

    test('long pages distinguish derived results from bounded readable text',
        () async {
      const url = 'https://example.org/long';
      final content = '${'a' * 11999}🌲tail';
      final llm = _CapturingRuntimeConfigurableLlm();
      Future<ToolResult> fetch(BaseLLM? model) => buildDefaultWebpageFetcher(
          client: _FakeHttpClient(responses: {
            url: http.Response('<p>$content</p>', 200,
                headers: {'content-type': 'text/html; charset=utf-8'}),
          }),
          sideModelLlm: model)(groupId: 1, url: url, prompt: 'Summarize');
      final raw = await fetch(null);
      final text = projector.projectToContextText(raw)!;
      expect(text, contains('readable text'));
      expect(text, contains('truncated'));
      expect(text, isNot(contains('tail')));
      expect(raw.data['processedContent'], content);
      final summary = projector.projectToContextText(await fetch(llm))!;
      expect(llm.capturedPage, 'a' * 11999);
      expect(summary, contains('processed with side runtime'));
      expect(summary, contains('source text truncated before processing'));
      expect(summary, isNot(contains('aaaa')));
    });

    test('a stalled download releases the batch without closing other calls',
        () async {
      final client = _StallingPageClient();
      final fetch = buildDefaultWebpageFetcher(
        client: client,
        downloadTimeout: const Duration(milliseconds: 50),
      );
      final results = await Future.wait([
        for (final path in ['slow', 'fast'])
          fetch(groupId: 1, url: 'https://example.org/$path', prompt: 'read'),
      ]);
      expect(results.first.errorMessage, 'download_timeout');
      expect(results.first.status, ToolExecutionStatus.failure);
      expect(results.first.data.containsKey('processedContent'), isFalse);
      expect(results.last.status, ToolExecutionStatus.success);
      expect(results.last.data['processedContent'], 'ready');
      expect(client.closed, isFalse);
      client.close();
    });

    test(
        'side processing timeout retains original text with correct provenance',
        () async {
      const url = 'https://example.org/readable';
      final content = 'source' * 1000;
      final model = _CapturingRuntimeConfigurableLlm(
        process: () => Completer<String>().future,
      );
      final fetch = buildDefaultWebpageFetcher(
        client: _FakeHttpClient(
            responses: {url: http.Response('<p>$content</p>', 200)}),
        sideModelLlm: model,
        processingTimeout: const Duration(milliseconds: 10),
      );
      final result = await fetch(groupId: 1, url: url, prompt: 'read');
      expect(model.capturedPage, content);
      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['processedByModel'], isFalse);
      expect(result.data['processedContent'], content);
    });

    test('empty or failed extraction preserves long page evidence', () async {
      const url = 'https://example.org/readable';
      final content = 'source' * 2100;
      for (final process in <Future<String> Function()>[
        () async => '  ',
        () async => throw StateError('failed to process private source'),
      ]) {
        final model = _CapturingRuntimeConfigurableLlm(process: process);
        final fetch = buildDefaultWebpageFetcher(
          client: _FakeHttpClient(
              responses: {url: http.Response('<p>$content</p>', 200)}),
          sideModelLlm: model,
        );
        final result = await fetch(groupId: 1, url: url, prompt: 'read');
        expect(model.capturedPage, 'source' * 2000);
        expect(result.status, ToolExecutionStatus.success);
        expect(result.data['processedByModel'], isFalse);
        expect(result.data.containsKey('inputTruncated'), isFalse);
        expect(result.data['processedContent'], content);
        final projected = projector.projectToContextText(result)!;
        expect(projected, contains('readable text'));
        expect(projected, contains('[page content truncated]'));
      }
    });

    test('webpage fetcher returns failure for non-200 response', () async {
      final fetcher = buildDefaultWebpageFetcher(
        client: _FakeHttpClient(
          responses: {
            'https://example.com/missing': http.Response('missing', 404),
          },
        ),
      );

      final result = await fetcher(
        groupId: 1,
        url: 'https://example.com/missing',
        prompt: '提取页面核心内容',
      );

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'http_404');
    });

    test('webpage fetcher uses side runtime override when llm supports it',
        () async {
      final llm = _CapturingRuntimeConfigurableLlm();
      final content = '${'文' * 3000}🌳';
      final fetcher = buildDefaultWebpageFetcher(
        client: _FakeHttpClient(
          responses: {
            'https://example.com/article': http.Response(
              '<html><body><p>$content</p></body></html>',
              200,
              headers: {'content-type': 'text/html; charset=utf-8'},
            ),
          },
        ),
        sideModelLlm: llm,
      );

      final result = await fetcher(
        groupId: 42,
        url: 'https://example.com/article',
        prompt: '提取核心内容',
        sideRuntimeConfigOverride: const LLMConfig(
          apiKey: 'side-key',
          apiUrl: 'https://side.example/v1/messages',
          model: 'side-model',
        ),
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.data['processedByModel'], isTrue);
      expect(result.data.containsKey('inputTruncated'), isFalse);
      expect(llm.capturedPage, content);
      expect(llm.capturedConfig, isNotNull);
      expect(
        llm.capturedConfig!.sideRuntimeConfigOverride?.apiUrl,
        'https://side.example/v1/messages',
      );
      expect(
        llm.capturedConfig!.sideRuntimeConfigOverride?.model,
        'side-model',
      );
    });

    test('web search adapter returns failure when tavily api key is missing',
        () async {
      final searcher = buildTavilyWebSearcher(
        client: _FakeHttpClient(responses: const {}),
      );

      final result = await searcher(
        query: 'OpenAI 最新消息',
        apiKey: '',
      );

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'missing_api_key');
    });

    group('image generator', () {
      test('posts to images generations endpoint and maps b64 response',
          () async {
        final client = _FakeHttpClient(
          responses: {
            'https://api.openai.com/v1/images/generations': http.Response(
              jsonEncode({
                'data': [
                  {'b64_json': 'AAAA'},
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            ),
          },
        );
        final root = await Directory.systemTemp.createTemp('generated-photo');
        addTearDown(() => root.delete(recursive: true));
        final generator = buildOpenAIImageGenerator(
            client: client,
            storage: ChatAttachmentStorageService(
                resolveRootDirectory: () async => root));

        final result = await generator(
          prompt: 'A small brass robot painting clouds',
          model: 'gpt-image-2',
          size: '1024x1024',
          quality: 'high',
          apiKey: 'key-1',
          baseUrl: 'https://api.openai.com/v1/chat/completions',
        );

        expect(result.status, ToolExecutionStatus.success);
        expect(result.summary, '已生成图片');
        expect(client.requests.single.url.toString(),
            'https://api.openai.com/v1/images/generations');
        expect(client.requests.single.headers['Authorization'], 'Bearer key-1');
        expect(client.singleJsonBody, {
          'model': 'gpt-image-2',
          'prompt': 'A small brass robot painting clouds',
          'size': '1024x1024',
          'quality': 'high',
        });
        final images = result.data['generatedImages'] as List;
        expect(jsonEncode(images), isNot(contains('base64')));
        final file = File('${root.path}${images.single['localPath']}');
        expect(await file.readAsBytes(), [0, 0, 0]);
        expect(images.single['mimeType'], 'image/png');
        final projected = projector.projectToContextText(result);
        expect(projected, contains('inline display in chat: 1'));
        expect(projected, contains('Rendering is unverified'));
        expect(projected, isNot(contains(images.single['localPath'])));
      });

      test('uses medium quality and default image model when omitted',
          () async {
        final client = _FakeHttpClient(
          responses: {
            'https://api.openai.com/v1/images/generations': http.Response(
              jsonEncode({
                'data': [
                  {'b64_json': 'AAAA'},
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            ),
          },
        );
        final root = await Directory.systemTemp.createTemp('generated-photo');
        addTearDown(() => root.delete(recursive: true));
        final generator = buildOpenAIImageGenerator(
            client: client,
            storage: ChatAttachmentStorageService(
                resolveRootDirectory: () async => root));

        final result = await generator(
          prompt: 'A small brass robot painting clouds',
          model: null,
          size: '1024x1024',
          quality: null,
          apiKey: 'key-1',
          baseUrl: 'https://api.openai.com/v1',
        );

        expect(result.status, ToolExecutionStatus.success);
        expect(client.singleJsonBody['model'], 'gpt-image-2');
        expect(client.singleJsonBody['quality'], 'medium');
        expect(result.data['model'], 'gpt-image-2');
        expect(result.data['quality'], 'medium');
      });

      test('returns stable failure when image api key is missing', () async {
        final generator = buildOpenAIImageGenerator(
          storage: null,
          client: _FakeHttpClient(responses: const {}),
        );

        final result = await generator(
          prompt: 'A calendar cover',
          model: 'gpt-image-2',
          size: '1024x1024',
          quality: 'auto',
          apiKey: '',
          baseUrl: 'https://api.openai.com/v1',
        );

        expect(result.status, ToolExecutionStatus.failure);
        expect(result.errorMessage, 'missing_api_key');
      });
    });

    test('result sharer returns success when share sheet is invoked', () async {
      final sharer = buildDefaultResultSharer(
        shareInvoker: ({required text, subject}) async =>
            const ShareAdapterResult(
          status: ShareAdapterStatus.success,
          raw: 'share-sheet-opened',
        ),
      );

      final result = await sharer(
        text: '这是一段要分享的内容',
        subject: '分享标题',
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '已发起分享');
      expect(result.data['subject'], '分享标题');
      expect(result.data['shareStatus'], 'success');
      expect(result.statusLabel, '已发起');
      final text = projector.projectToContextText(result);
      expect(text, contains('delivery is unconfirmed'));
      expect(text, isNot(contains('这是一段要分享的内容')));
    });

    test('dismissed share sheet ends the call without implying delivery',
        () async {
      final share = buildDefaultResultSharer(
        shareInvoker: ({required text, subject}) async =>
            const ShareAdapterResult(status: ShareAdapterStatus.dismissed),
      );
      final result = await share(text: 'private');
      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '已取消分享');
      expect(result.statusLabel, '已取消');
      expect(projector.projectToContextText(result),
          contains('sharing cancelled'));
    });

    test('result sharer maps plugin failure into stable tool result', () async {
      final sharer = buildDefaultResultSharer(
        shareInvoker: ({required text, subject}) async {
          throw Exception('share failed');
        },
      );

      final result = await sharer(text: '分享内容');

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.summary, '分享结果失败');
      expect(result.errorMessage, 'share_failed');
    });

    test('reminder creator returns success when host intent is launched',
        () async {
      final creator = buildDefaultReminderCreator(
        launchIntent: (request) async {
          expect(request.action, 'create_reminder');
          expect(request.arguments['title'], '交周报');
          expect(request.arguments['dueAt'], '2026-03-31T20:00:00+08:00');
          return const HostIntentResult(
            status: HostIntentStatus.launched,
            message: 'reminder-intent-opened',
          );
        },
      );

      final result = await creator(
        title: '交周报',
        dueAt: '2026-03-31T20:00:00+08:00',
        note: '提前十分钟',
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '已发起提醒创建：交周报');
      expect(result.data['launchStatus'], 'launched');
      expect(result.statusLabel, '已打开');
      expect(projector.projectToContextText(result),
          contains('saving is unconfirmed'));
    });

    test('calendar event creator returns success when host intent is launched',
        () async {
      final creator = buildDefaultCalendarEventCreator(
        launchIntent: (request) async {
          expect(request.action, 'create_calendar_event');
          expect(request.arguments['title'], '项目评审');
          expect(request.arguments['startAt'], '2026-03-31T15:00:00+08:00');
          return const HostIntentResult(
            status: HostIntentStatus.launched,
            message: 'calendar-intent-opened',
          );
        },
      );

      final result = await creator(
        title: '项目评审',
        startAt: '2026-03-31T15:00:00+08:00',
        endAt: '2026-03-31T16:00:00+08:00',
        location: '会议室 A',
        notes: '带上周报',
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '已发起日历事件创建：项目评审');
      expect(result.data['launchStatus'], 'launched');
      expect(result.statusLabel, '已打开');
      expect(projector.projectToContextText(result),
          contains('saving is unconfirmed'));
    });

    test('host intent failure falls back to clipboard for reminder', () async {
      final creator = buildDefaultReminderCreator(
        launchIntent: (request) async => const HostIntentResult(
          status: HostIntentStatus.unavailable,
          message: 'intent-unavailable',
        ),
        clipboardWriter: (text) async {},
      );

      final result = await creator(
        title: '交周报',
        dueAt: '2026-03-31T20:00:00+08:00',
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '宿主提醒不可用，已复制提醒信息：交周报');
      expect(result.data['launchMode'], 'clipboard_fallback');
    });

    test(
        'reminder creator falls back to clipboard instructions when host is unavailable',
        () async {
      String? copiedText;
      final creator = buildDefaultReminderCreator(
        launchIntent: (request) async => const HostIntentResult(
          status: HostIntentStatus.unavailable,
          message: 'activity_not_resolved',
        ),
        clipboardWriter: (text) async {
          copiedText = text;
        },
      );

      final result = await creator(
        title: '交周报',
        dueAt: '2026-03-31T20:00:00+08:00',
        note: '提前十分钟',
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '宿主提醒不可用，已复制提醒信息：交周报');
      expect(result.data['launchMode'], 'clipboard_fallback');
      expect(result.data['fallbackAction'], 'clipboard');
      expect(result.statusLabel, '已复制');
      final projected = projector.projectToContextText(result);
      expect(projected, contains('nothing was created'));
      expect(projected, isNot(contains(copiedText!)));
      expect(copiedText, contains('交周报'));
      expect(copiedText, contains('2026-03-31 20:00 GMT+08:00'));
    });

    test('reminder creator reports calendar fallback launch explicitly',
        () async {
      final creator = buildDefaultReminderCreator(
        launchIntent: (request) async => const HostIntentResult(
          status: HostIntentStatus.launched,
          message: 'calendar_fallback_launched',
        ),
      );

      final result = await creator(
        title: '交周报',
        dueAt: '2026-03-31T20:00:00+08:00',
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '已改用日历，请确认保存：交周报');
      expect(result.statusLabel, '已打开日历');
      expect(projector.projectToContextText(result),
          contains('calendar opened instead'));
      expect(result.data['launchMode'], 'calendar_fallback');
    });

    test('reminder creator keeps local hour and minutes from iso dueAt',
        () async {
      late HostIntentRequest capturedRequest;
      final creator = buildDefaultReminderCreator(
        launchIntent: (request) async {
          capturedRequest = request;
          return const HostIntentResult(
            status: HostIntentStatus.launched,
            message: 'intent_launched',
          );
        },
      );

      final result = await creator(
        title: '交周报',
        dueAt: '2026-03-31T20:00:00+08:00',
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(capturedRequest.arguments['hour'], 20);
      expect(capturedRequest.arguments['minutes'], 0);
    });

    test('reminder creator rejects non-iso dueAt text', () async {
      final creator = buildDefaultReminderCreator(
        launchIntent: (request) async => throw UnimplementedError(),
      );

      final result = await creator(
        title: 'submit weekly report',
        dueAt: 'today at 8pm',
      );

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'missing_due_at');
    });

    test('calendar creator rejects non-iso startAt text', () async {
      final creator = buildDefaultCalendarEventCreator(
        launchIntent: (request) async => throw UnimplementedError(),
      );

      final result = await creator(
        title: 'project review',
        startAt: 'tomorrow at 3pm',
      );

      expect(result.status, ToolExecutionStatus.failure);
      expect(result.errorMessage, 'invalid_start_at');
    });

    test(
        'calendar creator falls back to clipboard instructions when host is unavailable',
        () async {
      String? copiedText;
      final creator = buildDefaultCalendarEventCreator(
        launchIntent: (request) async => const HostIntentResult(
          status: HostIntentStatus.unavailable,
          message: 'activity_not_resolved',
        ),
        clipboardWriter: (text) async {
          copiedText = text;
        },
      );

      final result = await creator(
        title: '项目评审',
        startAt: '2026-04-01T15:00:00+08:00',
        endAt: '2026-04-01T16:30:00+08:00',
        location: '会议室 A',
        notes: '带上周报',
      );

      expect(result.status, ToolExecutionStatus.success);
      expect(result.summary, '宿主日历不可用，已复制事件信息：项目评审');
      expect(result.data['launchMode'], 'clipboard_fallback');
      expect(result.data['fallbackAction'], 'clipboard');
      expect(result.statusLabel, '已复制');
      final projected = projector.projectToContextText(result);
      expect(projected, contains('nothing was created'));
      expect(projected, isNot(contains(copiedText!)));
      expect(copiedText, contains('项目评审'));
      expect(copiedText, contains('2026-04-01 15:00 GMT+08:00'));
      expect(copiedText, contains('会议室 A'));
    });
  });
}

class _CapturingRuntimeConfigurableLlm
    implements BaseLLM, RuntimeConfigurableBaseLlm {
  _CapturingRuntimeConfigurableLlm({this.process});

  final Future<String> Function()? process;
  ChatConfig? capturedConfig;
  String? capturedPage;

  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'test-model';

  @override
  Future<String> processWebpageContent({
    required String webpageContent,
    required String prompt,
  }) async {
    return 'legacy';
  }

  @override
  Future<String> processWebpageContentWithConfig({
    required String webpageContent,
    required String prompt,
    required ChatConfig config,
  }) async {
    capturedConfig = config;
    capturedPage = webpageContent;
    if (process != null) return process!();
    return 'processed with side runtime';
  }

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async {
    return 'summary';
  }

  @override
  Future<String> summarizeConversationWithConfig(
    List<ChatMessage> messages, {
    required ChatConfig config,
  }) async {
    return 'summary';
  }

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List<PlannerToolOption> availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async =>
      null;
}

class _FakeHttpClient extends http.BaseClient {
  _FakeHttpClient({required this.responses});

  final Map<String, http.Response> responses;
  final List<http.Request> requests = <http.Request>[];

  Map<String, dynamic> get singleJsonBody {
    expect(requests, hasLength(1));
    return jsonDecode(requests.single.body) as Map<String, dynamic>;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request is http.Request) {
      requests.add(request);
    }
    final response =
        responses[request.url.toString()] ?? http.Response('not found', 404);
    return http.StreamedResponse(
      Stream.value(response.bodyBytes),
      response.statusCode,
      headers: response.headers,
      request: request,
    );
  }
}

class _StallingSearchClient extends http.BaseClient {
  final aborted = <String>[];
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (closed) throw StateError('client closed');
    final path = request.url.path;
    final trigger =
        request is http.AbortableRequest ? request.abortTrigger : null;
    final abort =
        trigger?.then((_) => aborted.add(path)) ?? Completer<void>().future;
    if (path == '/headers') {
      await abort;
      throw http.RequestAbortedException(request.url);
    }
    if (path == '/body') {
      await Future<void>.delayed(const Duration(seconds: 2));
      final bytes = abort.then<List<int>>(
          (_) => throw http.RequestAbortedException(request.url));
      return http.StreamedResponse(Stream.fromFuture(bytes), 200);
    }
    if (path == '/network_error') throw http.ClientException('offline');
    return http.StreamedResponse(
      Stream.value(utf8.encode('{"results":[]}')),
      path == '/http_503' ? 503 : 200,
    );
  }

  @override
  void close() => closed = true;
}

class _StallingPageClient extends http.BaseClient {
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.path == '/slow') {
      return Completer<http.StreamedResponse>().future;
    }
    return http.StreamedResponse(
        Stream.value(utf8.encode('<p>ready</p>')), 200);
  }

  @override
  void close() => closed = true;
}
