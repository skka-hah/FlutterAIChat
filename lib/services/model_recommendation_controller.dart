import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/llm_config.dart';
import '../models/llm/llm_provider_config.dart';
import '../models/llm/llm_provider_model.dart';
import '../repositories/app_settings_repository.dart';
import '../repositories/model_recommendation_recovery_repository.dart';
import 'agent_run_manager.dart';
import 'model_recommendation_draft.dart';
import 'model_recommendation_runner.dart';
import 'model_recommendation_service.dart';
import 'prompt/prompt_locale.dart';

/// A configurable analyst choice that keeps connection credentials in settings.
class ModelRecommendationAnalyst {
  const ModelRecommendationAnalyst({
    required this.providerId,
    required this.providerName,
    required this.modelId,
    required this.modelName,
  });

  /// Saved provider identity and visible label.
  final String providerId;
  final String providerName;

  /// Saved model identity and visible label.
  final String modelId;
  final String modelName;

  @override
  bool operator ==(Object other) =>
      other is ModelRecommendationAnalyst &&
      other.providerId == providerId &&
      other.modelId == modelId;

  @override
  int get hashCode => Object.hash(providerId, modelId);
}

/// Editable settings from a previous attempt, awaiting a fresh user action.
class ModelRecommendationRecoveryDraft {
  const ModelRecommendationRecoveryDraft._({
    required this.revision,
    required this.purpose,
    required this.analyst,
  });

  /// Opaque token used to dismiss exactly this draft.
  final String revision;

  /// The last submitted recommendation purpose.
  final String purpose;

  /// Previously chosen model when it is still eligible at the saved provider.
  final ModelRecommendationAnalyst? analyst;
}

/// Options shown before scheduling a task for a saved provider.
class ModelRecommendationInputs {
  const ModelRecommendationInputs._({
    required this.providerName,
    required this.connectionIssue,
    required this.analysts,
    required this.selectedAnalyst,
    required this.searchConfigured,
    required this.recoveredDraft,
  });

  /// Visible label of the provider whose catalog will be read.
  final String providerName;

  /// Local configuration problem that prevents reading the target catalog.
  final ModelRecommendationConnectionIssue? connectionIssue;

  /// Models with a configured connection and compatible known capabilities.
  final List<ModelRecommendationAnalyst> analysts;

  /// Current global model if available for the recommendation task.
  final ModelRecommendationAnalyst? selectedAnalyst;

  /// Whether this installation can offer the optional web tools.
  final bool searchConfigured;

  /// Inputs to review after an interrupted attempt from an earlier process.
  final ModelRecommendationRecoveryDraft? recoveredDraft;
}

/// Which part of the target's saved connection needs attention.
enum ModelRecommendationConnectionIssue { missingApiKey, invalidAddress }

/// A provider's current in-process recommendation lifecycle.
enum ModelRecommendationPhase {
  idle,
  queued,
  running,
  stopping,
  ready,
  failure
}

/// Presentation state. Failure details remain internal to the task.
class ModelRecommendationState {
  const ModelRecommendationState._(
    this.phase, {
    this.report,
    this.isApplying = false,
  });

  /// Whether the recommendation is queued, executing, settling or finished.
  final ModelRecommendationPhase phase;

  /// Latest report, including partial results when a budget was reached.
  final ModelRecommendationReport? report;

  /// A confirmed change is being checked and saved.
  final bool isApplying;
}

/// The outcome of confirming a selection from the active catalog revision.
enum ModelRecommendationApplyResult {
  applied,
  noChanges,
  stale,
  invalidSelection,
  failure,
}

/// Owns provider-scoped tasks and drafts for the app's lifetime.
class ModelRecommendationController extends ChangeNotifier {
  ModelRecommendationController({
    required AppSettingsRepository repository,
    required AgentRunManager runManager,
    ModelRecommendationBudget? budget,
    http.Client Function()? createClient,
  })  : _repository = repository,
        _runManager = runManager,
        _budget = budget ?? _interactiveBudget,
        _createClient = createClient;

