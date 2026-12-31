import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'web_search_types.dart';

/// Storage keys for web search configuration inside `additionalConfig`.
abstract final class WebSearchConfigKeys {
  static const String provider = 'web_search.provider';
  static const String fallbackProviders = 'web_search.fallback_providers';
  static const String autoFallback = 'web_search.auto_fallback';
  static const String openAlexEnabled = 'web_search.openalex_enabled';
  static const String wikimediaImagesEnabled =
      'web_search.wikimedia_images_enabled';
}

/// Resolved runtime search configuration built from app settings.
class WebSearchRuntimeConfig {
  const WebSearchRuntimeConfig({
    required this.primaryProvider,
    required this.explicitPrimaryProviderRaw,
    required this.unsupportedPrimaryProvider,
    required this.fallbackProviders,
    required this.autoFallback,
    required this.providers,
    required this.openAlexEnabled,
    required this.wikimediaImagesEnabled,
  });

  /// Effective primary general provider (defaults to Tavily or first configured).
  final WebSearchProviderId primaryProvider;

  /// Non-empty raw `web_search.provider` string if explicitly configured.
  final String? explicitPrimaryProviderRaw;

  /// Non-null when `web_search.provider` names an unsupported provider ID.
  final String? unsupportedPrimaryProvider;

  /// Ordered explicit fallback providers.
  final List<WebSearchProviderId> fallbackProviders;

  /// Whether transient/quota failures should try subsequent configured engines.
  final bool autoFallback;

  /// All built-in provider configs indexed by ID.
  final Map<WebSearchProviderId, WebSearchProviderConfig> providers;

  /// Zero-key OpenAlex academic search toggle.
  final bool openAlexEnabled;

  /// Zero-key Wikimedia Commons photo search toggle.
  final bool wikimediaImagesEnabled;

  WebSearchProviderConfig configFor(WebSearchProviderId id) =>
      providers[id] ?? WebSearchProviderConfig(provider: id, enabled: false);

  /// All configured general-purpose web search providers in preference order.
  List<WebSearchProviderConfig> get configuredGeneralProviders {
    final ordered = <WebSearchProviderId>[
      primaryProvider,
      ...fallbackProviders,
      ...WebSearchProviderId.generalProviders,
    ];
    final seen = <WebSearchProviderId>{};
    final result = <WebSearchProviderConfig>[];
    for (final id in ordered) {
      if (!id.isGeneral || !seen.add(id)) continue;
      final config = configFor(id);
      if (config.isConfigured) {
        result.add(config);
      }
    }
    return List.unmodifiable(result);
  }

  /// Whether at least one general web search provider can handle requests.
  bool get hasConfiguredGeneralSearch =>
      unsupportedPrimaryProvider == null &&
      configuredGeneralProviders.isNotEmpty;

  /// Whether any text search (general or OpenAlex academic) is enabled.
  bool get hasConfiguredTextSearch =>
      hasConfiguredGeneralSearch || openAlexEnabled;

  /// Ordered candidates for general text search, respecting `autoFallback`.
  List<WebSearchProviderConfig> resolveTextCandidates({
    WebSearchOptions? options,
  }) {
    final candidates = <WebSearchProviderConfig>[];
    final seen = <WebSearchProviderId>{};

    void addIfConfigured(WebSearchProviderId id) {
      if (!seen.add(id)) return;
      final config = configFor(id);
      if (config.isConfigured && id.supportsText) {
        candidates.add(config);
      }
    }

    if (options?.topic == WebSearchTopic.academic && openAlexEnabled) {
      addIfConfigured(WebSearchProviderId.openalex);
    }

    if (unsupportedPrimaryProvider == null) {
      addIfConfigured(primaryProvider);
      if (autoFallback || !configFor(primaryProvider).isConfigured) {
        for (final fallback in fallbackProviders) {
          addIfConfigured(fallback);
        }
        if (autoFallback) {
          for (final general in WebSearchProviderId.generalProviders) {
            addIfConfigured(general);
          }
        }
      }
    }

    return List.unmodifiable(candidates);
  }

  /// Ordered candidates for `image_search` (must supply image descriptions).
  List<WebSearchProviderConfig> resolveImageCandidates() {
    if (unsupportedPrimaryProvider != null && !wikimediaImagesEnabled) {
      return const [];
    }
    final candidates = <WebSearchProviderConfig>[];
    final seen = <WebSearchProviderId>{};

    void addIfConfigured(WebSearchProviderId id) {
      if (!seen.add(id)) return;
      final config = configFor(id);
      if (config.isConfigured && id.supportsImageDescriptions) {
        candidates.add(config);
      }
    }

    if (unsupportedPrimaryProvider == null) {
      if (primaryProvider.supportsImageDescriptions) {
        addIfConfigured(primaryProvider);
      }
      for (final fallback in fallbackProviders) {
        if (fallback.supportsImageDescriptions) {
          addIfConfigured(fallback);
        }
      }
      for (final general in WebSearchProviderId.generalProviders) {
        if (general.supportsImageDescriptions) {
          addIfConfigured(general);
        }
      }
    }

    if (wikimediaImagesEnabled) {
      addIfConfigured(WebSearchProviderId.wikimedia);
    }

    return List.unmodifiable(candidates);
  }

