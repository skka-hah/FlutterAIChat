import 'dart:async';

import 'package:ai_chat/models/chat/assistant_turn_block.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/services/chat_timeline_projection_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_send_coordinator_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DefaultChatSendCoordinator', () {
    setUpAll(initSendCoordinatorTestDatabase);

    test(
        'preview-driven streaming response avoids persisted generating assistant message',
        () async {
      final databaseHelper = createTestDatabaseHelper('streaming_reasoning');
      final afterEventsGate = Completer<void>();
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.assistantTextDelta,
            role: MessageRole.assistant,
            content: '你好，',
          ),
        ],
        afterEventsGate: afterEventsGate,
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId = await databaseHelper.insertGroup(
        ChatGroup(
          title: 'group',
        ),
      );
      container.read(currentGroupProvider.notifier).state = ChatGroup(
        id: groupId,
        title: 'group',
      );

      final previewNotifier =
          container.read(selectedRuntimeStreamingPreviewNotifierProvider);
      previewNotifier.publish(
        const StreamingMessageStartEvent(messageId: 'preview_1'),
      );
      previewNotifier.publish(
        const StreamingContentBlockStartEvent(
          messageId: 'preview_1',
          contentBlockId: 'preview_1:text',
          blockType: StreamingContentBlockType.text,
        ),
      );
      previewNotifier.publish(
        const StreamingContentBlockDeltaEvent(
          messageId: 'preview_1',
          contentBlockId: 'preview_1:text',
          deltaType: StreamingContentDeltaType.text,
          value: '你好，',
        ),
      );
      await waitForPreviewText(
        container,
        messageId: 'preview_1',
        text: '你好，',
      );

      final sendFuture =
          container.read(chatSendCoordinatorProvider).sendMessage(
                '打一声招呼',
                scheduleAutoSummary: () {},
                cancelActiveStream: container
                    .read(chatControllerProvider)
                    .cancelStreamSubscription,
              );

      await waitForSendPhase(container, ChatSendPhase.streamingResponse);
      await pumpEventQueue();

      expect(
        container
            .read(messagesProvider)
            .where((message) => message.role == MessageRole.assistant),
        isEmpty,
      );
      expect(container.read(runtimeAssistantDraftProvider), isNull);

      afterEventsGate.complete();
      await sendFuture.timeout(const Duration(seconds: 1));
    });

    test('a completed reply persists all reasoning deltas across reload',
        () async {
      final database = createTestDatabaseHelper('streaming_reasoning');
      final groupId = await database.insertGroup(ChatGroup(title: 'group'));
      final container = await createSendCoordinatorContainer(
        databaseHelper: database,
        harness: FakeTurnHarness(
          databaseHelper: database,
          events: [
            for (final (index, part) in ['第一段', '第二段', '结论'].indexed)
              ChatEvent(
                turnId: 1,
                groupId: groupId,
                sequence: index + 1,
                eventType: index < 2
                    ? ChatEventType.assistantReasoningDelta
                    : ChatEventType.finalAnswer,
                role: MessageRole.assistant,
                content: part,
              ),
          ],
        ),
      );
      addTearDown(container.dispose);
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');
      await container.read(chatControllerProvider).sendMessage('解释一下');

      final messages = await database.getMessagesByGroup(groupId);
      final reply = messages.singleWhere((m) => m.role == MessageRole.assistant);
      expect(reply.status, MessageStatus.completed);
      expect(reply.text, '结论');
      expect(reply.reasoningContent, '第一段第二段');
    });

    test('completes a streamed assistant reply on final answer', () async {
      final databaseHelper = createTestDatabaseHelper('streaming_reasoning');
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.assistantTextDelta,
            role: MessageRole.assistant,
            content: '你好，',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.assistantTextDelta,
            role: MessageRole.assistant,
            content: '世界',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '你好，世界',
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
            '打一声招呼',
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );
      await pumpEventQueue();

      final assistant = container
          .read(messagesProvider)
          .lastWhere((message) => message.role == MessageRole.assistant);
      expect(assistant.text, '你好，世界');
      expect(assistant.status, MessageStatus.completed);
      expect(container.read(chatSendStateProvider).phase, ChatSendPhase.idle);
      expect(container.read(chatSendStateProvider).isGenerating, isFalse);
      expect(container.read(chatSendStateProvider).completedTurnId, isNull);

      final persisted = await databaseHelper.getMessagesByGroup(groupId);
      final persistedAssistant = persisted
          .lastWhere((message) => message.role == MessageRole.assistant);
      expect(persistedAssistant.text, '你好，世界');
      expect(persistedAssistant.status, MessageStatus.completed);
    });

    test(
        'preview-driven streamed reply settles as one completed assistant message',
        () async {
      final databaseHelper = createTestDatabaseHelper('streaming_reasoning');
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.assistantTextDelta,
            role: MessageRole.assistant,
            content: '你好，',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.assistantTextDelta,
            role: MessageRole.assistant,
            content: '世界',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '你好，世界',
            payloadJson: const {
              'previewMessageId': 'preview_1',
            },
          ),
        ],
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId = await databaseHelper.insertGroup(
        ChatGroup(
          title: 'group',
        ),
      );
      container.read(currentGroupProvider.notifier).state = ChatGroup(
        id: groupId,
        title: 'group',
      );

      final previewNotifier =
          container.read(selectedRuntimeStreamingPreviewNotifierProvider);
      previewNotifier.publish(
        const StreamingMessageStartEvent(messageId: 'preview_1'),
      );
      previewNotifier.publish(
        const StreamingContentBlockStartEvent(
          messageId: 'preview_1',
          contentBlockId: 'preview_1:text',
          blockType: StreamingContentBlockType.text,
        ),
      );
      previewNotifier.publish(
        const StreamingContentBlockDeltaEvent(
          messageId: 'preview_1',
          contentBlockId: 'preview_1:text',
          deltaType: StreamingContentDeltaType.text,
          value: '你好，世界',
        ),
      );
      await waitForPreviewText(
        container,
        messageId: 'preview_1',
        text: '你好，世界',
      );

      await container.read(chatSendCoordinatorProvider).sendMessage(
            '打一声招呼',
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );
      await pumpEventQueue();

      final assistantMessages = container
          .read(messagesProvider)
          .where((message) => message.role == MessageRole.assistant)
          .toList(growable: false);
      expect(assistantMessages, hasLength(1));
      expect(assistantMessages.single.text, '你好，世界');
      expect(assistantMessages.single.status, MessageStatus.completed);
      expect(
          container.read(runtimeStreamingPreviewStateProvider).isEmpty, isTrue);
      expect(container.read(runtimeAssistantDraftProvider), isNull);

      final persisted = await databaseHelper.getMessagesByGroup(groupId);
      final persistedAssistantMessages = persisted
          .where((message) => message.role == MessageRole.assistant)
          .toList(growable: false);
      expect(persistedAssistantMessages, hasLength(1));
      expect(persistedAssistantMessages.single.text, '你好，世界');
      expect(persistedAssistantMessages.single.status, MessageStatus.completed);
    });

    test(
        'runtime preview response stays placeholder-free before final takeover',
        () async {
      final databaseHelper = createTestDatabaseHelper('streaming_reasoning');
      final afterEventsGate = Completer<void>();
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.assistantTextDelta,
            role: MessageRole.assistant,
            content: '你好，',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.assistantTextDelta,
            role: MessageRole.assistant,
            content: '世界',
          ),
        ],
        afterEventsGate: afterEventsGate,
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId = await databaseHelper.insertGroup(
        ChatGroup(
          title: 'group',
        ),
      );
      container.read(currentGroupProvider.notifier).state = ChatGroup(
        id: groupId,
        title: 'group',
      );

      final sendFuture =
          container.read(chatSendCoordinatorProvider).sendMessage(
                '打一声招呼',
                scheduleAutoSummary: () {},
                cancelActiveStream: container
                    .read(chatControllerProvider)
                    .cancelStreamSubscription,
              );

      await waitForSendPhase(container, ChatSendPhase.streamingResponse);

      final turnId = harness.recordedTurns.single.id!;
      final dispatcher = container.read(turnProjectionDispatcherProvider(
          container.read(currentGroupProvider)?.id));
      await dispatcher.dispatchPreviewEvent(
        StreamingMessageStartEvent(
          messageId: 'preview_1',
          runtimeMetadata: {
            'streamTraceId': 'trace_1',
            'streamTurnId': '$turnId',
          },
        ),
      );
      await dispatcher.dispatchPreviewEvent(
        StreamingContentBlockStartEvent(
          messageId: 'preview_1',
          contentBlockId: 'preview_1:text',
          blockType: StreamingContentBlockType.text,
          runtimeMetadata: {
            'streamTraceId': 'trace_1',
            'streamTurnId': '$turnId',
          },
        ),
      );
      await dispatcher.dispatchPreviewEvent(
        StreamingContentBlockDeltaEvent(
          messageId: 'preview_1',
          contentBlockId: 'preview_1:text',
          deltaType: StreamingContentDeltaType.text,
          value: '你好，世界',
          runtimeMetadata: {
            'streamTraceId': 'trace_1',
            'streamTurnId': '$turnId',
          },
        ),
      );
      await waitForPreviewText(
        container,
        messageId: 'preview_1',
        text: '你好，世界',
      );

      expect(
        container
            .read(messagesProvider)
            .where((message) => message.role == MessageRole.assistant),
        isEmpty,
      );

      afterEventsGate.complete();
      await sendFuture.timeout(const Duration(seconds: 1));
    });

    test('final answer clears runtime preview before completed message settles',
        () async {
      final databaseHelper = createTestDatabaseHelper('streaming_reasoning');
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '最终回答',
            payloadJson: const {'previewMessageId': 'preview_1'},
          ),
        ],
      );
      final container = await createSendCoordinatorContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId = await databaseHelper.insertGroup(
        ChatGroup(
          title: 'group',
        ),
      );
      container.read(currentGroupProvider.notifier).state = ChatGroup(
        id: groupId,
        title: 'group',
      );

      final previewNotifier =
          container.read(selectedRuntimeStreamingPreviewNotifierProvider);
      previewNotifier.publish(
        const StreamingMessageStartEvent(messageId: 'preview_1'),
      );
      previewNotifier.publish(
        const StreamingContentBlockStartEvent(
          messageId: 'preview_1',
          contentBlockId: 'preview_1:text',
          blockType: StreamingContentBlockType.text,
        ),
      );
      previewNotifier.publish(
        const StreamingContentBlockDeltaEvent(
          messageId: 'preview_1',
          contentBlockId: 'preview_1:text',
          deltaType: StreamingContentDeltaType.text,
          value: '临时草稿',
        ),
      );
      await waitForPreviewText(
        container,
        messageId: 'preview_1',
        text: '临时草稿',
      );

      expect(
        container.read(runtimeStreamingPreviewStateProvider).messages,
        hasLength(1),
      );

      await container.read(chatSendCoordinatorProvider).sendMessage(
            '直接给我结果',
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );
      await pumpEventQueue();

      expect(
          container.read(runtimeStreamingPreviewStateProvider).isEmpty, isTrue);
      final assistant = container
          .read(messagesProvider)
          .lastWhere((message) => message.role == MessageRole.assistant);
      expect(assistant.text, '最终回答');
      expect(assistant.status, MessageStatus.completed);
    });

    test(
        'tool-use reasoning stays as a separate analysis message before workflow and is not folded into final answer',
        () async {
      final databaseHelper = createTestDatabaseHelper('streaming_reasoning');
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.assistantReasoningDelta,
            role: MessageRole.assistant,
            content: '先确认是否需要联网。',
            payloadJson: const {'scope': 'tool_use'},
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
      final toolUseBlockIndex = projection.assistantBlocks.indexWhere(
        (block) =>
            block.type == AssistantTurnBlockType.analysis &&
            block.reasoningText == '先确认是否需要联网。' &&
            block.payload?['reasoningScope'] == 'tool_use',
      );
      final firstToolBlockIndex = projection.assistantBlocks.indexWhere(
        (block) =>
            block.type == AssistantTurnBlockType.toolWorkflow ||
            block.type == AssistantTurnBlockType.toolResultSummary,
      );
      final finalResponse = projection.assistantBlocks.firstWhere(
        (block) =>
            block.type == AssistantTurnBlockType.finalResponse &&
            block.text == '这是最终回答。',
      );

      expect(toolUseBlockIndex, isNonNegative);
      expect(firstToolBlockIndex, greaterThan(toolUseBlockIndex));
      expect(finalResponse.reasoningText, isNull);

      final assistantMessages = container
          .read(messagesProvider)
          .where((message) => message.role == MessageRole.assistant)
          .toList(growable: false);
      expect(
        assistantMessages.any(
          (message) =>
              message.reasoningContent == '先确认是否需要联网。' &&
              message.payloadJson?['reasoningScope'] == 'tool_use' &&
              message.text.isEmpty,
        ),
        isTrue,
      );
    });

    test(
        'reasoning delta does not create an early final-answer placeholder before final answer stage',
        () async {
      final databaseHelper = createTestDatabaseHelper('streaming_reasoning');
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.assistantReasoningDelta,
            role: MessageRole.assistant,
            content: '先整理思路。',
            payloadJson: const {'scope': 'general'},
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 2,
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
            '开始回答',
            scheduleAutoSummary: () {},
            cancelActiveStream:
                container.read(chatControllerProvider).cancelStreamSubscription,
          );
      await pumpEventQueue();

      final assistantMessages = container
          .read(messagesProvider)
          .where((message) => message.role == MessageRole.assistant)
          .toList(growable: false);
      expect(assistantMessages, hasLength(1));
      expect(assistantMessages.single.text, '这是最终回答。');
      expect(assistantMessages.single.status, MessageStatus.completed);
      expect(assistantMessages.single.reasoningContent, '先整理思路。');

      final projection = ChatTimelineProjectionService().build(
        groupId: groupId,
        messages: container.read(messagesProvider),
      );
      expect(
        projection.assistantBlocks.any(
          (block) =>
              block.type == AssistantTurnBlockType.finalResponse &&
              block.text == '这是最终回答。' &&
              block.reasoningText == '先整理思路。',
        ),
        isTrue,
      );
    });
  });
}
