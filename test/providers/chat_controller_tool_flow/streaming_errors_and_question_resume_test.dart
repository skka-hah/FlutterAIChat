import 'dart:async';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/pending_interaction_fixture.dart';
import 'chat_controller_tool_flow_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ChatController.sendMessage tool flow', () {
    setUpAll(initToolFlowTestDatabase);

    test('agent loop delta 只会追加一次，避免流式文本重复', () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final orchestrator = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [],
        // Mirror a real resume turn: streamed text deltas followed by the
        // terminal finalAnswer that carries the complete answer text.
        //
        // Note on the truth path: `assistantTextDelta` content is intentionally
        // discarded by `AgentEventProcessor` (the visible streaming text is
        // owned by the runtime preview channel, fed by `StreamingMessageEvent`s
        // — see turn_projection_dispatcher_test for that merge/dedup coverage).
        // Here we assert the ChatController-level invariant the fake harness
        // can actually drive: a resume turn promotes exactly ONE persisted
        // assistant message, never a duplicated streamed answer.
        resumedEvents: [
          ChatEvent(
            turnId: 11,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.assistantTextDelta,
            role: MessageRole.assistant,
            content: '我先搜索',
          ),
          ChatEvent(
            turnId: 11,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.assistantTextDelta,
            role: MessageRole.assistant,
            content: '，再总结',
          ),
          ChatEvent(
            turnId: 11,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '我先搜索，再总结',
          ),
        ],
      );
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: FakeChatService(),
        harness: orchestrator,
      );
      addTearDown(container.dispose);

      final groupId =
          await databaseHelper.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');
      await databaseHelper.insertTurn(ChatTurn(
        id: 11,
        groupId: groupId,
        status: ChatTurnStatus.awaitingToolConfirmation,
        userInput: 'fixture',
      ));
      final confirmationMessage = ChatMessage(
        text: '准备执行工具：联网搜索',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.actionConfirmation,
        payloadJson: const {
          'toolName': 'web_search',
          'arguments': {'query': 'OpenAI latest news'},
          'status': 'awaitingConfirmation',
          'summary': '准备执行工具：联网搜索',
          'requiresConfirmation': true,
          'agentTurnId': 11,
        },
      );
      final confirmationMessageId =
          await insertPendingCard(databaseHelper, confirmationMessage, groupId);
      confirmationMessage.id = confirmationMessageId;
      container
          .read(selectedMessagesNotifierProvider)
          .setMessages([confirmationMessage]);

      await container
          .read(chatControllerProvider)
          .confirmToolInvocation(confirmationMessage, trustTool: true);
      await pumpEventQueue();

      final assistantTexts = container
          .read(messagesProvider)
          .where(
            (message) =>
                message.isAssistant && message.id != confirmationMessageId,
          )
          .map((message) => message.text)
          .where((text) => text.isNotEmpty)
          .toList();
      // Exactly one persisted assistant answer — the streamed deltas must not
      // produce a second, duplicated assistant message alongside finalAnswer.
      expect(
        assistantTexts.where((text) => text == '我先搜索，再总结'),
        hasLength(1),
      );
    });

    test('agent loop delta 会延迟持久化到最终 flush，而不是每个 delta 立即写库', () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final finalAnswerGate = Completer<void>();
      final orchestrator = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: const [],
        resumedEvents: [
          ChatEvent(
            turnId: 12,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.assistantTextDelta,
            role: MessageRole.assistant,
            content: '我先搜索',
          ),
          ChatEvent(
            turnId: 12,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.assistantTextDelta,
            role: MessageRole.assistant,
            content: '，再总结',
          ),
          ChatEvent(
            turnId: 12,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '我先搜索，再总结',
          ),
        ],
        resumeEventGate: finalAnswerGate,
        resumeEventGateIndex: 2,
      );
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: FakeChatService(),
        harness: orchestrator,
      );
      addTearDown(container.dispose);

      final groupId =
          await databaseHelper.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');
      await databaseHelper.insertTurn(ChatTurn(
        id: 12,
        groupId: groupId,
        status: ChatTurnStatus.awaitingToolConfirmation,
        userInput: 'fixture',
      ));
      final confirmationMessage = ChatMessage(
        text: '准备执行工具：联网搜索',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.actionConfirmation,
        payloadJson: const {
          'toolName': 'web_search',
          'arguments': {'query': 'OpenAI latest news'},
          'status': 'awaitingConfirmation',
          'summary': '准备执行工具：联网搜索',
          'requiresConfirmation': true,
          'agentTurnId': 12,
        },
      );
      final confirmationMessageId =
          await insertPendingCard(databaseHelper, confirmationMessage, groupId);
      confirmationMessage.id = confirmationMessageId;
      container
          .read(selectedMessagesNotifierProvider)
          .setMessages([confirmationMessage]);

      final future = container
          .read(chatControllerProvider)
          .confirmToolInvocation(confirmationMessage, trustTool: true);

      await orchestrator.resumeBeforeGateReached.future;
      await pumpEventQueue();

      final earlyPersistedMessages =
          await databaseHelper.getMessagesByGroup(groupId);
      final earlyAssistantMessages = earlyPersistedMessages
          .where(
            (message) =>
                message.id != confirmationMessageId && message.isAssistant,
          )
          .toList();
      expect(
        earlyAssistantMessages.every((message) => message.text.isEmpty),
        isTrue,
      );

      finalAnswerGate.complete();
      await future;

      final persistedMessages =
          await databaseHelper.getMessagesByGroup(groupId);
      final finalAssistantMessage = persistedMessages.firstWhere(
        (message) => message.id != confirmationMessageId && message.isAssistant,
      );
      expect(finalAssistantMessage.text, '我先搜索，再总结');
      expect(finalAssistantMessage.status, MessageStatus.completed);
    });

    test('agent loop 失败时会显示可见错误消息并复位发送状态', () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final orchestrator = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: const [],
        runTurnError: Exception('请先在设置页配置 API Key'),
      );
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: FakeChatService(),
        harness: orchestrator,
      );
      addTearDown(container.dispose);

      final groupId =
          await databaseHelper.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');

      await container.read(chatControllerProvider).sendMessage('测试缺配置失败');
      await pumpEventQueue();

      expect(container.read(sendPhaseProvider), ChatSendPhase.idle);
      expect(container.read(chatSendStateProvider).isGenerating, isFalse);

      final failureMessage = container
          .read(messagesProvider)
          .lastWhere((message) => message.role == MessageRole.assistant);
      expect(failureMessage.status, MessageStatus.failed);
      expect(failureMessage.text, '发送失败：请先在设置页配置 API Key');

      await databaseHelper.deleteGroup(groupId);
    });

    test('agent loop 达到迭代上限时会显示明确收口提示并复位发送状态', () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final orchestrator = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.turnStatus,
            role: MessageRole.system,
            content: 'max_iterations_reached',
          ),
        ],
        runTurnFailureCode: 'max_iterations_reached',
      );
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: FakeChatService(),
        harness: orchestrator,
      );
      addTearDown(container.dispose);

      final groupId =
          await databaseHelper.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');

      await container.read(chatControllerProvider).sendMessage('帮我继续检索');
      await pumpEventQueue();

      expect(container.read(sendPhaseProvider), ChatSendPhase.idle);
      expect(container.read(chatSendStateProvider).phase, ChatSendPhase.idle);
      expect(container.read(chatSendStateProvider).isGenerating, isFalse);

      final failureMessage = container
          .read(messagesProvider)
          .lastWhere((message) => message.role == MessageRole.assistant);
      expect(failureMessage.status, MessageStatus.failed);
      expect(
        failureMessage.text,
        '本轮已达到工具探索上限，已停止继续执行。当前收集到了一些中间结果，但模型还没来得及整理出最终答复。你可以让我基于现有结果继续总结，或缩小问题范围后再试一次。',
      );

      await databaseHelper.deleteGroup(groupId);
    });

    test(
        'submitQuestionAnswers replaces ask-prompt message with askUserQuestionResult',
        () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final orchestrator = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: const [],
        resumedQuestionEvents: [
          ChatEvent(
            turnId: 42,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.userInteractionResult,
            role: MessageRole.user,
            content: '已选择：移动端（iOS/Android）',
          ),
          ChatEvent(
            turnId: 42,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '收到，继续推进移动端方案。',
          ),
        ],
      );
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: FakeChatService(),
        harness: orchestrator,
      );
      addTearDown(container.dispose);

      final groupId =
          await databaseHelper.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');

      await databaseHelper.insertTurn(ChatTurn(
        id: 42,
        groupId: groupId,
        status: ChatTurnStatus.awaitingUserInteraction,
        userInput: 'fixture',
      ));
      const promptPayload = {
        'questions': [
          {
            'id': 'primary-platform',
            'header': 'Platform',
            'question': '目标平台是什么？',
            'multiSelect': false,
            'options': [
              {
                'label': '移动端（iOS/Android）',
                'description': '手机端优先',
              },
            ],
          },
        ],
        'agentTurnId': 42,
      };
      final promptMessage = ChatMessage(
        text: '请先回答几个问题',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.askUserQuestionPrompt,
        payloadJson: promptPayload,
      );
      promptMessage.id =
          await insertPendingCard(databaseHelper, promptMessage, groupId);
      container
          .read(selectedMessagesNotifierProvider)
          .addMessage(promptMessage);

      await container.read(chatSendCoordinatorProvider).submitQuestionAnswers(
            promptMessage,
            response: const AskUserQuestionResponse(
              answersByQuestionId: {
                'primary-platform': '移动端（iOS/Android）',
              },
              selectedOptionLabelsByQuestionId: {
                'primary-platform': ['移动端（iOS/Android）'],
              },
              freeTextAnswersByQuestionId: {},
            ),
          );
      await pumpEventQueue();

      final messages = container.read(messagesProvider);
      final replaced = messages.firstWhere((m) => m.id == promptMessage.id);
      expect(replaced.contentType, MessageContentType.askUserQuestionResult);
      expect(replaced.text, '已选择：移动端（iOS/Android）');
      expect(replaced.payloadJson?['status'], 'submitted');
      expect(replaced.payloadJson?['submittedAnswers'], isA<Map>());

      // No extra askUserQuestionResult message added
      final resultMessages = messages.where(
        (m) => m.contentType == MessageContentType.askUserQuestionResult,
      );
      expect(resultMessages.length, 1);

      // Final assistant answer still appended
      expect(
        messages.any(
          (m) =>
              m.isAssistant &&
              m.status == MessageStatus.completed &&
              m.text == '收到，继续推进移动端方案。',
        ),
        isTrue,
      );

      await databaseHelper.deleteGroup(groupId);
    });

    test(
        'submitQuestionAnswers keeps resumed loop cancellable and visible while waiting',
        () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final resumeQuestionGate = Completer<void>();
      final orchestrator = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: const [],
        resumedQuestionEvents: const [],
        resumeQuestionGate: resumeQuestionGate,
      );
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: FakeChatService(),
        harness: orchestrator,
      );
      addTearDown(container.dispose);

      final groupId =
          await databaseHelper.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');

      await databaseHelper.insertTurn(ChatTurn(
        id: 42,
        groupId: groupId,
        status: ChatTurnStatus.awaitingUserInteraction,
        userInput: 'fixture',
      ));
      const promptPayload = {
        'questions': [
          {
            'id': 'primary-platform',
            'header': 'Platform',
            'question': '目标平台是什么？',
            'multiSelect': false,
            'options': [
              {
                'label': '移动端（iOS/Android）',
                'description': '手机端优先',
              },
            ],
          },
        ],
        'agentTurnId': 42,
      };
      final promptMessage = ChatMessage(
        text: '请先回答几个问题',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.askUserQuestionPrompt,
        payloadJson: promptPayload,
      );
      promptMessage.id =
          await insertPendingCard(databaseHelper, promptMessage, groupId);
      container
          .read(selectedMessagesNotifierProvider)
          .addMessage(promptMessage);

      final future =
          container.read(chatSendCoordinatorProvider).submitQuestionAnswers(
                promptMessage,
                response: const AskUserQuestionResponse(
                  answersByQuestionId: {
                    'primary-platform': '移动端（iOS/Android）',
                  },
                  selectedOptionLabelsByQuestionId: {
                    'primary-platform': ['移动端（iOS/Android）'],
                  },
                  freeTextAnswersByQuestionId: {},
                ),
              );

      await orchestrator.resumeQuestionStarted.future;

      expect(container.read(sendPhaseProvider), isNot(ChatSendPhase.idle));
      expect(
          container
              .read(agentRunManagerProvider)
              .mainTurnForGroup(groupId)
              ?.turnId,
          42);

      resumeQuestionGate.complete();
      await future;
    });
  });
}
