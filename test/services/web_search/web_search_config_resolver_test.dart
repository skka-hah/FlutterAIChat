import 'package:ai_chat/services/web_search/web_search_config_resolver.dart';
import 'package:ai_chat/services/web_search/web_search_types.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const resolver = WebSearchConfigResolver();

  group('WebSearchConfigResolver', () {
    test('enables zero-key vertical enhancers by default when config is empty',
        () {
      final config = resolver.resolve(const {});
      expect(config.primaryProvider, WebSearchProviderId.tavily);
      expect(config.hasConfiguredGeneralSearch, isFalse);
      expect(config.hasConfiguredTextSearch, isTrue);
      expect(config.hasConfiguredImageSearch, isTrue);
      expect(config.autoFallback, isTrue);
      expect(config.openAlexEnabled, isTrue);
      expect(config.wikimediaImagesEnabled, isTrue);
      expect(
        config.resolveImageCandidates().map((c) => c.provider),
        [WebSearchProviderId.wikimedia],
      );
    });

    test('selects first configured general provider when provider key omitted',
        () {
      final config = resolver.resolve(const {
        'web_search.exa_api_key': 'exa-secret',
      });
      expect(config.primaryProvider, WebSearchProviderId.exa);
      expect(config.hasConfiguredGeneralSearch, isTrue);
      expect(config.hasConfiguredImageSearch, isTrue);
      expect(
        config.resolveTextCandidates().map((c) => c.provider),
        [WebSearchProviderId.exa],
      );
      expect(
        config.resolveImageCandidates().map((c) => c.provider),
        [WebSearchProviderId.wikimedia],
      );
    });

    test('allows disabling OpenAlex and Wikimedia Commons explicitly', () {
      final config = resolver.resolve(const {
        'web_search.exa_api_key': 'exa-secret',
        'web_search.openalex_enabled': 'false',
        'web_search.wikimedia_images_enabled': 'false',
      });
      expect(config.openAlexEnabled, isFalse);
      expect(config.wikimediaImagesEnabled, isFalse);
      expect(config.hasConfiguredImageSearch, isFalse);
      expect(
        config
            .resolveTextCandidates(
              options: const WebSearchOptions(topic: WebSearchTopic.academic),
            )
            .map((c) => c.provider),
        [WebSearchProviderId.exa],
      );
    });

    test('orders primary, explicit fallbacks, and remaining configured engines',
        () {
      final config = resolver.resolve(const {
        'web_search.provider': 'exa',
        'web_search.fallback_providers': 'searxng,tavily',
        'web_search.exa_api_key': 'exa-key',
        'web_search.tavily_api_key': 'tavily-key',
        'web_search.brave_api_key': 'brave-key',
        'web_search.searxng_base_url': 'https://search.example.com/search',
      });
      expect(
        config.resolveTextCandidates().map((c) => c.provider),
        [
          WebSearchProviderId.exa,
          WebSearchProviderId.searxng,
          WebSearchProviderId.tavily,
          WebSearchProviderId.brave,
        ],
      );
      expect(
        config.resolveImageCandidates().map((c) => c.provider),
        [WebSearchProviderId.tavily, WebSearchProviderId.wikimedia],
      );
    });

    test('honors auto_fallback=false by keeping only configured primary', () {
      final config = resolver.resolve(const {
        'web_search.provider': 'exa',
        'web_search.auto_fallback': 'false',
        'web_search.exa_api_key': 'exa-key',
        'web_search.tavily_api_key': 'tavily-key',
      });
      expect(
        config.resolveTextCandidates().map((c) => c.provider),
        [WebSearchProviderId.exa],
      );
    });

    test('places OpenAlex first for academic topic by default', () {
      final config = resolver.resolve(const {
        'web_search.provider': 'exa',
        'web_search.exa_api_key': 'exa-key',
      });
      expect(
        config
            .resolveTextCandidates(
              options: const WebSearchOptions(topic: WebSearchTopic.academic),
            )
            .map((c) => c.provider),
        [WebSearchProviderId.openalex, WebSearchProviderId.exa],
      );
      expect(
        config.resolveTextCandidates().map((c) => c.provider),
        [WebSearchProviderId.exa],
      );
    });

    test('flags unsupported explicit provider name without silent coercion',
        () {
      final config = resolver.resolve(const {
        'web_search.provider': 'custom_unknown',
        'web_search.tavily_api_key': 'tavily-key',
      });
      expect(config.unsupportedPrimaryProvider, 'custom_unknown');
      expect(config.hasConfiguredGeneralSearch, isFalse);
      expect(config.resolveTextCandidates(), isEmpty);
    });

    test('validates SearXNG requires valid http/https baseUrl', () {
      final invalid = resolver.resolve(const {
        'web_search.provider': 'searxng',
        'web_search.searxng_base_url': 'not-a-url',
      });
      expect(invalid.hasConfiguredGeneralSearch, isFalse);

      final valid = resolver.resolve(const {
        'web_search.provider': 'searxng',
        'web_search.searxng_base_url': 'https://search.example.com',
      });
      expect(valid.hasConfiguredGeneralSearch, isTrue);
      expect(
        valid.configFor(WebSearchProviderId.searxng).baseUrlHost,
        'search.example.com',
      );
    });

    test('routingFingerprint changes when routing or toggles change', () {
      final a = resolver.resolve(const {'web_search.exa_api_key': 'k1'});
      final b = resolver.resolve(const {
        'web_search.exa_api_key': 'k1',
        'web_search.openalex_enabled': 'false',
      });
      expect(a.routingFingerprint, isNot(b.routingFingerprint));
    });
  });
}
