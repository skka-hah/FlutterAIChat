import 'dart:async';
import 'dart:convert';

import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/llm/model_capability_override.dart';
import 'package:ai_chat/models/llm/model_capability_source_kind.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/llm_model_discovery_service.dart';
import 'package:ai_chat/services/model_budget_registry.dart';
import 'package:ai_chat/services/model_capability_resolver.dart';
import 'package:ai_chat/services/model_profile_resolver.dart';
import 'package:ai_chat/services/model_recommendation_service.dart';
import 'package:ai_chat/services/models_dev_catalog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _catalog = {
  'openai': {
    'models': {
      'new-model': {
        'id': 'new-model',
        'family': 'new-family',
        'release_date': '2026-12-01',
        'limit': {'context': 250000, 'input': 200000, 'output': 32000},
        'modalities': {
          'input': ['text', 'image'],
          'output': ['text'],
        },
        'tool_call': true,
        'structured_output': true,
        'reasoning': true,
        'reasoning_options': [
          {
            'type': 'effort',
            'values': ['low', 'high'],
          }
        ],
        'cost': {'input': 10},
      },
      'audio-only': {
        'id': 'audio-only',
        'modalities': {
          'output': ['audio'],
        },
      }
    }
  },
  'deepseek': {
    'models': {
      'deepseek-flash': {'id': 'deepseek-flash', 'tool_call': true},
    }
  },
  'anthropic': {
    'models': {
      'claude-fixture': {'id': 'claude-fixture', 'tool_call': true},
    }
  },
  'openrouter': {
    'models': {
      'vendor/text-fixture': {'id': 'vendor/text-fixture', 'tool_call': true},
    }
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('uses cached public facts for 24 hours after a download or revalidation',
      () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    var now = DateTime.utc(2026, 12, 29);
    var requests = 0;
    final catalog = ModelsDevCatalog(
      preferences: preferences,
      now: () => now,
      client: MockClient((request) async {
        requests++;
        expect(request.url.toString(), 'https://models.dev/api.json');
        expect(request.headers.containsKey('Authorization'), isFalse);
        expect(request.headers.containsKey('x-api-key'), isFalse);
        return http.Response(jsonEncode(_catalog), 200,
            headers: {'etag': 'W/"catalog-release"'});
      }),
    );
    await Future.wait([catalog.refresh(), catalog.refresh()]);
    expect(requests, 1);
    expect(catalog.checkedAt, now);
    final reference = catalog.lookup('https://api.openai.com/v1/responses',
        ApiStyle.responses, 'new-model')!;
    expect(reference.capabilities.contextWindowTotal, 250000);
    expect(reference.capabilities.maxInputTokens, 200000);
    expect(reference.capabilities.features!.inputModalities, ['text', 'image']);
    expect(reference.capabilities.features!.reasoningLevels, ['low', 'high']);
    expect(reference.capabilities.features!.structuredOutput, isTrue);
    expect(reference.family, 'new-family');
    expect(preferences.getString('models_dev.reference_catalog.v1'),
        isNot(contains('"cost"')));

    Future<ModelsDevCatalog> restart() async {
      await preferences.reload();
      return ModelsDevCatalog(
        preferences: preferences,
        now: () => now,
        client: MockClient((request) async {
          requests++;
          expect(request.headers['If-None-Match'], 'W/"catalog-release"');
          return http.Response('', 304);
        }),
      );
    }

    now = now.add(const Duration(hours: 23, minutes: 59));
    final restored = await restart();
    await restored.refresh();
    expect(requests, 1);
    expect(restored.checkedAt, catalog.checkedAt);
    expect(
        restored
            .lookup(
                'https://api.openai.com/v1', ApiStyle.responses, 'new-model')!
            .capabilities
            .maxOutputTokens,
        32000);

    now = now.add(const Duration(minutes: 1));
    await restored.refresh();
    expect(requests, 2);
    expect(restored.checkedAt, now);

    now = now.add(const Duration(hours: 23, minutes: 59));
    final revalidated = await restart();
    await revalidated.refresh();
    expect(requests, 2);
    expect(revalidated.checkedAt, restored.checkedAt);
    now = now.add(const Duration(minutes: 1));
    await revalidated.refresh();
    expect(requests, 3);
    expect(revalidated.checkedAt, now);
  });

  test('keeps stale data and backs off for a full hour after a failed refresh',
      () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    var now = DateTime.utc(2026, 12, 29);
    final client =
        MockClient((_) async => http.Response(jsonEncode(_catalog), 200));
    final catalog = ModelsDevCatalog(
      preferences: preferences,
      now: () => now,
      client: client,
    );
    await catalog.refresh();
    final checkedAt = catalog.checkedAt;
    final cached = preferences.getString('models_dev.reference_catalog.v1');

    now = now.add(const Duration(hours: 24));
    final offline = ModelsDevCatalog(
      preferences: preferences,
      now: () => now,
      client: MockClient((_) async {
        now = now.add(const Duration(minutes: 2));
        return http.Response('', 503);
      }),
    );
    await offline.refresh();
    expect(offline.checkedAt, checkedAt);
    expect(preferences.getString('models_dev.reference_catalog.v1'), cached);

    await preferences.reload();
    var requests = 0;
    final restarted = ModelsDevCatalog(
      preferences: preferences,
      now: () => now,
      client: MockClient((_) async {
        requests++;
        return http.Response(jsonEncode(_catalog), 200);
      }),
    );
    now = now.add(const Duration(minutes: 59));
    await restarted.refresh();
    expect(requests, 0);
    expect(
        restarted.lookup(
            'https://api.openai.com/v1', ApiStyle.responses, 'new-model'),
        isNotNull);
    now = now.add(const Duration(minutes: 1));
    await restarted.refresh();
    expect(requests, 1);
    expect(restarted.checkedAt, now);
  });

  test(
      'a 304 without a cached snapshot leaves the first download eligible after backoff',
      () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    var now = DateTime.utc(2026, 12, 29);
    var requests = 0;
    ModelsDevCatalog open() => ModelsDevCatalog(
          preferences: preferences,
          now: () => now,
          client: MockClient((_) async {
            if (++requests == 1) return http.Response('', 304);
            return http.Response(jsonEncode(_catalog), 200);
          }),
        );
    final initial = open();
    await initial.refresh();
    expect(requests, 1);
    expect(initial.checkedAt, isNull);

    await preferences.reload();
    final restarted = open();
    await restarted.refresh();
    expect(requests, 1);
    now = now.add(const Duration(hours: 1));
    await restarted.refresh();
    expect(requests, 2);
    expect(restarted.checkedAt, now);
  });

  test('persists retry eligibility before sending the first request', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final now = DateTime.utc(2026, 12, 29);
    final started = Completer<void>();
    final response = Completer<http.Response>();
    final catalog = ModelsDevCatalog(
      preferences: preferences,
      now: () => now,
      client: MockClient((_) {
        started.complete();
        return response.future;
      }),
    );
    final inProgress = catalog.refresh();
    await started.future;

    await preferences.reload();
    var requests = 0;
    final restarted = ModelsDevCatalog(
      preferences: preferences,
      now: () => now,
      client: MockClient((_) async {
        requests++;
        return http.Response(jsonEncode(_catalog), 200);
      }),
    );
    await restarted.refresh();
    expect(requests, 0);
    response.complete(http.Response('', 503));
    await inProgress;
  });

  test('does not match proxies, other styles, or approximate model IDs',
      () async {
    final catalog = ModelsDevCatalog(
        client:
            MockClient((_) async => http.Response(jsonEncode(_catalog), 200)));
    await catalog.refresh();
    for (final url in [
      'https://api.openai.com.evil.test/v1',
      'https://proxy.test/v1',
      'https://api.openai.com/custom',
      'http://api.openai.com/v1',
      'https://user@api.openai.com/v1',
      'https://api.openai.com/v1?key=value',
    ]) {
      expect(catalog.lookup(url, ApiStyle.responses, 'new-model'), isNull,
          reason: url);
    }
    expect(
        catalog.lookup('https://api.openai.com/v1', ApiStyle.anthropicMessages,
            'new-model'),
        isNull);
    expect(
        catalog.lookup('https://api.openai.com/v1', ApiStyle.responses,
            'new-model-latest'),
        isNull);
    expect(
        catalog
            .presetFor('https://api.anthropic.com/v1/messages',
                ApiStyle.anthropicMessages)!
            .id,
        'anthropic');
    expect(
        catalog
            .presetFor(
                'https://openrouter.ai/api/v1', ApiStyle.chatCompletions)!
            .id,
        'openrouter');
    expect(
        catalog.lookup('https://api.deepseek.com/v1/chat/completions',
            ApiStyle.chatCompletions, 'deepseek-flash'),
        isNotNull);
  });

  test('merges reference facts per field below provider and user settings',
      () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final catalog = ModelsDevCatalog(
        client:
            MockClient((_) async => http.Response(jsonEncode(_catalog), 200)));
    await catalog.refresh();
    final repository =
        AppSettingsRepository(preferences, modelsDevCatalog: catalog);
    const provider = LlmProviderConfig(
      id: 'p',
      name: 'OpenAI',
      apiKey: 'private',
      baseUrl: 'https://api.openai.com/v1',
      apiStyle: ApiStyle.responses,
      models: [
        LlmProviderModel(
          id: 'new-model',
          name: '',
          discoveredMetadata: ModelCapabilityOverride(maxOutputTokens: 16000),
          capabilityOverride: ModelCapabilityOverride(maxInputTokens: 100000),
        ),
      ],
    );
    final model = repository.withModelReferences(provider).models.single;
    final result = ModelProfileResolver.resolve(
      providerId: provider.id,
      baseUrl: provider.baseUrl,
      style: ApiStyle.responses,
      modelId: model.id,
      model: model,
    );
    expect(result.contextWindowTotal, 250000);
    expect(result.maxInputTokens, 100000);
    expect(result.maxOutputTokens, 16000);
    expect(result.fieldSources['contextWindowTotal'],
        ModelCapabilitySourceKind.modelsDev);
    expect(result.fieldSources['maxInputTokens'],
        ModelCapabilitySourceKind.localOverride);
    expect(result.fieldSources['maxOutputTokens'],
        ModelCapabilitySourceKind.providerMetadata);
    expect(model.toJson().containsKey('referenceMetadata'), isFalse);
    expect(model.toJson()['discoveredMetadata'],
        isNot(contains('contextWindowTotal')));
    await repository.saveProvider(provider);
    expect(
        (await repository.getProviders())
            .single
            .models
            .single
            .referenceMetadata,
        isNotNull);
    final runtime = await repository.getLlmConfig();
    expect(runtime.additionalConfig['llm.selected_model_supports_image_input'],
        isTrue);
    final budget = await ModelCapabilityResolver(
      settingsRepository: repository,
      budgetRegistry: ModelBudgetRegistry(),
    ).resolveForRuntime(runtime);
    expect(budget.maxContextTokens, 250000);
    expect(budget.effectiveInputBudget, 100000);
    expect(
        budget.capability.features.availableReasoningLevels, ['low', 'high']);
  });

  test('malformed responses and corrupt cache leave the app usable', () async {
    SharedPreferences.setMockInitialValues({
      'models_dev.reference_catalog.v1': '{broken',
    });
    final preferences = await SharedPreferences.getInstance();
    final catalog = ModelsDevCatalog(
      preferences: preferences,
      client: MockClient((_) async => http.Response('not json', 200)),
    );
    await catalog.refresh();
    expect(catalog.checkedAt, isNull);
    expect(
        catalog.lookup(
            'https://api.openai.com/v1', ApiStyle.responses, 'new-model'),
        isNull);
  });

  test('a partial update preserves cached data for other providers', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    var now = DateTime.utc(2026, 12, 29);
    Map<String, Object?> payload = _catalog;
    final catalog = ModelsDevCatalog(
      preferences: preferences,
      now: () => now,
      client: MockClient((_) async => http.Response(jsonEncode(payload), 200)),
    );
    await catalog.refresh();
    payload = {
      'openai': {
        'models': {
          'new-model': {
            'id': 'new-model',
            'limit': {'context': 125000}
          }
        }
      },
    };
    now = now.add(const Duration(hours: 24));
    await catalog.refresh();
    final restored = ModelsDevCatalog(preferences: preferences);
    expect(
        restored
            .lookup(
                'https://api.openai.com/v1', ApiStyle.responses, 'new-model')!
            .capabilities
            .contextWindowTotal,
        125000);
    expect(
        restored.lookup('https://api.deepseek.com', ApiStyle.chatCompletions,
            'deepseek-flash'),
        isNotNull);
  });

  test('unmatched addresses and non-text models keep their own scope',
      () async {
    const provider = LlmProviderConfig(
      id: 'p',
      name: 'OpenAI',
      apiKey: 'test',
      baseUrl: 'https://api.openai.com/v1',
      apiStyle: ApiStyle.responses,
      models: [
        LlmProviderModel(id: 'new-model', name: ''),
        LlmProviderModel(id: 'audio-only', name: ''),
      ],
    );
    SharedPreferences.setMockInitialValues({
      'llm.providers_seeded': true,
      'llm.providers_json': jsonEncode([
        {
          'id': 'broken',
          'name': 'Broken',
          'baseUrl': 'https://[invalid',
          'models': [],
        },
        provider.toJson(),
      ]),
    });
    final preferences = await SharedPreferences.getInstance();
    final catalog = ModelsDevCatalog(
        client:
            MockClient((_) async => http.Response(jsonEncode(_catalog), 200)));
    await catalog.refresh();
    final repository =
        AppSettingsRepository(preferences, modelsDevCatalog: catalog);
    final providers = await repository.getProviders();
    expect(providers.map((item) => item.id), ['broken', 'p']);
    final models = providers.last.models;
    expect(repository.canUseModelForChat(provider, models.first), isTrue);
    expect(repository.supportsModelImageInput(provider, models.first), isTrue);
    expect(repository.canUseModelForChat(provider, models.last), isFalse);
  });

  test('recommendations enrich only models listed by the selected provider',
      () async {
    final reference = ModelsDevCatalog(
        client:
            MockClient((_) async => http.Response(jsonEncode(_catalog), 200)));
    await reference.refresh();
    const provider = LlmProviderConfig(
      id: 'p',
      name: 'OpenAI',
      apiKey: 'private',
      baseUrl: 'https://api.openai.com/v1',
      apiStyle: ApiStyle.responses,
      models: [],
    );
    final discovery = LlmModelDiscoveryService(
        httpClient: MockClient((_) async => http.Response(
            jsonEncode({
              'data': [
                {'id': 'new-model'},
                {'id': 'unlisted-in-reference'},
              ]
            }),
            200)));
    final snapshot = await discovery.discoverCatalog(
      provider: provider,
      timeLimit: const Duration(seconds: 5),
      maxPages: 1,
    );
    final task = ModelRecommendationTask(
      provider: provider,
      catalog: snapshot,
      maxRecommendations: 2,
      referenceCatalog: reference,
    );
    final input = jsonDecode(task.inputFor('chat')) as Map;
    final models = input['catalog'] as List;
    expect(models.map((item) => item['modelId']),
        ['new-model', 'unlisted-in-reference']);
    expect(models.first['modelsDev']['family'], 'new-family');
    expect(models.first['fieldSources']['contextWindowTotal'], 'modelsDev');
    expect(models.last.containsKey('modelsDev'), isFalse);
    expect(task.inputFor('chat'), isNot(contains('private')));
  });
}