  static final _interactiveBudget = ModelRecommendationBudget(
    timeLimit: const Duration(seconds: 85),
    requestTimeout: const Duration(seconds: 20),
    maxCatalogPages: 4,
    maxSearches: 3,
    maxPagesRead: 5,
    maxRecommendations: modelRecommendationLineupLimit,
  );

  final AppSettingsRepository _repository;
  final AgentRunManager _runManager;
  final ModelRecommendationBudget _budget;
  final http.Client Function()? _createClient;
  final _states = <String, ModelRecommendationState>{};
  final _results = <String, ModelRecommendationResult>{};
  final _runs = <String, ({AgentRun run, Future<void> settled})>{};
  bool _disposed = false;

  /// Returns the same task state after closing and reopening Settings.
  ModelRecommendationState stateFor(String providerId) =>
      _states[providerId] ??
      const ModelRecommendationState._(ModelRecommendationPhase.idle);

  /// Reads saved options on demand and exposes no endpoint or API key.
  Future<ModelRecommendationInputs?> prepare(String providerId) async {
    try {
      if (stateFor(providerId).phase == ModelRecommendationPhase.stopping) {
        await _runs[providerId]?.settled;
      }
      final providers = await _repository.getProviders();
      final provider = _provider(providers, providerId);
      if (provider == null) return null;
      final selection = await _repository.getSelectionState();
      final analysts = [
        for (final candidate in providers.where(_hasConnection))
          for (final model in candidate.models)
            if (_canAnalyze(candidate, model))
              ModelRecommendationAnalyst(
                providerId: candidate.id,
                providerName: candidate.name,
                modelId: model.id,
                modelName: model.displayName,
              ),
      ];
      final searchConfigured = await _searchConfigured();
      final checkpoint = !_disposed &&
              stateFor(providerId).phase == ModelRecommendationPhase.idle
          ? _repository.recommendationRecovery.read(providerId)
          : null;
      return ModelRecommendationInputs._(
        providerName: provider.name,
        connectionIssue: _connectionIssue(provider),
        analysts: List.unmodifiable(analysts),
        selectedAnalyst: analysts
            .where((analyst) =>
                analyst.providerId == selection.selectedProviderId &&
                analyst.modelId == selection.selectedModelId)
            .firstOrNull,
        searchConfigured: searchConfigured,
        recoveredDraft: checkpoint == null
            ? null
            : ModelRecommendationRecoveryDraft._(
                revision: checkpoint.revision,
                purpose: checkpoint.purpose,
                analyst: analysts
                    .where((analyst) =>
                        analyst.providerId == checkpoint.analystProviderId &&
                        analyst.modelId == checkpoint.analystModelId)
                    .firstOrNull,
              ),
      );
    } on Object {
      return null;
    }
  }

  /// Discards only the restored draft currently shown in the editor.
  Future<bool> dismissRecovery({
    required String providerId,
    required String revision,
  }) async {
    if (_disposed ||
        stateFor(providerId).phase != ModelRecommendationPhase.idle) {
      return false;
    }
    return _repository.recommendationRecovery
        .clear(providerId, revision: revision);
  }

