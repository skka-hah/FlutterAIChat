import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/models/trace/chat_trace_event.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/services/chat_trace_recorder.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_controller_tool_flow_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ChatController.sendMessage tool flow', () {
    setUpAll(initToolFlowTestDatabase);

    test('需要确认的工具会先插入 actionConfirmation 消息', () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final orchestrator = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.userMessage,
            role: MessageRole.user,
            content: '提醒我交周报',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.assistantToolConfirmation,
            role: MessageRole.assistant,
            content: '准备执行工具：创建提醒',
            payloadJson: {
              'toolName': 'create_reminder',
              'arguments': {'title': '交周报'},
            },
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

      await container.read(chatControllerProvider).sendMessage('提醒我交周报');
      await pumpEventQueue();

      final messages = container.read(messagesProvider);
      final confirmationMessage = messages.firstWhere(
        (message) =>
            message.contentType == MessageContentType.actionConfirmation,
      );

      expect(confirmationMessage.text, '准备执行工具：创建提醒');
      expect(
        confirmationMessage.payloadJson?['traceTurnId'],
        isA<String>().having((value) => value, 'non-empty', isNotEmpty),
      );
      expect(
        messages.where(
          (message) => message.contentType == MessageContentType.toolResult,
        ),
        isEmpty,
      );

      await databaseHelper.deleteGroup(groupId);
    });

    test('需要确认的工具会让发送事务停留在 awaitingConfirmation', () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final orchestrator = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.assistantToolConfirmation,
            role: MessageRole.assistant,
            content: '准备执行工具：创建提醒',
            payloadJson: {
              'toolName': 'create_reminder',
              'arguments': {'title': '交周报'},
            },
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

      await container.read(chatControllerProvider).sendMessage('提醒我交周报');
      await pumpEventQueue();

      expect(
        container.read(sendPhaseProvider),
        ChatSendPhase.awaitingConfirmation,
      );
      expect(
        container.read(chatSendStateProvider).phase,
        ChatSendPhase.awaitingConfirmation,
      );
      expect(container.read(chatSendStateProvider).isGenerating, isFalse);

      await databaseHelper.deleteGroup(groupId);
    });

    test('继续并信任会通过 harness resume 执行挂起工具', () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final traceLogs = <Map<String, dynamic>>[];
      final traceRecorder = ChatTraceRecorder(
        logger: (entry) => traceLogs.add(entry),
      );
      final orchestrator = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.assistantToolConfirmation,
            role: MessageRole.assistant,
            content: '准备执行工具：创建提醒',
            payloadJson: const {
              'toolName': 'create_reminder',
              'arguments': {'title': '交周报'},
            },
          ),
        ],
        resumedEvents: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.toolExecutionStarted,
            role: MessageRole.system,
            content: '正在执行工具：创建提醒',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '已创建提醒：交周报',
            payloadJson: const {
              'toolName': 'create_reminder',
              'status': 'success',
              'summary': '已创建提醒：交周报',
              'data': {'title': '交周报'},
            },
          ),
        ],
      );
      final chatService = FakeChatService(
        confirmedToolResult: const ToolPreparationResult(
          toolInvocation: ToolInvocation(
            toolName: 'create_reminder',
            arguments: {'title': '交周报'},
            status: ToolInvocationStatus.running,
            summary: '正在执行工具：创建提醒',
            requiresConfirmation: false,
          ),
          toolResult: ToolResult(
            toolName: 'create_reminder',
            status: ToolExecutionStatus.success,
            summary: '已创建提醒：交周报',
            data: {'title': '交周报'},
          ),
        ),
      );
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: chatService,
        harness: orchestrator,
        traceRecorder: traceRecorder,
      );
      addTearDown(container.dispose);

      final groupId =
          await databaseHelper.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');

      await container.read(chatControllerProvider).sendMessage('提醒我交周报');
      await pumpEventQueue();

      final confirmationMessage = container.read(messagesProvider).firstWhere(
            (message) =>
                message.contentType == MessageContentType.actionConfirmation,
          );
      await container
          .read(chatControllerProvider)
          .confirmToolInvocation(confirmationMessage, trustTool: true);
      await waitForSendPhase(container, ChatSendPhase.idle);

      final messages = container.read(messagesProvider);
      expect(
        messages.any(
          (message) =>
              message.contentType == MessageContentType.toolInvocation &&
              message.text == '正在执行工具：创建提醒',
        ),
        isTrue,
      );
      expect(
        messages.any(
          (message) =>
              message.contentType == MessageContentType.toolResult &&
              message.text == '已创建提醒：交周报',
        ),
        isTrue,
      );
      expect(orchestrator.resumedTrustFlags, [true]);
      final initialTurnId = traceLogs.firstWhere((entry) =>
          entry['stage'] == ChatTraceStage.sendStart.name)['turnId'] as String;
      expect(
        traceLogs.any(
          (entry) =>
              entry['turnId'] == initialTurnId &&
              entry['stage'] == ChatTraceStage.toolConfirmationAction.name &&
              entry['status'] == ChatTraceStatus.success.name &&
              entry['summary'] == '用户确认继续执行工具',
        ),
        isTrue,
      );
      expect(chatService.confirmedTurnIds, isEmpty);

      await databaseHelper.deleteGroup(groupId);
    });

    test('agent loop confirmation 会通过 harness 恢复执行并补齐最终回答', () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final orchestrator = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [],
        resumedEvents: [
          ChatEvent(
            turnId: 9,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.toolExecutionStarted,
            role: MessageRole.system,
            content: '正在执行工具：创建提醒',
          ),
          ChatEvent(
            turnId: 9,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '已创建提醒：交周报',
            payloadJson: {
              'toolName': 'create_reminder',
              'status': 'success',
              'summary': '已创建提醒：交周报',
              'data': {'title': '交周报'},
            },
          ),
          ChatEvent(
            turnId: 9,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.assistantTextDelta,
            role: MessageRole.assistant,
            content: '提醒',
          ),
          ChatEvent(
            turnId: 9,
            groupId: 1,
            sequence: 4,
            eventType: ChatEventType.assistantTextDelta,
            role: MessageRole.assistant,
            content: '已安排',
          ),
          ChatEvent(
            turnId: 9,
            groupId: 1,
            sequence: 5,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '提醒已安排',
          ),
        ],
      );
      final chatService = FakeChatService();
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: chatService,
        harness: orchestrator,
      );
      addTearDown(container.dispose);

      final seeded = await seedPendingConfirmationCard(
        databaseHelper: databaseHelper,
        container: container,
        turnId: 9,
        text: '准备执行工具：创建提醒',
        payloadJson: const {
          'toolName': 'create_reminder',
          'arguments': {'title': '交周报'},
          'status': 'awaitingConfirmation',
          'summary': '准备执行工具：创建提醒',
          'requiresConfirmation': true,
          'agentTurnId': 9,
        },
      );

      await container
          .read(chatControllerProvider)
          .confirmToolInvocation(seeded.confirmationMessage, trustTool: true);
      await pumpEventQueue();

      final messages = container.read(messagesProvider);
      expect(
        messages.any(
          (message) =>
              message.contentType == MessageContentType.toolInvocation &&
              message.text == '正在执行工具：创建提醒',
        ),
        isTrue,
      );
      expect(
        messages.any(
          (message) =>
              message.contentType == MessageContentType.toolResult &&
              message.text == '已创建提醒：交周报',
        ),
        isTrue,
      );
      expect(
        messages.any(
          (message) =>
              message.isAssistant &&
              message.status == MessageStatus.completed &&
              message.text == '提醒已安排',
        ),
        isTrue,
      );
      expect(orchestrator.resumedTurnIds, [9]);
      expect(chatService.confirmedTurnIds, isEmpty);
    });

    test('agent loop confirmation 遇到 toolError 时会保留失败策略 payload', () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final orchestrator = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [],
        resumedEvents: [
          ChatEvent(
            turnId: 13,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.toolError,
            role: MessageRole.system,
            content: '搜索历史记录失败',
            status: 'empty_query',
            payloadJson: const {
              'toolName': 'search_chat_history',
              'status': 'failure',
              'summary': '搜索历史记录失败',
              'executionPolicy': 'blocked',
              'toolAccess': {
                'toolName': 'search_chat_history',
                'executionDecision': 'blocked',
                'executionPolicy': 'blocked',
                'isVisibleToPlanner': false,
              },
              'errorMessage': 'empty_query',
            },
          ),
          ChatEvent(
            turnId: 13,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '我改用直接回答继续完成本轮。',
          ),
        ],
      );
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: FakeChatService(),
        harness: orchestrator,
      );
      addTearDown(container.dispose);

      final seeded = await seedPendingConfirmationCard(
        databaseHelper: databaseHelper,
        container: container,
        turnId: 13,
        text: '准备执行工具：搜索历史记录',
        payloadJson: const {
          'toolName': 'search_chat_history',
          'arguments': {'query': ''},
          'status': 'awaitingConfirmation',
          'summary': '准备执行工具：搜索历史记录',
          'requiresConfirmation': true,
          'agentTurnId': 13,
        },
      );

      await container
          .read(chatControllerProvider)
          .confirmToolInvocation(seeded.confirmationMessage, trustTool: true);
      await pumpEventQueue();

      final messages = container.read(messagesProvider);
      final toolMessage = messages.firstWhere(
        (message) => message.contentType == MessageContentType.toolResult,
      );

      expect(toolMessage.text, '搜索历史记录失败');
      expect(toolMessage.payloadJson?['executionPolicy'], 'blocked');
      expect(
        toolMessage.payloadJson?['toolAccess']?['executionPolicy'],
        'blocked',
      );
      expect(toolMessage.payloadJson?['errorMessage'], 'empty_query');
      expect(
        messages.any(
          (message) =>
              message.isAssistant &&
              message.status == MessageStatus.completed &&
              message.text == '我改用直接回答继续完成本轮。',
        ),
        isTrue,
      );
    });

    test('agent loop confirmation 后若下一步仍需确认，会展示新的确认卡并替换旧卡状态', () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final orchestrator = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [],
        resumedEvents: [
          ChatEvent(
            turnId: 12,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.toolExecutionStarted,
            role: MessageRole.system,
            content: '正在执行工具：写入文件',
            payloadJson: const {
              'toolName': 'Write',
              'arguments': {
                'file_path': 'notes/db-version.md',
                'content': '数据库版本：7',
              },
              'status': 'running',
              'summary': '正在执行工具：写入文件',
              'requiresConfirmation': false,
            },
          ),
          ChatEvent(
            turnId: 12,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '已写入文件：notes/db-version.md',
            payloadJson: const {
              'toolName': 'Write',
              'status': 'success',
              'summary': '已写入文件：notes/db-version.md',
            },
          ),
          ChatEvent(
            turnId: 12,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.assistantToolCall,
            role: MessageRole.assistant,
            content: '准备执行工具：创建提醒',
            payloadJson: const {
              'toolName': 'create_reminder',
              'arguments': {'title': '给测试同学'},
              'status': 'proposed',
              'summary': '准备执行工具：创建提醒',
              'requiresConfirmation': false,
            },
          ),
          ChatEvent(
            turnId: 12,
            groupId: 1,
            sequence: 4,
            eventType: ChatEventType.assistantToolConfirmation,
            role: MessageRole.assistant,
            content: '请确认执行工具：创建提醒',
            payloadJson: const {
              'toolName': 'create_reminder',
              'arguments': {'title': '给测试同学'},
              'status': 'awaitingConfirmation',
              'summary': '请确认执行工具：创建提醒',
              'requiresConfirmation': true,
            },
          ),
        ],
      );
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: FakeChatService(),
        harness: orchestrator,
      );
      addTearDown(container.dispose);

      final seeded = await seedPendingConfirmationCard(
        databaseHelper: databaseHelper,
        container: container,
        turnId: 12,
        text: '请确认执行工具：写入文件',
        payloadJson: const {
          'toolName': 'Write',
          'arguments': {
            'file_path': 'notes/db-version.md',
            'content': '数据库版本：7',
          },
          'status': 'awaitingConfirmation',
          'summary': '请确认执行工具：写入文件',
          'requiresConfirmation': true,
          'agentTurnId': 12,
        },
      );
      final confirmationMessageId = seeded.confirmationMessage.id!;

      await container
          .read(chatControllerProvider)
          .confirmToolInvocation(seeded.confirmationMessage, trustTool: true);
      await pumpEventQueue();

      final messages = container.read(messagesProvider);
      final replacedMessage = messages.firstWhere(
        (message) => message.id == confirmationMessageId,
      );
      expect(replacedMessage.text, '正在执行工具：写入文件');
      expect(replacedMessage.contentType, MessageContentType.toolInvocation);
      expect(replacedMessage.payloadJson?['status'], 'running');
      expect(replacedMessage.payloadJson?['requiresConfirmation'], isFalse);

      final followupConfirmation = messages.firstWhere(
        (message) =>
            message.id != confirmationMessageId &&
            message.contentType == MessageContentType.actionConfirmation,
      );
      expect(followupConfirmation.text, '请确认执行工具：创建提醒');
      expect(followupConfirmation.payloadJson?['toolName'], 'create_reminder');
      expect(
          followupConfirmation.payloadJson?['status'], 'awaitingConfirmation');

      expect(container.read(sendPhaseProvider),
          ChatSendPhase.awaitingConfirmation);
    });

    test('取消工具会记录取消 trace 并复位发送阶段', () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final traceLogs = <Map<String, dynamic>>[];
      final traceRecorder = ChatTraceRecorder(
        logger: (entry) => traceLogs.add(entry),
      );
      final orchestrator = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.assistantToolConfirmation,
            role: MessageRole.assistant,
            content: '准备执行工具：创建提醒',
            payloadJson: const {
              'toolName': 'create_reminder',
              'stepId': 1,
              'providerCallId': 'cancel_1',
              'arguments': {'title': '交周报'},
            },
          ),
        ],
      );
      final chatService = FakeChatService();
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: chatService,
        harness: orchestrator,
        traceRecorder: traceRecorder,
      );
      addTearDown(container.dispose);

      final groupId =
          await databaseHelper.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');

      await container.read(chatControllerProvider).sendMessage('提醒我交周报');
      await pumpEventQueue();

      final turnId = orchestrator.recordedTurns.single.id!;
      final stepId = (await databaseHelper.getTurnSteps(turnId)).single.id!;
      expect(stepId, 1);
      final confirmationMessage = container.read(messagesProvider).firstWhere(
            (message) =>
                message.contentType == MessageContentType.actionConfirmation,
          );
      await container
          .read(chatControllerProvider)
          .cancelToolInvocation(confirmationMessage);

      expect(container.read(sendPhaseProvider), ChatSendPhase.idle);
      final updatedMessage = container
          .read(messagesProvider)
          .firstWhere((message) => message.id == confirmationMessage.id);
      expect(updatedMessage.text, '已取消工具执行');
      expect(updatedMessage.contentType, MessageContentType.toolInvocation);
      expect(updatedMessage.payloadJson?['status'], 'cancelled');
      expect(updatedMessage.payloadJson?['requiresConfirmation'], isFalse);
      final saved = (await databaseHelper.getMessagesByGroup(groupId))
          .singleWhere((item) => item.id == confirmationMessage.id);
      expect(saved.payloadJson?['status'], 'cancelled');
      expect((await databaseHelper.getTurnStep(stepId))!.status,
          ChatTurnStepStatus.skipped);
      await container
          .read(chatControllerProvider)
          .cancelToolInvocation(confirmationMessage);
      final cancellation = (await databaseHelper.getEventsByTurn(turnId))
          .singleWhere((e) => e.eventType == ChatEventType.toolError);
      expect(cancellation.payloadJson?['providerCallId'], 'cancel_1');
      expect(cancellation.payloadJson?['errorMessage'], 'tool_cancelled');
      expect((await databaseHelper.getTurn(turnId))!.toolCallCount, 0);

      final initialTurnId = traceLogs.firstWhere((entry) =>
          entry['stage'] == ChatTraceStage.sendStart.name)['turnId'] as String;
      expect(
        traceLogs.any(
          (entry) =>
              entry['turnId'] == initialTurnId &&
              entry['stage'] == ChatTraceStage.toolConfirmationAction.name &&
              entry['status'] == ChatTraceStatus.success.name &&
              entry['summary'] == '用户取消工具执行',
        ),
        isTrue,
      );

      await databaseHelper.deleteGroup(groupId);
    });

    test('stale confirmation message does not resume tool execution again',
        () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final orchestrator = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: const [],
        resumedEvents: const [],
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

      final staleMessage = ChatMessage(
        id: 42,
        text: '准备执行工具：编辑文件',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.actionConfirmation,
        payloadJson: const {
          'toolName': 'Edit',
          'arguments': {
            'file_path': '我的爱好.md',
            'old_string': '---',
            'new_string': '---\n\n## 二、看电影',
          },
          'status': 'awaitingConfirmation',
          'summary': '准备执行工具：编辑文件',
          'requiresConfirmation': true,
          'agentTurnId': 9,
        },
      );
      container.read(selectedMessagesNotifierProvider).setMessages([
        staleMessage.copyWith(
          text: '正在执行工具：编辑文件',
          contentType: MessageContentType.toolInvocation,
          payloadJson: const {
            'toolName': 'Edit',
            'arguments': {
              'file_path': '我的爱好.md',
              'old_string': '---',
              'new_string': '---\n\n## 二、看电影',
            },
            'status': 'running',
            'summary': '正在执行工具：编辑文件',
            'requiresConfirmation': false,
            'agentTurnId': 9,
          },
        ),
      ]);

      await container.read(chatControllerProvider).confirmToolInvocation(
            staleMessage,
            trustTool: true,
          );
      await pumpEventQueue();

      expect(orchestrator.resumedTurnIds, isEmpty);
      expect(orchestrator.resumedTrustFlags, isEmpty);
    });
  });
}
