import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/llm_provider_model.dart';
import '../models/llm/model_capability_override.dart';
import '../models/llm/model_features.dart';

/// A vetted connection preset. Remote catalog URLs never receive credentials.
class ModelsDevProviderPreset {
  const ModelsDevProviderPreset(this.id, this.name, this.baseUrl, this.style);

  final String id;
  final String name;
  final String baseUrl;
  final ApiStyle style;
}

/// Reference facts for one exact model ID on a known provider connection.
class ModelsDevModelReference {
  const ModelsDevModelReference(
      {required this.capabilities, this.family, this.releaseDate});

  final ModelCapabilityOverride capabilities;
  final String? family;
  final String? releaseDate;

  /// Non-price facts supplied to the model recommendation task.
  Map<String, Object?> toRecommendationFacts() => {
        if (family != null) 'family': family,
        if (releaseDate != null) 'releaseDate': releaseDate,
      };
}

/// Shared, offline-readable models.dev reference data.
///
/// Only the supported presets are cached. Connection credentials and user
/// settings are never sent to models.dev or included in the cache.
class ModelsDevCatalog extends ChangeNotifier {
  ModelsDevCatalog({
    SharedPreferences? preferences,
    http.Client? client,
    DateTime Function() now = DateTime.now,
  })  : _preferences = preferences,
        _client = client,
        _now = now {
    _retryAfter =
        DateTime.tryParse(preferences?.getString(_retryAfterKey) ?? '');
    final cached = preferences?.getString(_cacheKey);
    if (cached != null) {
      try {
        final snapshot = jsonDecode(cached);
        if (snapshot is! Map) throw const FormatException('Invalid cache');
        final cachedModels = snapshot['models'];
        _models = _readModels(cachedModels);
        _cachedRows = Map<String, dynamic>.from(cachedModels as Map);
        if (_models.isNotEmpty) {
          final checkedAt = snapshot['checkedAt'];
          _checkedAt =
              checkedAt is String ? DateTime.tryParse(checkedAt) : null;
          _etag = _readEtag(snapshot['etag']);
        }
      } on FormatException {
        // A damaged cache is replaced after the next successful refresh.
      }
    }
  }

  static const _cacheKey = 'models_dev.reference_catalog.v1';
  static const _retryAfterKey = 'models_dev.reference_catalog.retry_after';
  static const _refreshInterval = Duration(hours: 24);
  static const _retryInterval = Duration(hours: 1);
  static const _maxBytes = 16 * 1024 * 1024;
  static final _uri = Uri.parse('https://models.dev/api.json');
  static const presets = [
    ModelsDevProviderPreset(
        'openai', 'OpenAI', 'https://api.openai.com/v1', ApiStyle.responses),
    ModelsDevProviderPreset('anthropic', 'Anthropic',
        'https://api.anthropic.com/v1/messages', ApiStyle.anthropicMessages),
    ModelsDevProviderPreset('deepseek', 'DeepSeek', 'https://api.deepseek.com',
        ApiStyle.chatCompletions),
    ModelsDevProviderPreset('openrouter', 'OpenRouter',
        'https://openrouter.ai/api/v1', ApiStyle.chatCompletions),
  ];

  final SharedPreferences? _preferences;
  final http.Client? _client;
  final DateTime Function() _now;
  Map<String, Map<String, ModelsDevModelReference>> _models = const {};
  Map<String, dynamic> _cachedRows = const {};
  Future<void>? _refreshing;
  DateTime? _checkedAt;
  DateTime? _retryAfter;
  String? _etag;

  /// UTC time of the last successful download or cache revalidation.
  DateTime? get checkedAt => _checkedAt;

  /// Matches only the known official endpoint and exact upstream model ID.
  ModelsDevModelReference? lookup(
      String baseUrl, ApiStyle style, String modelId) {
    final preset = presetFor(baseUrl, style);
    return preset == null ? null : _models[preset.id]?[modelId.trim()];
  }