  /// Runs the chosen analyst with saved configuration and the shared quota.
  /// One attempt per provider is active at a time.
  Future<void> start({
    required String providerId,
    required ModelRecommendationAnalyst analyst,
    required String purpose,
    required bool allowWebResearch,
    PromptLocale promptLocale = PromptLocale.english,
  }) async {
    if (_disposed ||
        _runs.containsKey(providerId) ||
        stateFor(providerId).isApplying) {
      return;
    }
    _results.remove(providerId);
    final normalizedPurpose = purpose.trim();
    if (normalizedPurpose.isEmpty) {
      _setState(providerId,
          const ModelRecommendationState._(ModelRecommendationPhase.failure));
      return;
    }
    final checkpoint = ModelRecommendationCheckpoint.start(
      purpose: normalizedPurpose,
      analystProviderId: analyst.providerId,
      analystModelId: analyst.modelId,
    );
    // Record the accepted inputs even while waiting for a shared slot.
    final saved = _repository
        .saveModelRecommendationCheckpoint(providerId, checkpoint)
        .onError((Object _, StackTrace __) => false);
    ModelRecommendationResult? result;
    final run = _runManager.startDetached(execute: (owner) async {
      _setState(providerId,
          const ModelRecommendationState._(ModelRecommendationPhase.running));
      if (!await saved || owner.isCancellationRequested) {
        return AgentRunOutcome.completed;
      }
      final (providers, canSearch) = await (
        _repository.getProviders().timeout(_budget.requestTimeout),
        allowWebResearch ? _searchConfigured() : Future.value(false),
      ).wait;
      final provider = _provider(providers, providerId);
      final analystProvider = _provider(providers, analyst.providerId);
      final analystModel = analystProvider?.models
          .where((model) => model.id == analyst.modelId)
          .firstOrNull;
      if (owner.isCancellationRequested) return AgentRunOutcome.cancelled;
      if (_repository.recommendationRecovery.read(providerId)?.revision !=
              checkpoint.revision ||
          provider == null ||
          !_hasConnection(provider) ||
          analystProvider == null ||
          !_hasConnection(analystProvider) ||
          analystModel == null ||
          !_canAnalyze(analystProvider, analystModel)) {
        return AgentRunOutcome.completed;
      }
      final completed = await runModelRecommendation(
        repository: _repository,
        provider: provider,
        analyst: LLMConfig(
          apiKey: analystProvider.apiKey,
          apiUrl: analystProvider.baseUrl,
          model: analystModel.id,
          apiStyle: _style(analystProvider),
          modelSettings: analystModel,
          additionalConfig: {
            'llm.selected_provider_id': analystProvider.id,
            'llm.selected_base_url': analystProvider.baseUrl,
          },
        ),
        purpose: normalizedPurpose,
        budget: _budget,
        allowWebResearch: canSearch,
        promptLocale: promptLocale,
        createClient: _createClient,
        execution: (manager: _runManager, run: owner),
      );
      if (_repository.recommendationRecovery.read(providerId)?.revision ==
          checkpoint.revision) {
        result = completed;
      }
      return AgentRunOutcome.completed;
    });
    final settled = Completer<void>();
    _runs[providerId] = (run: run, settled: settled.future);
    _setState(providerId,
        const ModelRecommendationState._(ModelRecommendationPhase.queued));
    try {
      try {
        await run.done;
      } on Object {
        result = null;
      }
      final stopped =
          stateFor(providerId).phase == ModelRecommendationPhase.stopping;
      if (stopped) {
        // Keep the editable inputs even if the user stopped before admission.
        await saved;
      } else if (!_disposed) {
        await _repository.recommendationRecovery.clear(
          providerId,
          revision: checkpoint.revision,
        );
      }
      _runs.remove(providerId);
      if (_disposed) return;
      if (stopped) {
        _setState(providerId,
            const ModelRecommendationState._(ModelRecommendationPhase.idle));
        return;
      }
      final completed = result;
      if (completed == null) {
        _setState(providerId,
            const ModelRecommendationState._(ModelRecommendationPhase.failure));
        return;
      }
      _results[providerId] = completed;
      _setState(
        providerId,
        ModelRecommendationState._(ModelRecommendationPhase.ready,
            report: completed.report),
      );
    } finally {
      settled.complete();
    }
  }

  /// Stops just this provider's attempt and leaves its settings available to edit.
  Future<bool> stop(String providerId) async {
    final attempt = _runs[providerId];
    if (_disposed ||
        attempt == null ||
        !_runManager.cancel(attempt.run.runId)) {
      return false;
    }
    _setState(providerId,
        const ModelRecommendationState._(ModelRecommendationPhase.stopping));
    await attempt.settled;
    return true;
  }

