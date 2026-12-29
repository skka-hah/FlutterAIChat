import 'dart:async';
import 'dart:math';

import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/llm_provider_config.dart';
import 'llm_model_discovery_service.dart';
import 'model_profile_resolver.dart';

/// Structured, read-only model calls used by the headless recommendation.
abstract interface class ModelRecommendationPlanner {
  /// Proposes bounded searches for missing facts that may change selection.
  Future<List<String>> planSearch({
    required List<Map<String, Object?>> catalog,
    required String purpose,
    required int maxQueries,
  });

  /// Returns proposed recommendations and observations for host validation.
  Future<Map<String, Object?>> recommend({
    required List<Map<String, Object?>> catalog,
    required String purpose,
    required List<Map<String, Object?>> evidence,
    required int maxRecommendations,
  });
}

/// Read-only search and page access for a single attempt.
abstract interface class ModelRecommendationWeb {
  /// Searches only while the operation's remaining time permits it.
  Future<List<Uri>> search(String query, {Duration? timeLimit});

  /// Reads a search hit within the operation's remaining time.
  Future<({Uri url, String title, String content})?> read(Uri url,
      {Duration? timeLimit});
}

/// Caller-selected limits for one headless attempt.
class ModelRecommendationBudget {
  ModelRecommendationBudget({
    required this.timeLimit,
    required this.requestTimeout,
    required this.maxCatalogPages,
    required this.maxSearches,
    required this.maxPagesRead,
    required this.maxRecommendations,
  }) {
    if (timeLimit <= Duration.zero ||
        requestTimeout <= Duration.zero ||
        maxCatalogPages < 1 ||
        maxSearches < 0 ||
        maxPagesRead < 0 ||
        maxRecommendations < 1) {
      throw ArgumentError('Invalid model discovery budget');
    }
  }

  final Duration timeLimit;
  final Duration requestTimeout;
  final int maxCatalogPages;
  final int maxSearches;
  final int maxPagesRead;
  final int maxRecommendations;
}

/// Whether structured recommendations could be obtained within the budget.
enum ModelRecommendationStatus {
  complete,
  budgetReached,
  incomplete,
  noCatalog
}

/// A provider-scoped result with unverified suggestions and authoritative IDs.
class ModelRecommendationReport {
  ModelRecommendationReport._({
    required this.catalog,
    required this.catalogRevision,
    required this.status,
    required this.searches,
    required this.pagesRead,
    required Map<String, Object?> payload,
  }) : _payload = payload;

  final LlmModelCatalogSnapshot catalog;
  final String catalogRevision;
  final ModelRecommendationStatus status;
  final int searches;
  final int pagesRead;
  final Map<String, Object?> _payload;

  /// Serialize only the report. Model inputs and provider credentials stay local.
  Map<String, Object?> toJson() => Map.unmodifiable(_payload);
}

/// Reads a catalog and enriches selected facts without changing settings.
class ModelRecommendationService {
  ModelRecommendationService({
    required LlmModelDiscoveryService discovery,
    required ModelRecommendationPlanner planner,
    ModelRecommendationWeb? web,
  })  : _discovery = discovery,
        _planner = planner,
        _web = web;

  final LlmModelDiscoveryService _discovery;
  final ModelRecommendationPlanner _planner;
  final ModelRecommendationWeb? _web;

