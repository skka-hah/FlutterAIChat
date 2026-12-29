import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/llm/api_protocol_resolver.dart';
import '../models/llm/configurable_http_llm.dart';
import '../models/llm/llm_config.dart';
import '../models/llm/llm_provider_config.dart';
import '../repositories/app_settings_repository.dart';
import 'chat_service.dart';
import 'llm_model_discovery_service.dart';
import 'llm_model_recommendation_planner.dart';
import 'model_budget_registry.dart';
import 'model_capability_resolver.dart';
import 'model_recommendation_draft.dart';
import 'model_recommendation_service.dart';
import 'model_recommendation_web.dart';

/// Runs one headless attempt using the explicitly selected analyst model.
/// The settings repository supplies policy and existing metadata. The caller
/// previews the returned draft before using any settings write entry point.
Future<({ModelRecommendationReport report, ModelRecommendationDraft draft})>
    runModelRecommendation({
  required AppSettingsRepository repository,
  required LlmProviderConfig provider,
  required LLMConfig analyst,
  required String purpose,
  required ModelRecommendationBudget budget,
  required bool allowWebResearch,
  http.Client Function()? createClient,
}) async {
  final startingConfig = jsonEncode(provider.toJson());
  final timer = Stopwatch()..start();
  final client = (createClient ?? http.Client.new)();
  try {
    final registry = ModelBudgetRegistry();
    final llm = ConfigurableHttpLLM(
      settingsRepository: repository,
      httpClient: client,
      plannerRequestTimeout: budget.requestTimeout,
      plannerStreamOverallTimeout: budget.requestTimeout,
      mainFlowNetworkRetryAttempts: 1,
      modelBudgetRegistry: registry,
      // Additional capability probes would compete with this attempt's budget.
      modelCapabilityResolver: ModelCapabilityResolver(
        settingsRepository: repository,
        budgetRegistry: registry,
      ),
    );
    final style = analyst.apiStyle ??
        const ApiProtocolResolver().resolveStyle(analyst.apiUrl);
    final report = await ModelRecommendationService(
      discovery: LlmModelDiscoveryService(httpClient: client),
      planner: LlmModelRecommendationPlanner(
        llm: llm,
        config: ChatConfig(systemPrompt: '', runtimeConfigOverride: analyst),
        apiStyle: style.toChatTurnProviderStyle(),
      ),
      web: allowWebResearch
          ? ModelRecommendationWebTools(
              repository: repository,
              client: client,
              requestTimeout: budget.requestTimeout,
              shouldContinue: () =>
                  timer.elapsed < budget.timeLimit - budget.requestTimeout,
            )
          : null,
    ).run(provider: provider, purpose: purpose, budget: budget);
    if (jsonEncode(provider.toJson()) != startingConfig) {
      throw StateError(
          'Model provider configuration changed during discovery.');
    }
    return (
      report: report,
      draft: ModelRecommendationDraft.fromCatalog(
        provider: provider,
        catalogRevision: report.catalogRevision,
        models: report.catalog.models,
      ),
    );
  } finally {
    client.close();
  }
}