  /// Rechecks the current revision in the provider's serialized write stream.
  /// Only catalog entries explicitly selected by the user can be appended.
  Future<ModelRecommendationApplyResult> apply({
    required String providerId,
    required String catalogRevision,
    required Iterable<String> selectedModelIds,
  }) async {
    final result = _results[providerId];
    if (_disposed ||
        stateFor(providerId).isApplying ||
        result == null ||
        result.report.catalogRevision != catalogRevision) {
      return ModelRecommendationApplyResult.stale;
    }
    final selected = selectedModelIds.toSet();
    _setState(
      providerId,
      ModelRecommendationState._(ModelRecommendationPhase.ready,
          report: result.report, isApplying: true),
    );
    try {
      LlmProviderConfig? merged;
      final written = await _repository.appendProviderModels(
        providerId: providerId,
        buildAdditions: (current) {
          final updated = result.draft.merge(
            current: current,
            catalogRevision: catalogRevision,
            selectedModelIds: selected,
          );
          merged = updated;
          return updated.models.skip(current.models.length);
        },
      );
      if (!written) return ModelRecommendationApplyResult.noChanges;
      if (!_disposed) {
        _results[providerId] = (
          report: result.report,
          draft: ModelRecommendationDraft.fromCatalog(
            provider: merged!,
            catalogRevision: catalogRevision,
            models: result.report.catalog.models,
          ),
        );
      }
      return ModelRecommendationApplyResult.applied;
    } on StateError {
      return ModelRecommendationApplyResult.stale;
    } on ArgumentError {
      return ModelRecommendationApplyResult.invalidSelection;
    } on Object {
      return ModelRecommendationApplyResult.failure;
    } finally {
      _setState(
        providerId,
        ModelRecommendationState._(ModelRecommendationPhase.ready,
            report: result.report),
      );
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final attempt in _runs.values) {
      _runManager.cancel(attempt.run.runId);
    }
    super.dispose();
  }

  void _setState(String providerId, ModelRecommendationState state) {
    if (_disposed) return;
    _states[providerId] = state;
    notifyListeners();
  }

  Future<bool> _searchConfigured() async {
    try {
      final (config, blocked) = await (
        _repository.getAdditionalConfig(),
        _repository.getBlockedToolNames(),
      ).wait.timeout(_budget.requestTimeout);
      final provider = config['web_search.provider'];
      final apiKey = config['web_search.tavily_api_key'];
      return (provider is! String ||
              provider.trim().isEmpty ||
              provider.trim() == 'tavily') &&
          apiKey is String &&
          apiKey.trim().isNotEmpty &&
          !blocked.contains('web_search') &&
          !blocked.contains('fetch_webpage');
    } on Object {
      return false;
    }
  }

  static LlmProviderConfig? _provider(
          Iterable<LlmProviderConfig> providers, String id) =>
      providers.where((provider) => provider.id == id).firstOrNull;

  static ApiStyle _style(LlmProviderConfig provider) =>
      provider.apiStyle ??
      const ApiProtocolResolver().resolveStyle(provider.baseUrl);

  static bool _hasConnection(LlmProviderConfig provider) =>
      _connectionIssue(provider) == null;

  static ModelRecommendationConnectionIssue? _connectionIssue(
      LlmProviderConfig provider) {
    if (provider.apiKey.trim().isEmpty) {
      return ModelRecommendationConnectionIssue.missingApiKey;
    }
    final url = Uri.tryParse(provider.baseUrl);
    if (url == null ||
        (url.scheme != 'https' && url.scheme != 'http') ||
        url.host.isEmpty) {
      return ModelRecommendationConnectionIssue.invalidAddress;
    }
    return null;
  }

  bool _canAnalyze(LlmProviderConfig provider, LlmProviderModel model) {
    final features = _repository.resolveModelProfile(provider, model).features;
    return model.id.isNotEmpty &&
        _repository.canUseModelForChat(provider, model) &&
        features.tools != false &&
        features.inputModalities?.contains('text') != false &&
        features.outputModalities?.contains('text') != false;
  }
}