  /// Runs without a visible settings page or a chat session.
  Future<ModelRecommendationReport> run({
    required LlmProviderConfig provider,
    required String purpose,
    required ModelRecommendationBudget budget,
  }) async {
    if (purpose.trim().isEmpty) throw ArgumentError('Missing model purpose');
    final watch = Stopwatch()..start();
    final timeLeftForResearch = budget.timeLimit - budget.requestTimeout;
    final catalog = await _discovery.discoverCatalog(
      provider: provider,
      timeLimit: timeLeftForResearch > Duration.zero
          ? timeLeftForResearch
          : budget.timeLimit,
      maxPages: budget.maxCatalogPages,
      requestTimeout: budget.requestTimeout,
    );
    final catalogElapsedMs = watch.elapsedMilliseconds;
    final random = Random.secure();
    final revision = List.generate(16, (_) => random.nextInt(256))
        .map((part) => part.toRadixString(16).padLeft(2, '0'))
        .join();
    final models = _catalogFacts(provider, catalog);
    final entries = {for (final model in models) model['modelId']: model};
    final evidence = <String, Map<String, Object?>>{};
    final suggestions = <Map<String, Object?>>[];
    final observations = <Map<String, Object?>>[];
    var searches = 0;
    var pagesRead = 0;
    var budgetReached = false;
    var incomplete = false;

    Future<T> request<T>(
        Duration deadline, Future<T> Function(Duration limit) execute) {
      final remaining = deadline - watch.elapsed;
      if (remaining <= Duration.zero) throw TimeoutException('Model discovery');
      final limit =
          remaining < budget.requestTimeout ? remaining : budget.requestTimeout;
      return execute(limit).timeout(limit);
    }

    final web = _web;
    if (models.isNotEmpty &&
        web != null &&
        budget.maxSearches > 0 &&
        budget.maxPagesRead > 0) {
      final urls = <Uri>{};
      try {
        final proposed = await request(
          timeLeftForResearch,
          (_) => _planner.planSearch(
            catalog: models,
            purpose: purpose,
            maxQueries: budget.maxSearches,
          ),
        );
        final queries = {
          for (final query in proposed)
            if (query.trim().isNotEmpty && query.length <= 300) query.trim(),
        };
        budgetReached = queries.length > budget.maxSearches;
        for (final query in queries.take(budget.maxSearches)) {
          try {
            final hits = await request(timeLeftForResearch, (limit) {
              searches++;
              return web.search(query, timeLimit: limit);
            });
            urls.addAll(hits.where(_isWebUrl));
          } on TimeoutException {
            budgetReached = true;
            break;
          } on Exception {
            incomplete = true;
          }
        }
      } on TimeoutException {
        budgetReached = true;
      } on Exception {
        incomplete = true;
      }
      final loadedUrls = <Uri>{};
      budgetReached |= urls.length > budget.maxPagesRead;
      for (final url in urls.take(budget.maxPagesRead)) {
        try {
          final page = await request(timeLeftForResearch, (limit) {
            pagesRead++;
            return web.read(url, timeLimit: limit);
          });
          if (page == null ||
              page.content.trim().isEmpty ||
              !_isWebUrl(page.url)) {
            incomplete = true;
            continue;
          }
          if (!loadedUrls.add(page.url)) continue;
          final id = 'web-${evidence.length + 1}';
          evidence[id] = {
            'id': id,
            'url': page.url.toString(),
            'title': _excerpt(page.title, 200),
            'content': _excerpt(page.content, 3000),
            'checkedAt': DateTime.now().toUtc().toIso8601String(),
          };
        } on TimeoutException {
          budgetReached = true;
          break;
        } on Exception {
          incomplete = true;
        }
      }
    }
    if (models.isNotEmpty) {
      try {
        final proposal = await request(
          budget.timeLimit,
          (_) => _planner.recommend(
            catalog: models,
            purpose: purpose,
            evidence: List.unmodifiable(evidence.values),
            maxRecommendations: budget.maxRecommendations,
          ),
        );
        incomplete |= !_validateRecommendations(
          proposal['recommendations'],
          entries,
          evidence.keys.toSet(),
          budget.maxRecommendations,
          suggestions,
        );
        incomplete |= !_validateObservations(
          proposal['observations'],
          entries,
          evidence.keys.toSet(),
          observations,
        );
      } on TimeoutException {
        budgetReached = true;
      } on Exception {
        incomplete = true;
      }
    }
    final status = models.isEmpty
        ? ModelRecommendationStatus.noCatalog
        : budgetReached
            ? ModelRecommendationStatus.budgetReached
            : incomplete
                ? ModelRecommendationStatus.incomplete
                : ModelRecommendationStatus.complete;
    return ModelRecommendationReport._(
      catalog: catalog,
      catalogRevision: revision,
      status: status,
      searches: searches,
      pagesRead: pagesRead,
      payload: {
        'providerId': provider.id,
        'catalogRevision': revision,
        'catalogStatus': catalog.stopReason.name,
        'enrichmentStatus': status.name,
        'catalogElapsedMs': catalogElapsedMs,
        'elapsedMs': watch.elapsedMilliseconds,
        'searches': searches,
        'pagesRead': pagesRead,
        'models': models,
        'evidence': {
          for (final entry in evidence.entries)
            entry.key: {
              'kind': 'webPage',
              'url': entry.value['url'],
              'title': entry.value['title'],
              'checkedAt': entry.value['checkedAt'],
            },
        },
        'recommendations': suggestions,
        'observations': observations,
      },
    );
  }

