import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/model_capability_source_kind.dart';
import 'package:ai_chat/models/llm/resolved_model_capability.dart';
import 'package:ai_chat/models/session/context_compaction_config.dart';
import 'package:ai_chat/models/session/model_budget_profile.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/services/model_capability_resolver.dart';
import 'package:ai_chat/services/model_budget_registry.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('SessionTokenBudgetService', () {
    test('empty assistant replies add zero tokens alongside nonempty history',
        () {
      final budget = SessionTokenBudgetService();
      final empty = ChatMessage(text: '', role: MessageRole.assistant);
      final first = ChatMessage(text: 'Plan a trip', role: MessageRole.user);
      final last = ChatMessage(text: '只坐火车。', role: MessageRole.user);
      final baseline = budget.estimateMessagesTokens([first, last]);
      expect(baseline, greaterThan(budget.estimateMessagesTokens([first])));
      expect(baseline, greaterThan(budget.estimateMessagesTokens([last])));
      expect(budget.estimateMessagesTokens([empty]), 0);
      expect(budget.estimateMessagesTokens([first, empty, last]), baseline);
    });

    test('derives planner budget from resolved model capability and policy',
        () async {
      SharedPreferences.setMockInitialValues({});
      final repository = AppSettingsRepository(
        await SharedPreferences.getInstance(),
        localDefaultsLoader: () async => null,
      );
      await repository.saveModelCapabilityCache(
        const ResolvedModelCapability(
          providerId: 'openai',
          providerStyle: ApiStyle.responses,
          baseUrlFingerprint: 'https://api.openai.com/v1',
          modelId: 'gpt-5',
          contextWindowTotal: 1000000,
          maxInputTokens: 256000,
          maxOutputTokens: 32000,
          source: ModelCapabilitySourceKind.providerMetadata,
        ),
      );
      final service = SessionTokenBudgetService(
        modelCapabilityResolver: ModelCapabilityResolver(
          settingsRepository: repository,
          budgetRegistry: ModelBudgetRegistry(
            profiles: {
              'gpt-5': const ModelBudgetProfile(
                modelId: 'gpt-5-policy',
                maxContextTokens: 0,
                reservedOutputTokens: 12000,
                reasoningReserveTokens: 8000,
                safetyMarginTokens: 4000,
                compactionConfig: ContextCompactionConfig(
                  autoCompactBufferTokens: 4000,
                ),
              ),
            },
          ),
        ),
      );

      final result = service.evaluatePlannerBudget(
        runtimeConfig: const LLMConfig(
          apiKey: 'k',
          apiUrl: 'https://api.openai.com/v1',
          model: 'gpt-5',
          apiStyle: ApiStyle.responses,
          additionalConfig: {
            'llm.selected_provider_id': 'openai',
            'llm.selected_api_style': 'responses',
            'llm.selected_base_url': 'https://api.openai.com/v1',
          },
        ),
        fixedPrefixTokens: 2000,
        summaryTokens: 1000,
        recentTurnsTokens: 4000,
        currentTurnTokens: 3000,
        toolSchemaTokens: 2000,
      );

      expect(result.effectiveInputBudget, 256000);
      expect(result.maxContextTokens, 1000000);
      expect(
          result.capabilitySource, ModelCapabilitySourceKind.providerMetadata);
    });

    test('uses smaller provider input cap when deriving effective input budget',
        () {
      final service = SessionTokenBudgetService(
        modelBudgetRegistry: ModelBudgetRegistry(
          profiles: {
            'test-model': const ModelBudgetProfile(
              modelId: 'test-model',
              maxContextTokens: 1000,
              providerInputCap: 700,
              reservedOutputTokens: 100,
              reasoningReserveTokens: 50,
              safetyMarginTokens: 50,
              compactionConfig: ContextCompactionConfig(
                autoCompactBufferTokens: 80,
              ),
            ),
          },
        ),
      );

      final result = service.evaluatePlannerBudget(
        modelName: 'test-model',
        fixedPrefixTokens: 200,
        summaryTokens: 100,
        recentTurnsTokens: 60,
        currentTurnTokens: 40,
        toolSchemaTokens: 20,
      );

      expect(result.effectiveInputBudget, 700);
      expect(result.autoCompactTriggerTokens, 620);
      expect(result.fixedPrefixTokens, 200);
      expect(result.toolSchemaTokens, 20);
      expect(result.totalInputTokens, 420);
      expect(result.shouldCompact, isFalse);
    });

    test('signals compression when estimated input reaches pressure threshold',
        () {
      final service = SessionTokenBudgetService(
        modelBudgetRegistry: ModelBudgetRegistry(
          profiles: {
            'test-model': const ModelBudgetProfile(
              modelId: 'test-model',
              maxContextTokens: 1000,
              providerInputCap: 900,
              reservedOutputTokens: 200,
              reasoningReserveTokens: 100,
              safetyMarginTokens: 100,
              compactionConfig: ContextCompactionConfig(
                autoCompactBufferTokens: 120,
              ),
            ),
          },
        ),
      );

      // The fixture leaves 600 input tokens, including a 120-token buffer.
      for (final (total, shouldCompact) in [
        (479, false),
        (480, true),
        (481, true),
        (620, true),
      ]) {
        final result = service.evaluatePlannerBudget(
          modelName: 'test-model',
          fixedPrefixTokens: 200,
          summaryTokens: 140,
          recentTurnsTokens: 90,
          currentTurnTokens: total - 440,
          toolSchemaTokens: 10,
        );

        expect(result.totalInputTokens, total);
        expect(result.effectiveInputBudget, 600);
        expect(result.shouldCompact, shouldCompact, reason: 'total=$total');
        expect(result.autoCompactTriggerTokens, 480);
        expect(result.plannerInputUsageRatio, closeTo(total / 480, 0.0001));
        expect(result.effectiveInputUsageRatio, closeTo(total / 600, 0.0001));
      }
    });

    test('estimates message tokens from mixed ascii and non-ascii text', () {
      final service = SessionTokenBudgetService();
      final question =
          ChatMessage(text: 'How are you?', role: MessageRole.user);
      final reply = ChatMessage(text: '很好，谢谢！', role: MessageRole.assistant);
      final both = service.estimateMessagesTokens([question, reply]);
      for (final message in [question, reply]) {
        final single = service.estimateMessagesTokens([message]);
        expect(single, greaterThan(0));
        expect(both, greaterThan(single));
        final longer = message.copyWith(text: message.text * 5);
        expect(service.estimateMessagesTokens([longer]), greaterThan(single));
      }
    });
  });
}