  bool get hasConfiguredImageSearch => resolveImageCandidates().isNotEmpty;

  /// Non-secret fingerprint so cache entries invalidate when routing changes.
  String get routingFingerprint {
    final payload = [
      primaryProvider.id,
      unsupportedPrimaryProvider ?? '',
      autoFallback ? '1' : '0',
      openAlexEnabled ? '1' : '0',
      wikimediaImagesEnabled ? '1' : '0',
      fallbackProviders.map((p) => p.id).join(','),
      for (final id in WebSearchProviderId.values)
        '${id.id}:${configFor(id).isConfigured ? "1" : "0"}:${configFor(id).effectiveBaseUrl}',
    ].join('|');
    return sha256.convert(utf8.encode(payload)).toString().substring(0, 16);
  }
}

/// Parses `additionalConfig` into a validated [WebSearchRuntimeConfig].
class WebSearchConfigResolver {
  const WebSearchConfigResolver();

  WebSearchRuntimeConfig resolve(Map<String, dynamic> additionalConfig) {
    final openAlexEnabled =
        _parseBool(additionalConfig[WebSearchConfigKeys.openAlexEnabled]) ??
            false;
    final wikimediaEnabled = _parseBool(
          additionalConfig[WebSearchConfigKeys.wikimediaImagesEnabled],
        ) ??
        false;
    final autoFallback =
        _parseBool(additionalConfig[WebSearchConfigKeys.autoFallback]) ?? true;

    final providers = <WebSearchProviderId, WebSearchProviderConfig>{};
    for (final id in WebSearchProviderId.values) {
      final apiKey = id.apiKeyConfigKey.isEmpty
          ? null
          : _normalizeText(additionalConfig[id.apiKeyConfigKey]);
      final baseUrl = id.baseUrlConfigKey.isEmpty
          ? null
          : _normalizeText(additionalConfig[id.baseUrlConfigKey]);
      final enabled = switch (id) {
        WebSearchProviderId.openalex => openAlexEnabled,
        WebSearchProviderId.wikimedia => wikimediaEnabled,
        _ => true,
      };
      providers[id] = WebSearchProviderConfig(
        provider: id,
        apiKey: apiKey,
        baseUrl: baseUrl,
        enabled: enabled,
      );
    }

    final rawProvider = _normalizeText(
      additionalConfig[WebSearchConfigKeys.provider],
    );
    final parsedPrimary = WebSearchProviderId.tryParse(rawProvider);
    final unsupportedPrimary =
        rawProvider != null && (parsedPrimary == null || !parsedPrimary.isGeneral)
            ? rawProvider
            : null;

    WebSearchProviderId primaryProvider;
    if (parsedPrimary != null && parsedPrimary.isGeneral) {
      primaryProvider = parsedPrimary;
    } else if (providers[WebSearchProviderId.tavily]?.isConfigured == true) {
      primaryProvider = WebSearchProviderId.tavily;
    } else {
      primaryProvider = WebSearchProviderId.generalProviders.firstWhere(
        (id) => providers[id]?.isConfigured == true,
        orElse: () => WebSearchProviderId.tavily,
      );
    }

    final fallbackProviders = _parseFallbackProviders(
      additionalConfig[WebSearchConfigKeys.fallbackProviders],
      exclude: primaryProvider,
    );

    return WebSearchRuntimeConfig(
      primaryProvider: primaryProvider,
      explicitPrimaryProviderRaw: rawProvider,
      unsupportedPrimaryProvider: unsupportedPrimary,
      fallbackProviders: fallbackProviders,
      autoFallback: autoFallback,
      providers: Map.unmodifiable(providers),
      openAlexEnabled: openAlexEnabled,
      wikimediaImagesEnabled: wikimediaEnabled,
    );
  }

  static String? _normalizeText(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static bool? _parseBool(Object? value) {
    if (value is bool) return value;
    if (value is String) {
      final normalized = value.trim().toLowerCase();
      if (normalized == 'true' || normalized == '1') return true;
      if (normalized == 'false' || normalized == '0') return false;
    }
    return null;
  }

  static List<WebSearchProviderId> _parseFallbackProviders(
    Object? raw, {
    required WebSearchProviderId exclude,
  }) {
    final tokens = <String>[];
    if (raw is String) {
      tokens.addAll(raw.split(','));
    } else if (raw is List) {
      for (final item in raw) {
        if (item is String) tokens.add(item);
      }
    }
    final seen = <WebSearchProviderId>{exclude};
    final result = <WebSearchProviderId>[];
    for (final token in tokens) {
      final parsed = WebSearchProviderId.tryParse(token);
      if (parsed != null && parsed.isGeneral && seen.add(parsed)) {
        result.add(parsed);
      }
    }
    return List.unmodifiable(result);
  }
}
