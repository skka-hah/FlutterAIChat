import 'dart:async';

import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/trace/chat_trace_event.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/services/chat_trace_recorder.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_controller_tool_flow_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ChatController.sendMessage tool flow', () {
    setUpAll(initToolFlowTestDatabase);

    test('工具命中时会新增 toolResult 消息再生成最终回答', () async {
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
            content: '我刚才提过数据库版本吗？',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.assistantToolCall,
            role: MessageRole.assistant,
            content: '准备执行工具：search_chat_history',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.toolExecutionStarted,
            role: MessageRole.system,
            content: '正在执行工具：search_chat_history',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 4,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '已执行：搜索历史记录',
            payloadJson: {
              'toolName': 'search_chat_history',
              'status': 'success',
              'summary': '已执行：搜索历史记录',
              'data': {
                'query': '数据库',
                'matchCount': 1,
                'matches': [
                  {
                    'id': 1,
                    'text': '数据库版本已经升级到 6',
                    'role': 'assistant',
                  },
                ],
              },
            },
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 5,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '最终回答',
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

      await container.read(chatControllerProvider).sendMessage('我刚才提过数据库版本吗？');
      await pumpEventQueue();

      final messages = container.read(messagesProvider);
      final toolMessage = messages.firstWhere(
        (message) => message.contentType == MessageContentType.toolResult,
      );
      final finalAssistantMessage = messages.firstWhere(
        (message) =>
            message.isAssistant &&
            message.contentType == MessageContentType.plainText &&
            message.status == MessageStatus.completed &&
            message.text == '最终回答',
      );
      final persisted = await databaseHelper.getMessagesByGroup(groupId);

      expect(toolMessage.text, '已执行：搜索历史记录');
      expect(toolMessage.payloadJson?['toolName'], 'search_chat_history');
      expect(toolMessage.payloadJson?['data']?['matchCount'], 1);
      expect(finalAssistantMessage.text, '最终回答');
      expect(
        persisted.where(
            (message) => message.contentType == MessageContentType.toolResult),
        isNotEmpty,
      );

      await databaseHelper.deleteGroup(groupId);
    });

    test('agent loop 可在最终回答前连续消费多次工具事件', () async {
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
            content: '先搜数据库版本，再查最新 schema',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.assistantToolCall,
            role: MessageRole.assistant,
            content: '准备执行工具：search_chat_history',
            payloadJson: const {
              'toolName': 'search_chat_history',
              'arguments': {'query': '数据库版本'},
            },
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '历史里提到数据库版本已经升级到 7',
            payloadJson: const {
              'toolName': 'search_chat_history',
              'status': 'success',
              'summary': '历史里提到数据库版本已经升级到 7',
              'data': {'version': 7},
            },
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 4,
            eventType: ChatEventType.assistantToolCall,
            role: MessageRole.assistant,
            content: '准备执行工具：fetch_webpage',
            payloadJson: const {
              'toolName': 'fetch_webpage',
              'arguments': {'url': 'https://example.com/schema'},
            },
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 5,
            eventType: ChatEventType.toolResult,
            role: MessageRole.system,
            content: '官网 schema 文档显示当前表结构已切到 turn/event 模式',
            payloadJson: const {
              'toolName': 'fetch_webpage',
              'status': 'success',
              'summary': '官网 schema 文档显示当前表结构已切到 turn/event 模式',
              'data': {'source': 'https://example.com/schema'},
            },
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 6,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '我先查了历史，再查了 schema 文档，现在可以确认已经是 turn/event 结构。',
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

      await container
          .read(chatControllerProvider)
          .sendMessage('先搜数据库版本，再查最新 schema');
      await pumpEventQueue();

      final messages = container.read(messagesProvider);
      final toolResults = messages
          .where(
              (message) => message.contentType == MessageContentType.toolResult)
          .toList();

      expect(toolResults, hasLength(2));
      expect(toolResults.first.text, '历史里提到数据库版本已经升级到 7');
      expect(toolResults.last.text, '官网 schema 文档显示当前表结构已切到 turn/event 模式');
      expect(
        messages.any(
          (message) =>
              message.isAssistant &&
              message.status == MessageStatus.completed &&
              message.text == '我先查了历史，再查了 schema 文档，现在可以确认已经是 turn/event 结构。',
        ),
        isTrue,
      );
      expect(
          orchestrator.recordedTurns.single.userInput, '先搜数据库版本，再查最新 schema');
    });

    test('不需要工具时不会新增 toolResult 消息', () async {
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
            content: '直接回答这个问题',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 2,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '最终回答',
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

      await container.read(chatControllerProvider).sendMessage('直接回答这个问题');
      await pumpEventQueue();

      final messages = container.read(messagesProvider);

      expect(
        messages.where(
            (message) => message.contentType == MessageContentType.toolResult),
        isEmpty,
      );
      expect(
        messages.any(
          (message) =>
              message.isAssistant &&
              message.status == MessageStatus.completed &&
              message.text == '最终回答',
        ),
        isTrue,
      );

      await databaseHelper.deleteGroup(groupId);
    });

    test('工具失败时仍会记录失败状态消息且最终回答链路不中断', () async {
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
            content: '帮我查一下',
          ),
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 2,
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
            turnId: 1,
            groupId: 1,
            sequence: 3,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '最终回答',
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

      await container.read(chatControllerProvider).sendMessage('帮我查一下');
      await pumpEventQueue();

      final messages = container.read(messagesProvider);
      final toolMessage = messages.firstWhere(
        (message) => message.contentType == MessageContentType.toolResult,
      );

      expect(toolMessage.text, '搜索历史记录失败');
      expect(toolMessage.payloadJson?['status'], 'failure');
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
              message.text == '最终回答',
        ),
        isTrue,
      );

      await databaseHelper.deleteGroup(groupId);
    });

    test('发送时会立即进入 preparing 并插入用户消息，不等待工具准备完成', () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final runTurnGate = Completer<void>();
      final orchestrator = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '最终回答',
          ),
        ],
        runTurnGate: runTurnGate,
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

      final sent =
          container.read(chatControllerProvider).sendMessage('立即显示这条消息');
      await orchestrator.firstRunStarted.future;

      expect(
        container.read(sendPhaseProvider),
        ChatSendPhase.preparing,
      );
      expect(
          container.read(chatSendStateProvider).phase, ChatSendPhase.preparing);
      expect(container.read(chatSendStateProvider).isGenerating, isFalse);
      expect(
        container.read(messagesProvider).any(
              (message) => message.isUser && message.text == '立即显示这条消息',
            ),
        isTrue,
      );

      runTurnGate.complete();
      await sent;
      expect(container.read(sendPhaseProvider), ChatSendPhase.idle);
      expect(container.read(chatSendStateProvider).phase, ChatSendPhase.idle);
      expect(container.read(chatSendStateProvider).isGenerating, isFalse);

      await databaseHelper.deleteGroup(groupId);
    });

    test('sendMessage records controller trace boundary events in order',
        () async {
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
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '最终回答',
          ),
        ],
      );
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: FakeChatService(),
        harness: orchestrator,
        traceRecorder: traceRecorder,
      );
      addTearDown(container.dispose);

      final groupId =
          await databaseHelper.insertGroup(ChatGroup(title: 'group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'group');

      await container.read(chatControllerProvider).sendMessage('测试发送 trace');
      await pumpEventQueue();

      final traceTurnIds =
          traceLogs.map((entry) => entry['turnId']).whereType<String>().toSet();
      expect(traceTurnIds, hasLength(1));

      final stages = traceLogs
          .where((entry) => entry['turnId'] == traceTurnIds.single)
          .map((entry) => entry['stage'])
          .toList();

      expect(
        stages,
        containsAllInOrder([
          ChatTraceStage.sendStart.name,
          ChatTraceStage.sendDone.name,
        ]),
      );
      expect(traceLogs.first['status'], ChatTraceStatus.started.name);
      expect(traceLogs.last['status'], ChatTraceStatus.success.name);

      await databaseHelper.deleteGroup(groupId);
    });

    test('sendMessage stores runtime current date in turn provider state',
        () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final orchestrator = FakeTurnHarness(
        databaseHelper: databaseHelper,
        events: [
          ChatEvent(
            turnId: 1,
            groupId: 1,
            sequence: 1,
            eventType: ChatEventType.finalAnswer,
            role: MessageRole.assistant,
            content: '这是今天的摘要。',
          ),
        ],
      );
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: FakeChatService(),
        harness: orchestrator,
      );
      addTearDown(container.dispose);

      final groupId = await databaseHelper.insertGroup(
        ChatGroup(title: 'Date Aware Send Flow'),
      );
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'Date Aware Send Flow');

      await container.read(chatControllerProvider).sendMessage('今天有什么新消息？');

      final recordedTurn = orchestrator.recordedTurns.single;
      final runtimeContext =
          recordedTurn.providerStateJson?['runtime_context'] as Map?;
      expect(runtimeContext, isNotNull);
      expect(runtimeContext?['current_date'], isA<String>());
      expect(runtimeContext?.containsKey('date_change_reminder'), isFalse);

      await databaseHelper.deleteGroup(groupId);
    });
  });
}
