import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/llm_model_discovery_service.dart';
import 'package:ai_chat/services/llm_model_test_service.dart';
import 'package:ai_chat/services/quick_provider_setup_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late AppSettingsRepository repository;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    repository = AppSettingsRepository(
      prefs,
      localDefaultsLoader: () async => null,
    );
  });

  group('QuickProviderPreset', () {
    test('aligns canonical endpoints and api styles with ModelsDevCatalog', () {
      expect(
        QuickProviderPreset.values.map((p) => p.id).toList(),
        ['openai', 'anthropic', 'deepseek', 'openrouter'],
      );

      for (final preset in QuickProviderPreset.values) {
        final matched =
            repository.modelsDevCatalog.presetFor(preset.baseUrl, preset.apiStyle);
        expect(matched, isNotNull, reason: 'preset ${preset.id} should match');
        expect(matched!.id, preset.id);
        expect(matched.name, preset.name);
        expect(matched.style, preset.apiStyle);
      }

      expect(
        QuickProviderPreset.openai.baseUrl,
        'https://api.openai.com/v1/responses',
      );
      expect(QuickProviderPreset.openai.apiStyle, ApiStyle.responses);
      expect(
        QuickProviderPreset.anthropic.baseUrl,
        'https://api.anthropic.com/v1/messages',
      );
      expect(
        QuickProviderPreset.anthropic.apiStyle,
        ApiStyle.anthropicMessages,
      );
      expect(
        QuickProviderPreset.deepseek.baseUrl,
        'https://api.deepseek.com/chat/completions',
      );
      expect(QuickProviderPreset.deepseek.apiStyle, ApiStyle.chatCompletions);
      expect(
        QuickProviderPreset.openrouter.baseUrl,
        'https://openrouter.ai/api/v1/chat/completions',
      );
      expect(
        QuickProviderPreset.openrouter.apiStyle,
        ApiStyle.chatCompletions,
      );
    });
  });

  group('QuickProviderSetupService end-to-end presets', () {
    test('OpenAI preset discovers models, picks flagship + mini side, verifies, and persists',
        () async {
      final seenRequests = <String>[];
      final client = MockClient((request) async {
        seenRequests.add('${request.method} ${request.url}');
        if (request.method == 'GET' && request.url.path == '/v1/models') {
          expect(request.headers['Authorization'], 'Bearer sk-openai-test-key');
          return http.Response(
            jsonEncode({
              'data': [
                {'id': 'text-embedding-3-large'},
                {'id': 'whisper-1'},
                {'id': 'gpt-image-2'},
                {'id': 'gpt-4o-mini'},
                {'id': 'gpt-4.1'},
                {'id': 'gpt-5.4'},
                {'id': 'gpt-5.4-mini'},
              ],
            }),
            200,
          );
        }
        if (request.method == 'POST' && request.url.path == '/v1/responses') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['model'], 'gpt-5.4');
          return http.Response(
            jsonEncode({
              'output': [
                {
                  'type': 'message',
                  'content': [
                    {'type': 'output_text', 'text': 'pong'},
                  ],
                },
              ],
            }),
            200,
          );
        }
        return http.Response('unexpected ${request.url}', 404);
      });

      final service = QuickProviderSetupService(
        repository: repository,
        discoveryService: LlmModelDiscoveryService(httpClient: client),
        testService: LlmModelTestService(httpClient: client),
        now: () => DateTime.utc(2026, 12, 31, 10, 0, 0),
      );

      final result = await service.setupWithPreset(
        preset: QuickProviderPreset.openai,
        apiKey: '  sk-openai-test-key  ',
      );

      expect(result.preset, QuickProviderPreset.openai);
      expect(result.selectedPrimaryModelId, 'gpt-5.4');
      expect(result.selectedSideModelId, 'gpt-5.4-mini');
      expect(result.discoveredModelCount, 7);
      expect(result.provider.name, 'OpenAI');
      expect(result.provider.apiKey, 'sk-openai-test-key');
      expect(result.provider.baseUrl, 'https://api.openai.com/v1/responses');
      expect(result.provider.apiStyle, ApiStyle.responses);
      expect(result.provider.sideModelId, 'gpt-5.4-mini');
      expect(result.provider.models.first.id, 'gpt-5.4');
      expect(result.provider.models[1].id, 'gpt-5.4-mini');

      final providers = await repository.getProviders();
      expect(providers, hasLength(1));
      final selection = await repository.getSelectionState();
      expect(selection.selectedProviderId, result.provider.id);
      expect(selection.selectedModelId, 'gpt-5.4');
      expect(seenRequests, [
        'GET https://api.openai.com/v1/models',
        'POST https://api.openai.com/v1/responses',
      ]);
    });

    test('Anthropic preset uses x-api-key, picks Sonnet primary and Haiku side',
        () async {
      final client = MockClient((request) async {
        expect(request.headers['x-api-key'], 'sk-ant-valid');
        expect(request.headers['anthropic-version'], '2023-06-01');
        if (request.method == 'GET' && request.url.path == '/v1/models') {
          return http.Response(
            jsonEncode({
              'data': [
                {'id': 'claude-haiku-4-5-20251001', 'display_name': 'Claude Haiku 4.5'},
                {'id': 'claude-opus-4-6', 'display_name': 'Claude Opus 4.6'},
                {'id': 'claude-sonnet-4-6', 'display_name': 'Claude Sonnet 4.6'},
              ],
              'has_more': false,
            }),
            200,
          );
        }
        if (request.method == 'POST' && request.url.path == '/v1/messages') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['model'], 'claude-sonnet-4-6');
          return http.Response(
            jsonEncode({
              'content': [
                {'type': 'text', 'text': 'pong'},
              ],
            }),
            200,
          );
        }
        return http.Response('unexpected', 404);
      });

      final service = QuickProviderSetupService(
        repository: repository,
        discoveryService: LlmModelDiscoveryService(httpClient: client),
        testService: LlmModelTestService(httpClient: client),
      );

      final result = await service.setupWithPreset(
        preset: QuickProviderPreset.anthropic,
        apiKey: 'sk-ant-valid',
        customName: 'My Claude',
      );

      expect(result.provider.name, 'My Claude');
      expect(result.provider.apiStyle, ApiStyle.anthropicMessages);
      expect(result.selectedPrimaryModelId, 'claude-sonnet-4-6');
      expect(result.selectedSideModelId, 'claude-haiku-4-5-20251001');
      expect(result.discoveredModelCount, 3);
    });

    test('DeepSeek preset picks pro/flash or chat cleanly', () async {
      final service = QuickProviderSetupService(
        repository: repository,
        discoverModels: (_) async => const [
          LlmProviderModel(id: 'deepseek-reasoner', name: ''),
          LlmProviderModel(id: 'deepseek-chat', name: ''),
        ],
        verifyModel: (_, __) async {},
      );

      final result = await service.setupWithPreset(
        preset: QuickProviderPreset.deepseek,
        apiKey: 'sk-ds-key',
      );

      expect(result.selectedPrimaryModelId, 'deepseek-chat');
      expect(result.selectedSideModelId, 'deepseek-chat');
      expect(result.provider.apiStyle, ApiStyle.chatCompletions);

      final v4Service = QuickProviderSetupService(
        repository: repository,
        discoverModels: (_) async => const [
          LlmProviderModel(id: 'deepseek-flash', name: ''),
          LlmProviderModel(id: 'deepseek-v4-pro', name: ''),
        ],
        verifyModel: (_, __) async {},
      );
      final v4Result = await v4Service.setupWithPreset(
        preset: QuickProviderPreset.deepseek,
        apiKey: 'sk-ds-key',
      );
      expect(v4Result.selectedPrimaryModelId, 'deepseek-v4-pro');
      expect(v4Result.selectedSideModelId, 'deepseek-flash');
    });

    test('OpenRouter preset filters dedicated image models and selects flagship + fast side',
        () async {
      final service = QuickProviderSetupService(
        repository: repository,
        discoverModels: (_) async => const [
          LlmProviderModel(id: 'google/gemini-3.1-flash-image', name: ''),
          LlmProviderModel(id: 'google/gemini-2.5-flash', name: ''),
          LlmProviderModel(id: 'anthropic/claude-sonnet-4.6', name: ''),
          LlmProviderModel(id: 'openai/gpt-4.1-mini', name: ''),
        ],
        verifyModel: (_, __) async {},
      );

      final result = await service.setupWithPreset(
        preset: QuickProviderPreset.openrouter,
        apiKey: 'sk-or-key',
      );

      expect(result.selectedPrimaryModelId, 'anthropic/claude-sonnet-4.6');
      expect(result.selectedSideModelId, 'openai/gpt-4.1-mini');
      expect(result.discoveredModelCount, 4);
    });
  });

  group('Model selection heuristics and repository preservation', () {
    test('falls back cleanly when only unknown or single chat models exist',
        () async {
      final singleModelService = QuickProviderSetupService(
        repository: repository,
        discoverModels: (_) async => const [
          LlmProviderModel(id: 'custom-chat-v1', name: 'Custom Chat'),
        ],
        verifyModel: (_, __) async {},
      );
      final single = await singleModelService.setupWithPreset(
        preset: QuickProviderPreset.openai,
        apiKey: 'sk-single',
      );
      expect(single.selectedPrimaryModelId, 'custom-chat-v1');
      expect(single.selectedSideModelId, 'custom-chat-v1');

      final unknownPairService = QuickProviderSetupService(
        repository: repository,
        discoverModels: (_) async => const [
          LlmProviderModel(id: 'acme-small', name: ''),
          LlmProviderModel(id: 'acme-pro', name: ''),
        ],
        verifyModel: (_, __) async {},
      );
      final pair = await unknownPairService.setupWithPreset(
        preset: QuickProviderPreset.openai,
        apiKey: 'sk-pair',
      );
      expect(pair.selectedPrimaryModelId, 'acme-pro');
      expect(pair.selectedSideModelId, 'acme-small');
    });

    test('preserves unrelated existing providers and allocates unique IDs',
        () async {
      const existing = LlmProviderConfig(
        id: 'existing-custom',
        name: 'My Existing Provider',
        apiKey: 'sk-existing-keep-me',
        baseUrl: 'https://custom.example.com/v1/chat/completions',
        apiStyle: ApiStyle.chatCompletions,
        models: [LlmProviderModel(id: 'my-model', name: 'My Model')],
        sideModelId: 'my-model',
      );
      await repository.saveProvider(existing);
      await repository.selectProviderAndModel(
        providerId: existing.id,
        modelId: 'my-model',
      );

      final fixedTime = DateTime.utc(2026, 12, 31, 12, 0, 0);
      final service = QuickProviderSetupService(
        repository: repository,
        discoverModels: (_) async => const [
          LlmProviderModel(id: 'gpt-4.1', name: ''),
          LlmProviderModel(id: 'gpt-4.1-mini', name: ''),
        ],
        verifyModel: (_, __) async {},
        now: () => fixedTime,
      );

      final first = await service.setupWithPreset(
        preset: QuickProviderPreset.openai,
        apiKey: 'sk-first',
      );
      final second = await service.setupWithPreset(
        preset: QuickProviderPreset.openai,
        apiKey: 'sk-second',
      );

      final all = await repository.getProviders();
      expect(all, hasLength(3));
      final preserved = all.firstWhere((p) => p.id == existing.id);
      expect(preserved.name, 'My Existing Provider');
      expect(preserved.apiKey, 'sk-existing-keep-me');
      expect(preserved.models.single.id, 'my-model');
      expect(first.provider.id, isNot(second.provider.id));

      final selection = await repository.getSelectionState();
      expect(selection.selectedProviderId, second.provider.id);
      expect(selection.selectedModelId, 'gpt-4.1');
    });
  });

  group('Error handling and secret protection', () {
    const secretKey = 'sk-ultra-secret-do-not-leak-987654';

    test('rejects empty apiKey without touching repository', () async {
      final service = QuickProviderSetupService(
        repository: repository,
        discoverModels: (_) async => fail('must not discover with empty key'),
      );

      await expectLater(
        () => service.setupWithPreset(
          preset: QuickProviderPreset.openai,
          apiKey: '   ',
        ),
        throwsA(
          isA<QuickProviderSetupException>()
              .having((e) => e.code, 'code', QuickProviderSetupErrorCode.emptyApiKey),
        ),
      );
      expect(await repository.getProviders(), isEmpty);
    });

    test('auth failure during discovery leaves repository unchanged and never leaks secret',
        () async {
      final client = MockClient((request) async {
        return http.Response(
          '{"error":{"message":"Invalid API key: $secretKey"}}',
          401,
        );
      });
      final service = QuickProviderSetupService(
        repository: repository,
        discoveryService: LlmModelDiscoveryService(httpClient: client),
        testService: LlmModelTestService(httpClient: client),
      );

      await expectLater(
        () => service.setupWithPreset(
          preset: QuickProviderPreset.openai,
          apiKey: secretKey,
        ),
        throwsA(
          isA<QuickProviderSetupException>()
              .having((e) => e.code, 'code', QuickProviderSetupErrorCode.authFailed)
              .having((e) => e.safeUserMessage, 'safeUserMessage',
                  isNot(contains(secretKey)))
              .having((e) => e.toString(), 'toString',
                  isNot(contains(secretKey))),
        ),
      );
      expect(await repository.getProviders(), isEmpty);
    });

    test('network failure during discovery leaves repository unchanged and never leaks secret',
        () async {
      final service = QuickProviderSetupService(
        repository: repository,
        discoverModels: (_) async =>
            throw Exception('SocketException while sending $secretKey'),
        verifyModel: (_, __) async {},
      );

      await expectLater(
        () => service.setupWithPreset(
          preset: QuickProviderPreset.deepseek,
          apiKey: secretKey,
        ),
        throwsA(
          isA<QuickProviderSetupException>()
              .having(
                  (e) => e.code, 'code', QuickProviderSetupErrorCode.networkFailed)
              .having((e) => e.safeUserMessage, 'safeUserMessage',
                  isNot(contains(secretKey))),
        ),
      );
      expect(await repository.getProviders(), isEmpty);
    });

    test('verification auth failure after public catalog leaves repository unchanged and hides secret',
        () async {
      final client = MockClient((request) async {
        if (request.method == 'GET') {
          return http.Response(
            jsonEncode({
              'data': [
                {'id': 'anthropic/claude-sonnet-4.6'},
              ],
            }),
            200,
          );
        }
        return http.Response(
          '{"error":"Unauthorized token $secretKey"}',
          401,
        );
      });
      final service = QuickProviderSetupService(
        repository: repository,
        discoveryService: LlmModelDiscoveryService(httpClient: client),
        testService: LlmModelTestService(httpClient: client),
      );

      await expectLater(
        () => service.setupWithPreset(
          preset: QuickProviderPreset.openrouter,
          apiKey: secretKey,
        ),
        throwsA(
          isA<QuickProviderSetupException>()
              .having((e) => e.code, 'code', QuickProviderSetupErrorCode.authFailed)
              .having((e) => e.safeUserMessage, 'safeUserMessage',
                  isNot(contains(secretKey))),
        ),
      );
      expect(await repository.getProviders(), isEmpty);
    });

    test('catalog with only non-chat models fails with noUsableModels without persisting',
        () async {
      final service = QuickProviderSetupService(
        repository: repository,
        discoverModels: (_) async => const [
          LlmProviderModel(id: 'text-embedding-3-large', name: ''),
          LlmProviderModel(id: 'gpt-image-2', name: ''),
          LlmProviderModel(id: 'whisper-1', name: ''),
        ],
        verifyModel: (_, __) async {},
      );

      await expectLater(
        () => service.setupWithPreset(
          preset: QuickProviderPreset.openai,
          apiKey: secretKey,
        ),
        throwsA(
          isA<QuickProviderSetupException>().having(
            (e) => e.code,
            'code',
            QuickProviderSetupErrorCode.noUsableModels,
          ),
        ),
      );
      expect(await repository.getProviders(), isEmpty);
    });

    test('timeout during verification maps to timeout code without persisting',
        () async {
      final service = QuickProviderSetupService(
        repository: repository,
        discoverModels: (_) async => const [
          LlmProviderModel(id: 'deepseek-chat', name: ''),
        ],
        verifyModel: (_, __) async =>
            throw TimeoutException('Timed out using $secretKey'),
      );

      await expectLater(
        () => service.setupWithPreset(
          preset: QuickProviderPreset.deepseek,
          apiKey: secretKey,
        ),
        throwsA(
          isA<QuickProviderSetupException>()
              .having((e) => e.code, 'code', QuickProviderSetupErrorCode.timeout)
              .having((e) => e.safeUserMessage, 'safeUserMessage',
                  isNot(contains(secretKey))),
        ),
      );
      expect(await repository.getProviders(), isEmpty);
    });
  });
}
