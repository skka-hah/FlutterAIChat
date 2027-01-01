import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'model_metadata_parser.dart';

import 'package:http/http.dart' as http;

import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/llm_provider_config.dart';
import '../models/llm/llm_provider_model.dart';

/// Why a bounded model catalog read finished.
enum LlmModelCatalogStopReason {
  complete,
  pageLimit,
  deadline,
  accessDenied,
  requestFailed,
  invalidResponse,
  invalidPagination,
}

/// Ordered results from the pages that could be read within the budget.
class LlmModelCatalogSnapshot {
  LlmModelCatalogSnapshot._({
    required Iterable<LlmProviderModel> models,
    required this.pagesRead,
    required this.stopReason,
  }) : models = List.unmodifiable(models);

  /// Models in first-seen order, deduplicated by exact ID.
  final List<LlmProviderModel> models;

  /// Number of successfully decoded pages, including an empty final page.
  final int pagesRead;

  /// Completion or the reason results may be partial.
  final LlmModelCatalogStopReason stopReason;

  /// True when the endpoint returned its final or only page.
  bool get isComplete => stopReason == LlmModelCatalogStopReason.complete;
}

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

    final models = _extractModels(jsonDecode(response.body));
    if (models.isEmpty) {
      throw Exception('模型探测失败: 未返回可用模型');
    }
    return models;
  }

  /// Reads a provider's catalog with a shared deadline and a page limit.
  /// Previously decoded pages remain available if a later page fails.
  Future<LlmModelCatalogSnapshot> discoverCatalog({
    required LlmProviderConfig provider,
    required Duration timeLimit,
    required int maxPages,
    Duration? requestTimeout,
  }) async {
    if (timeLimit <= Duration.zero) {
      throw ArgumentError.value(timeLimit, 'timeLimit', 'Must be positive');
    }
    if (maxPages < 1) {
      throw ArgumentError.value(maxPages, 'maxPages', 'Must be positive');
    }
    if (requestTimeout != null && requestTimeout <= Duration.zero) {
      throw ArgumentError.value(
          requestTimeout, 'requestTimeout', 'Must be positive');
    }
    _validateProvider(provider);
    final endpoint = _buildModelsUri(provider);
    if (!const {'http', 'https'}.contains(endpoint.scheme) ||
        endpoint.host.isEmpty) {
      throw ArgumentError('Model catalog requires an HTTP or HTTPS endpoint.');
    }

    final paginated = _style(provider) == ApiStyle.anthropicMessages;
    final query = Map<String, String>.of(endpoint.queryParameters);
    if (paginated) {
      query
        ..remove('after_id')
        ..remove('before_id');
    }
    final headers = _buildHeaders(provider);
    final seenCursors = <String>{};
    final models = <String, LlmProviderModel>{};
    var pagesRead = 0;
    final elapsed = Stopwatch()..start();

    LlmModelCatalogSnapshot finish(LlmModelCatalogStopReason reason) =>
        LlmModelCatalogSnapshot._(
          models: models.values,
          pagesRead: pagesRead,
          stopReason: reason,
        );

    while (pagesRead < maxPages) {
      final remaining = timeLimit - elapsed.elapsed;
      if (remaining <= Duration.zero) {
        return finish(LlmModelCatalogStopReason.deadline);
      }
      final pageUri =
          paginated ? endpoint.replace(queryParameters: query) : endpoint;
      final Object? page;
      try {
        final pageLimit = requestTimeout != null && requestTimeout < remaining
            ? requestTimeout
            : remaining;
        final (statusCode, body) =
            await _readCatalogPage(pageUri, headers, pageLimit);
        if (body == null) {
          return finish(statusCode == 401 || statusCode == 403
              ? LlmModelCatalogStopReason.accessDenied
              : LlmModelCatalogStopReason.requestFailed);
        }
        page = jsonDecode(body);
        if (page is! Map<String, dynamic> || page['data'] is! List) {
          return finish(LlmModelCatalogStopReason.invalidResponse);
        }
        for (final model in _extractModels(page)) {
          models.putIfAbsent(model.id, () => model);
        }
      } on TimeoutException {
        return finish(LlmModelCatalogStopReason.deadline);
      } on FormatException {
        return finish(LlmModelCatalogStopReason.invalidResponse);
      } on TypeError {
        return finish(LlmModelCatalogStopReason.invalidResponse);
      } on Exception {
        return finish(LlmModelCatalogStopReason.requestFailed);
      }

      pagesRead++;
      final hasMore = page['has_more'];
      if (hasMore == null || hasMore == false) {
        return finish(LlmModelCatalogStopReason.complete);
      }
      final cursor = page['last_id'];
      if (!paginated ||
          hasMore != true ||
          cursor is! String ||
          cursor.trim().isEmpty ||
          !seenCursors.add(cursor)) {
        return finish(LlmModelCatalogStopReason.invalidPagination);
      }
      query['after_id'] = cursor;
    }
    return finish(LlmModelCatalogStopReason.pageLimit);
  }

  Future<(int, String?)> _readCatalogPage(
    Uri uri,
    Map<String, String> headers,
    Duration remaining,
  ) async {
    final abort = Completer<void>();
    final request = http.AbortableRequest(
      'GET',
      uri,
      abortTrigger: abort.future,
    )
      ..followRedirects = false
      ..headers.addAll(headers);
    StreamIterator<List<int>>? body;

    Future<(int, String?)> read() async {
      final response = await _httpClient.send(request);
      if (abort.isCompleted || response.statusCode != 200) {
        response.stream.listen(null, onError: (_) {}).cancel().ignore();
        return (response.statusCode, null);
      }
      final iterator = StreamIterator(response.stream);
      body = iterator;
      final bytes = BytesBuilder(copy: false);
      while (await iterator.moveNext()) {
        bytes.add(iterator.current);
      }
      return (response.statusCode, utf8.decode(bytes.takeBytes()));
    }

    try {
      return await read().timeout(remaining);
    } finally {
      abort.complete();
      body?.cancel().ignore();
    }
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

  ApiStyle _style(LlmProviderConfig provider) => _protocolResolver.resolveStyle(
        provider.baseUrl,
        configuredStyle: provider.apiStyle,
      );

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
    if (_style(provider) == ApiStyle.geminiGenerateContent) {
      return {
        'Content-Type': 'application/json',
        'x-goog-api-key': provider.apiKey,
      };
    }
    return {
      'Content-Type': 'application/json',
      'Authorization': 'Bearer ${provider.apiKey}',
    };
  }

  List<LlmProviderModel> _extractModels(Object? decoded) {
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
