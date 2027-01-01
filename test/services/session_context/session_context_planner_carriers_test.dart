import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'session_context_test_support.dart';

void main() {
  setUpAll(initSessionContextTestDatabase);

  group('SessionContextService', () {
    test(
        'buildPlannerCarriers projects assistantTurnSnapshot to RawAssistantCarrier '
        'and userInteractionResult to toolResult', () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_service_carriers_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'carriers',
        ),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      final pastTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.completed,
          userInput: 'q',
        ),
      );
      await eventRepository.appendUserMessage(
        turnId: pastTurnId,
        groupId: groupId,
        content: 'q',
      );
      await eventRepository.appendAssistantTurnSnapshot(
        turnId: pastTurnId,
        groupId: groupId,
        apiStyle: ChatTurnProviderStyle.openaiChatCompletions,
        rawAssistantMessageJson: const {
          'role': 'assistant',
          'content': 'past response',
          'reasoning_content': 'past reasoning',
        },
      );

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '继续',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: createTestTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: FakeBaseLLM()),
      );

      final carriers = await service.buildPlannerCarriers(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '继续',
          ),
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 2,
            eventType: ChatEventType.userInteractionResult,
            role: MessageRole.system,
            content: 'Android',
            payloadJson: const {'providerCallId': 'call_ask_1'},
          ),
        ],
        config: ChatConfig(systemPrompt: '你是助手'),
      );

      final rawCarriers = carriers.whereType<RawAssistantCarrier>().toList();
      expect(rawCarriers, hasLength(1));
      expect(rawCarriers.single.rawJson['content'], 'past response');
      expect(rawCarriers.single.rawJson['reasoning_content'], 'past reasoning');

      final toolResults = carriers
          .whereType<SyntheticCarrier>()
          .where((c) => c.role == SyntheticRole.toolResult)
          .toList();
      expect(toolResults, hasLength(1));
      expect(toolResults.single.toolCallId, 'call_ask_1');
      expect(toolResults.single.content, 'Android');

      await storage.deleteGroup(groupId);
    });

    test(
        'buildPlannerCarriers projects structured web search payload into tool result carrier',
        () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_service_web_search_carrier_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'web search carrier',
        ),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '搜索 Claude 最新新闻',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: createTestTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: FakeBaseLLM()),
      );

      final carriers = await service.buildPlannerCarriers(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '搜索 Claude 最新新闻',
          ),
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 2,
            eventType: ChatEventType.assistantTurnSnapshot,
            role: MessageRole.assistant,
            payloadJson: const {
              'apiStyle': 'anthropicMessages',
              'rawAssistantMessage': {
                'role': 'assistant',
                'content': [
                  {
                    'type': 'tool_use',
                    'id': 'call_web_1',
                    'name': 'web_search',
                    'input': {'query': 'Claude latest news 2026'},
                  },
                ],
              },
            },
          ),
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 3,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '已执行联网搜索',
            payloadJson: const {
              'toolName': 'web_search',
              'status': 'success',
              'summary': '已执行联网搜索',
              'providerCallId': 'call_web_1',
              'data': {
                'query': 'Claude latest news 2026',
                'results': [
                  {
                    'title': 'Claude Updates by Anthropic',
                    'url': 'https://example.com/claude-updates',
                    'snippet': 'Claude shipped new enterprise features.',
                  },
                ],
              },
            },
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
      );

      final toolResults = carriers
          .whereType<SyntheticCarrier>()
          .where((c) => c.role == SyntheticRole.toolResult)
          .toList();
      expect(toolResults, hasLength(1));
      expect(toolResults.single.toolCallId, 'call_web_1');
      expect(toolResults.single.content, contains('web_search query'));
      expect(toolResults.single.content, contains('Claude latest news 2026'));
      expect(
        toolResults.single.content,
        contains('https://example.com/claude-updates'),
      );
      expect(
        toolResults.single.content,
        contains('Claude shipped new enterprise features.'),
      );
      expect(toolResults.single.content, isNot(equals('已执行联网搜索')));

      await storage.deleteGroup(groupId);
    });

    test(
        'buildPlannerCarriers keeps current-turn chat-completions tool snapshot paired with tool result carrier',
        () async {
      final storage = DatabaseHelper(
        databaseName:
            'session_context_service_chat_completions_pairing_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'chat completions pairing',
        ),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '继续',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: createTestTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: FakeBaseLLM()),
      );

      final carriers = await service.buildPlannerCarriers(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '继续',
          ),
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 2,
            eventType: ChatEventType.assistantTurnSnapshot,
            role: MessageRole.assistant,
            payloadJson: const {
              'apiStyle': 'openaiChatCompletions',
              'rawAssistantMessage': {
                'role': 'assistant',
                'content': '',
                'tool_calls': [
                  {
                    'id': 'call_ask_1',
                    'type': 'function',
                    'function': {
                      'name': 'ask_user_question',
                      'arguments':
                          '{"questions":[{"id":"platform","question":"平台?"}]}',
                    },
                  },
                ],
              },
            },
          ),
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 3,
            eventType: ChatEventType.userInteractionResult,
            role: MessageRole.system,
            content: 'User answered AskUserQuestion:\n- 平台: Android',
            payloadJson: const {'providerCallId': 'call_ask_1'},
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
      );

      final rawCarriers = carriers.whereType<RawAssistantCarrier>().toList();
      expect(rawCarriers, hasLength(1));
      expect(rawCarriers.single.apiStyle,
          ChatTurnProviderStyle.openaiChatCompletions);
      expect(
        (rawCarriers.single.rawJson['tool_calls'] as List).single['id'],
        'call_ask_1',
      );

      final toolResults = carriers
          .whereType<SyntheticCarrier>()
          .where((c) => c.role == SyntheticRole.toolResult)
          .toList();
      expect(toolResults, hasLength(1));
      expect(toolResults.single.toolCallId, 'call_ask_1');
      expect(toolResults.single.content, contains('平台: Android'));

      await storage.deleteGroup(groupId);
    });

    test(
        'buildPlannerCarriers does not use UI summary when tool payload is empty',
        () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_service_empty_tool_result_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'empty tool result carrier',
        ),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '搜索 Claude 最新新闻',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: createTestTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: FakeBaseLLM()),
      );

      final carriers = await service.buildPlannerCarriers(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '搜索 Claude 最新新闻',
          ),
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 2,
            eventType: ChatEventType.assistantTurnSnapshot,
            role: MessageRole.assistant,
            payloadJson: const {
              'apiStyle': 'anthropicMessages',
              'rawAssistantMessage': {
                'role': 'assistant',
                'content': [
                  {
                    'type': 'tool_use',
                    'id': 'call_web_empty',
                    'name': 'web_search',
                    'input': {'query': 'Claude latest news 2026'},
                  },
                ],
              },
            },
          ),
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 3,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '已执行联网搜索',
            payloadJson: const {
              'toolName': 'web_search',
              'status': 'success',
              'summary': '已执行联网搜索',
              'providerCallId': 'call_web_empty',
              'data': {},
            },
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
      );

      final toolResult = carriers
          .whereType<SyntheticCarrier>()
          .singleWhere((c) => c.role == SyntheticRole.toolResult);
      expect(toolResult.toolCallId, 'call_web_empty');
      expect(toolResult.content, isNot(equals('已执行联网搜索')));
      expect(toolResult.content, 'web_search completed with empty result.');

      await storage.deleteGroup(groupId);
    });

    test(
        'buildPlannerCarriers skips UI-only events (textDelta / reasoningDelta / '
        'assistantPlannerMessage) when no snapshot is present', () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_service_carriers_no_snapshot_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'carriers-noraw',
        ),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      final pastTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.completed,
          userInput: 'q',
        ),
      );
      await eventRepository.appendUserMessage(
        turnId: pastTurnId,
        groupId: groupId,
        content: 'q',
      );
      // No assistantTurnSnapshot — only fragmented UI events.
      await eventRepository.appendAssistantPlannerMessage(
        turnId: pastTurnId,
        groupId: groupId,
        content: 'fragment only',
      );

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '继续',
        ),
      );

      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: createTestTokenBudgetService(
          maxContextTokens: 10000,
          reservedOutputTokens: 1000,
          safetyMarginTokens: 500,
        ),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: FakeBaseLLM()),
      );

      final carriers = await service.buildPlannerCarriers(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: const [],
        config: ChatConfig(systemPrompt: 'sys'),
      );

      // No RawAssistantCarrier for that past turn (no snapshot was written).
      expect(carriers.whereType<RawAssistantCarrier>(), isEmpty);
      // But the user message still surfaces as a Synthetic user carrier.
      final userMessages = carriers
          .whereType<SyntheticCarrier>()
          .where((c) => c.role == SyntheticRole.user)
          .toList();
      expect(userMessages.any((c) => c.content == 'q'), isTrue);

      await storage.deleteGroup(groupId);
    });

    test(
        'buildPlannerCarriers replays validated toolResult multimodalAttachments and counts image tokens in budget state',
        () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_multimodal_tool_result_carrier_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(title: 'multimodal tool result'),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: 'Read the screenshot',
        ),
      );

      final tokenBudget = createTestTokenBudgetService(
        maxContextTokens: 10000,
        reservedOutputTokens: 1000,
        safetyMarginTokens: 500,
      );
      final service = SessionContextService(
        chatTurnRepository: turnRepository,
        chatEventRepository: eventRepository,
        snapshotRepository: snapshotRepository,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: tokenBudget,
        summaryService: SessionSummaryService(
          summaryGenerator: (_) async => throw UnimplementedError(),
        ),
        chatService: ChatService(llm: FakeBaseLLM()),
      );

      final validAttachment = ChatAttachment.image(
        localId: 'read-img-1',
        fileName: 'chart.png',
        mimeType: 'image/png',
        status: ChatAttachmentStatus.ready,
        localPath: '/workspaces/.default/chart.png',
        providerFileRefJson: const {'width': 1024, 'height': 1024},
      ).toJson();
      final unreadyAttachment = ChatAttachment.image(
        localId: 'read-img-unready',
        fileName: 'pending.png',
        mimeType: 'image/png',
        status: ChatAttachmentStatus.preparing,
        localPath: '/workspaces/.default/pending.png',
      ).toJson();
      final docAttachment = ChatAttachment(
        localId: 'doc-1',
        kind: ChatAttachmentKind.document,
        source: ChatAttachmentSource.localFile,
        fileName: 'notes.txt',
        mimeType: 'text/plain',
        status: ChatAttachmentStatus.ready,
        localPath: '/workspaces/.default/notes.txt',
      ).toJson();

      final transcript = [
        ChatEvent(
          turnId: currentTurnId,
          groupId: groupId,
          sequence: 1,
          eventType: ChatEventType.userMessage,
          role: MessageRole.user,
          content: 'Read the screenshot',
        ),
        ChatEvent(
          turnId: currentTurnId,
          groupId: groupId,
          sequence: 2,
          eventType: ChatEventType.toolResult,
          role: MessageRole.system,
          content: '已读取图片',
          payloadJson: {
            'toolName': 'Read',
            'status': 'success',
            'summary': '已读取图片',
            'providerCallId': 'call_read_img',
            'data': {
              'filePath': '/workspaces/.default/chart.png',
              'mimeType': 'image/png',
              'byteSize': 2048,
              'width': 1024,
              'height': 1024,
              'multimodalAttachments': [
                validAttachment,
                unreadyAttachment,
                docAttachment,
              ],
            },
          },
        ),
      ];

      final carriers = await service.buildPlannerCarriers(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: transcript,
        config: ChatConfig(systemPrompt: ''),
      );

      final toolCarrier = carriers
          .whereType<SyntheticCarrier>()
          .singleWhere((c) => c.role == SyntheticRole.toolResult);
      expect(toolCarrier.toolCallId, 'call_read_img');
      expect(toolCarrier.content, contains('Read path: /workspaces/.default/chart.png'));
      expect(toolCarrier.content, contains('dimensions: 1024x1024'));
      expect(toolCarrier.attachments, hasLength(1));
      expect(toolCarrier.attachments.single.localId, 'read-img-1');
      // 1024x1024 image alone contributes 765 tokens.
      expect(toolCarrier.estimatedTokens, greaterThanOrEqualTo(765));

      final state = await service.buildPlannerContextState(
        groupId: groupId,
        currentTurnId: currentTurnId,
        currentTurnTranscript: transcript,
        config: ChatConfig(systemPrompt: ''),
      );
      expect(state.budgetEvaluation.currentTurnTokens, greaterThanOrEqualTo(765));

      await storage.deleteGroup(groupId);
    });
  });
}
