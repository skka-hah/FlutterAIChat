import 'dart:convert';
import 'dart:io';

import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/services/llm_model_discovery_service.dart';
import 'package:ai_chat/services/model_recommendation_runner.dart';
import 'package:ai_chat/services/model_recommendation_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../test_utils/local_test_provider_selector.dart';

const _catalogPageLimit = 4;
const _requestTimeout = Duration(seconds: 20);
const _purpose = 'Build a broad, current app lineup from the supplied catalog. '
    'Cover the mainstream families available and include actively maintained '
    'versions or tiers when they serve meaningfully different needs. Consider '
    'everyday chat, fast or low-cost use, advanced reasoning, multimodal input, '
    'and image generation or editing where supported. Return one flat row per '
    'exact catalog model ID, with its family and useful app roles. Skip '
    'redundant aliases, dated snapshots of an equivalent choice, and retired '
    'or unrelated endpoints. Prioritize official documentation for important '
    'capability differences and leave uncertain secondary details unknown.';
final _modelIdLabel = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.:+/@-]{0,127}$');
final _familyLabel = RegExp(r'^[A-Za-z0-9][A-Za-z0-9 .+_/-]{0,63}$');
final _roleLabel = RegExp(r'^[A-Za-z][A-Za-z0-9_-]{0,31}$');

void main() {
  final enabled = Platform.environment['RUN_LIVE_MODEL_RECOMMENDATION'] == '1';
  test(
    'live model recommendation compares two budgets on one frozen catalog',
    _compareBudgets,
    tags: const ['live-headless-agent'],
    timeout: const Timeout(Duration(minutes: 4)),
    skip: enabled ? false : 'Set RUN_LIVE_MODEL_RECOMMENDATION=1 to opt in.',
  );
}

