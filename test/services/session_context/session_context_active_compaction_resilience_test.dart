import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/session/context_compaction_config.dart';
import 'package:ai_chat/models/session/model_budget_profile.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/llm_local_defaults.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/model_budget_registry.dart';
import 'package:ai_chat/services/prompt/prompt_locale.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../testing/testing.dart';

SessionTokenBudgetService _budgetService({
  required int maxContextTokens,
  int reservedOutputTokens = 50,
  int safetyMarginTokens = 20,
  Map<String, ModelBudgetProfile> overrides = const {},
}) {
  return SessionTokenBudgetService(
    modelBudgetRegistry: ModelBudgetRegistry(
      profiles: const {},
      familyProfiles: const {},
      fallbackProfile: ModelBudgetProfile(
        modelId: 'test-model',
        maxContextTokens: maxContextTokens,
        reservedOutputTokens: reservedOutputTokens,
        reasoningReserveTokens: 0,
        safetyMarginTokens: safetyMarginTokens,
        compactionConfig: const ContextCompactionConfig(
          autoCompactBufferTokens: 0,
          defaultRecentCompletedTurns: 2,
          minRecentCompletedTurns: 1,
        ),
      ),
      runtimeOverrides: overrides,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SessionContextService active compaction & runtime config override', () {
    test(
        'preparePlannerIteration fails gracefully when active-turn summary throws',
        () async {
      final storage = WebChatStorage.inMemory();
      final turns = ChatTurnRepository(storage);
      final events = ChatEventRepository(storage);
      final snapshots = SessionContextSnapshotRepository(storage);
      final groupId = await storage.insertGroup(ChatGroup(title: 'resilience'));
      final turnId = await turns.createTurn(ChatTurn(
        groupId: groupId,
        status: ChatTurnStatus.running,
        userInput: 'Summarize long logs',
      ));

      final service = SessionContextService(
        chatTurnRepository: turns,
        chatEventRepository: events,
        snapshotRepository: snapshots,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _budgetService(maxContextTokens: 300),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async =>
              throw StateError('transient side model timeout'),
        ),
        chatService: ChatService(llm: FakeBaseLLM(modelName: 'test-model')),
      );

      final transcript = [
        ChatEvent(
          id: 1,
          turnId: turnId,
          groupId: groupId,
          sequence: 1,
          eventType: ChatEventType.userMessage,
          role: MessageRole.user,
          content: 'Summarize long logs',
          payloadJson: const {'userMessageKind': 'start'},
        ),
        ChatEvent(
          id: 2,
          turnId: turnId,
          groupId: groupId,
          sequence: 2,
          eventType: ChatEventType.toolResult,
          role: MessageRole.system,
          content: 'Read file',
          payloadJson: {
            'toolName': 'Read',
            'status': 'success',
            'summary': 'Read file',
            'providerCallId': 'call_1',
            'data': {'content': 'log entry ' * 120},
          },
        ),
      ];

      final iteration = await service.preparePlannerIteration(
        groupId: groupId,
        currentTurnId: turnId,
        currentTurnTranscript: transcript,
        config: ChatConfig(systemPrompt: 'System'),
      );

      expect(iteration.compaction, isNull);
      expect(iteration.carriers, isNotEmpty);
    });

    test(
        'active-turn compaction budgets user updates in tokens rather than UTF-16 length',
        () async {
      final storage = WebChatStorage.inMemory();
      final turns = ChatTurnRepository(storage);
      final events = ChatEventRepository(storage);
      final snapshots = SessionContextSnapshotRepository(storage);
      final groupId = await storage.insertGroup(ChatGroup(title: 'tokens'));
      final turnId = await turns.createTurn(ChatTurn(
        groupId: groupId,
        status: ChatTurnStatus.running,
        userInput: 'Draft report',
      ));

      final tokenBudget = _budgetService(
        maxContextTokens: 2400,
        reservedOutputTokens: 100,
        safetyMarginTokens: 20,
      );
      final service = SessionContextService(
        chatTurnRepository: turns,
        chatEventRepository: events,
        snapshotRepository: snapshots,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: tokenBudget,
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => 'Brief summary.',
        ),
        chatService: ChatService(llm: FakeBaseLLM(modelName: 'test-model')),
      );

      // A CJK update has 1 UTF-16 code unit per character but 2 estimated tokens.
      // With 600 CJK chars (length 600 < 1024 cap, but token cost 1201 > 1024 cap),
      // token-based budgeting rejects the oversized CJK update while preserving
      // the newer update that fits.
      const fittingUpdate = '改为周六下午';
      final oversizedCjkUpdate = '补充说明' * 150; // 600 UTF-16 chars, 1200 tokens
      expect(oversizedCjkUpdate.length, 600);
      expect(tokenBudget.estimateTextTokens(oversizedCjkUpdate), 1200);

      final transcript = [
        ChatEvent(
          id: 1,
          turnId: turnId,
          groupId: groupId,
          sequence: 1,
          eventType: ChatEventType.userMessage,
          role: MessageRole.user,
          content: 'Draft report',
          payloadJson: const {'userMessageKind': 'start'},
        ),
        ChatEvent(
          id: 2,
          turnId: turnId,
          groupId: groupId,
          sequence: 2,
          eventType: ChatEventType.toolResult,
          role: MessageRole.system,
          content: 'Large output',
          payloadJson: {
            'toolName': 'Read',
            'status': 'success',
            'summary': 'Large output',
            'providerCallId': 'call_1',
            'data': {'content': 'padding words ' * 300},
          },
        ),
        ChatEvent(
          id: 3,
          turnId: turnId,
          groupId: groupId,
          sequence: 3,
          eventType: ChatEventType.userMessage,
          role: MessageRole.user,
          content: oversizedCjkUpdate,
          payloadJson: const {'userMessageKind': 'followUp'},
        ),
        ChatEvent(
          id: 4,
          turnId: turnId,
          groupId: groupId,
          sequence: 4,
          eventType: ChatEventType.userMessage,
          role: MessageRole.user,
          content: fittingUpdate,
          payloadJson: const {'userMessageKind': 'followUp'},
        ),
      ];

      final plan = await service.planActiveTurnCompaction(
        groupId: groupId,
        currentTurnId: turnId,
        currentTurnTranscript: transcript,
        config: ChatConfig(systemPrompt: '', promptLocale: PromptLocale.english),
        boundaryEventId: 4,
      );

      expect(plan, isNotNull);
      expect(plan!.continuationSummaryText, contains(fittingUpdate));
      expect(plan.continuationSummaryText, isNot(contains(oversizedCjkUpdate)));
      expect(
        tokenBudget.estimateTextTokens(plan.continuationSummaryText),
        lessThan(2280),
      );
    });

    test(
        'buildPlannerContextState honors config.runtimeConfigOverride over global default settings',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = AppSettingsRepository(
        prefs,
        localDefaultsLoader: () async => const LlmLocalDefaults(
          defaultProviderId: 'global',
          defaultModelId: 'global-default-model',
          providers: [
            LlmProviderConfig(
              id: 'global',
              name: 'Global',
              apiKey: 'global-key',
              baseUrl: 'https://global.example/v1',
              models: [
                LlmProviderModel(
                  id: 'global-default-model',
                  name: 'Global Default',
                ),
              ],
            ),
          ],
        ),
      );
      final storage = WebChatStorage.inMemory();
      final turns = ChatTurnRepository(storage);
      final events = ChatEventRepository(storage);
      final snapshots = SessionContextSnapshotRepository(storage);
      final groupId = await storage.insertGroup(ChatGroup(title: 'override'));
      final turnId = await turns.createTurn(ChatTurn(
        groupId: groupId,
        status: ChatTurnStatus.running,
        userInput: 'Check override budget',
      ));

      const overrideProfile = ModelBudgetProfile(
        modelId: 'override-bound-model',
        maxContextTokens: 64000,
        reservedOutputTokens: 4000,
        reasoningReserveTokens: 0,
        safetyMarginTokens: 1000,
      );
      final service = SessionContextService(
        chatTurnRepository: turns,
        chatEventRepository: events,
        snapshotRepository: snapshots,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: _budgetService(
          maxContextTokens: 16000,
          overrides: {'override-bound-model': overrideProfile},
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => 'summary',
        ),
        chatService:
            ChatService(llm: FakeBaseLLM(modelName: 'fallback-chat-model')),
        settingsRepository: settings,
      );

      final state = await service.buildPlannerContextState(
        groupId: groupId,
        currentTurnId: turnId,
        currentTurnTranscript: const [],
        config: ChatConfig(
          systemPrompt: 'System',
          runtimeConfigOverride: const LLMConfig(
            apiKey: 'override-key',
            apiUrl: 'https://override.example/v1/responses',
            model: 'override-bound-model',
            apiStyle: ApiStyle.responses,
          ),
        ),
      );

      expect(state.modelName, 'override-bound-model');
      expect(state.resolvedBudget.policy.maxContextTokens, 64000);
    });
  });
}