  /// Finds a preset without matching arbitrary hosts, paths or proxy URLs.
  ModelsDevProviderPreset? presetFor(String baseUrl, ApiStyle style) {
    Uri? modelsUri(String value, ApiStyle apiStyle) {
      final uri = Uri.tryParse(value.trim());
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment) {
        return null;
      }
      const resolver = ApiProtocolResolver();
      return resolver
          .buildModelsUri(resolver.buildRequestUri(value, apiStyle).toString());
    }

    final target = modelsUri(baseUrl, style);
    if (target == null) return null;
    for (final preset in presets) {
      final compatibleStyle = preset.style == ApiStyle.anthropicMessages
          ? style == ApiStyle.anthropicMessages
          : style != ApiStyle.anthropicMessages;
      final official = modelsUri(preset.baseUrl, preset.style);
      // DeepSeek documents /v1 as an alternate OpenAI-compatible base path.
      final sameEndpoint = target == official ||
          (preset.id == 'deepseek' &&
              target == official?.replace(path: '/v1/models'));
      if (compatibleStyle && sameEndpoint) {
        return preset;
      }
    }
    return null;
  }

  /// Enriches a model without persisting reference facts as provider claims.
  LlmProviderModel annotate(
          String baseUrl, ApiStyle style, LlmProviderModel model) =>
      model.withReferenceMetadata(
          lookup(baseUrl, style, model.id)?.capabilities);

  /// Refreshes a stale or missing snapshot when the retry interval allows it.
  Future<void> refresh() {
    final active = _refreshing;
    if (active != null) return active;
    final now = _now().toUtc();
    if (_retryAfter?.isAfter(now) == true ||
        _checkedAt?.add(_refreshInterval).isAfter(now) == true) {
      return Future<void>.value();
    }
    final operation = _refresh(now).whenComplete(() => _refreshing = null);
    return _refreshing = operation;
  }

  Future<void> _refresh(DateTime startedAt) async {
    // Persist the deadline before sending so an interrupted launch also backs off.
    await _recordRetryAfter(startedAt.add(_retryInterval));
    final bool changed;
    try {
      changed = await _fetch();
    } catch (_) {
      // Start a full retry interval when the failed check finishes.
      await _recordRetryAfter(_now().toUtc().add(_retryInterval));
      return;
    }
    _checkedAt = _now().toUtc();
    try {
      await _preferences?.setString(
          _cacheKey,
          jsonEncode({
            'checkedAt': _checkedAt!.toIso8601String(),
            if (_etag != null) 'etag': _etag,
            'models': _cachedRows,
          }));
    } catch (_) {
      // The in-memory snapshot remains usable if local storage is full.
    }
    if (changed) notifyListeners();
  }

  Future<void> _recordRetryAfter(DateTime deadline) async {
    _retryAfter = deadline;
    try {
      await _preferences?.setString(_retryAfterKey, deadline.toIso8601String());
    } catch (_) {
      // Continue to enforce the retry interval in this process.
    }
  }

  Future<bool> _fetch() async {
    final client = _client ?? http.Client();
    final abort = Completer<void>();
    try {
      Future<({Uint8List bytes, String? etag})?> read() async {
        final request =
            http.AbortableRequest('GET', _uri, abortTrigger: abort.future)
              ..followRedirects = false;
        // Browsers handle cache revalidation without an extra CORS preflight.
        final etag = _etag;
        if (!kIsWeb && etag != null) {
          request.headers['If-None-Match'] = etag;
        }
        final response = await client.send(request);
        if (response.statusCode != 200) {
          response.stream.listen(null, onError: (_) {}).cancel().ignore();
          if (response.statusCode == 304) return null;
          throw const FormatException('Catalog unavailable');
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response.stream) {
          if (bytes.length + chunk.length > _maxBytes) {
            throw const FormatException('Catalog too large');
          }
          bytes.add(chunk);
        }
        return (
          bytes: bytes.takeBytes(),
          etag: _readEtag(response.headers['etag']),
        );
      }

      final response = await read().timeout(const Duration(seconds: 30));
      if (response == null) {
        if (_models.isEmpty) {
          throw const FormatException('No cached catalog to revalidate');
        }
        return false;
      }
      final compact = await compute(_extractRows, response.bytes);
      final parsed = _readModels(compact);
      if (parsed.isEmpty) throw const FormatException('Empty catalog');
      // A degraded upstream response must not erase other providers' facts.
      _models = {..._models, ...parsed};
      _cachedRows = {
        ..._cachedRows,
        for (final id in parsed.keys) id: compact[id],
      };
      _etag = parsed.length == presets.length ? response.etag : null;
      return true;
    } finally {
      if (!abort.isCompleted) abort.complete();
      if (_client == null) client.close();
    }
  }

  static String? _readEtag(Object? value) {
    if (value is! String || value.length > 200) return null;
    return RegExp(r'^(W/)?"[\x21\x23-\x7E]*"$').hasMatch(value) ? value : null;
  }

  static Map<String, dynamic> _extractRows(Uint8List bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid catalog');
    }
    final rows = <String, dynamic>{};
    for (final preset in presets) {
      final provider = decoded[preset.id];
      if (provider is! Map || provider['models'] is! Map) continue;
      final models = <String, dynamic>{};
      for (final raw in (provider['models'] as Map).values) {
        if (raw is! Map || raw['id'] is! String) continue;
        final id = (raw['id'] as String).trim();
        if (id.isEmpty) continue;
        models[id] = {
          for (final key in const [
            'limit',
            'modalities',
            'tool_call',
            'structured_output',
            'reasoning',
            'reasoning_options',
            'temperature',
            'family',
            'release_date',
          ])
            if (raw[key] != null) key: raw[key],
        };
      }
      if (models.isNotEmpty) rows[preset.id] = models;
    }
    return rows;
  }

  static Map<String, Map<String, ModelsDevModelReference>> _readModels(
      Object? value) {
    if (value is! Map) throw const FormatException('Invalid catalog');
    final result = <String, Map<String, ModelsDevModelReference>>{};
    for (final preset in presets) {
      final rawModels = value[preset.id];
      if (rawModels is! Map) continue;
      final models = <String, ModelsDevModelReference>{};
      for (final entry in rawModels.entries) {
        if (entry.key is! String || entry.value is! Map) continue;
        final raw = entry.value as Map;
        final limits = raw['limit'] is Map ? raw['limit'] as Map : const {};
        final modalities =
            raw['modalities'] is Map ? raw['modalities'] as Map : const {};
        int? positive(Object? n) => n is int && n > 0 ? n : null;
        bool? flag(String key) => raw[key] is bool ? raw[key] as bool : null;
        List<String>? strings(Object? list) => list is List
            ? list.whereType<String>().toList(growable: false)
            : null;
        String? text(String key) =>
            raw[key] is String ? (raw[key] as String).trim() : null;
        List<String>? levels;
        final options = raw['reasoning_options'];
        if (options is List) {
          for (final option in options.whereType<Map>()) {
            if (option['type'] == 'effort') {
              levels = strings(option['values'])
                  ?.where(ModelFeatures.standardReasoningLevels.contains)
                  .toList(growable: false);
              break;
            }
          }
        }
        if (levels == null && flag('reasoning') == false) levels = const [];
        final capabilities = ModelCapabilityOverride(
          contextWindowTotal: positive(limits['context']),
          maxInputTokens: positive(limits['input']),
          maxOutputTokens: positive(limits['output']),
          features: ModelFeatures(
            inputModalities: strings(modalities['input']),
            outputModalities: strings(modalities['output']),
            tools: flag('tool_call'),
            structuredOutput: flag('structured_output'),
            reasoningLevels: levels,
            temperature: flag('temperature'),
          ),
        );
        final family = text('family');
        final releaseDate = text('release_date');
        if (capabilities.isEmpty && family == null && releaseDate == null) {
          continue;
        }
        models[entry.key as String] = ModelsDevModelReference(
          capabilities: capabilities,
          family: family,
          releaseDate: releaseDate,
        );
      }
      if (models.isNotEmpty) result[preset.id] = models;
    }
    return result;
  }
}