Future<void> _compareBudgets() async {
  final env = Platform.environment;
  final targetId = env['MODEL_RECOMMENDATION_LIVE_CATALOG_PROVIDER']?.trim();
  if (targetId == null || targetId.isEmpty) {
    fail('Set MODEL_RECOMMENDATION_LIVE_CATALOG_PROVIDER to a configured ID.');
  }
  final styles = ChatTurnProviderStyle.values
      .where((style) => isHeadlessLiveEnabled(style));
  if (styles.length != 1) {
    fail(
        'Select exactly one analyst using a HEADLESS_LIVE_PROVIDER_* variable.');
  }
  final defaults = _readDefaults();
  final provider =
      defaults.providers.where((item) => item.id == targetId).firstOrNull;
  if (provider == null || provider.apiKey.trim().isEmpty) {
    fail('The selected catalog provider requires a configured API key.');
  }
  final analystProvider = _selectAnalyst(defaults, styles.single);
  if (analystProvider.apiKey.trim().isEmpty) {
    fail('The selected analyst provider requires a configured API key.');
  }
  final requestedModel = env['MODEL_RECOMMENDATION_LIVE_ANALYST_MODEL']?.trim();
  final analystModel = requestedModel == null || requestedModel.isEmpty
      ? analystProvider.models.firstOrNull
      : analystProvider.models
          .where((model) => model.id == requestedModel)
          .firstOrNull;
  if (analystModel == null) {
    fail('Select an analyst model from the explicitly configured provider.');
  }
  final searchKey = defaults.additionalConfig['web_search.tavily_api_key'];
  if ((defaults.additionalConfig['web_search.provider'] ?? 'tavily') !=
          'tavily' ||
      searchKey is! String ||
      searchKey.trim().isEmpty) {
    fail('This live comparison requires configured Tavily web search.');
  }

  SharedPreferences.setMockInitialValues({});
  final repository = AppSettingsRepository(
    await SharedPreferences.getInstance(),
    localDefaultsLoader: () async => defaults,
  );
  final analystStyle = analystProvider.apiStyle ??
      const ApiProtocolResolver().resolveStyle(analystProvider.baseUrl);
  final analyst = LLMConfig(
    apiKey: analystProvider.apiKey,
    apiUrl: analystProvider.baseUrl,
    apiStyle: analystStyle,
    model: analystModel.id,
    modelSettings: analystModel,
  );
  final analystEndpoint =
      const ApiProtocolResolver().buildRequestUri(analyst.apiUrl, analystStyle);

  final snapshotClock = Stopwatch()..start();
  final frozen = await _capture(provider);
  snapshotClock.stop();
  final catalogIds = frozen.snapshot.models.map((model) => model.id).toList();
  final exactCatalogIds = catalogIds.toSet();
  final privateValues = {
    provider.apiKey.trim().toLowerCase(),
    analystProvider.apiKey.trim().toLowerCase(),
    searchKey.trim().toLowerCase(),
  };
  final metrics = <Map<String, Object?>>[];
  final previousDebugPrint = debugPrint;
  for (final (name, seconds, maxSearches, maxPagesRead) in [
    ('quick', 45, 1, 2),
    ('deeper', 85, 3, 5),
  ]) {
    final usage = _UsageTotals();
    final client = _LiveReplayClient(frozen.pages, analystEndpoint);
    debugPrint = (message, {wrapWidth}) => usage.accept(message);
    final ModelRecommendationReport report;
    try {
      final result = await runModelRecommendation(
        repository: repository,
        provider: provider,
        analyst: analyst,
        purpose: _purpose,
        budget: ModelRecommendationBudget(
          timeLimit: Duration(seconds: seconds),
          requestTimeout: _requestTimeout,
          maxCatalogPages: _catalogPageLimit,
          maxSearches: maxSearches,
          maxPagesRead: maxPagesRead,
          maxRecommendations: modelRecommendationLineupLimit,
        ),
        allowWebResearch: true,
        createClient: () => client,
      );
      report = result.report;
    } catch (_) {
      // Transport failures can contain configured URLs or upstream bodies.
      fail('The $name live attempt failed before producing a report.');
    } finally {
      debugPrint = previousDebugPrint;
    }
    final sameCatalog = report.catalog.isComplete &&
        listEquals(
          report.catalog.models.map((model) => model.id).toList(),
          catalogIds,
        );
    expect(sameCatalog, isTrue,
        reason: 'Both budgets must use the same catalog.');
    expect(client.catalogReplays, frozen.snapshot.pagesRead);
    expect(report.searches, lessThanOrEqualTo(maxSearches));
    expect(report.pagesRead, lessThanOrEqualTo(maxPagesRead));
    final json = report.toJson();
    final entries = (json['models']! as List).cast<Map>();
    final knownImageInput = entries.where((entry) {
      final features = entry['features'];
      return features is Map &&
          features['inputModalities'] is List &&
          (features['inputModalities'] as List).contains('image');
    }).length;
    final knownImageGeneration = entries.where((entry) {
      final features = entry['features'];
      return features is Map &&
          features['image'] is Map &&
          (features['image'] as Map)['generation'] is bool;
    }).length;
    final observationCount = (json['observations']! as List).length;
    final evidenceCount = (json['evidence']! as Map).length;
    final recommendations = json['recommendations']! as List;
    final lineup =
        _lineupMetrics(recommendations, exactCatalogIds, privateValues);
    final item = <String, Object?>{
      'profile': name,
      'timeLimitSeconds': seconds,
      'requestTimeoutSeconds': _requestTimeout.inSeconds,
      'status': report.status.name,
      'elapsedMs': json['elapsedMs'],
      'catalogReplayMs': json['catalogElapsedMs'],
      'catalogModelCount': entries.length,
      'declaredImageInputCount': knownImageInput,
      'knownImageGenerationCount': knownImageGeneration,
      'observations': observationCount,
      'readEvidencePages': evidenceCount,
      'maxRecommendations': modelRecommendationLineupLimit,
      'recommendations': recommendations.length,
      ...lineup,
      'analystRequests': client.analystRequests,
      'analystHttpStatuses': client.analystHttpStatuses,
      'searches': report.searches,
      'pageReads': report.pagesRead,
      ...usage.toJson(),
    };
    metrics.add(item);
    previousDebugPrint(
        'Model recommendation live metrics: ${jsonEncode(item)}');
  }

  previousDebugPrint(
    'Frozen catalog capture: '
    '${jsonEncode({
          'elapsedMs': snapshotClock.elapsedMilliseconds,
          'pages': frozen.snapshot.pagesRead,
          'models': frozen.snapshot.models.length,
          'analystModelId':
              _safeLabel(analystModel.id, _modelIdLabel, privateValues),
          if (analystProvider.id == provider.id)
            'analystListed': frozen.snapshot.models
                .any((model) => model.id == analystModel.id),
        })}',
  );
  expect(
      metrics.every((item) => (item['analystRequests']! as int) > 0), isTrue);
  expect(
    metrics.any((item) => (item['recommendations']! as int) > 0),
    isTrue,
    reason: 'At least one budget must produce recommendations.',
  );
  expect(
    metrics.any((item) =>
        (item['searches']! as int) > 0 &&
        (item['readEvidencePages']! as int) > 0),
    isTrue,
    reason:
        'At least one budget must exercise live search and readable evidence.',
  );
}

