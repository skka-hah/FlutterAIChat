import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/llm/image_generation_preferences.dart';
import 'package:ai_chat/services/image_generation_config_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('ImageGenerationConfigResolver', () {
    test('uses selected model preferences and its documented constraints', () {
      final config = const ImageGenerationConfigResolver().resolve(
        providers: const [
          LlmProviderConfig(
            id: 'p',
            name: 'Images',
            apiKey: 'key',
            baseUrl: 'https://example.test/v1',
            models: [
              LlmProviderModel(
                id: 'gpt-image-2.6-flare',
                name: '',
                supportsImageGeneration: true,
                imagePreferences: ImageGenerationPreferences(
                  quality: 'xhigh',
                  size: '1536x1024',
                  format: 'webp',
                  background: 'transparent',
                ),
              ),
            ],
          ),
        ],
        additionalConfig: const {},
      );
      expect(config!.qualityDefault, 'xhigh');
      expect(config.sizeDefault, '1536x1024');
      expect(config.formatDefault, 'webp');
      expect(config.backgroundDefault, 'transparent');
      expect(config.features!.qualities, contains('max'));
    });
    test('auto-selects the only model marked as image generation capable', () {
      const resolver = ImageGenerationConfigResolver();

      final config = resolver.resolve(
        providers: const [
          LlmProviderConfig(
            id: 'chat-provider',
            name: 'Chat Provider',
            apiKey: 'chat-key',
            baseUrl: 'https://chat.example/v1',
            models: [
              LlmProviderModel(id: 'chat-model', name: 'Chat Model'),
            ],
          ),
          LlmProviderConfig(
            id: 'beehears',
            name: 'Beehears',
            apiKey: 'image-key',
            baseUrl: 'https://ai.beehears.com/v1',
            models: [
              LlmProviderModel(
                id: 'gpt-image-2',
                name: 'GPT Image 2',
                supportsImageGeneration: true,
              ),
            ],
          ),
        ],
        additionalConfig: const {
          'llm.selected_provider_id': 'chat-provider',
        },
      );

      expect(config, isNotNull);
      expect(config!.providerId, 'beehears');
      expect(config.model, 'gpt-image-2');
      expect(config.apiKey, 'image-key');
      expect(config.baseUrl, 'https://ai.beehears.com/v1');
      expect(config.qualityDefault, 'medium');
    });

    test('uses explicit default when multiple image generation models exist',
        () {
      const resolver = ImageGenerationConfigResolver();

      final config = resolver.resolve(
        providers: const [
          LlmProviderConfig(
            id: 'openai',
            name: 'OpenAI',
            apiKey: 'openai-key',
            baseUrl: 'https://api.openai.com/v1',
            models: [
              LlmProviderModel(
                id: 'gpt-image-1',
                name: 'GPT Image 1',
                supportsImageGeneration: true,
              ),
            ],
          ),
          LlmProviderConfig(
            id: 'beehears',
            name: 'Beehears',
            apiKey: 'image-key',
            baseUrl: 'https://ai.beehears.com/v1',
            models: [
              LlmProviderModel(
                id: 'gpt-image-2',
                name: 'GPT Image 2',
                supportsImageGeneration: true,
              ),
            ],
          ),
        ],
        additionalConfig: const {
          'image_generation.default_provider_id': 'beehears',
          'image_generation.default_model_id': 'gpt-image-2',
          'image_generation.quality_default': 'low',
        },
      );

      expect(config, isNotNull);
      expect(config!.providerId, 'beehears');
      expect(config.model, 'gpt-image-2');
    });

    test('returns null when explicit default is not image generation capable',
        () {
      const resolver = ImageGenerationConfigResolver();

      final config = resolver.resolve(
        providers: const [
          LlmProviderConfig(
            id: 'beehears',
            name: 'Beehears',
            apiKey: 'image-key',
            baseUrl: 'https://ai.beehears.com/v1',
            models: [
              LlmProviderModel(id: 'text-model', name: 'Text Model'),
            ],
          ),
        ],
        additionalConfig: const {
          'image_generation.default_provider_id': 'beehears',
          'image_generation.default_model_id': 'text-model',
        },
      );

      expect(config, isNull);
    });

    test('image input support does not imply image generation support', () {
      const resolver = ImageGenerationConfigResolver();

      final config = resolver.resolve(
        providers: const [
          LlmProviderConfig(
            id: 'vision-provider',
            name: 'Vision Provider',
            apiKey: 'vision-key',
            baseUrl: 'https://vision.example/v1',
            models: [
              LlmProviderModel(
                id: 'vision-model',
                name: 'Vision Model',
                supportsImageInput: true,
              ),
            ],
          ),
        ],
        additionalConfig: const {
          'llm.selected_provider_id': 'vision-provider',
        },
      );

      expect(config, isNull);
    });
  });
}
