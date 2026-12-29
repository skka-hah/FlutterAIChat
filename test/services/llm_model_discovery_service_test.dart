import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/services/llm_model_discovery_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  group('LlmModelDiscoveryService', () {
    test('uses Anthropic authentication and preserves model capabilities',
        () async {
      final service = LlmModelDiscoveryService(
        httpClient: _FakeHttpClient(
          handler: (request) async {
            expect(request.url.path, '/v1/models');
            expect(request.headers['x-api-key'], 'test-key');
            expect(request.headers['anthropic-version'], '2023-06-01');
            expect(request.headers.containsKey('Authorization'), isFalse);
            return http.Response(
                jsonEncode({
                  'data': [
                    {
                      'id': 'claude-custom',
                      'display_name': 'Claude Custom',
                      'max_input_tokens': 100000,
                      'max_tokens': 10000,
                      'capabilities': {
                        'image_input': {'supported': true}
                      },
                    },
                  ],
                }),
                200);
          },
        ),
      );
      final models = await service.discoverModels(
        provider: const LlmProviderConfig(
          id: 'claude',
          name: 'Claude',
          apiKey: 'test-key',
          baseUrl: 'https://api.anthropic.com/v1/messages',
          apiStyle: ApiStyle.anthropicMessages,
          models: [],
        ),
      );
      expect(models.single.name, 'Claude Custom');
      expect(models.single.discoveredMetadata!.contextWindowTotal, isNull);
      expect(models.single.discoveredMetadata!.maxInputTokens, 100000);
      expect(models.single.discoveredMetadata!.features!.inputModalities,
          ['text', 'image']);
    });
    test('discovers models from OpenAI-compatible models endpoint', () async {
      final service = LlmModelDiscoveryService(
        httpClient: _FakeHttpClient(
          handler: (request) async {
            expect(request.url.toString(), 'https://api.example.com/v1/models');
            expect(request.headers['Authorization'], 'Bearer test-key');
            return http.Response(
              jsonEncode({
                'data': [
                  {'id': 'gpt-4o-mini'},
                  {'id': 'gpt-4.1'},
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        ),
      );

      final models = await service.discoverModels(
        provider: const LlmProviderConfig(
          id: 'provider',
          name: 'Provider',
          apiKey: 'test-key',
          baseUrl: 'https://api.example.com/v1',
          models: [],
        ),
      );

      expect(models.map((item) => item.id), ['gpt-4o-mini', 'gpt-4.1']);
      expect(models.map((item) => item.name), ['', '']);
    });

    test('normalizes explicit endpoint urls back to the shared models endpoint',
        () async {
      final service = LlmModelDiscoveryService(
        httpClient: _FakeHttpClient(
          handler: (request) async {
            expect(request.url.toString(), 'https://api.example.com/v1/models');
            return http.Response(
              jsonEncode({
                'data': [
                  {'id': 'gpt-4o-mini'},
                ],
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          },
        ),
      );

      final models = await service.discoverModels(
        provider: const LlmProviderConfig(
          id: 'provider',
          name: 'Provider',
          apiKey: 'test-key',
          baseUrl: 'https://api.example.com/v1/chat/completions',
          models: [],
        ),
      );

      expect(models.map((item) => item.id), ['gpt-4o-mini']);
    });

    test('throws readable error when discovery request fails', () async {
      final service = LlmModelDiscoveryService(
        httpClient: _FakeHttpClient(
          handler: (request) async => http.Response(
            '{"error":{"message":"unauthorized"}}',
            401,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );

      expect(
        () => service.discoverModels(
          provider: const LlmProviderConfig(
            id: 'provider',
            name: 'Provider',
            apiKey: 'test-key',
            baseUrl: 'https://api.example.com/v1',
            models: [],
          ),
        ),
        throwsA(
          isA<Exception>().having(
            (error) => error.toString(),
            'message',
            contains('unauthorized'),
          ),
        ),
      );
    });

    test('throws readable error when endpoint returns no models', () async {
      final service = LlmModelDiscoveryService(
        httpClient: _FakeHttpClient(
          handler: (request) async => http.Response(
            jsonEncode({'data': []}),
            200,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );

      expect(
        () => service.discoverModels(
          provider: const LlmProviderConfig(
            id: 'provider',
            name: 'Provider',
            apiKey: 'test-key',
            baseUrl: 'https://api.example.com/v1',
            models: [],
          ),
        ),
        throwsA(
          isA<Exception>().having(
            (error) => error.toString(),
            'message',
            contains('未返回可用模型'),
          ),
        ),
      );
    });
  });

  group('bounded model catalog', () {
    const anthropic = LlmProviderConfig(
      id: 'claude',
      name: 'Claude',
      apiKey: 'test-key',
      baseUrl: 'https://api.anthropic.com/v1/messages?after_id=stale&region=us',
      apiStyle: ApiStyle.anthropicMessages,
      models: [],
    );
    const openAi = LlmProviderConfig(
      id: 'openai',
      name: 'OpenAI compatible',
      apiKey: 'test-key',
      baseUrl: 'https://api.example.com/v1/responses',
      models: [],
    );

    http.Response page(
      List<Map<String, dynamic>> models, {
      bool hasMore = false,
      String? cursor,
    }) =>
        http.Response.bytes(
          utf8.encode(jsonEncode({
            'data': models,
            'has_more': hasMore,
            if (cursor != null) 'last_id': cursor,
          })),
          200,
        );

    test('follows Anthropic cursors and retains first-seen exact ID order',
        () async {
      final requests = <http.BaseRequest>[];
      final service = LlmModelDiscoveryService(
        httpClient: _FakeHttpClient(handler: (request) async {
          requests.add(request);
          if (requests.length == 1) {
            return page([
              {
                'id': 'claude-a',
                'display_name': '第一项',
                'max_input_tokens': 100000,
              },
            ], hasMore: true, cursor: 'claude-a');
          }
          return page([
            {'id': 'claude-a', 'display_name': 'Duplicate'},
            {'id': 'claude-b'},
          ]);
        }),
      );
      final result = await service.discoverCatalog(
        provider: anthropic,
        timeLimit: const Duration(seconds: 2),
        maxPages: 2,
      );

      expect(result.isComplete, isTrue);
      expect(result.pagesRead, 2);
      expect(result.models.map((model) => model.id), ['claude-a', 'claude-b']);
      expect(result.models.first.name, '第一项');
      expect(result.models.first.discoveredMetadata!.maxInputTokens, 100000);
      expect(result.models.clear, throwsUnsupportedError);
      expect(requests, hasLength(2));
      for (final request in requests) {
        expect(request, isA<http.AbortableRequest>());
        expect(request.followRedirects, isFalse);
        expect(request.url.host, 'api.anthropic.com');
        expect(request.url.path, '/v1/models');
        expect(request.url.queryParameters['region'], 'us');
        expect(request.headers['x-api-key'], 'test-key');
        expect(request.headers['anthropic-version'], '2023-06-01');
      }
      expect(requests.first.url.queryParameters['after_id'], isNull);
      expect(requests.last.url.queryParameters['after_id'], 'claude-a');
    });

    test('accepts the OpenAI-compatible single-page contract', () async {
      final service = LlmModelDiscoveryService(
        httpClient: _FakeHttpClient(handler: (request) async {
          expect(request.url.path, '/v1/models');
          expect(request.headers['Authorization'], 'Bearer test-key');
          return http.Response('{"data":[{"id":"vision-model"}]}', 200);
        }),
      );
      final result = await service.discoverCatalog(
        provider: openAi,
        timeLimit: const Duration(seconds: 2),
        maxPages: 1,
      );
      expect(result.isComplete, isTrue);
      expect(result.models.single.id, 'vision-model');
    });

    test('keeps the metadata declared by the OpenRouter catalog', () async {
      final service = LlmModelDiscoveryService(
        httpClient: _FakeHttpClient(handler: (request) async {
          expect(request.url.toString(), 'https://openrouter.ai/api/v1/models');
          return page([
            {
              'id': 'openai/gpt-6-luna',
              'name': 'OpenAI: GPT-6 Luna',
              'context_length': 1050000,
              'architecture': {
                'input_modalities': ['file', 'image', 'text'],
                'output_modalities': ['text'],
              },
              'top_provider': {
                'context_length': 1050000,
                'max_completion_tokens': 128000,
              },
            },
            {'id': 'unannotated/model'},
          ]);
        }),
      );
      final result = await service.discoverCatalog(
        provider: const LlmProviderConfig(
          id: 'openrouter',
          name: 'OpenRouter',
          apiKey: 'test-key',
          baseUrl: 'https://openrouter.ai/api/v1',
          apiStyle: ApiStyle.chatCompletions,
          models: [],
        ),
        timeLimit: const Duration(seconds: 2),
        maxPages: 1,
      );

      expect(result.isComplete, isTrue);
      final luna = result.models.first;
      expect(luna.id, 'openai/gpt-6-luna');
      expect(luna.discoveredMetadata?.contextWindowTotal, 1050000);
      expect(luna.discoveredMetadata?.maxOutputTokens, 128000);
      expect(luna.discoveredMetadata?.maxInputTokens, isNull);
      expect(luna.discoveredMetadata?.features?.inputModalities,
          ['file', 'image', 'text']);
      expect(luna.discoveredMetadata?.features?.outputModalities, ['text']);
      expect(result.models.last.discoveredMetadata, isNull);
    });

    for (final (label, reason, secondPage, maxPages, expectedPages) in [
      (
        'page limit',
        LlmModelCatalogStopReason.pageLimit,
        null,
        1,
        1,
      ),
      (
        'repeat cursor',
        LlmModelCatalogStopReason.invalidPagination,
        page([
          {'id': 'claude-b'}
        ], hasMore: true, cursor: 'claude-a'),
        3,
        2,
      ),
      (
        'missing cursor',
        LlmModelCatalogStopReason.invalidPagination,
        page([
          {'id': 'claude-b'}
        ], hasMore: true),
        3,
        2,
      ),
      (
        'upstream failure',
        LlmModelCatalogStopReason.requestFailed,
        http.Response('untrusted diagnostics', 503),
        3,
        1,
      ),
      (
        'catalog authentication failure',
        LlmModelCatalogStopReason.accessDenied,
        http.Response('untrusted authentication diagnostics', 401),
        3,
        1,
      ),
      (
        'unsupported redirect',
        LlmModelCatalogStopReason.requestFailed,
        http.Response('', 302, headers: {'location': 'https://example.test/'}),
        3,
        1,
      ),
      (
        'undecodable page',
        LlmModelCatalogStopReason.invalidResponse,
        http.Response('{"data": {}}', 200),
        3,
        1,
      ),
    ]) {
      test('preserves decoded pages after $label', () async {
        var requests = 0;
        final service = LlmModelDiscoveryService(
          httpClient: _FakeHttpClient(handler: (_) async {
            if (++requests == 1) {
              return page([
                {'id': 'claude-a'}
              ], hasMore: true, cursor: 'claude-a');
            }
            return secondPage!;
          }),
        );
        final result = await service.discoverCatalog(
          provider: anthropic,
          timeLimit: const Duration(seconds: 2),
          maxPages: maxPages,
        );
        expect(result.isComplete, isFalse);
        expect(result.stopReason, reason);
        expect(result.pagesRead, expectedPages);
        expect(result.models.map((model) => model.id), [
          'claude-a',
          if (expectedPages == 2) 'claude-b',
        ]);
        expect(requests, secondPage == null ? 1 : 2);
      });
    }

    for (final limitPerPage in [false, true]) {
      test(
          '${limitPerPage ? 'page' : 'catalog'} deadline aborts a stalled body',
          () async {
        var requests = 0;
        final bodyCancelled = Completer<void>();
        final body = StreamController<List<int>>(
          onCancel: bodyCancelled.complete,
        );
        addTearDown(body.close);
        Future<void>? aborted;
        final service = LlmModelDiscoveryService(
          httpClient: _FakeHttpClient(handler: (request) async {
            if (++requests == 1) {
              return page([
                {'id': 'claude-a'}
              ], hasMore: true, cursor: 'claude-a');
            }
            aborted = (request as http.AbortableRequest).abortTrigger;
            return http.StreamedResponse(body.stream, 200);
          }),
        );

        final result = await service
            .discoverCatalog(
              provider: anthropic,
              timeLimit: limitPerPage
                  ? const Duration(seconds: 10)
                  : const Duration(milliseconds: 150),
              requestTimeout:
                  limitPerPage ? const Duration(milliseconds: 150) : null,
              maxPages: 3,
            )
            .timeout(const Duration(seconds: 2));

        expect(result.stopReason, LlmModelCatalogStopReason.deadline);
        expect(result.pagesRead, 1);
        expect(result.models.single.id, 'claude-a');
        await aborted!.timeout(const Duration(seconds: 1));
        await bodyCancelled.future.timeout(const Duration(seconds: 1));
        expect(requests, 2);
      });
    }
  });
}

class _FakeHttpClient extends http.BaseClient {
  _FakeHttpClient({required this.handler});

  final Future<http.BaseResponse> Function(http.BaseRequest request) handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await handler(request);
    if (response is http.StreamedResponse) {
      return response;
    }
    final buffered = response as http.Response;
    return http.StreamedResponse(
      Stream.value(buffered.bodyBytes),
      buffered.statusCode,
      headers: buffered.headers,
      reasonPhrase: buffered.reasonPhrase,
    );
  }
}
