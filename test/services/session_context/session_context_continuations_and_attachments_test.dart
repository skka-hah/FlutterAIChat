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
        'buildPlannerCarriers keeps document text out of the image protocol for mixed input',
        () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_document_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'attachment reminder carrier',
        ),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '',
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
            content: '',
            payloadJson: {
              'attachments': [
                ChatAttachment(
                  localId: 'doc',
                  kind: ChatAttachmentKind.document,
                  source: ChatAttachmentSource.localFile,
                  fileName: 'notes.txt',
                  mimeType: 'text/plain',
                  status: ChatAttachmentStatus.ready,
                  providerFileRefJson: const {'text': 'Text from notes'},
                ).toJson(),
                ChatAttachment.image(
                  localId: 'att-1',
                  fileName: 'demo.png',
                  mimeType: 'image/png',
                  status: ChatAttachmentStatus.ready,
                  providerFileRefJson: const {
                    'data_url': 'data:image/png;base64,AAAA',
                  },
                ).toJson(),
              ],
            },
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
      );

      final systemCarriers = carriers
          .whereType<SyntheticCarrier>()
          .where((c) => c.role == SyntheticRole.system)
          .toList();
      expect(
        systemCarriers.any(
          (carrier) =>
              carrier.content.contains('<system-reminder>') &&
              carrier.content.contains('The user sent 1 image attachment') &&
              carrier.content.contains('Do not say that no image was provided'),
        ),
        isTrue,
      );
      final attachmentUserCarriers = carriers
          .whereType<SyntheticCarrier>()
          .where((c) => c.role == SyntheticRole.user)
          .where((c) => c.attachments.isNotEmpty)
          .toList();
      expect(attachmentUserCarriers, hasLength(1));
      expect(
          attachmentUserCarriers.single.content, contains('Text from notes'));
      expect(attachmentUserCarriers.single.attachments.single.localId, 'att-1');

      await storage.deleteGroup(groupId);
    });

    test(
        'buildPlannerCarriers adds hidden attachment reminder for attachment-only user turn',
        () async {
      final storage = DatabaseHelper(
        databaseName: 'session_context_service_attachment_reminder_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(
          title: 'attachment reminder carrier',
        ),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);

      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '',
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
            content: '',
            payloadJson: {
              'attachments': [
                ChatAttachment.image(
                  localId: 'att-1',
                  fileName: 'demo.png',
                  mimeType: 'image/png',
                  status: ChatAttachmentStatus.ready,
                  providerFileRefJson: const {
                    'data_url': 'data:image/png;base64,AAAA',
                  },
                ).toJson(),
              ],
            },
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
      );

      final systemCarriers = carriers
          .whereType<SyntheticCarrier>()
          .where((c) => c.role == SyntheticRole.system)
          .toList();
      expect(
        systemCarriers.any(
          (carrier) =>
              carrier.content.contains('<system-reminder>') &&
              carrier.content.contains('The user sent 1 image attachment') &&
              carrier.content.contains('Do not say that no image was provided'),
        ),
        isTrue,
      );
      final attachmentUserCarriers = carriers
          .whereType<SyntheticCarrier>()
          .where((c) => c.role == SyntheticRole.user)
          .where((c) => c.attachments.isNotEmpty)
          .toList();
      expect(attachmentUserCarriers, hasLength(1));
      expect(attachmentUserCarriers.single.attachments.single.localId, 'att-1');

      await storage.deleteGroup(groupId);
    });

    test(
        'buildPlannerCarriers keeps assistant snapshot but skips current-turn '
        'assistantPlannerMessage before toolResult continuation', () async {
      final storage = DatabaseHelper(
        databaseName:
            'session_context_service_skip_current_turn_planner_message_test.db',
      );
      final groupId = await storage.insertGroup(
        ChatGroup(title: 'carriers-current-turn-planner-message'),
      );
      final turnRepository = ChatTurnRepository(storage);
      final eventRepository = ChatEventRepository(storage);
      final snapshotRepository = SessionContextSnapshotRepository(storage);
      final currentTurnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '可视化iOS架构',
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
            content: '可视化iOS架构',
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
                    'type': 'text',
                    'text':
                        'I\'ll create an interactive visualization of the iOS architecture. Let me first get the design contract.',
                  },
                  {
                    'type': 'tool_use',
                    'id': 'call_00_Wb4vfroJvsouMPg95VfJ6175',
                    'name': 'create_visualization__guideline',
                    'input': {},
                  },
                ],
              },
            },
          ),
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 3,
            eventType: ChatEventType.assistantPlannerMessage,
            role: MessageRole.assistant,
            content:
                'I\'ll create an interactive visualization of the iOS architecture. Let me first get the design contract.',
          ),
          ChatEvent(
            turnId: currentTurnId,
            groupId: groupId,
            sequence: 4,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content:
                'create_visualization__guideline returned structured result',
            payloadJson: const {
              'toolName': 'create_visualization__guideline',
              'status': 'success',
              'summary':
                  'create_visualization__guideline returned structured result',
              'providerCallId': 'call_00_Wb4vfroJvsouMPg95VfJ6175',
              'data': {
                'usage': 'Use the host theme.',
                'host_markup_contract': '<div id="artifact-root"></div>',
                'layout_constraints': ['Leave vertical swipes to chat.'],
                'rendering_rules': ['Work offline.'],
              },
            },
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
      );

      expect(carriers.whereType<RawAssistantCarrier>(), hasLength(1));
      final syntheticUsers = carriers
          .whereType<SyntheticCarrier>()
          .where((carrier) => carrier.role == SyntheticRole.user)
          .toList();
      expect(
        syntheticUsers.any((carrier) => carrier.content == '可视化iOS架构'),
        isTrue,
      );
      expect(
        syntheticUsers.any(
          (carrier) =>
              carrier.content ==
              'I\'ll create an interactive visualization of the iOS architecture. Let me first get the design contract.',
        ),
        isFalse,
      );

      final toolResults = carriers
          .whereType<SyntheticCarrier>()
          .where((carrier) => carrier.role == SyntheticRole.toolResult)
          .toList();
      expect(toolResults, hasLength(1));
      expect(
        toolResults.single.toolCallId,
        'call_00_Wb4vfroJvsouMPg95VfJ6175',
      );
      final content = toolResults.single.content;
      expect(content, contains('Use the host theme.'));
      expect(content, contains('artifact-root'));
      expect(content, contains('Leave vertical swipes to chat.'));
      expect(content, contains('Work offline.'));
      expect(content, isNot(contains('returned structured result')));

      await storage.deleteGroup(groupId);
    });

    test(
        'buildPlannerCarriers keeps interrupted partial assistant snapshot and reminder together',
        () async {
      final storage = DatabaseHelper(
        databaseName:
            'session_context_service_interrupted_partial_context_test.db',
      );
      final groupId = await storage.insertGroup(ChatGroup(title: 'partial'));
      final turnId = await storage.insertTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.cancelled,
          userInput: '继续刚才的回答',
          providerStyle: ChatTurnProviderStyle.openaiResponses,
        ),
      );
      final service = SessionContextService(
        chatTurnRepository: ChatTurnRepository(storage),
        chatEventRepository: ChatEventRepository(storage),
        snapshotRepository: SessionContextSnapshotRepository(storage),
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
        currentTurnId: turnId,
        currentTurnTranscript: [
          ChatEvent(
            turnId: turnId,
            groupId: groupId,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '继续刚才的回答',
            payloadJson: const {'userMessageKind': 'start'},
          ),
          ChatEvent(
            turnId: turnId,
            groupId: groupId,
            sequence: 2,
            eventType: ChatEventType.assistantTurnSnapshot,
            role: MessageRole.assistant,
            payloadJson: const {
              'apiStyle': 'openaiResponses',
              'rawAssistantMessage': {
                'interruptedPartialRecovery': true,
                'output': [
                  {
                    'type': 'message',
                    'role': 'assistant',
                    'content': [
                      {
                        'type': 'output_text',
                        'text': '这是半截回答',
                        'annotations': [],
                      },
                    ],
                  },
                ],
              },
            },
          ),
          ChatEvent(
            turnId: turnId,
            groupId: groupId,
            sequence: 3,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content:
                'The previous response was interrupted before it completed.',
            payloadJson: const {'userMessageKind': 'systemReminder'},
          ),
        ],
        config: ChatConfig(systemPrompt: ''),
      );

      final userCarriers = carriers
          .whereType<SyntheticCarrier>()
          .where((carrier) => carrier.role == SyntheticRole.user)
          .toList(growable: false);
      expect(
        userCarriers.any((carrier) => carrier.content == '继续刚才的回答'),
        isTrue,
      );
      expect(carriers.whereType<RawAssistantCarrier>(), hasLength(1));
      expect(
        carriers.whereType<RawAssistantCarrier>().single.rawJson['output'],
        isNotEmpty,
      );
      expect(
        userCarriers.any(
          (carrier) =>
              carrier.content ==
              'The previous response was interrupted before it completed.',
        ),
        isTrue,
      );

      await storage.deleteGroup(groupId);
    });
  });
}
