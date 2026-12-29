import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/image_generation_preferences.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/llm/model_capability_override.dart';
import 'package:ai_chat/models/llm/model_features.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/model_recommendation_draft.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _manual = LlmProviderModel(
  id: 'manual',
  name: '我的模型',
  supportsImageInput: true,
  supportsImageGeneration: true,
  capabilityOverride: ModelCapabilityOverride(maxInputTokens: 2400),
  discoveredMetadata: ModelCapabilityOverride(maxOutputTokens: 800),
  reasoningEffort: 'high',
  imagePreferences: ImageGenerationPreferences(format: 'webp'),
);

const _provider = LlmProviderConfig(
  id: 'provider',
  name: '测试服务',
  apiKey: 'test-credential',
  baseUrl: 'https://example.test/v1',
  apiStyle: ApiStyle.responses,
  models: [_manual, LlmProviderModel(id: 'uncatalogued', name: '手动保留')],
  sideModelId: 'manual',
);

const _revision = 'catalog-1';
const _catalog = [
  LlmProviderModel(id: 'manual', name: '不要覆盖手动名称'),
  LlmProviderModel(
    id: 'gpt-image-1',
    name: '首个目录条目',
    supportsImageInput: true,
    supportsImageGeneration: true,
    capabilityOverride: ModelCapabilityOverride(maxInputTokens: 200),
    discoveredMetadata: ModelCapabilityOverride(
      features: ModelFeatures(image: ImageModelFeatures(generation: true)),
    ),
    reasoningEffort: 'high',
    imagePreferences: ImageGenerationPreferences(format: 'png'),
  ),
  LlmProviderModel(id: 'next', name: '第二个模型'),
  LlmProviderModel(id: 'gpt-image-1', name: '重复条目'),
  LlmProviderModel(id: 'unselected', name: '未勾选'),
];

ModelRecommendationDraft _draft(LlmProviderConfig provider) =>
    ModelRecommendationDraft.fromCatalog(
      provider: provider,
      catalogRevision: _revision,
      models: _catalog,
    );

void main() {
  test('merges explicit IDs in catalog order and preserves manual settings',
      () {
    final draft = _draft(_provider);
    final current = LlmProviderConfig.fromJson(_provider.toJson());
    final merged = draft.merge(
      current: current,
      catalogRevision: _revision,
      selectedModelIds: ['next', 'manual', 'gpt-image-1', 'next'],
    );

    expect(merged.models.map((model) => model.id),
        ['manual', 'uncatalogued', 'gpt-image-1', 'next']);
    expect(merged.models.take(2), orderedEquals(current.models));
    expect(merged.sideModelId, current.sideModelId);
    expect(merged.apiStyle, current.apiStyle);
    final added = merged.models[2];
    expect(added.name, '首个目录条目');
    expect(added.discoveredMetadata?.features?.image?.generation, isTrue);
    expect(added.supportsImageGeneration, isFalse);
    expect(added.supportsImageInput, isFalse);
    expect(added.capabilityOverride, isNull);
    expect(added.reasoningEffort, isNull);
    expect(added.imagePreferences, isNull);

    expect(
      _draft(merged).merge(
        current: merged,
        catalogRevision: _revision,
        selectedModelIds: ['gpt-image-1', 'next'],
      ),
      same(merged),
    );
    expect(
      () => draft.merge(
        current: merged,
        catalogRevision: _revision,
        selectedModelIds: ['next'],
      ),
      throwsStateError,
    );
  });

  test('empty selection changes nothing and unknown IDs are refused', () {
    final draft = _draft(_provider);
    expect(
      draft.merge(
        current: _provider,
        catalogRevision: _revision,
        selectedModelIds: [],
      ),
      same(_provider),
    );
    expect(
      () => draft.merge(
        current: _provider,
        catalogRevision: _revision,
        selectedModelIds: ['next', 'uncatalogued'],
      ),
      throwsArgumentError,
    );
  });

  test('different revisions and changes anywhere in the provider are stale',
      () {
    final draft = _draft(_provider);
    for (final change in [
      {'id': 'other'},
      {'baseUrl': 'https://other.example.test/v1'},
      {'apiKey': 'replacement'},
      {'apiStyle': 'chatCompletions'},
      {'sideModelId': 'uncatalogued'},
      {
        'models': [
          {..._manual.toJson(), 'reasoningEffort': 'low'},
          _provider.models.last.toJson(),
        ],
      },
    ]) {
      expect(
        () => draft.merge(
          current:
              LlmProviderConfig.fromJson({..._provider.toJson(), ...change}),
          catalogRevision: _revision,
          selectedModelIds: ['next'],
        ),
        throwsStateError,
      );
    }
    expect(
      () => draft.merge(
        current: _provider,
        catalogRevision: 'catalog-2',
        selectedModelIds: ['next'],
      ),
      throwsStateError,
    );
  });

  test('catalog metadata is frozen across caller and preview edits', () {
    final modalities = ['text'];
    final draft = ModelRecommendationDraft.fromCatalog(
      provider: _provider,
      catalogRevision: _revision,
      models: [
        LlmProviderModel(
          id: 'next',
          name: '测试模型',
          discoveredMetadata: ModelCapabilityOverride(
            features: ModelFeatures(inputModalities: modalities),
          ),
        ),
      ],
    );
    modalities[0] = 'audio';
    List<String> previewModalities() => draft
        .merge(
          current: _provider,
          catalogRevision: _revision,
          selectedModelIds: ['next'],
        )
        .models
        .last
        .discoveredMetadata!
        .features!
        .inputModalities!;
    final first = previewModalities();
    expect(first, ['text']);
    first[0] = 'image';
    expect(previewModalities(), ['text']);
  });

  test('only explicitly saving the preview writes to test settings', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final repository = AppSettingsRepository(
      await SharedPreferences.getInstance(),
      localDefaultsLoader: () async => null,
    );
    await repository.saveProvider(_provider);
    await repository.selectProviderAndModel(
      providerId: _provider.id,
      modelId: 'uncatalogued',
    );
    await repository.saveImageGenerationSelection(
      providerId: _provider.id,
      modelId: _manual.id,
    );
    final current = (await repository.getProviders()).single;
    final result = _draft(current).merge(
      current: current,
      catalogRevision: _revision,
      selectedModelIds: ['gpt-image-1'],
    );

    expect((await repository.getProviders()).single.toJson(), current.toJson());
    await repository.saveProvider(result);
    expect((await repository.getProviders()).single.toJson(), result.toJson());
    final selection = await repository.getSelectionState();
    expect(selection.selectedProviderId, _provider.id);
    expect(selection.selectedModelId, 'uncatalogued');
    final config = await repository.getAdditionalConfig();
    expect(config['image_generation.default_provider_id'], _provider.id);
    expect(config['image_generation.default_model_id'], _manual.id);
  });
}
