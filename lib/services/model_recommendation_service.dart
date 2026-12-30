import 'dart:convert';
import 'dart:math';

import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/llm_provider_config.dart';
import '../models/tool/tool_result.dart';
import '../tools/handlers/submit_model_recommendation_tool_handler.dart';
import 'llm_model_discovery_service.dart';
import 'model_profile_resolver.dart';
import 'models_dev_catalog.dart';

/// Maximum distinct model IDs requested by the standard recommendation flow.
const modelRecommendationLineupLimit = 12;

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

/// Holds a frozen catalog and validates structured results for one Agent turn.
class ModelRecommendationTask {
  ModelRecommendationTask({
    required LlmProviderConfig provider,
    required this.catalog,
    required this.maxRecommendations,
    ModelsDevCatalog? referenceCatalog,
  })  : _providerId = provider.id,
        _models = _catalogFacts(provider, catalog, referenceCatalog);

  final String _providerId;
  final List<Map<String, Object?>> _models;

  /// Directory captured before the analyst execution.
  final LlmModelCatalogSnapshot catalog;

  /// Maximum accepted recommendations in a single report.
  final int maxRecommendations;

  /// Supplies catalog facts and the task purpose without configuration secrets.
  String inputFor(String purpose) => jsonEncode({
        'purpose': purpose,
        'catalog': _models,
        'maxRecommendations': maxRecommendations,
      });

  /// Checks normalized tool arguments against the frozen catalog and read results.
  ToolResult validate(
    Map<String, dynamic> arguments, {
    required Set<String> evidenceIds,
  }) {
    const tool = SubmitModelRecommendationToolHandler.toolName;
    final entries = {for (final model in _models) model['modelId']: model};
    final recommendations = <Map<String, Object?>>[];
    final observations = <Map<String, Object?>>[];
    if (!_validateObservations(
          arguments['observations'],
          entries,
          evidenceIds,
          observations,
        ) ||
        !_validateRecommendations(
          arguments['recommendations'],
          entries,
          evidenceIds,
          maxRecommendations,
          observations,
          recommendations,
        )) {
      return const ToolResult(
        toolName: tool,
        status: ToolExecutionStatus.failure,
        errorMessage: 'invalid_model_recommendation',
        summary: '请核对模型 ID、角色、能力字段和证据，每个模型 ID 只能提交一次。',
      );
    }
    return ToolResult(
      toolName: tool,
      status: ToolExecutionStatus.success,
      summary: '推荐报告已通过校验。',
      data: {'recommendations': recommendations, 'observations': observations},
    );
  }

  /// Builds the output from the verified tool result committed by the Harness.
  ModelRecommendationReport report({
    required ToolResult? submission,
    required bool turnCompleted,
    required bool budgetReached,
    required Map<String, Map<String, Object?>> evidence,
    required int searches,
    required int pagesRead,
    required int catalogElapsedMs,
    required int elapsedMs,
  }) {
    final random = Random.secure();
    final revision = List.generate(16, (_) => random.nextInt(256))
        .map((part) => part.toRadixString(16).padLeft(2, '0'))
        .join();
    final status = _models.isEmpty
        ? ModelRecommendationStatus.noCatalog
        : budgetReached
            ? ModelRecommendationStatus.budgetReached
            : submission != null && turnCompleted
                ? ModelRecommendationStatus.complete
                : ModelRecommendationStatus.incomplete;
    return ModelRecommendationReport._(
      catalog: catalog,
      catalogRevision: revision,
      status: status,
      searches: searches,
      pagesRead: pagesRead,
      payload: {
        'providerId': _providerId,
        'catalogRevision': revision,
        'catalogStatus': catalog.stopReason.name,
        'enrichmentStatus': status.name,
        'catalogElapsedMs': catalogElapsedMs,
        'elapsedMs': elapsedMs,
        'searches': searches,
        'pagesRead': pagesRead,
        'models': _models,
        'evidence': {
          for (final entry in evidence.entries)
            entry.key: {
              'kind': 'webPage',
              'url': entry.value['url'],
              'title': entry.value['title'],
              'checkedAt': entry.value['checkedAt'],
              'excerpt': entry.value['content'],
            },
        },
        'recommendations': submission?.data['recommendations'] ?? const [],
        'observations': submission?.data['observations'] ?? const [],
      },
    );
  }

