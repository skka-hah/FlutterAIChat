import 'dart:async';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_send_coordinator_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DefaultChatSendCoordinator', () {
    setUpAll(initSendCoordinatorTestDatabase);

    for (final cancelBeforePublication in [false, true]) {
      test(
          cancelBeforePublication
              ? 'cancelling during the persisted outcome read suppresses live completion'
              : 'publishes persisted live completion for the original conversation',
          () async {
        final database = createTestDatabaseHelper('cancellation_interruption');
        final owner = await database.insertGroup(ChatGroup(title: 'owner'));
        final other = await database.insertGroup(ChatGroup(title: 'other'));
        final turns = GatedCompletedTurnRepository(database);
        final container = await createSendCoordinatorContainer(
          databaseHelper: database,
          turnRepository: turns,
          harness: FakeTurnHarness(
            databaseHelper: database,
            runTurnCompletes: true,
            events: [
              ChatEvent(
                turnId: 1,
                groupId: owner,
                sequence: 1,
                eventType: ChatEventType.finalAnswer,
                role: MessageRole.assistant,
                content: '完成',
              ),
            ],
          ),
        );
        addTearDown(container.dispose);
        container.read(currentGroupProvider.notifier).state =
            ChatGroup(id: owner, title: 'owner');
        final selectedCompletion = chatSendStateForGroupProvider(owner)
            .select((s) => s.completedTurnId);
        final completions = <int?>[];
        final listener = container.listen(
            selectedCompletion, (_, next) => completions.add(next));

        final controller = container.read(chatControllerProvider);
        final send = controller.sendMessage('请完成任务');
        final stored = await turns.completedRead.future
            .timeout(const Duration(seconds: 5));
        expect(stored.groupId, owner);
        expect(stored.status, ChatTurnStatus.completed);
        expect(completions, isEmpty);
        if (cancelBeforePublication) controller.cancelStreamSubscription();
        container.read(currentGroupProvider.notifier).state =
            ChatGroup(id: other, title: 'other');
        turns.release.complete();
        await send.timeout(const Duration(seconds: 5));

        expect(completions, cancelBeforePublication ? isEmpty : [stored.id]);
        expect(container.read(chatSendStateProvider).completedTurnId, isNull);
        listener.close();
      });
    }

    test(
        'cancelling a streaming assistant turn with run failure falls back to failed',
        () async {
      final databaseHelper =
          createTestDatabaseHelper('cancellation_interruption');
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
            content: '还在生成',
          ),
        ],
        afterEventsGate: afterEventsGate,
        runTurnFailureCode: 'max_iterations_reached',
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

      final sendFuture = container.read(chatControllerProvider).sendMessage(
            '开始生成',
          );

      await waitForSendPhase(container, ChatSendPhase.streamingResponse);
      container.read(chatControllerProvider).cancelStreamSubscription();
      afterEventsGate.complete();
      await sendFuture.timeout(const Duration(seconds: 1));

      expect(container.read(chatSendStateProvider).phase, ChatSendPhase.idle);
      expect(container.read(chatSendStateProvider).isGenerating, isFalse);

      final persisted = await databaseHelper.getMessagesByGroup(groupId);
      final turns = await ChatTurnRepository(databaseHelper).getTurnsByGroup(
        groupId,
      );
      expect(turns, isNotEmpty);
      expect(turns.single.status, ChatTurnStatus.failed);
      expect(
        persisted.where((message) => message.role == MessageRole.assistant),
        isNotEmpty,
      );
    });

    test(
        'cancelStreamSubscription settles active send and marks turn cancelled without assistant placeholder',
        () async {
      final databaseHelper =
          createTestDatabaseHelper('cancellation_interruption');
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
            content: '正在生成中',
          ),
        ],
        afterEventsGate: afterEventsGate,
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

      final sendFuture = container.read(chatControllerProvider).sendMessage(
            '请开始生成',
          );

      await waitForSendPhase(container, ChatSendPhase.streamingResponse);
      container.read(chatControllerProvider).cancelStreamSubscription();
      afterEventsGate.complete();
      await sendFuture.timeout(const Duration(seconds: 1));

      final assistant = container
          .read(messagesProvider)
          .where((message) => message.role == MessageRole.assistant)
          .lastOrNull;
      expect(assistant, isNotNull);
      expect(assistant!.status, MessageStatus.interrupted);
      expect(assistant.text.trim(), isNotEmpty);
      expect(container.read(streamSubscriptionProvider), isNull);
      expect(container.read(chatSendStateProvider).phase, ChatSendPhase.idle);
      expect(container.read(chatSendStateProvider).isGenerating, isFalse);

      final turns = await ChatTurnRepository(databaseHelper).getTurnsByGroup(
        groupId,
      );
      expect(turns, isNotEmpty);
      expect(turns.single.status, ChatTurnStatus.cancelled);
      expect(turns.single.stopReason, 'cancelled_by_user');
    });

    test('cancelled preview-driven response projects interrupted partial text',
        () async {
      final databaseHelper =
          createTestDatabaseHelper('cancellation_interruption');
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
            content: '正在生成中',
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
          value: '正在生成中',
        ),
      );
      await waitForPreviewText(
        container,
        messageId: 'preview_1',
        text: '正在生成中',
      );

      final sendFuture = container.read(chatControllerProvider).sendMessage(
            '请开始生成',
          );

      await waitForSendPhase(container, ChatSendPhase.streamingResponse);
      await pumpEventQueue();

      expect(
        container
            .read(messagesProvider)
            .where((message) => message.role == MessageRole.assistant),
        isEmpty,
      );

      container.read(chatControllerProvider).cancelStreamSubscription();
      afterEventsGate.complete();
      await sendFuture.timeout(const Duration(seconds: 1));
      await pumpEventQueue();

      final assistant = container
          .read(messagesProvider)
          .lastWhere((message) => message.role == MessageRole.assistant);
      expect(assistant.text, '正在生成中');
      expect(assistant.status, MessageStatus.interrupted);
      expect(
        container.read(runtimeStreamingPreviewStateProvider).isEmpty,
        isTrue,
      );

      final turnId = harness.recordedTurns.single.id!;
      final transcript =
          await ChatEventRepository(databaseHelper).listEventsByTurn(turnId);
      final interruptedSnapshot = transcript.singleWhere(
        (event) => event.eventType == ChatEventType.assistantTurnSnapshot,
      );
      expect(
        interruptedSnapshot.payloadJson?['rawAssistantMessage']
            ?['interruptedPartialRecovery'],
        isTrue,
      );
      final reminder = transcript.singleWhere(
        (event) =>
            event.eventType == ChatEventType.userMessage &&
            event.userMessageKind == ChatEventUserMessageKind.systemReminder,
      );
      expect(
        reminder.content,
        'User interrupted the previous response before it completed.',
      );
    });

    test('cancelled turn during preparing appends visible cancellation summary',
        () async {
      final databaseHelper =
          createTestDatabaseHelper('cancellation_interruption');
      final afterEventsGate = Completer<void>();
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: const [],
        afterEventsGate: afterEventsGate,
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

      final sendFuture = container.read(chatControllerProvider).sendMessage(
            '请开始处理',
          );

      await waitForSendPhase(container, ChatSendPhase.preparing);

      container.read(chatControllerProvider).cancelStreamSubscription();
      afterEventsGate.complete();
      await sendFuture.timeout(const Duration(seconds: 1));
      await pumpEventQueue();

      final assistant = container
          .read(messagesProvider)
          .where((message) => message.role == MessageRole.assistant)
          .lastOrNull;
      if (assistant != null) {
        expect(
          assistant.text,
          '已停止本轮回答。你可以继续提问，或让我基于当前结果继续整理。',
        );
        expect(assistant.status, MessageStatus.interrupted);
      }
    });

    test('cancelled turn marks active tool workflow message as cancelled',
        () async {
      final databaseHelper =
          createTestDatabaseHelper('cancellation_interruption');
      final afterEventsGate = Completer<void>();
      final harness = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: const [],
        afterEventsGate: afterEventsGate,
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

      final sendFuture = container.read(chatControllerProvider).sendMessage(
            '先搜索',
          );

      await waitForSendPhase(container, ChatSendPhase.preparing);
      final toolMessage = ChatMessage(
        text: '正在执行工具：web_search',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.toolInvocation,
        payloadJson: {
          'toolName': 'web_search',
          'arguments': {'query': 'OpenAI'},
          'status': 'running',
          'summary': '正在执行工具：web_search',
          'requiresConfirmation': false,
        },
      );
      final toolMessageId =
          await databaseHelper.insertMessage(toolMessage, groupId);
      toolMessage.id = toolMessageId;
      container.read(selectedMessagesNotifierProvider).addMessage(toolMessage);

      container.read(chatControllerProvider).cancelStreamSubscription();
      afterEventsGate.complete();
      await sendFuture.timeout(const Duration(seconds: 1));
      await pumpEventQueue();

      final cancelledToolMessage = container.read(messagesProvider).lastWhere(
            (message) =>
                message.contentType == MessageContentType.toolInvocation,
          );
      expect(cancelledToolMessage.text, '已取消工具执行');
      expect(cancelledToolMessage.payloadJson?['status'], 'cancelled');
    });
  });
}
