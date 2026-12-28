import 'package:http/http.dart' as http;

import '../../models/llm/llm_config.dart';
import '../../models/llm/model_capability_source_kind.dart';
import '../../models/llm/model_features.dart';
import '../../models/llm/resolved_model_capability.dart';
import '../model_metadata_parser.dart';
import 'provider_model_capability_source.dart';

class AnthropicModelCapabilitySource implements ProviderModelCapabilitySource {
  AnthropicModelCapabilitySource({
    http.Client? httpClient,
  }) : _httpClient = httpClient ?? http.Client();

  final http.Client _httpClient;

  @override
  bool supports(LLMConfig config) {
    final providerId = readSelectedProviderId(config);
    return providerId == 'anthropic' ||
        Uri.tryParse(readSelectedBaseUrl(config) ?? '')?.host ==
            'api.anthropic.com';
  }

  @override
  Future<ResolvedModelCapability?> fetch(LLMConfig config) async {
    if (!supports(config)) {
      return null;
    }
    final baseUrl = readSelectedBaseUrl(config);
    final modelId = readSelectedModelId(config);
    if (baseUrl == null || modelId.isEmpty || config.apiKey.trim().isEmpty) {
      return null;
    }
    final baseUri = Uri.tryParse(baseUrl);
    if (baseUri == null || !baseUri.hasScheme || !baseUri.hasAuthority) {
      return null;
    }

    final response = await _httpClient.get(
      baseUri.replace(path: '/v1/models', queryParameters: {'limit': '1000'}),
      headers: {
        'content-type': 'application/json',
        'x-api-key': config.apiKey,
        'anthropic-version': '2023-06-01',
      },
    );
    if (response.statusCode != 200) {
      return null;
    }

    final decoded = decodeJsonMap(response);
    final data = decoded?['data'];
    if (data is! List) {
      return null;
    }
    Map<String, dynamic>? match;
    for (final rawEntry in data) {
      if (rawEntry is! Map) {
        continue;
      }
      final entry = Map<String, dynamic>.from(rawEntry);
      final entryId = (entry['id'] as String? ?? '').trim();
      if (entryId == modelId) {
        match = entry;
        break;
      }
    }
    if (match == null) {
      return null;
    }

    final metadata = ModelMetadataParser.parse(match);

    return buildResolvedCapability(
      config: config,
      source: ModelCapabilitySourceKind.providerMetadata,
      contextWindowTotal: metadata.contextWindowTotal,
      maxInputTokens: metadata.maxInputTokens,
      maxOutputTokens: metadata.maxOutputTokens,
      features: metadata.features ?? const ModelFeatures(),
    );
  }
}
