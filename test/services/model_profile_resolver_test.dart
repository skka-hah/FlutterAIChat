import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/llm/model_capability_override.dart';
import 'package:ai_chat/models/llm/model_capability_source_kind.dart';
import 'package:ai_chat/models/llm/model_features.dart';
import 'package:ai_chat/models/llm/resolved_model_capability.dart';
import 'package:ai_chat/services/model_metadata_parser.dart';
import 'package:ai_chat/services/model_profile_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('resolves individual fields and retains their sources', () {
    final result = ModelProfileResolver.resolve(
      providerId: 'p',
      baseUrl: 'https://example.test',
      style: ApiStyle.responses,
      modelId: 'gpt-image-2',
      model: const LlmProviderModel(
        id: 'gpt-image-2',
        name: '',
        discoveredMetadata: ModelCapabilityOverride(
          maxOutputTokens: 2000,
          features:
              ModelFeatures(image: ImageModelFeatures(qualities: ['low'])),
        ),
        capabilityOverride: ModelCapabilityOverride(
          maxOutputTokens: 1000,
          features: ModelFeatures(image: ImageModelFeatures(formats: ['png'])),
        ),
      ),
      provider: const ResolvedModelCapability(
        providerId: 'p',
        providerStyle: ApiStyle.responses,
        baseUrlFingerprint: 'https://example.test',
        modelId: 'gpt-image-2',
        source: ModelCapabilitySourceKind.providerMetadata,
        features: ModelFeatures(image: ImageModelFeatures(qualities: ['high'])),
      ),
    );
    expect(result.maxOutputTokens, 1000);
    expect(result.features.image!.generation, isTrue);
    expect(result.features.image!.qualities, ['high']);
    expect(result.features.image!.formats, ['png']);
    expect(result.fieldSources['maxOutputTokens'],
        ModelCapabilitySourceKind.localOverride);
    expect(result.fieldSources['image.qualities'],
        ModelCapabilitySourceKind.providerMetadata);
    expect(result.fieldSources['image.generation'],
        ModelCapabilitySourceKind.builtinCatalog);
  });

  test('unknown model and independent input limit do not imply a total', () {
    final result = ModelProfileResolver.resolve(
      providerId: 'p',
      baseUrl: 'https://example.test',
      style: ApiStyle.anthropicMessages,
      modelId: 'custom',
      model: const LlmProviderModel(
        id: 'custom',
        name: '',
        discoveredMetadata: ModelCapabilityOverride(maxInputTokens: 50000),
      ),
      fallback: const ResolvedModelCapability(
        providerId: 'fallback',
        providerStyle: ApiStyle.chatCompletions,
        baseUrlFingerprint: '',
        modelId: 'fallback',
        contextWindowTotal: 32000,
        source: ModelCapabilitySourceKind.builtInFallback,
      ),
    );
    expect(result.contextWindowTotal, isNull);
    expect(result.maxInputTokens, 50000);
    expect(result.features.tools, isNull);
    expect(result.fieldSources.containsKey('contextWindowTotal'), isFalse);
  });

  test('official model metadata preserves modalities and supported effort', () {
    final deepseek = ModelMetadataParser.parse({
      'context_window': 1048576,
      'max_output_tokens': 393216,
      'input_modalities': ['text'],
      'output_modalities': ['text'],
      'effort': {
        'supported_levels': ['low', 'high', 'max']
      },
    });
    expect(deepseek.contextWindowTotal, 1048576);
    expect(deepseek.features!.inputModalities, ['text']);
    expect(deepseek.features!.reasoningLevels, ['low', 'high', 'max']);
    final claude = ModelMetadataParser.parse({
      'max_input_tokens': 200000,
      'max_tokens': 64000,
      'capabilities': {
        'image_input': {'supported': false},
        'effort': {
          'supported': true,
          'low': {'supported': true},
          'high': {'supported': true},
          'max': {'supported': false}
        },
        'thinking': {
          'types': {
            'adaptive': {'supported': true}
          }
        },
      },
    });
    expect(claude.contextWindowTotal, isNull);
    expect(claude.maxInputTokens, 200000);
    expect(claude.features!.inputModalities, ['text']);
    expect(claude.features!.reasoningLevels, ['low', 'high']);
    expect(claude.features!.adaptiveThinking, isTrue);
    final restored = ModelCapabilityOverride.fromJson(claude.toJson());
    final resolved = ModelProfileResolver.resolve(
      providerId: 'p',
      baseUrl: 'https://example.test',
      style: ApiStyle.anthropicMessages,
      modelId: 'custom',
      model: LlmProviderModel(
          id: 'custom', name: '', discoveredMetadata: restored),
    );
    expect(resolved.features.adaptiveThinking, isTrue);
    expect(resolved.fieldSources['adaptiveThinking'],
        ModelCapabilitySourceKind.providerMetadata);
  });

  test('built-in image input differs from image generation', () {
    expect(
        ModelProfileResolver.supportsImageInput(
          const LlmProviderModel(id: 'deepseek-v4-pro', name: ''),
        ),
        isFalse);
    expect(
        ModelProfileResolver.supportsImageInput(
          const LlmProviderModel(id: 'deepseek-flash', name: ''),
        ),
        isTrue);
    expect(
        ModelProfileResolver.supportsImageInput(
          const LlmProviderModel(id: 'unknown', name: ''),
        ),
        isNull);
  });
}