  static List<Map<String, Object?>> _catalogFacts(LlmProviderConfig provider,
      LlmModelCatalogSnapshot catalog, ModelsDevCatalog? referenceCatalog) {
    final style = provider.apiStyle ??
        const ApiProtocolResolver().resolveStyle(provider.baseUrl);
    final saved = {for (final model in provider.models) model.id: model};
    return catalog.models.map((model) {
      final current = saved[model.id];
      final reference =
          referenceCatalog?.lookup(provider.baseUrl, style, model.id);
      final referencedModel =
          model.withReferenceMetadata(reference?.capabilities);
      final profile = ModelProfileResolver.resolve(
        providerId: provider.id,
        baseUrl: provider.baseUrl,
        style: style,
        modelId: model.id,
        model: referencedModel,
        override: current?.capabilityOverride,
      );
      return <String, Object?>{
        'modelId': model.id,
        if (model.displayName != model.id) 'name': model.displayName,
        'availability': 'listed',
        if (reference != null && reference.toRecommendationFacts().isNotEmpty)
          'modelsDev': reference.toRecommendationFacts(),
        if (!ModelProfileResolver.allowsChatOutput(
          model.id,
          profile.features,
          imageGenerationConfigured:
              current?.supportsImageGeneration ?? model.supportsImageGeneration,
        ))
          'chatEligible': false,
        ..._profileFacts(profile.toJson()),
      };
    }).toList(growable: false);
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
    List<Map<String, Object?>> observations,
    List<Map<String, Object?>> output,
  ) {
    if (proposed is! List || proposed.length > limit) return false;
    final seen = <String>{};
    final observedWithoutImageGeneration = {
      for (final item in observations)
        if (item
            case {
              'modelId': final String modelId,
              'field': 'image.generation',
              'value': false,
            })
          modelId,
    };
    for (final item in proposed) {
      if (item
          case {
            'modelId': final String modelId,
            'family': final String family,
            'roles': final List roles,
            'reason': final String reason,
            'evidenceIds': final List sources,
          }
          when entries.containsKey(modelId) &&
              SubmitModelRecommendationToolHandler.hasValidRoles(roles) &&
              (entries[modelId]!['chatEligible'] != false ||
                  roles.every((role) => role == 'imageGeneration')) &&
              (!roles.contains('imageGeneration') ||
                  (!observedWithoutImageGeneration.contains(modelId) &&
                      _declaredBoolean(entries[modelId]!, 'image.generation') !=
                          false)) &&
              sources.every(evidence.contains) &&
              seen.add(modelId)) {
        output.add({
          'modelId': modelId,
          'family': family.trim(),
          'roles': List<String>.of(roles.cast<String>()),
          'reason': _excerpt(reason, 250),
          'evidenceIds': sources.cast<String>().toSet().toList(),
          'verificationRequired': true,
        });
      } else {
        return false;
      }
    }
    return true;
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

  static bool? _declaredBoolean(Map<String, Object?> entry, String field) {
    final features = entry['features'];
    if (features is! Map) return null;
    final path = field.split('.');
    return switch (features[path.first]) {
      final bool value when path.length == 1 => value,
      final Map values when path.length == 2 => values[path.last] as bool?,
      final List values when path.length == 2 && values.contains(path.last) =>
        true,
      _ => null,
    };
  }

  static String _excerpt(String value, int length) {
    final text = value.trim();
    return text.length <= length
        ? text
        : String.fromCharCodes(text.runes.take(length));
  }
}