Map<String, Object?> _lineupMetrics(
  List<Object?> recommendations,
  Set<String> exactCatalogIds,
  Set<String> privateValues,
) {
  expect(recommendations.length,
      lessThanOrEqualTo(modelRecommendationLineupLimit));
  final modelIds = <String>{};
  final familyCounts = <String, ({String name, int count})>{};
  final lineup = <Map<String, Object?>>[];
  for (final entry in recommendations) {
    if (entry
        case {
          'modelId': final String modelId,
          'family': final String family,
          'roles': final List roles,
        } when roles.every((role) => role is String)) {
      expect(exactCatalogIds.contains(modelId), isTrue,
          reason:
              'Each recommended ID must exactly match a frozen catalog ID.');
      expect(modelIds.add(modelId), isTrue,
          reason: 'A flat lineup may include each model ID only once.');
      final familyName = family.trim();
      if (familyName.isNotEmpty) {
        familyCounts.update(
          familyName.toLowerCase(),
          (group) => (name: group.name, count: group.count + 1),
          ifAbsent: () => (name: familyName, count: 1),
        );
      }
      lineup.add({
        'modelId': _safeLabel(modelId, _modelIdLabel, privateValues),
        'family': familyName.isEmpty
            ? null
            : _safeLabel(familyName, _familyLabel, privateValues),
        'roles': [
          for (final role in roles.cast<String>())
            _safeLabel(role, _roleLabel, privateValues),
        ],
      });
    } else {
      fail(
          'Each recommendation must provide an ID, a family and a roles array.');
    }
  }
  return {
    'distinctRecommendedModels': modelIds.length,
    'recommendedFamilyCount': familyCounts.length,
    'recommendedFamilies': [
      for (final (:name, :count) in familyCounts.values)
        {
          'family': _safeLabel(name, _familyLabel, privateValues),
          'models': count,
        },
    ],
    'lineup': lineup,
  };
}

String _safeLabel(String value, RegExp allowed, Set<String> privateValues) {
  if (allowed.firstMatch(value)?.group(0) != value ||
      value.contains('://') ||
      privateValues.any(value.toLowerCase().contains)) {
    return '[redacted]';
  }
  return value;
}

LlmLocalDefaults _readDefaults() {
  try {
    return loadInjectedLocalDefaults();
  } catch (_) {
    fail('Cannot load the live defaults. Check LIVE_LLM_LOCAL_DEFAULTS_PATH.');
  }
}

LlmProviderConfig _selectAnalyst(
    LlmLocalDefaults defaults, ChatTurnProviderStyle style) {
  try {
    return selectHeadlessLiveProvider(defaults: defaults, style: style)
        .provider;
  } catch (_) {
    fail('The explicit analyst provider does not match the selected protocol.');
  }
}

typedef _FrozenCatalog = ({
  LlmModelCatalogSnapshot snapshot,
  Map<Uri, List<int>> pages,
});

