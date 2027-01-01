import 'dart:async';

import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/models/trace/chat_trace_event.dart';
import 'package:ai_chat/providers/assistant_task_providers.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/repositories/assistant_task_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/session_context_snapshot_repository.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/assistant_task_service.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/chat_trace_recorder.dart';
import 'package:ai_chat/services/session_context_projector.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/session_summary_service.dart';
import 'package:ai_chat/services/session_token_budget_service.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../testing/testing.dart';
import 'chat_send_coordinator/chat_send_coordinator_test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(initSendCoordinatorTestDatabase);

  group('ChatController.compactCurrentSession guards and group scoping', () {
    test('rejects manual compaction while an active turn owns the group',
        () async {
      SharedPreferences.setMockInitialValues({});
      final storage = WebChatStorage.inMemory();
      final groupId = await storage.insertGroup(ChatGroup(title: 'Busy'));
      final runs = AgentRunManager(maxConcurrentRuns: 2);
      final hold = Completer<AgentRunOutcome>();
      final activeRun = runs.start(
        groupId: groupId,
        execute: (_) => hold.future,
      )!;
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(storage),
          agentRunManagerProvider.overrideWithValue(runs),
        ],
      );
      addTearDown(() async {
        if (!hold.isCompleted) hold.complete(AgentRunOutcome.completed);
        await activeRun.done;
        container.dispose();
      });

      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'Busy');

      await expectLater(
        container.read(chatControllerProvider).compactCurrentSession(),
        throwsA(isA<StateError>().having(
          (e) => e.message,
          'message',
          'active_turn_in_progress',
        )),
      );
    });

    test(
        'scopes send phase to the compacting group and skips reload if selection changed',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = WebChatStorage.inMemory();
      final turns = ChatTurnRepository(storage);
      final events = ChatEventRepository(storage);
      final snapshots = SessionContextSnapshotRepository(storage);
      final groupA = await storage.insertGroup(ChatGroup(title: 'Group A'));
      final groupB = await storage.insertGroup(ChatGroup(title: 'Group B'));

      for (var i = 1; i <= 2; i++) {
        final turnId = await turns.createTurn(ChatTurn(
          groupId: groupA,
          status: ChatTurnStatus.completed,
          userInput: 'Question $i',
          finalResponseText: 'Answer $i',
        ));
        await events.appendUserMessage(
          turnId: turnId,
          groupId: groupA,
          content: 'Question $i',
        );
        await events.appendFinalAnswer(
          turnId: turnId,
          groupId: groupA,
          content: 'Answer $i',
        );
      }
      await storage.insertMessage(
        ChatMessage(
          text: 'Group B message',
          role: MessageRole.user,
          status: MessageStatus.completed,
        ),
        groupB,
      );

      final summaryStarted = Completer<void>();
      final summaryRelease = Completer<String>();
      final contextService = SessionContextService(
        chatTurnRepository: turns,
        chatEventRepository: events,
        snapshotRepository: snapshots,
        chatStorage: storage,
        contextProjector: SessionContextProjector(),
        tokenBudgetService: SessionTokenBudgetService(),
        summaryService: SessionSummaryService(
          summaryGenerator: (_) {
            summaryStarted.complete();
            return summaryRelease.future;
          },
        ),
        chatService: ChatService(llm: FakeBaseLLM(modelName: 'test-model')),
      );

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          databaseProvider.overrideWithValue(storage),
          sessionContextServiceProvider.overrideWithValue(contextService),
          chatServiceProvider
              .overrideWithValue(ChatService(llm: FakeBaseLLM())),
        ],
      );
      addTearDown(container.dispose);

      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupA, title: 'Group A');
      container.read(messagesForGroupProvider(groupB).notifier).setMessages([
        ChatMessage(
          id: 999,
          text: 'In-memory Group B sentinel',
          role: MessageRole.user,
          status: MessageStatus.completed,
        ),
      ]);

      final compactionFuture =
          container.read(chatControllerProvider).compactCurrentSession();
      await summaryStarted.future;

      expect(
        container.read(chatSendStateForGroupProvider(groupA)).phase,
        ChatSendPhase.preparing,
      );
      expect(
        container.read(chatSendStateForGroupProvider(groupB)).phase,
        ChatSendPhase.idle,
      );

      // Switch to Group B while Group A is compacting.
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupB, title: 'Group B');

      summaryRelease.complete('Compacted summary for Group A');
      final result = await compactionFuture;

      expect(result.didCompactHistory, isTrue);
      expect(
        container.read(chatSendStateForGroupProvider(groupA)).phase,
        ChatSendPhase.idle,
      );
      expect(
        container.read(chatSendStateForGroupProvider(groupB)).phase,
        ChatSendPhase.idle,
      );
      // Group B's in-memory messages were NOT overwritten by loadMessages().
      expect(
        container.read(messagesForGroupProvider(groupB)).single.text,
        'In-memory Group B sentinel',
      );
    });
  });

  group('AssistantTaskService coordinator integration', () {
    test(
        'ChatSessionCoordinator.deleteGroup notifies AssistantTaskService.onGroupDeleted',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = WebChatStorage.inMemory();
      final turns = ChatTurnRepository(storage);
      final events = ChatEventRepository(storage);
      final runs = AgentRunManager(maxConcurrentRuns: 2);
      final assistant = AssistantTaskService(
        repository: AssistantTaskRepository.web(storage),
        turns: turns,
        events: events,
        runs: runs,
        dispatch: ({
          required groupId,
          required requestId,
          required prompt,
          attachments = const [],
        }) async {},
      );

      final home = await assistant.openHome();
      final originTurnId = await storage.insertTurn(ChatTurn(
        groupId: home.id!,
        status: ChatTurnStatus.running,
        userInput: 'delegate work',
      ));
      final stepId = await storage.insertTurnStep(ChatTurnStep(
        turnId: originTurnId,
        stepIndex: 0,
        toolName: 'delegate_assistant_task',
        toolArgsJson: const {},
        status: ChatTurnStepStatus.running,
      ));
      final receipt = await assistant.delegate(
        assistantGroupId: home.id!,
        sourceTurnId: originTurnId,
        callId: '$originTurnId:$stepId',
        title: 'Worker chat',
        prompt: 'Inspect logs',
        ownsExecution: () => true,
      );
      final workerGroupId = (await assistant.find(receipt.taskId))!.task.groupId;
      expect(assistant.isWorkerGroup(workerGroupId), isTrue);

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          databaseProvider.overrideWithValue(storage),
          agentRunManagerProvider.overrideWithValue(runs),
          assistantTaskServiceProvider.overrideWith((ref) => assistant),
        ],
      );
      addTearDown(container.dispose);

      await container
          .read(chatSessionCoordinatorProvider)
          .deleteGroup(workerGroupId);
      expect(assistant.isWorkerGroup(workerGroupId), isFalse);
      expect(assistant.homeGroupId, home.id);

      await container.read(chatSessionCoordinatorProvider).deleteGroup(home.id!);
      expect(assistant.homeGroupId, isNull);
    });

    test(
        'sendAssistantTask skips dispatch when queued request is already cancelled and suspended cancel resets worker send state',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = WebChatStorage.inMemory();
      final turns = ChatTurnRepository(storage);
      final events = ChatEventRepository(storage);
      final runs = AgentRunManager(maxConcurrentRuns: 2);
      final assistant = AssistantTaskService(
        repository: AssistantTaskRepository.web(storage),
        turns: turns,
        events: events,
        runs: runs,
        dispatch: ({
          required groupId,
          required requestId,
          required prompt,
          attachments = const [],
        }) async {},
      );

      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          databaseProvider.overrideWithValue(storage),
          agentRunManagerProvider.overrideWithValue(runs),
          assistantTaskServiceProvider.overrideWith((ref) => assistant),
          chatServiceProvider
              .overrideWithValue(ChatService(llm: FakeBaseLLM())),
          scrollControllerProvider.overrideWith((ref) => ScrollController()),
          textControllerProvider
              .overrideWith((ref) => TextEditingController()),
          focusNodeProvider.overrideWith((ref) => FocusNode()),
        ],
      );
      addTearDown(container.dispose);

      // Initialize coordinator so cancellation hooks attach.
      final coordinator =
          container.read(chatSendCoordinatorProvider) as DefaultChatSendCoordinator;

      final home = await assistant.openHome();
      final originTurnId = await storage.insertTurn(ChatTurn(
        groupId: home.id!,
        status: ChatTurnStatus.running,
        userInput: 'run background check',
      ));
      final step1 = await storage.insertTurnStep(ChatTurnStep(
        turnId: originTurnId,
        stepIndex: 0,
        toolName: 'delegate_assistant_task',
        toolArgsJson: const {},
        status: ChatTurnStepStatus.running,
      ));
      final queuedReceipt = await assistant.delegate(
        assistantGroupId: home.id!,
        sourceTurnId: originTurnId,
        callId: '$originTurnId:$step1',
        title: 'Queued cancel race',
        prompt: 'Should not execute after cancel',
        ownsExecution: () => true,
      );
      final queuedTask = (await assistant.find(queuedReceipt.taskId))!.task;

      // Cancel while still queued, then simulate late sendAssistantTask arrival.
      expect(await assistant.cancelTask(queuedTask.id), isTrue);
      await coordinator.sendAssistantTask(
        groupId: queuedTask.groupId,
        requestId: queuedTask.latestRequestId,
        prompt: queuedTask.latestPrompt,
      );
      expect(await storage.getMessagesByGroup(queuedTask.groupId), isEmpty);
      expect(await storage.getTurnsByGroup(queuedTask.groupId), isEmpty);

      // Now verify suspended worker turn cancellation resets UI send state & card.
      final step2 = await storage.insertTurnStep(ChatTurnStep(
        turnId: originTurnId,
        stepIndex: 1,
        toolName: 'delegate_assistant_task',
        toolArgsJson: const {},
        status: ChatTurnStepStatus.running,
      ));
      final suspendedReceipt = await assistant.delegate(
        assistantGroupId: home.id!,
        sourceTurnId: originTurnId,
        callId: '$originTurnId:$step2',
        title: 'Suspended worker',
        prompt: 'Needs confirmation',
        ownsExecution: () => true,
      );
      final workerTask = (await assistant.find(suspendedReceipt.taskId))!.task;
      final workerTurnId = await turns.createTurn(ChatTurn(
        groupId: workerTask.groupId,
        status: ChatTurnStatus.awaitingToolConfirmation,
        userInput: 'Needs confirmation',
      ));
      await assistant.markDispatched(workerTask.latestRequestId, workerTurnId);
      final workerStepId = await storage.insertTurnStep(ChatTurnStep(
        turnId: workerTurnId,
        stepIndex: 1,
        providerCallId: 'call_worker_1',
        toolName: 'Write',
        toolArgsJson: const {'file_path': '/workspaces/.default/x.md'},
        status: ChatTurnStepStatus.planned,
      ));
      final card = ChatMessage(
        text: '等待工具确认',
        role: MessageRole.assistant,
        status: MessageStatus.completed,
        contentType: MessageContentType.actionConfirmation,
        payloadJson: {
          'agentTurnId': workerTurnId,
          'stepId': workerStepId,
          'providerCallId': 'call_worker_1',
          'toolName': 'Write',
          'arguments': const {'file_path': '/workspaces/.default/x.md'},
          'status': ToolInvocationStatus.awaitingConfirmation.name,
          'summary': '写入文件',
          'requiresConfirmation': true,
        },
      );
      final cardId = await storage.insertMessage(card, workerTask.groupId);
      card.id = cardId;
      container
          .read(messagesForGroupProvider(workerTask.groupId).notifier)
          .setMessages([card]);
      container
          .read(chatSendStateForGroupProvider(workerTask.groupId).notifier)
          .setPhase(ChatSendPhase.awaitingConfirmation);
      runs.restoreSuspendedTurn(
        groupId: workerTask.groupId,
        turnId: workerTurnId,
      );

      expect(await assistant.cancelTask(workerTask.id), isTrue);
      expect(
        container.read(chatSendStateForGroupProvider(workerTask.groupId)).phase,
        ChatSendPhase.idle,
      );
      final updatedInMemoryCard = container
          .read(messagesForGroupProvider(workerTask.groupId))
          .singleWhere((m) => m.id == cardId);
      expect(
        updatedInMemoryCard.payloadJson?['status'],
        ToolInvocationStatus.cancelled.name,
      );
    });

    test(
        'sendAssistantTask preserves assistantRequestId through flattened requests and keeps background cancellations group-scoped',
        () async {
      final dbHelper =
          createTestDatabaseHelper('send_coordinator_assistant_and_cancel');
      addTearDown(dbHelper.close);
      final groupA = await dbHelper.insertGroup(ChatGroup(title: 'Group A'));
      final groupB = await dbHelper.insertGroup(ChatGroup(title: 'Group B'));
      final recordedTraces = <Map<String, dynamic>>[];
      final traceRecorder = ChatTraceRecorder(logger: recordedTraces.add);

      final release = Completer<void>();
      final harness = FakeTurnHarness(
        databaseHelper: dbHelper,
        afterEventsGate: release,
        events: [
          ChatEvent(
            turnId: 0,
            groupId: groupA,
            sequence: 1,
            eventType: ChatEventType.turnStatus,
            role: MessageRole.system,
            content: 'planner_action_respond',
          ),
        ],
      );

      final container = await createSendCoordinatorContainer(
        databaseHelper: dbHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      // Verify cancelling group A while group B is selected mutates only group A.
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupA, title: 'Group A');
      container.read(messagesForGroupProvider(groupB).notifier).setMessages([
        ChatMessage(
          id: 500,
          text: 'Group B untouched',
          role: MessageRole.assistant,
          status: MessageStatus.completed,
        ),
      ]);

      final sendFuture = container
          .read(chatSendCoordinatorProvider)
          .sendMessageRequest(
            const SendMessageRequest(text: 'Start in Group A'),
            scheduleAutoSummary: () {},
            cancelActiveStream: () {},
          );
      while (harness.recordedTurns.isEmpty) {
        await pumpEventQueue();
      }

      // Switch UI selection to Group B, then cancel Group A's run directly.
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupB, title: 'Group B');
      final activeRun =
          container.read(agentRunManagerProvider).mainTurnForGroup(groupA)!;
      container.read(agentRunManagerProvider).cancel(activeRun.runId);
      release.complete();
      await sendFuture;

      expect(
        container.read(messagesForGroupProvider(groupB)).single.text,
        'Group B untouched',
      );
      expect(
        container
            .read(messagesForGroupProvider(groupA))
            .any((m) => m.isAssistant && m.status == MessageStatus.interrupted),
        isTrue,
      );

      // Verify assistantRequestId is preserved by _flattenSendRequests so
      // delegated sends omit userMessagePreview from sendStart traces.
      final assistantTurns = ChatTurnRepository(dbHelper);
      final assistantEvents = ChatEventRepository(dbHelper);
      final assistantRuns = AgentRunManager(maxConcurrentRuns: 2);
      final assistantService = AssistantTaskService(
        repository: AssistantTaskRepository(dbHelper),
        turns: assistantTurns,
        events: assistantEvents,
        runs: assistantRuns,
        dispatch: ({
          required groupId,
          required requestId,
          required prompt,
          attachments = const [],
        }) async {},
      );
      final home = await assistantService.openHome();
      final originTurnId = await dbHelper.insertTurn(ChatTurn(
        groupId: home.id!,
        status: ChatTurnStatus.running,
        userInput: 'delegate sensitive work',
      ));
      final delegateStep = await dbHelper.insertTurnStep(ChatTurnStep(
        turnId: originTurnId,
        stepIndex: 0,
        toolName: 'delegate_assistant_task',
        toolArgsJson: const {},
        status: ChatTurnStepStatus.running,
      ));
      final receipt = await assistantService.delegate(
        assistantGroupId: home.id!,
        sourceTurnId: originTurnId,
        callId: '$originTurnId:$delegateStep',
        title: 'Sensitive task',
        prompt: 'Sensitive delegated prompt',
        ownsExecution: () => true,
      );
      final task = (await assistantService.find(receipt.taskId))!.task;

      final delegatedContainer = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(dbHelper),
          agentRunManagerProvider.overrideWithValue(assistantRuns),
          assistantTaskServiceProvider.overrideWith((ref) => assistantService),
          traceRecorderProvider.overrideWithValue(traceRecorder),
          chatServiceProvider
              .overrideWithValue(ChatService(llm: FakeBaseLLM())),
          turnHarnessFactoryProvider.overrideWithValue(
            (_) => FakeTurnHarness(
              databaseHelper: dbHelper,
              runTurnCompletes: true,
              events: [
                ChatEvent(
                  turnId: 0,
                  groupId: task.groupId,
                  sequence: 1,
                  eventType: ChatEventType.finalAnswer,
                  role: MessageRole.assistant,
                  content: 'done',
                  payloadJson: const {'isFinalAnswer': true},
                ),
              ],
            ),
          ),
          skillRuntimeServiceProvider.overrideWithValue(
            CatalogSkillRuntimeService(
              availableCatalog: const [],
              skillByLookup: const {},
            ),
          ),
          scrollControllerProvider.overrideWith((ref) => ScrollController()),
          textControllerProvider
              .overrideWith((ref) => TextEditingController()),
          focusNodeProvider.overrideWith((ref) => FocusNode()),
        ],
      );
      addTearDown(delegatedContainer.dispose);

      await (delegatedContainer.read(chatSendCoordinatorProvider)
              as DefaultChatSendCoordinator)
          .sendAssistantTask(
        groupId: task.groupId,
        requestId: task.latestRequestId,
        prompt: task.latestPrompt,
      );

      final sendStartTrace = recordedTraces
          .where((e) => e['stage'] == ChatTraceStage.sendStart.name)
          .last;
      final traceData = sendStartTrace['data'] as Map<String, dynamic>;
      expect(traceData.containsKey('userMessagePreview'), isFalse);
    });
  });
}
