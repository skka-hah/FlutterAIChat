import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../models/llm/llm_provider_config.dart';
import '../models/speech/speech_input_config.dart';
import '../services/debug_assets.dart';
import '../services/web_search/web_search_config_resolver.dart';
import '../services/web_search/web_search_types.dart';

class LlmLocalDefaults {
  /// Default provider selected during the first local seed.
  final String? defaultProviderId;

  /// Default model selected during the first local seed.
  final String? defaultModelId;

  /// Provider directory imported into shared preferences on first launch.
  final List<LlmProviderConfig> providers;

  /// Extra runtime config shared with non-LLM integrations such as tools.
  final Map<String, dynamic> additionalConfig;

  /// Optional speech input config injected for development and test instances.
  final SpeechInputConfig? speechInput;

  const LlmLocalDefaults({
    this.defaultProviderId,
    this.defaultModelId,
    this.providers = const [],
    this.additionalConfig = const {},
    this.speechInput,
  });

  factory LlmLocalDefaults.fromJson(Map<String, dynamic> json) {
    String? normalize(dynamic value) {
      if (value is! String) {
        return null;
      }
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    final rawProviders = json['providers'];
    final providers = rawProviders is List
        ? rawProviders
            .whereType<Map>()
            .map((item) =>
                LlmProviderConfig.fromJson(Map<String, dynamic>.from(item)))
            .where(
              (item) =>
                  item.id.isNotEmpty &&
                  item.name.isNotEmpty &&
                  item.baseUrl.isNotEmpty &&
                  item.models.isNotEmpty,
            )
            .toList(growable: false)
        : const <LlmProviderConfig>[];

    return LlmLocalDefaults(
      defaultProviderId: normalize(json['default_provider_id']),
      defaultModelId: normalize(json['default_model_id']),
      providers: providers,
      additionalConfig: _readAdditionalConfig(json),
      speechInput: _readSpeechInput(json),
    );
  }

  bool get isEmpty =>
      providers.isEmpty && additionalConfig.isEmpty && speechInput == null;

  static Map<String, dynamic> _readAdditionalConfig(Map<String, dynamic> json) {
    final webSearch = json['web_search'];
    final imageGeneration = json['image_generation'];

    String? normalize(dynamic value) {
      if (value is! String) {
        return null;
      }
      final trimmed = value.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    String? normalizeBool(dynamic value) {
      if (value is bool) return value ? 'true' : 'false';
      return normalize(value);
    }

    String? normalizeList(dynamic value) {
      if (value is String) return normalize(value);
      if (value is List) {
        final items = value
            .whereType<String>()
            .map((item) => item.trim())
            .where((item) => item.isNotEmpty)
            .toList(growable: false);
        return items.isEmpty ? null : items.join(',');
      }
      return null;
    }

    final webSearchConfig = <String, dynamic>{};
    if (webSearch is Map) {
      final provider = normalize(webSearch['provider']);
      final fallbackProviders = normalizeList(webSearch['fallback_providers']);
      final autoFallback = normalizeBool(webSearch['auto_fallback']);
      final openAlexEnabled = normalizeBool(webSearch['openalex_enabled']);
      final wikimediaEnabled =
          normalizeBool(webSearch['wikimedia_images_enabled']);
      if (provider != null) {
        webSearchConfig[WebSearchConfigKeys.provider] = provider;
      }
      if (fallbackProviders != null) {
        webSearchConfig[WebSearchConfigKeys.fallbackProviders] =
            fallbackProviders;
      }
      if (autoFallback != null) {
        webSearchConfig[WebSearchConfigKeys.autoFallback] = autoFallback;
      }
      if (openAlexEnabled != null) {
        webSearchConfig[WebSearchConfigKeys.openAlexEnabled] = openAlexEnabled;
      }
      if (wikimediaEnabled != null) {
        webSearchConfig[WebSearchConfigKeys.wikimediaImagesEnabled] =
            wikimediaEnabled;
      }
      for (final id in WebSearchProviderId.values) {
        if (id.apiKeyConfigKey.isNotEmpty) {
          final jsonKey = '${id.id}_api_key';
          final value = normalize(webSearch[jsonKey]);
          if (value != null) webSearchConfig[id.apiKeyConfigKey] = value;
        }
        if (id.baseUrlConfigKey.isNotEmpty) {
          final jsonKey = '${id.id}_base_url';
          final value = normalize(webSearch[jsonKey]);
          if (value != null) webSearchConfig[id.baseUrlConfigKey] = value;
        }
      }
    }
    final imageDefaultProviderId = imageGeneration is Map
        ? normalize(imageGeneration['default_provider_id'])
        : null;
    final imageDefaultModelId = imageGeneration is Map
        ? normalize(imageGeneration['default_model_id'])
        : null;
    final imageQualityDefault = imageGeneration is Map
        ? normalize(imageGeneration['quality_default'])
        : null;

    return {
      ...webSearchConfig,
      if (imageDefaultProviderId != null)
        'image_generation.default_provider_id': imageDefaultProviderId,
      if (imageDefaultModelId != null)
        'image_generation.default_model_id': imageDefaultModelId,
      if (imageQualityDefault != null)
        'image_generation.quality_default': imageQualityDefault,
    };
  }

  static SpeechInputConfig? _readSpeechInput(Map<String, dynamic> json) {
    final speechInput = json['speechInput'];
    if (speechInput is! Map) {
      return null;
    }
    return SpeechInputConfig.fromJson(
      Map<String, dynamic>.from(speechInput),
    );
  }
}

/// Optional local configuration. A missing or malformed file leaves setup manual.
class AssetLlmLocalDefaultsLoader {
  const AssetLlmLocalDefaultsLoader({this.assetBundle});

  /// Optional test bundle used instead of the platform's debug resources.
  final AssetBundle? assetBundle;

  Future<LlmLocalDefaults?> load() async {
    try {
      if (kDebugMode) {
        return _parse(await DebugAsset.defaults.read(bundle: assetBundle));
      }
      if (!Platform.isIOS) return null;
      return loadReleaseDefaultsFromApplicationSupport(
        directoryProvider: getApplicationSupportDirectory,
      );
    } catch (_) {
      return null;
    }
  }

  /// Read local install defaults without bundling credentials in a Release app.
  @visibleForTesting
  static Future<LlmLocalDefaults?> loadReleaseDefaultsFromApplicationSupport({
    required Future<Directory> Function() directoryProvider,
  }) async {
    try {
      final directory = await directoryProvider();
      final file = File(path.join(directory.path, 'local_defaults.json'));
      if (!await file.exists()) return null;
      return _parse(await file.readAsString());
    } catch (_) {
      return null;
    }
  }

  static LlmLocalDefaults? _parse(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) return null;
    final defaults = LlmLocalDefaults.fromJson(decoded);
    return defaults.isEmpty ? null : defaults;
  }
}
