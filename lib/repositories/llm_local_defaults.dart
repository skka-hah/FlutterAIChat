import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../models/llm/llm_provider_config.dart';
import '../models/speech/speech_input_config.dart';
import '../services/debug_assets.dart';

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

    final provider = webSearch is Map ? normalize(webSearch['provider']) : null;
    final tavilyApiKey =
        webSearch is Map ? normalize(webSearch['tavily_api_key']) : null;
    final tavilyBaseUrl =
        webSearch is Map ? normalize(webSearch['tavily_base_url']) : null;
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
      if (provider != null) 'web_search.provider': provider,
      if (tavilyApiKey != null) 'web_search.tavily_api_key': tavilyApiKey,
      if (tavilyBaseUrl != null) 'web_search.tavily_base_url': tavilyBaseUrl,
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
