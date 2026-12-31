import 'package:ai_chat/models/chat/assistant_turn_block.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/models/llm/api_protocol_resolver.dart';
import 'package:ai_chat/models/llm/llm_provider_config.dart';
import 'package:ai_chat/models/llm/llm_provider_model.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/session/session_runtime_config.dart';
import 'package:ai_chat/models/session/turn_model_binding.dart';
import 'package:ai_chat/models/skill/skill_catalog_entry.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/services/chat_timeline_projection_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/pending_interaction_fixture.dart';
import 'chat_send_coordinator_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DefaultChatSendCoordinator', () {
    setUpAll(initSendCoordinatorTestDatabase);

    test('user prompt stays separate from base rules in the turn config',
        () async {
      final database = createTestDatabaseHelper('tool_workflow_config');
      final groupId = await database.insertGroup(ChatGroup(title: 'group'));
      final harness =
          FakeTurnHarness(databaseHelper: database, events: const []);
      final container = await createSendCoordinatorContainer(
        databaseHelper: database,
        harness: harness,
      );
      addTearDown(container.dispose);
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');
      final controller = container.read(chatControllerProvider);
      const prompt = '请在回答中使用公制单位';
      await controller.setSystemPrompt(prompt);
      await controller.sendMessage('估计一下这段路有多远');

      final config = harness.recordedConfigs.single;
      expect(config.systemPrompt, isNot(contains(prompt)));
      expect(config.userSystemPrompt, prompt);
    });

    test('passes current session runtime override into turn config', () async {
      final databaseHelper = createTestDatabaseHelper('tool_workflow_config');
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: const [],
      );
      final settingsRepository = await createSendCoordinatorSettingsRepository(
        defaultProviderId: 'global-provider',
        defaultModelId: 'global-model',
        providers: [
          const LlmProviderConfig(
            id: 'global-provider',
            name: 'Global',
            apiKey: 'global-key',
            baseUrl: 'https://global.example/v1/chat/completions',
            apiStyle: ApiStyle.chatCompletions,
            models: [
              LlmProviderModel(
                id: 'global-model',
                name: 'global-model',
              ),
            ],
          ),
          const LlmProviderConfig(
            id: 'session-provider',
            name: 'Session',
            apiKey: 'session-key',
            baseUrl: 'https://session.example/v1/chat/completions',
            apiStyle: ApiStyle.chatCompletions,
            models: [
              LlmProviderModel(
                id: 'session-model',
                name: 'session-model',
              ),
            ],
          ),
        ],
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
        settingsRepository: settingsRepository,
      );
      addTearDown(container.dispose);

      final groupId =
          await databaseHelper.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');
      container.read(currentSessionRuntimeConfigProvider.notifier).state =
          SessionRuntimeConfig(
        groupId: groupId,
        providerId: 'session-provider',
        modelId: 'session-model',
        providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
        sideModelId: 'removed-side-model',
      );

      await container.read(chatSendCoordinatorProvider).sendMessage(
            '使用当前会话模型',
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );

      expect(harness.recordedConfigs, hasLength(1));
      final runtimeOverride =
          harness.recordedConfigs.single.runtimeConfigOverride;
      expect(runtimeOverride, isNotNull);
      expect(runtimeOverride?.apiKey, 'session-key');
      expect(runtimeOverride?.apiUrl,
          'https://session.example/v1/chat/completions');
      expect(runtimeOverride?.model, 'session-model');
      expect(runtimeOverride?.apiStyle, ApiStyle.chatCompletions);
      expect(harness.recordedConfigs.single.sideModelUnavailable, isTrue);
      expect(harness.recordedConfigs.single.sideRuntimeConfigOverride, isNull);
    });

    test('persists current session provider style onto created turn', () async {
      final databaseHelper = createTestDatabaseHelper('tool_workflow_config');
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: const [],
      );
      final settingsRepository = await createSendCoordinatorSettingsRepository(
        defaultProviderId: 'responses-provider',
        defaultModelId: 'responses-model',
        providers: [
          const LlmProviderConfig(
            id: 'responses-provider',
            name: 'Responses',
            apiKey: 'responses-key',
            baseUrl: 'https://responses.example/v1/responses',
            apiStyle: ApiStyle.responses,
            models: [
              LlmProviderModel(
                id: 'responses-model',
                name: 'responses-model',
              ),
            ],
          ),
        ],
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
        settingsRepository: settingsRepository,
      );
      addTearDown(container.dispose);

      final groupId =
          await databaseHelper.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');
      container.read(currentSessionRuntimeConfigProvider.notifier).state =
          SessionRuntimeConfig(
        groupId: groupId,
        providerId: 'responses-provider',
        modelId: 'responses-model',
        providerStyle: ChatTurnProviderStyle.openaiResponses,
      );

      await container.read(chatSendCoordinatorProvider).sendMessage(
            '继续当前响应风格',
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );

      expect(harness.recordedTurns, hasLength(1));
      expect(
        harness.recordedTurns.single.providerStyle,
        ChatTurnProviderStyle.openaiResponses,
      );
      expect(harness.recordedTurns.single.modelName, 'responses-model');
    });

    test(
        'explicit slash skill injects reminder before real user message in transcript',
        () async {
      final databaseHelper = createTestDatabaseHelper('tool_workflow_config');
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '已按 verify workflow 继续处理。',
          ),
        ],
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
        skillRuntimeService: CatalogSkillRuntimeService(
          availableCatalog: const [
            SkillCatalogEntry(
              id: 'verify',
              name: 'verify',
              description: 'Run project verification after code changes.',
              qualifiedPath: '/skills/installed/verify',
              isEnabled: true,
            ),
          ],
          skillByLookup: const {
            'verify': SkillFixture(
              id: 'verify',
              name: 'verify',
              description: 'Run project verification after code changes.',
              bodyText:
                  'After code changes, run tests before claiming success.',
              skillRootPath: '/skills/installed/verify',
              entryFilePath: '/skills/installed/verify/SKILL.md',
            ),
          },
        ),
      );
      addTearDown(container.dispose);

      final groupId =
          await databaseHelper.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');

      await container.read(chatSendCoordinatorProvider).sendMessage(
            '/verify\n请检查这次改动\n也检查有关测试',
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );
      await pumpEventQueue();

      const request = '请检查这次改动\n也检查有关测试';
      expect(harness.recordedTurns.single.userInput, request);
      final runtimeContext = harness.recordedTurns.single
          .providerStateJson?['runtime_context'] as Map<String, dynamic>?;
      final seed =
          (runtimeContext?['seeded_user_messages'] as List).single as Map;
      expect(seed['skillActivation'], containsPair('skillId', 'verify'));
      expect(seed['text'], request);

      final userMessages = container
          .read(messagesProvider)
          .where((message) => message.role == MessageRole.user)
          .toList(growable: false);
      expect(userMessages, hasLength(1));
      expect(userMessages.single.text, request);
    });

    test('a pending confirmation checks and uses the original model binding',
        () async {
      final storage = createTestDatabaseHelper('tool_workflow_config');
      final harness = FakeTurnHarness(
        databaseHelper: storage,
        events: const [],
        resumeAfterConfirmationFinalStatus: ChatTurnStatus.completed,
      );
      final settings = await createSendCoordinatorSettingsRepository(
        defaultProviderId: boundTestProvider.id,
        defaultModelId: 'original',
        providers: [boundTestProvider],
      );
      final container = await createSendCoordinatorContainer(
          databaseHelper: storage,
          harness: harness,
          settingsRepository: settings);
      addTearDown(container.dispose);
      final id = await storage.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: id, title: 'group');
      final selection =
          container.read(currentSessionRuntimeConfigProvider.notifier);
      selection.state = boundTestRuntime(id);
      final coordinator = container.read(chatSendCoordinatorProvider);
      await coordinator.sendMessage(
        '提醒我开会',
        scheduleAutoSummary: () {},
        cancelActiveStream: () {},
      );
      final turn = harness.recordedTurns.single;
      final ledger = ChatTurnRepository(storage);
      await ledger.markAwaitingToolConfirmation(turn.id!);
      final message = ChatMessage(
        text: '请确认执行工具：创建提醒',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.actionConfirmation,
        payloadJson: {
          'toolName': 'create_reminder',
          'arguments': {'title': '开会'},
          'status': 'awaitingConfirmation',
          'summary': '请确认执行工具：创建提醒',
          'requiresConfirmation': true,
          'agentTurnId': turn.id,
        },
      );
      message.id = await insertPendingCard(storage, message, id);
      selection.state = boundTestRuntime(id).copyWith(
        modelId: 'replacement',
        reasoningEffort: 'low',
      );
      await settings.saveProvider(
        LlmProviderConfig(
          id: boundTestProvider.id,
          name: boundTestProvider.name,
          apiKey: boundTestProvider.apiKey,
          baseUrl: 'https://changed.example/v1/responses',
          apiStyle: boundTestProvider.apiStyle,
          models: boundTestProvider.models,
        ),
      );
      await expectLater(
        coordinator.confirmToolInvocation(message, trustTool: true),
        throwsA(isA<PendingTurnModelUnavailable>()),
      );
      expect(harness.resumeAfterConfirmationInvocations, isEmpty);
      expect((await ledger.getTurn(turn.id!))?.status,
          ChatTurnStatus.awaitingToolConfirmation);
      expect(container.read(chatSendStateProvider).phase,
          ChatSendPhase.awaitingConfirmation);

      await settings.saveProvider(boundTestProvider);
      await coordinator.confirmToolInvocation(message);

      expect(harness.resumeAfterConfirmationInvocations, hasLength(1));
      expect(harness.resumeConfigs.single.runtimeConfigOverride?.model,
          'original');
      expect(
        harness
            .resumeConfigs.single.runtimeConfigOverride?.sessionReasoningEffort,
        'high',
      );
      expect(selection.state?.modelId, 'replacement');
      expect(turn.providerStateJson.toString(), isNot(contains('key-secret')));
    });

    test('final answer stays after tool-use blocks in the projected timeline',
        () async {
      final databaseHelper = createTestDatabaseHelper('tool_workflow_config');
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.assistantReasoningDelta,
            role: MessageRole.assistant,
            content: '先分析是否需要外部信息。',
            payloadJson: const {'scope': 'general'},
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.toolExecutionStarted,
            role: MessageRole.assistant,
            content: '正在执行工具',
            payloadJson: const {
              'toolName': 'web_search',
              'arguments': {'query': 'FlutterAIChat'},
              'status': 'running',
              'summary': '正在执行工具',
              'requiresConfirmation': false,
              'stepId': 1,
            },
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '已获得搜索结果',
            payloadJson: const {
              'toolName': 'web_search',
              'status': 'success',
              'summary': '已获得搜索结果',
              'data': {'items': []},
              'stepId': 1,
            },
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 4,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '这是最终回答。',
          ),
        ],
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId =
          await databaseHelper.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');

      await container.read(chatSendCoordinatorProvider).sendMessage(
            '帮我查一下',
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );
      await pumpEventQueue();

      final projection = ChatTimelineProjectionService().build(
        groupId: groupId,
        messages: container.read(messagesProvider),
      );
      final finalResponseIndex = projection.assistantBlocks.indexWhere(
        (block) =>
            block.type == AssistantTurnBlockType.finalResponse &&
            block.text == '这是最终回答。',
      );
      final toolResultIndex = projection.assistantBlocks.indexWhere(
        (block) => block.type == AssistantTurnBlockType.toolResultSummary,
      );

      expect(finalResponseIndex, greaterThan(toolResultIndex));
      expect(
        container
            .read(messagesProvider)
            .where((message) => message.role == MessageRole.assistant)
            .where((message) =>
                message.contentType == MessageContentType.plainText),
        hasLength(1),
      );
    });

    test(
        'confirmToolInvocation resumes pending confirmation and settles the turn',
        () async {
      final databaseHelper = createTestDatabaseHelper('tool_workflow_config');
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: const [],
        resumeAfterConfirmationEvents: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.toolExecutionStarted,
            role: MessageRole.system,
            content: '正在执行工具：创建提醒',
            payloadJson: {
              'toolName': 'create_reminder',
              'arguments': {'title': '开会'},
              'status': 'running',
              'summary': '正在执行工具：创建提醒',
              'requiresConfirmation': false,
            },
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '已创建提醒：开会',
            payloadJson: {
              'toolName': 'create_reminder',
              'status': 'success',
              'summary': '已创建提醒：开会',
            },
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '提醒已经安排好了。',
          ),
        ],
        resumeAfterConfirmationFinalStatus: ChatTurnStatus.completed,
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId =
          await databaseHelper.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');
      final turnId = await ChatTurnRepository(databaseHelper).createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.awaitingToolConfirmation,
          userInput: '提醒我开会',
        ),
      );

      final confirmationMessage = ChatMessage(
        text: '请确认执行工具：创建提醒',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.actionConfirmation,
        payloadJson: {
          'toolName': 'create_reminder',
          'arguments': {'title': '开会'},
          'status': 'awaitingConfirmation',
          'summary': '请确认执行工具：创建提醒',
          'requiresConfirmation': true,
          'agentTurnId': turnId,
          traceTurnIdPayloadKey: 'trace-confirm-1',
        },
      );
      final messageId =
          await insertPendingCard(databaseHelper, confirmationMessage, groupId);
      confirmationMessage.id = messageId;
      container
          .read(selectedMessagesNotifierProvider)
          .addMessage(confirmationMessage);

      await container.read(chatSendCoordinatorProvider).confirmToolInvocation(
            confirmationMessage,
          );
      await pumpEventQueue();

      expect(harness.resumeAfterConfirmationInvocations, hasLength(1));
      final resumedMessage = container
          .read(messagesProvider)
          .firstWhere((message) => message.id == messageId);
      expect(resumedMessage.text, '正在执行工具：创建提醒');
      expect(resumedMessage.contentType, MessageContentType.toolInvocation);
      expect(resumedMessage.payloadJson?['status'], 'running');

      final finalAnswer = container.read(messagesProvider).lastWhere(
            (message) =>
                message.role == MessageRole.assistant &&
                message.contentType == MessageContentType.plainText,
          );
      expect(finalAnswer.text, '提醒已经安排好了。');
      expect(container.read(chatSendStateProvider).phase, ChatSendPhase.idle);
      expect(container.read(chatSendStateProvider).isGenerating, isFalse);
      expect(
        (await ChatTurnRepository(databaseHelper).getTurn(turnId))!.status,
        ChatTurnStatus.completed,
      );
    });

    test(
        'submitQuestionAnswers replaces prompt with result and completes resumed turn',
        () async {
      final databaseHelper = createTestDatabaseHelper('tool_workflow_config');
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: const [],
        resumeAfterQuestionAnsweredEvents: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.userInteractionResult,
            role: MessageRole.system,
            content: 'User answered AskUserQuestion:\n- Storage: SQLite',
            payloadJson: {
              'answersByQuestionId': {'storage_layer': 'SQLite'},
              'providerCallId': 'ask_call_1',
            },
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '建议采用 SQLite 方案。',
          ),
        ],
        resumeAfterQuestionAnsweredFinalStatus: ChatTurnStatus.completed,
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId =
          await databaseHelper.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');
      final turnId = await ChatTurnRepository(databaseHelper).createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.awaitingUserInteraction,
          userInput: '帮我确定存储方案',
        ),
      );

      final promptPayload = {
        'questions': const [
          {
            'id': 'storage_layer',
            'header': 'Storage',
            'question': 'Which storage layer should we use?',
            'multiSelect': false,
            'options': [
              {
                'label': 'SQLite',
                'description': 'Local relational store',
              },
            ],
          },
        ],
        'agentTurnId': turnId,
        'stepId': 9,
        'providerCallId': 'ask_call_1',
        traceTurnIdPayloadKey: 'trace-ask-1',
      };
      final promptMessage = ChatMessage(
        text: '请先回答几个问题',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.askUserQuestionPrompt,
        payloadJson: promptPayload,
      );
      final promptMessageId =
          await insertPendingCard(databaseHelper, promptMessage, groupId);
      promptMessage.id = promptMessageId;
      container
          .read(selectedMessagesNotifierProvider)
          .addMessage(promptMessage);

      await container.read(chatSendCoordinatorProvider).submitQuestionAnswers(
            promptMessage,
            response: AskUserQuestionResponse.fromJson(const {
              'answersByQuestionId': {
                'storage_layer': 'SQLite',
              },
              'selectedOptionLabelsByQuestionId': {
                'storage_layer': ['SQLite'],
              },
              'freeTextAnswersByQuestionId': {},
            }),
          );
      await pumpEventQueue();

      expect(harness.resumeAfterQuestionAnsweredRequests, hasLength(1));
      final resultMessage = container
          .read(messagesProvider)
          .firstWhere((message) => message.id == promptMessageId);
      expect(
        resultMessage.contentType,
        MessageContentType.askUserQuestionResult,
      );
      expect(
        resultMessage.text,
        'User answered AskUserQuestion:\n- Storage: SQLite',
      );
      expect(resultMessage.payloadJson?['status'], 'submitted');
      expect(
        resultMessage.payloadJson?['submittedAnswers'],
        isA<Map<String, dynamic>>(),
      );

      final finalAnswer = container.read(messagesProvider).lastWhere(
            (message) =>
                message.role == MessageRole.assistant &&
                message.contentType == MessageContentType.plainText,
          );
      expect(finalAnswer.text, '建议采用 SQLite 方案。');
      expect(container.read(chatSendStateProvider).phase, ChatSendPhase.idle);
      expect(container.read(chatSendStateProvider).isGenerating, isFalse);
      expect(
        (await ChatTurnRepository(databaseHelper).getTurn(turnId))!.status,
        ChatTurnStatus.completed,
      );
    });
  });
}
