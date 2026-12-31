import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:flutter_test/flutter_test.dart';

import 'chat_controller_tool_flow_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ChatController.sendMessage tool flow', () {
    setUpAll(initToolFlowTestDatabase);

    test(
        'chat controller delegates send transaction boundary to a dedicated coordinator',
        () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final coordinator = FakeChatSendCoordinator();
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: FakeChatService(),
        coordinator: coordinator,
      );
      addTearDown(container.dispose);

      await container.read(chatControllerProvider).sendMessage('委托发送测试');

      expect(coordinator.sentMessages, ['委托发送测试']);
    });

    test(
        'chat controller delegates confirm and cancel tool actions to coordinator',
        () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final coordinator = FakeChatSendCoordinator();
      final sessionCoordinator = FakeChatSessionCoordinator();
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: FakeChatService(),
        coordinator: coordinator,
        sessionCoordinator: sessionCoordinator,
      );
      addTearDown(container.dispose);

      final message = ChatMessage(
        id: 42,
        text: '准备执行工具：创建提醒',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.actionConfirmation,
        payloadJson: const {
          'toolName': 'create_reminder',
          'arguments': {'title': '交周报'},
          'status': 'awaitingConfirmation',
          'summary': '准备执行工具：创建提醒',
          'requiresConfirmation': true,
        },
      );

      await container
          .read(chatControllerProvider)
          .confirmToolInvocation(message, trustTool: true);
      await container
          .read(chatControllerProvider)
          .cancelToolInvocation(message);

      expect(coordinator.confirmedMessages, [message]);
      expect(coordinator.confirmedTrustFlags, [true]);
      expect(coordinator.cancelledMessages, [message]);
      expect(sessionCoordinator.loadGroupsCalls, 0);
    });

    test(
        'chat controller delegates session lifecycle actions to session coordinator',
        () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final sessionCoordinator = FakeChatSessionCoordinator();
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: FakeChatService(),
        sessionCoordinator: sessionCoordinator,
      );
      addTearDown(container.dispose);

      final group = ChatGroup(id: 7, title: 'group');

      await container.read(chatControllerProvider).loadGroups();
      await container.read(chatControllerProvider).loadCurrentGroup();
      await container.read(chatControllerProvider).createNewGroup();
      await container.read(chatControllerProvider).loadMessages();
      await container.read(chatControllerProvider).loadMoreMessages();
      await container.read(chatControllerProvider).selectGroup(group);

      expect(sessionCoordinator.loadGroupsCalls, 1);
      expect(sessionCoordinator.loadCurrentGroupCalls, 1);
      expect(sessionCoordinator.createNewGroupCalls, 1);
      expect(sessionCoordinator.loadMessagesCalls, 1);
      expect(sessionCoordinator.loadMoreMessagesCalls, 1);
      expect(sessionCoordinator.selectedGroups, [group]);
    });

    test('chat controller delegates deleteGroup to session coordinator',
        () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final sessionCoordinator = FakeChatSessionCoordinator();
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: FakeChatService(),
        sessionCoordinator: sessionCoordinator,
      );
      addTearDown(container.dispose);

      await container.read(chatControllerProvider).deleteGroup(42);

      expect(sessionCoordinator.deletedGroupIds, [42]);
    });

    test('chat controller delegates summary lifecycle to summary controller',
        () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final summaryController = FakeChatSummaryController();
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: FakeChatService(),
        summaryController: summaryController,
      );
      addTearDown(container.dispose);

      final summary = await container
          .read(chatControllerProvider)
          .summarizeAndUpdateTitle();
      container.read(chatControllerProvider).cancelAutoSummaryTimer();

      expect(summary, 'fake-summary');
      expect(summaryController.summarizeCalls, 1);
      expect(summaryController.cancelTimerCalls, 1);
    });

    test(
        'chat controller delegates preferences lifecycle to preferences controller',
        () async {
      final databaseHelper = createToolFlowTestDatabaseHelper();
      final preferencesController = FakeChatPreferencesController();
      final container = createToolFlowContainer(
        databaseHelper: databaseHelper,
        chatService: FakeChatService(),
        preferencesController: preferencesController,
      );
      addTearDown(container.dispose);

      await container
          .read(chatControllerProvider)
          .setSystemPrompt('new prompt');

      expect(preferencesController.systemPrompts, ['new prompt']);
    });
  });
}
