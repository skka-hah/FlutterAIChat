import 'dart:convert';

import 'model_metadata_parser.dart';

import 'package:http/http.dart' as http;

import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/llm_provider_config.dart';
import '../models/llm/llm_provider_model.dart';

class LlmModelDiscoveryService {
  LlmModelDiscoveryService({
    http.Client? httpClient,
    ApiProtocolResolver? protocolResolver,
  })  : _httpClient = httpClient ?? http.Client(),
        _protocolResolver = protocolResolver ?? const ApiProtocolResolver();

  final http.Client _httpClient;
  final ApiProtocolResolver _protocolResolver;

  Future<List<LlmProviderModel>> discoverModels({
    required LlmProviderConfig provider,
  }) async {
    _validateProvider(provider);

    final response = await _httpClient.get(
      _buildModelsUri(provider),
      headers: _buildHeaders(provider),
    );

    if (response.statusCode != 200) {
      final body = response.body.trim();
      throw Exception(
        '模型探测失败: ${response.statusCode} ${response.reasonPhrase ?? ''} $body',
      );
    }

    final models = _extractModels(response.body);
    if (models.isEmpty) {
      throw Exception('模型探测失败: 未返回可用模型');
    }
    return models;
  }

  void _validateProvider(LlmProviderConfig provider) {
    if (provider.apiKey.trim().isEmpty) {
      throw Exception('请先填写 API Key');
    }
    final baseUrl = provider.baseUrl.trim();
    final uri = Uri.tryParse(baseUrl);
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
      throw Exception('请先填写有效的 Base URL');
    }
  }

  ApiStyle _style(LlmProviderConfig provider) =>
      provider.apiStyle ?? _protocolResolver.resolveStyle(provider.baseUrl);

  Uri _buildModelsUri(LlmProviderConfig provider) {
    final uri = _protocolResolver.buildModelsUri(provider.baseUrl);
    if (_style(provider) != ApiStyle.anthropicMessages) return uri;
    final path = uri.path.endsWith('/v1/models')
        ? uri.path
        : '${uri.path.substring(0, uri.path.length - '/models'.length)}/v1/models';
    return uri.replace(path: path, queryParameters: {
      ...uri.queryParameters,
      'limit': '1000',
    });
  }

  Map<String, String> _buildHeaders(LlmProviderConfig provider) {
    if (_style(provider) == ApiStyle.anthropicMessages) {
      return {
        'Content-Type': 'application/json',
        'x-api-key': provider.apiKey,
        'anthropic-version': '2023-06-01',
      };
    }
    return {
      'Content-Type': 'application/json',
      'Authorization': 'Bearer ${provider.apiKey}',
    };
  }

  List<LlmProviderModel> _extractModels(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      return const <LlmProviderModel>[];
    }
    final data = decoded['data'];
    if (data is! List) {
      return const <LlmProviderModel>[];
    }

    return data
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .map(
          (item) {
            final metadata = ModelMetadataParser.parse(item);
            return LlmProviderModel(
              id: (item['id'] as String? ?? '').trim(),
              name: (item['name'] as String? ??
                      item['display_name'] as String? ??
                      '')
                  .trim(),
              discoveredMetadata: metadata.isEmpty ? null : metadata,
            );
          },
        )
        .where((item) => item.id.isNotEmpty)
        .toList(growable: false);
  }
}