Future<_FrozenCatalog> _capture(LlmProviderConfig provider) async {
  final client = _CatalogCaptureClient();
  final LlmModelCatalogSnapshot snapshot;
  try {
    snapshot =
        await LlmModelDiscoveryService(httpClient: client).discoverCatalog(
      provider: provider,
      timeLimit: const Duration(seconds: 30),
      maxPages: _catalogPageLimit,
      requestTimeout: _requestTimeout,
    );
  } catch (_) {
    fail('Could not capture the configured live catalog.');
  } finally {
    client.close();
  }
  if (!snapshot.isComplete || snapshot.models.isEmpty) {
    fail('A nonempty, complete live catalog is required for the comparison '
        '(${snapshot.stopReason.name}).');
  }
  return (
    snapshot: snapshot,
    pages: Map<Uri, List<int>>.unmodifiable(client.pages),
  );
}

class _CatalogCaptureClient extends http.BaseClient {
  final _inner = http.Client();
  final pages = <Uri, List<int>>{};

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final response = await _inner.send(request);
    if (response.statusCode != 200) return response;
    final bytes = await response.stream.toBytes();
    pages[request.url] = bytes;
    return _catalogResponse(request, bytes);
  }

  @override
  void close() => _inner.close();
}

class _LiveReplayClient extends http.BaseClient {
  _LiveReplayClient(this._catalog, this._analystEndpoint);

  final Map<Uri, List<int>> _catalog;
  final Uri _analystEndpoint;
  final _inner = http.Client();
  var catalogReplays = 0;
  var analystRequests = 0;
  final analystHttpStatuses = <String, int>{};

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.method == 'GET' &&
        (request.headers.containsKey('authorization') ||
            request.headers.containsKey('x-api-key'))) {
      final bytes = _catalog[request.url];
      if (bytes == null) throw StateError('Unexpected catalog page request.');
      catalogReplays++;
      return _catalogResponse(request, bytes);
    }
    if (request.method == 'POST' && request.url == _analystEndpoint) {
      analystRequests++;
      final response = await _inner.send(request);
      final status = response.statusCode.toString();
      analystHttpStatuses.update(status, (count) => count + 1,
          ifAbsent: () => 1);
      return response;
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

http.StreamedResponse _catalogResponse(
        http.BaseRequest request, List<int> bytes) =>
    http.StreamedResponse(
      Stream.value(bytes),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
      request: request,
    );

class _UsageTotals {
  static final _input = RegExp(r'(?:^| )inputTokens=(\d+)(?: |$)');
  static final _output = RegExp(r'(?:^| )outputTokens=(\d+)(?: |$)');
  static final _cachedInput = RegExp(r'(?:^| )cachedInputTokens=(\d+)(?: |$)');
  var _inputTokens = 0;
  var _outputTokens = 0;
  var _cachedInputTokens = 0;
  var _requestsWithInput = 0;
  var _requestsWithOutput = 0;
  var _requestsWithCachedInput = 0;

  void accept(String? line) {
    if (line == null ||
        !line.contains('[ConfigurableHttpLLM] llm.request.done ')) {
      return;
    }
    int? value(RegExp field) =>
        int.tryParse(field.firstMatch(line)?.group(1) ?? '');
    if (value(_input) case final input?) {
      _inputTokens += input;
      _requestsWithInput++;
    }
    if (value(_output) case final output?) {
      _outputTokens += output;
      _requestsWithOutput++;
    }
    if (value(_cachedInput) case final cached?) {
      _cachedInputTokens += cached;
      _requestsWithCachedInput++;
    }
  }

  Map<String, Object?> toJson() => {
        'reportedInputTokens': _requestsWithInput == 0 ? null : _inputTokens,
        'reportedOutputTokens': _requestsWithOutput == 0 ? null : _outputTokens,
        'reportedCachedInputTokens':
            _requestsWithCachedInput == 0 ? null : _cachedInputTokens,
        'requestsWithInputUsage': _requestsWithInput,
        'requestsWithOutputUsage': _requestsWithOutput,
        'requestsWithCachedInputUsage': _requestsWithCachedInput,
      };
}
