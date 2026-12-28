import 'package:http/http.dart' as http;

import '../../models/llm/llm_config.dart';
import '../../models/llm/model_features.dart';
import '../../models/llm/model_capability_source_kind.dart';
import '../../models/llm/resolved_model_capability.dart';
import '../model_metadata_parser.dart';
import 'provider_model_capability_source.dart';

/// Reads DeepSeek's documented model metadata from its own API.
class DeepSeekModelCapabilitySource implements ProviderModelCapabilitySource {
  DeepSeekModelCapabilitySource({http.Client? httpClient})
      : _client = httpClient ?? http.Client();

  final http.Client _client;

  @override
  bool supports(LLMConfig config) =>
      Uri.tryParse(readSelectedBaseUrl(config) ?? '')?.host ==
      'api.deepseek.com';

  @override
  Future<ResolvedModelCapability?> fetch(LLMConfig config) async {
    if (!supports(config) || config.apiKey.trim().isEmpty) return null;
    final response = await _client.get(
      Uri.https('api.deepseek.com', '/models'),
      headers: {'Authorization': 'Bearer ${config.apiKey}'},
    ).timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) return null;
    final data = decodeJsonMap(response)?['data'];
    if (data is! List) return null;
    for (final item in data.whereType<Map>()) {
      if (item['id'] != readSelectedModelId(config)) continue;
      final metadata =
          ModelMetadataParser.parse(Map<String, dynamic>.from(item));
      final base = buildResolvedCapability(
        config: config,
        source: ModelCapabilitySourceKind.providerMetadata,
        contextWindowTotal: metadata.contextWindowTotal,
        maxInputTokens: metadata.maxInputTokens,
        maxOutputTokens: metadata.maxOutputTokens,
      );
      return ResolvedModelCapability(
        providerId: base.providerId,
        providerStyle: base.providerStyle,
        baseUrlFingerprint: base.baseUrlFingerprint,
        modelId: base.modelId,
        contextWindowTotal: base.contextWindowTotal,
        maxInputTokens: base.maxInputTokens,
        maxOutputTokens: base.maxOutputTokens,
        features: metadata.features ?? const ModelFeatures(),
        source: base.source,
      );
    }
    return null;
  }
}