  static List<Map<String, Object?>> _catalogFacts(
      LlmProviderConfig provider, LlmModelCatalogSnapshot catalog) {
    final style = provider.apiStyle ??
        const ApiProtocolResolver().resolveStyle(provider.baseUrl);
    final saved = {for (final model in provider.models) model.id: model};
    return [
      for (final model in catalog.models)
        {
          'modelId': model.id,
          if (model.displayName != model.id) 'name': model.displayName,
          'availability': 'listed',
          ..._profileFacts(ModelProfileResolver.resolve(
            providerId: provider.id,
            baseUrl: provider.baseUrl,
            style: style,
            modelId: model.id,
            model: model,
            override: saved[model.id]?.capabilityOverride,
          ).toJson()),
        },
    ];
  }

  static Map<String, Object?> _profileFacts(Map<String, dynamic> profile) => {
        for (final field in const [
          'features',
          'contextWindowTotal',
          'maxInputTokens',
          'maxOutputTokens',
          'fieldSources',
        ])
          if (profile.containsKey(field)) field: profile[field],
      };

  static bool _validateRecommendations(
    Object? proposed,
    Map<Object?, Map<String, Object?>> entries,
    Set<String> evidence,
    int limit,
    List<Map<String, Object?>> output,
  ) {
    if (proposed is! List) return false;
    var valid = true;
    final seen = <(String, String)>{};
    for (final item in proposed) {
      if (output.length == limit) return false;
      if (item
          case {
            'modelId': final String modelId,
            'role': final String role,
            'reason': final String reason,
            'evidenceIds': final List sources,
          }
          when entries.containsKey(modelId) &&
              const {'primary', 'side', 'imageGeneration'}.contains(role) &&
              (role != 'imageGeneration' ||
                  _declaredBoolean(entries[modelId]!, 'image.generation') !=
                      false) &&
              reason.trim().isNotEmpty &&
              sources.every(evidence.contains) &&
              seen.add((modelId, role))) {
        output.add({
          'modelId': modelId,
          'role': role,
          'reason': _excerpt(reason, 250),
          'evidenceIds': sources.cast<String>().toSet().toList(),
          'verificationRequired': true,
        });
      } else {
        valid = false;
      }
    }
    return valid;
  }

  static bool _validateObservations(
    Object? proposed,
    Map<Object?, Map<String, Object?>> entries,
    Set<String> evidence,
    List<Map<String, Object?>> output,
  ) {
    if (proposed is! List) return false;
    var valid = true;
    final seen = <(String, String, bool, String)>{};
    final valuesByField = <(String, String), Set<bool>>{};
    for (final item in proposed) {
      if (item
          case {
            'modelId': final String modelId,
            'field': final String field,
            'value': final bool value,
            'evidenceId': final String source,
          }
          when entries.containsKey(modelId) &&
              evidence.contains(source) &&
              const {
                'image.generation',
                'image.editing',
                'inputModalities.image',
                'tools',
                'parallelTools',
                'structuredOutput',
                'streaming',
              }.contains(field) &&
              seen.add((modelId, field, value, source))) {
        final declared = _declaredBoolean(entries[modelId]!, field);
        (valuesByField[(modelId, field)] ??= {}).add(value);
        output.add({
          'modelId': modelId,
          'field': field,
          'value': value,
          'evidenceId': source,
          'source': 'modelInterpretation',
          if (declared != null && declared != value)
            'conflictsWithCatalog': true,
        });
      } else {
        valid = false;
      }
    }
    for (final observation in output) {
      final values =
          valuesByField[(observation['modelId'], observation['field'])];
      if (values?.length == 2) observation['conflictingSources'] = true;
    }
    return valid;
  }

  static bool _isWebUrl(Uri uri) =>
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      !uri.hasFragment;

  static bool? _declaredBoolean(Map<String, Object?> entry, String field) {
    final features = entry['features'];
    if (features is! Map) return null;
    final value = switch (field) {
      'image.generation' => features['image'] is Map
          ? (features['image'] as Map)['generation']
          : null,
      'image.editing' =>
        features['image'] is Map ? (features['image'] as Map)['editing'] : null,
      'inputModalities.image' => features['inputModalities'] is List &&
              (features['inputModalities'] as List).contains('image')
          ? true
          : null,
      _ => features[field],
    };
    return value is bool ? value : null;
  }

  static String _excerpt(String value, int length) {
    final text = value.trim();
    return text.length <= length
        ? text
        : String.fromCharCodes(text.runes.take(length));
  }
}
