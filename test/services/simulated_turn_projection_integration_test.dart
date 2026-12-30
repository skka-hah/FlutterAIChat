import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:ai_chat/controllers/agent_event_processor.dart';
import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/agent_loop_limits.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/agent/model_tool_call.dart';
import 'package:ai_chat/models/agent/model_turn_decision.dart';
import 'package:ai_chat/models/agent/stop_verification_result.dart';
import 'package:ai_chat/models/chat/assistant_turn_block.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/debug/streaming_trace_snapshot.dart';
import 'package:ai_chat/providers/streaming_trace_providers.dart';
import 'package:ai_chat/services/follow_up_dispatch_queue.dart';
import 'package:ai_chat/models/chat_group.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/chat/send_message_request.dart';
import 'package:ai_chat/models/chat/runtime_streaming_preview_state.dart';
import 'package:ai_chat/models/context/planner_context_carrier.dart';
import 'package:ai_chat/models/interaction/ask_user_question_response.dart';
import 'package:ai_chat/models/llm/base_llm.dart';
import 'package:ai_chat/models/llm/llm_config.dart';
import 'package:ai_chat/models/llm/streaming_message_event.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_argument_property.dart';
import 'package:ai_chat/models/tool/tool_argument_schema.dart';
import 'package:ai_chat/models/tool/tool_definition.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/providers/chat_providers.dart';
import 'package:ai_chat/providers/chat_reading_position_providers.dart';
import 'package:ai_chat/providers/task_notifications.dart';
import 'package:ai_chat/repositories/app_settings_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/repositories/chat_turn_step_repository.dart';
import 'package:ai_chat/repositories/chat_recovery_repository.dart';
import 'package:ai_chat/services/agent_planner_service.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/chat_backends/local_agent_session_backend.dart';
import 'package:ai_chat/services/chat_service.dart';
import 'package:ai_chat/services/prompt/runtime_user_context_service.dart';
import 'package:ai_chat/services/session_context_service.dart';
import 'package:ai_chat/services/tool_call_service.dart';
import 'package:ai_chat/tools/core/tool_execution_context.dart';
import 'package:ai_chat/services/tool_executor.dart';
import 'package:ai_chat/services/tool_policy_service.dart';
import 'package:ai_chat/services/transcript_builder_service.dart';
import 'package:ai_chat/services/turn_harness.dart';
import 'package:ai_chat/services/turn_verifier.dart';
import 'package:ai_chat/tools/handlers/ask_user_question_tool_handler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

typedef _AgentEventProcessorFactory = AgentEventProcessor Function({
  required int groupId,
  required String traceTurnId,
  int? agentTurnId,
  AgentEventHooks hooks,
});

final _agentEventProcessorFactoryProvider =
    Provider<_AgentEventProcessorFactory>((ref) {
  return ({
    required int groupId,
    required String traceTurnId,
    int? agentTurnId,
    AgentEventHooks hooks = const AgentEventHooks(),
  }) {
    return AgentEventProcessor(
      ref: ref,
      groupId: groupId,
      traceTurnId: traceTurnId,
      agentTurnId: agentTurnId,
      hooks: hooks,
    );
  };
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('simulated turn projection integration', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    for (final failed in [false, true]) {
      test(
          'a consumed steer survives reload with a single terminal row (failure: $failed)',
          () async {
        final database = _createTestDatabaseHelper();
        final groupId = await database.insertGroup(ChatGroup(title: 'active'));
        final llm = _QueuedDecisionLLM([
          ModelTurnDecision(
            toolCalls: const [],
            assistantMessage: failed ? '请求失败' : '完成',
            diagnosticCode:
                failed ? 'planner_request_failed' : 'planner_action_respond',
            providerState: const {},
            isTerminal: true,
          ),
        ]);
        final planner = AgentPlannerService(
          llm: llm,
          toolPolicyService: await _createToolPolicyService(),
          availableTools: const [],
        );
        late ProviderContainer container;
        container = await _createContainer(
          databaseHelper: database,
          harnessFactory: (id) => _createHarness(
            databaseHelper: database,
            planner: planner,
            followUps: container.read(followUpDispatchQueueProvider(id)),
            toolCallService: _QueuedToolCallService(
              chatStorage: database,
              definitions: const {},
              queuedResultsByTool: const {},
            ),
          ),
        );
        addTearDown(container.dispose);
        container.read(currentGroupProvider.notifier).state =
            await database.getGroupById(groupId);
        container.read(chatReaderForegroundProvider.notifier).state = false;
        container.read(followUpDispatchQueueProvider(groupId)).enqueue(
              groupId: groupId,
              request: const SendMessageRequest(text: '补充条件'),
            );
        final queued = container
            .read(followUpDispatchQueueProvider(groupId))
            .entriesForGroup(groupId)
            .single;
        expect(queued.stage, FollowUpStage.waiting);
        await container.read(chatControllerProvider).sendMessage('初始问题');
        expect(queued.stage, FollowUpStage.included);
        expect(llm.capturedMessages.single.map((m) => m.text),
            containsAllInOrder(['初始问题', '补充条件']));
        for (final messages in [
          container.read(messagesForGroupProvider(groupId)),
          await database.getMessagesByGroup(groupId),
        ]) {
          expect(messages.where((m) => m.isUser).map((m) => m.text),
              ['初始问题', '补充条件']);
          expect(messages.where((m) => m.isAssistant).single.status,
              failed ? MessageStatus.failed : MessageStatus.completed);
        }
        final turns = await database.getTurnsByGroup(groupId);
        expect(turns.single.status,
            failed ? ChatTurnStatus.failed : ChatTurnStatus.completed);
        final notice = container.read(inAppTaskNoticesProvider).single;
        expect(notice.kind,
            failed ? InAppTaskNoticeKind.chatFailed : InAppTaskNoticeKind.chatCompleted);
        expect(notice.messageId, (await database.getMessagesByGroup(groupId)).last.id);
        expect(notice.turnId, turns.single.id);
        expect(
            container
                .read(streamingTraceRecorderForGroupProvider(groupId))
                ?.status,
            failed
                ? StreamingTraceLifecycleStatus.aborted
                : StreamingTraceLifecycleStatus.completed);
      });
    }

    for (final promote in [false, true]) {
      test(
          'steer interrupts only the live preview, keeping other queued input '
          '(promote: $promote)', () async {
        final database = _createTestDatabaseHelper();
        final groupId = await database.insertGroup(ChatGroup(title: 'active'));
        final streaming = Completer<void>();
        final replanning = Completer<void>();
        final finish = Completer<void>();
        final llm = _QueuedDecisionLLM([
          for (final answer in ['未完成的文本', '调整后的回答', '另一个回答'])
            ModelTurnDecision(
              toolCalls: const [],
              assistantMessage: answer,
              providerState: const {},
              isTerminal: true,
            ),
        ]);
        llm.beforeReply = (config) async {
          if (llm.capturedMessages.length == 1) {
            config.onPlannerRuntimeStream!(const StreamingMessageStartEvent(
              messageId: 'partial',
            ));
            streaming.complete();
            await config.run!.plannerRequest!.cancellationRequested;
          } else if (llm.capturedMessages.length == 2) {
            replanning.complete();
            await finish.future;
          }
        };
        late ProviderContainer container;
        final planner = AgentPlannerService(
          llm: llm,
          toolPolicyService: await _createToolPolicyService(),
          onPlannerRuntimeStream: (event) {
            unawaited(container
                .read(turnProjectionDispatcherProvider(groupId))
                .dispatchPreviewEvent(event,
                    runId: event.runtimeMetadata!['streamRunId'] as int));
          },
        );
        container = await _createContainer(
          databaseHelper: database,
          harnessFactory: (id) => _createHarness(
            databaseHelper: database,
            planner: planner,
            followUps: container.read(followUpDispatchQueueProvider(id)),
            toolCallService: _QueuedToolCallService(
              chatStorage: database,
              definitions: const {},
              queuedResultsByTool: const {},
            ),
          ),
        );
        addTearDown(container.dispose);
        container.read(currentGroupProvider.notifier).state =
            await database.getGroupById(groupId);
        final controller = container.read(chatControllerProvider);
        final queue = container.read(followUpDispatchQueueProvider(groupId));
        final manager = container.read(agentRunManagerProvider);
        final active = controller.sendMessage('初始问题');
        await streaming.future.timeout(const Duration(seconds: 3));
        final run = manager.mainTurnForGroup(groupId)!;
        final first = run.plannerRequest!;
        await controller.sendMessageRequest(const SendMessageRequest(
          text: '下轮问题',
          dispatchMode: SendMessageDispatchMode.queue,
        ));
        expect(first.isCancellationRequested, isFalse);
        expect(container.read(runtimeStreamingPreviewStateProvider).isEmpty,
            isFalse);
        await controller.sendMessageRequest(SendMessageRequest(
          text: '调整问题',
          dispatchMode: promote
              ? SendMessageDispatchMode.queue
              : SendMessageDispatchMode.steer,
        ));
        final entries = queue.entriesForGroup(groupId);
        if (promote) {
          expect(first.isCancellationRequested, isFalse);
          expect(queue.promote(entries.last), isTrue);
        }
        await replanning.future.timeout(const Duration(seconds: 3));
        expect(first.isCancellationRequested, isTrue);
        expect(manager.mainTurnForGroup(groupId), same(run));
        expect(run.isCancellationRequested, isFalse);
        expect(run.plannerRequest!.isCancellationRequested, isFalse);
        expect(entries.first.stage, FollowUpStage.queued);
        expect(entries.last.stage, FollowUpStage.included);
        expect(container.read(runtimeStreamingPreviewStateProvider).isEmpty,
            isTrue);
        final messages = llm.capturedMessages[1].map((m) => m.text);
        expect(messages, containsAllInOrder(['初始问题', '调整问题']));
        expect(messages, isNot(contains('下轮问题')));
        expect(messages, isNot(contains('未完成的文本')));
        finish.complete();
        await active;
        expect(entries.first.stage, FollowUpStage.sent);
        expect(await database.getTurnsByGroup(groupId), hasLength(2));
        expect((await database.getMessagesByGroup(groupId)).map((m) => m.text),
            ['初始问题', '调整问题', '调整后的回答', '下轮问题', '另一个回答']);
      });
    }

    test(
        'startup recovery preserves events and restores actionable checkpoints',
        () async {
      final database = _createTestDatabaseHelper();
      final group = await database.insertGroup(ChatGroup(title: 'interrupted'));
      final waitingGroup =
          await database.insertGroup(ChatGroup(title: 'waiting'));
      final repository = ChatTurnRepository(database);
      final turn = await repository.createTurn(ChatTurn(
        groupId: group,
        status: ChatTurnStatus.running,
        userInput: 'interrupted request',
      ));
      final checkpoint = await repository.createTurn(ChatTurn(
        groupId: waitingGroup,
        status: ChatTurnStatus.awaitingToolConfirmation,
        userInput: 'needs confirmation',
      ));
      final events = ChatEventRepository(database);
      await events.appendUserMessage(
          turnId: turn, groupId: group, content: 'interrupted request');
      final stepId = await database.insertTurnStep(ChatTurnStep(
        turnId: checkpoint,
        stepIndex: 0,
        providerCallId: 'call_restore_reminder',
        toolName: 'create_reminder',
        toolArgsJson: const {'title': 'Check packing list'},
        status: ChatTurnStepStatus.planned,
      ));
      final invocation = ToolInvocation(
        toolName: 'create_reminder',
        arguments: const {'title': 'Check packing list'},
        status: ToolInvocationStatus.awaitingConfirmation,
        summary: 'Add a reminder',
        requiresConfirmation: true,
        stepId: stepId,
        providerCallId: 'call_restore_reminder',
      );
      await events.appendToolConfirmation(
        turnId: checkpoint,
        groupId: waitingGroup,
        toolName: invocation.toolName,
        arguments: invocation.arguments,
        summary: invocation.summary,
        payloadJson: invocation.toJson(),
      );

      final checkpoints = await repository.interruptAbandonedTurns();
      expect(checkpoints.map((turn) => turn.id), [checkpoint]);
      expect((await repository.getTurn(turn))?.stopReason,
          'app_process_interrupted');
      expect((await events.listEventsByTurn(turn)).single.content,
          'interrupted request');
      expect((await repository.getTurn(checkpoint))?.status,
          ChatTurnStatus.awaitingToolConfirmation);
      await repository.interruptAbandonedTurns();
      final card = (await database.getMessagesByGroup(waitingGroup)).single;
      expect(card.contentType, MessageContentType.actionConfirmation);
      expect(card.payloadJson, {
        ...invocation.toJson(),
        'agentTurnId': checkpoint,
      });
      expect((await events.listEventsByTurn(checkpoint)).single.eventType,
          ChatEventType.assistantToolConfirmation);
      expect((await database.getMessagesByGroup(group)).single.status,
          MessageStatus.interrupted);

      final container = await _createContainer(databaseHelper: database);
      addTearDown(container.dispose);
      final manager = container.read(agentRunManagerProvider);
      manager.restoreSuspendedTurn(groupId: waitingGroup, turnId: checkpoint);
      final chat = container.read(chatControllerProvider);
      await chat.selectGroup((await database.getGroupById(waitingGroup))!);
      final visible = container.read(activePendingToolConfirmationProvider);
      expect(visible?.message.id, card.id);
      await chat.cancelToolInvocation(visible!.message);
      expect((await repository.getTurn(checkpoint))?.status,
          ChatTurnStatus.cancelled);
      expect(manager.mainTurnForGroup(waitingGroup), isNull);
      expect(
        (await events.listEventsByTurn(checkpoint))
            .map((item) => item.eventType),
        [ChatEventType.assistantToolConfirmation, ChatEventType.toolError],
      );
    });

    test(
        'a stopped slot wait keeps the original input and newer draft editable',
        () async {
      final database = _createTestDatabaseHelper();
      final group = await database.insertGroup(ChatGroup(title: 'Queued chat'));
      final current = (await database.getGroupById(group))!;
      final container = await _createContainer(
        databaseHelper: database,
        harnessFactory: (_) => throw StateError('The queued send must not run'),
      );
      addTearDown(container.dispose);
      final chat = container.read(chatControllerProvider);
      await chat.selectGroup(current);
      final manager = container.read(agentRunManagerProvider);
      final occupied = Completer<void>();
      final blockers = List.generate(
        manager.maxConcurrentRuns,
        (_) => manager.startDetached(execute: (_) async {
          await occupied.future;
          return AgentRunOutcome.completed;
        }),
      );
      addTearDown(() async {
        occupied.complete();
        await Future.wait(blockers.map((run) => run.done));
      });

      final original = SendMessageRequest(
        text: '  Compare the map with the packing list.\n',
        attachments: [
          ChatAttachment.image(
            localId: 'map',
            fileName: 'map.png',
            mimeType: 'image/png',
            status: ChatAttachmentStatus.ready,
            localPath: '/workspaces/.default/attachments/persisted/map.png',
          ),
        ],
      );
      final send = chat.sendMessageRequest(original);
      expect(manager.mainTurnForGroup(group)?.phase, AgentRunPhase.queued);
      container.read(textControllerProvider).text = 'Still editing this note';

      final preferences = await SharedPreferences.getInstance();
      final reopened = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
      ]);
      addTearDown(reopened.dispose);
      reopened.read(currentGroupProvider.notifier).state = current;
      final restored = reopened.read(followUpDispatchQueueProvider(group));
      final recovered = restored.entriesForGroup(group).single;
      expect(recovered.stage, FollowUpStage.recovered);
      expect(recovered.request.text, original.text);
      expect(recovered.request.attachments.single.localId, 'map');
      expect(restored.takeNextTurn(group), isEmpty);
      expect(reopened.read(textControllerProvider).text,
          'Still editing this note');

      chat.cancelStreamSubscription();
      await send;
      final item = container
          .read(followUpDispatchQueueProvider(group))
          .entriesForGroup(group)
          .single;
      expect(item.stage, FollowUpStage.cancelled);
      expect(item.request, same(original));
      expect(container.read(textControllerProvider).text,
          'Still editing this note');
      expect(await database.getTurnsByGroup(group), isEmpty);
      expect(await database.getMessagesByGroup(group), isEmpty);
    });

    test(
        'process recovery keeps partial text and prepares a reviewable task '
        'without replaying tool calls or system reminders', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final recovery = ChatRecoveryRepository(prefs);
      final database = _createTestDatabaseHelper();
      final group = await database.insertGroup(ChatGroup(title: 'resume'));
      final repository = ChatTurnRepository(database);
      final turn = await repository.createTurn(ChatTurn(
        groupId: group,
        status: ChatTurnStatus.running,
        userInput: '整理行程',
      ));
      final events = ChatEventRepository(database);
      await events.appendUserMessage(
          turnId: turn, groupId: group, content: '整理行程');
      await events.appendUserMessage(
          turnId: turn,
          groupId: group,
          content: '内部提醒',
          kind: ChatEventUserMessageKind.systemReminder);
      await events.appendUserMessage(
          turnId: turn,
          groupId: group,
          content: '带上地图',
          kind: ChatEventUserMessageKind.followUp);
      await database.insertTurnStep(ChatTurnStep(
        turnId: turn,
        stepIndex: 0,
        toolName: 'Write',
        toolArgsJson: const {'raw': '不应复用'},
        status: ChatTurnStepStatus.completed,
      ));
      recovery.write(group, 'preview', {'turn': turn, 'text': '已规划第一天'});
      await repository.interruptAbandonedTurns(recovery: recovery);
      await repository.interruptAbandonedTurns(recovery: recovery);
      final row = (await database.getMessagesByGroup(group)).single;
      expect(row.status, MessageStatus.interrupted);
      expect(row.payloadJson?['processInterrupted'], isTrue);
      expect(row.text, contains('已规划第一天'));
      expect(recovery.read(group, 'preview'), isNull);
      expect(await repository.continuationDraft(group + 1, turn), isNull);
      final draft = await repository.continuationDraft(group, turn);
      expect(draft!.text, contains('整理行程'));
      expect(draft.text, contains('带上地图'));
      expect(draft.text, contains('Write'));
      expect(draft.text, isNot(contains('内部提醒')));
      expect(draft.text, isNot(contains('不应复用')));
      expect(await database.getTurnsByGroup(group), hasLength(1));
      expect(await database.getTurnSteps(turn), hasLength(1));
      expect(await events.listEventsByTurn(turn), hasLength(3));
    });

    test(
        'external backend runs beside local Agent with isolated history and interaction ids',
        () async {
      final database = _createTestDatabaseHelper();
      final externalId = await database.insertGroup(ChatGroup(
        title: 'external',
        backendId: 'fake',
        backendSessionId: 'fake-conversation-1',
      ));
      final localId = await database.insertGroup(ChatGroup(title: 'local'));
      final fakeBackend = _FakeChatSessionBackend();
      final planner = AgentPlannerService(
        llm: _QueuedDecisionLLM([
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: 'local answer',
            providerState: {},
            isTerminal: true,
          ),
        ]),
        toolPolicyService: await _createToolPolicyService(),
        availableTools: const [],
      );
      final container = await _createContainer(
        databaseHelper: database,
        harness: _createHarness(
          databaseHelper: database,
          planner: planner,
          toolCallService: _QueuedToolCallService(
            chatStorage: database,
            definitions: const {},
            queuedResultsByTool: const {},
          ),
        ),
        additionalBackends: [fakeBackend],
      );
      addTearDown(container.dispose);
      final chat = container.read(chatControllerProvider);
      final external = (await database.getGroupById(externalId))!;
      final local = (await database.getGroupById(localId))!;

      await chat.selectGroup(external);
      final externalSend = chat.sendMessage('external request');
      await fakeBackend.executionStarted.future;
      final pending = container
          .read(chatBackendPendingInteractionsForSessionProvider(externalId))
          .single;

      final otherExternalId = await database.insertGroup(ChatGroup(
        title: 'other fake session',
        backendId: 'fake',
        backendSessionId: 'fake-conversation-2',
      ));
      await chat.selectGroup((await database.getGroupById(otherExternalId))!);
      await chat.resolveBackendPendingInteraction(
        pending,
        action: 'continue',
      );
      expect(fakeBackend.resolvedInteractions, isEmpty);

      await chat.selectGroup(local);
      await chat.sendMessage('local request');
      expect((await database.getMessagesByGroup(localId)).last.text,
          'local answer');
      expect((await database.getTurnsByGroup(localId)), hasLength(1));
      expect((await database.getMessagesByGroup(externalId)), isEmpty);
      expect(await database.getTurnsByGroup(externalId), isEmpty);

      await chat.selectGroup(external);
      expect(container.read(messagesProvider).map((message) => message.text),
          contains('partial external output'));
      final sourceMessage = ChatMessage(
        id: pending.reference.messageId,
        text: pending.prompt,
        role: MessageRole.assistant,
        payloadJson: {
          'executionId': pending.reference.executionId,
          'interactionId': pending.reference.interactionId,
        },
      );
      await chat.resolveBackendInteraction(
        sourceMessage,
        action: 'continue',
      );
      await externalSend;

      expect(fakeBackend.resolvedInteractions, hasLength(1));
      expect(container.read(messagesProvider).last.text, 'external answer');
      expect((await database.getMessagesByGroup(externalId)), isEmpty);
      expect(await database.getTurnsByGroup(externalId), isEmpty);
      expect((await database.getTurnsByGroup(localId)).single.status,
          ChatTurnStatus.completed);
    });

    test('stopping an external backend preserves partial output in its session',
        () async {
      final database = _createTestDatabaseHelper();
      final sessionId = await database.insertGroup(ChatGroup(
        title: 'external stop',
        backendId: 'fake',
        backendSessionId: 'fake-stop-1',
      ));
      final fakeBackend = _FakeChatSessionBackend();
      final container = await _createContainer(
        databaseHelper: database,
        additionalBackends: [fakeBackend],
      );
      addTearDown(container.dispose);
      final chat = container.read(chatControllerProvider);
      await chat.selectGroup((await database.getGroupById(sessionId))!);

      final send = chat.sendMessage('stop after partial output');
      await fakeBackend.executionStarted.future;
      chat.cancelStreamSubscription();
      await send;

      final assistant = container
          .read(messagesProvider)
          .lastWhere((message) => message.role == MessageRole.assistant);
      expect(assistant.text, 'partial external output');
      expect(assistant.status, MessageStatus.interrupted);
      expect(container.read(sendPhaseProvider), ChatSendPhase.idle);
      expect(await database.getTurnsByGroup(sessionId), isEmpty);
      expect(await database.getMessagesByGroup(sessionId), isEmpty);
    });

    test(
        'backend registry rejects duplicate ids and capabilities are session scoped',
        () async {
      final fakeBackend = _FakeChatSessionBackend();
      expect(
        () => ChatBackendRegistry([fakeBackend, fakeBackend]),
        throwsArgumentError,
      );

      final database = _createTestDatabaseHelper();
      final localId = await database.insertGroup(ChatGroup(title: 'local'));
      final externalId = await database.insertGroup(ChatGroup(
        title: 'external',
        backendId: 'fake',
        backendSessionId: 'fake-session-capability',
      ));
      final container = await _createContainer(
        databaseHelper: database,
        additionalBackends: [fakeBackend],
      );
      addTearDown(container.dispose);

      await container
          .read(chatControllerProvider)
          .selectGroup((await database.getGroupById(localId))!);
      expect(container.read(chatBackendCapabilitiesProvider).canSteer, isTrue);
      expect(container.read(chatBackendCapabilitiesProvider).canConfirmTools,
          isTrue);

      await container
          .read(chatControllerProvider)
          .selectGroup((await database.getGroupById(externalId))!);
      final externalCapabilities =
          container.read(chatBackendCapabilitiesProvider);
      expect(externalCapabilities.canStop, isTrue);
      expect(externalCapabilities.canSteer, isFalse);
      expect(externalCapabilities.canConfirmTools, isFalse);
      expect(externalCapabilities.canAttachFiles, isFalse);
    });

    test('external history uses backend cursors without local transcript rows',
        () async {
      final database = _createTestDatabaseHelper();
      final sessionId = await database.insertGroup(ChatGroup(
        title: 'external history',
        backendId: 'fake',
        backendSessionId: 'fake-session-history',
      ));
      final fakeBackend = _FakeChatSessionBackend(historyPageSize: 2);
      fakeBackend.seedHistory(
        sessionId,
        List.generate(
          5,
          (index) => ChatMessage(
            id: -1000 - index,
            text: 'history $index',
            role: MessageRole.user,
            status: MessageStatus.completed,
            timestamp: DateTime.utc(2025, 1, 1).add(Duration(minutes: index)),
          ),
        ),
      );
      final container = await _createContainer(
        databaseHelper: database,
        additionalBackends: [fakeBackend],
      );
      addTearDown(container.dispose);
      final chat = container.read(chatControllerProvider);
      await chat.selectGroup((await database.getGroupById(sessionId))!);
      expect(container.read(messagesProvider).map((message) => message.text),
          ['history 0', 'history 1']);
      expect(container.read(hasMoreMessagesProvider), isTrue);

      await chat.loadMoreMessages();
      expect(container.read(messagesProvider).map((message) => message.text),
          ['history 0', 'history 1', 'history 2', 'history 3']);
      await chat.loadMoreMessages();
      expect(container.read(messagesProvider).map((message) => message.text),
          ['history 0', 'history 1', 'history 2', 'history 3', 'history 4']);
      expect(container.read(hasMoreMessagesProvider), isFalse);
      expect(await database.getMessagesByGroup(sessionId), isEmpty);
      expect(await database.getTurnsByGroup(sessionId), isEmpty);
    });

    test('late backend presentation events cannot recreate a deleted session',
        () async {
      final database = _createTestDatabaseHelper();
      final sessionId = await database.insertGroup(ChatGroup(
        title: 'external delete',
        backendId: 'fake',
        backendSessionId: 'fake-session-delete',
      ));
      final fakeBackend = _FakeChatSessionBackend();
      final container = await _createContainer(
        databaseHelper: database,
        additionalBackends: [fakeBackend],
      );
      addTearDown(container.dispose);
      final chat = container.read(chatControllerProvider);
      final group = (await database.getGroupById(sessionId))!;
      await chat.selectGroup(group);
      final session = chatBackendSessionFor(group);
      final staleSink =
          container.read(chatBackendPresentationSinkProvider(session));

      await chat.deleteGroup(sessionId);
      staleSink.addMessage(
        ChatMessage(
          text: 'late output',
          role: MessageRole.assistant,
          status: MessageStatus.completed,
        ),
      );

      expect(await database.getGroupById(sessionId), isNull);
      expect(container.read(messagesForGroupProvider(sessionId)), isEmpty);
      expect(await database.getMessagesByGroup(sessionId), isEmpty);
    });

    test('a waiting question resumes only its own turn after B completes',
        () async {
      final database = _createTestDatabaseHelper();
      final a = ChatGroup(
          id: await database.insertGroup(ChatGroup(title: 'A')), title: 'A');
      final b = ChatGroup(
          id: await database.insertGroup(ChatGroup(title: 'B')), title: 'B');
      final question = AskUserQuestionToolHandler().definition;
      final planner = AgentPlannerService(
        llm: _QueuedDecisionLLM([
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'ask_user_question',
                providerCallId: 'ask-a',
                sequence: 0,
                arguments: {
                  'questions': [
                    {
                      'id': 'choice',
                      'header': 'Choice',
                      'question': 'Continue?',
                      'multiSelect': false,
                      'options': [
                        {'label': 'Yes', 'description': 'Continue A'}
                      ],
                    }
                  ]
                },
              )
            ],
            assistantMessage: null,
            providerState: {},
            isTerminal: false,
          ),
          const ModelTurnDecision(
              toolCalls: [],
              assistantMessage: 'B complete',
              providerState: {},
              isTerminal: true),
          const ModelTurnDecision(
              toolCalls: [],
              assistantMessage: 'A complete',
              providerState: {},
              isTerminal: true),
        ]),
        toolPolicyService: await _createToolPolicyService(),
        availableTools: [question],
      );
      final harness = _createHarness(
        databaseHelper: database,
        planner: planner,
        toolCallService: _QueuedToolCallService(
          chatStorage: database,
          definitions: {'ask_user_question': question},
          queuedResultsByTool: {},
        ),
      );
      final container =
          await _createContainer(databaseHelper: database, harness: harness);
      addTearDown(container.dispose);
      final chat = container.read(chatControllerProvider);
      final coordinator = container.read(chatSendCoordinatorProvider);
      await chat.selectGroup(a);
      await chat.sendMessage('Start A');
      final prompt = container.read(activeAskUserQuestionMessageProvider)!;
      final originalRun =
          container.read(agentRunManagerProvider).mainTurnForGroup(a.id!)!;
      const answer = AskUserQuestionResponse(
        answersByQuestionId: {'choice': 'Yes'},
        selectedOptionLabelsByQuestionId: {
          'choice': ['Yes']
        },
        freeTextAnswersByQuestionId: {},
      );

      final interaction = container.read(chatInteractionCoordinatorProvider);
      final messageId = prompt.id!;
      container.read(questionCardDraftsProvider.notifier)
        ..selectOption(
            messageId: messageId,
            questionId: 'choice',
            label: 'Other',
            multiSelect: false)
        ..setOtherText(
            messageId: messageId, questionId: 'choice', value: 'Only in A');
      final draft = container.read(questionCardDraftsProvider)[messageId]!;

      // Switch while the original submission checks its persisted owner. A
      // duplicate can also return early without accepting the first answer.
      final pending = interaction.submitQuestionAnswers(prompt);
      final duplicate = interaction.submitQuestionAnswers(prompt);
      await chat.selectGroup(b);
      await Future.wait([pending, duplicate]);
      expect(
          container.read(questionCardDraftsProvider)[messageId], same(draft));
      expect((await database.getTurn(originalRun.turnId!))?.status,
          ChatTurnStatus.awaitingUserInteraction);
      expect(
          (await database.getEventsByTurn(originalRun.turnId!))
              .where((e) => e.eventType == ChatEventType.userInteractionResult),
          isEmpty);
      await coordinator.submitQuestionAnswers(prompt, response: answer);
      await chat.sendMessage('Start B');
      expect(
          (await database.getMessagesByGroup(b.id!)).last.text, 'B complete');
      await chat.selectGroup(a);
      await Future.wait([
        interaction.submitQuestionAnswers(prompt),
        interaction.submitQuestionAnswers(prompt),
      ]);

      expect(container.read(questionCardDraftsProvider)[messageId], isNull);
      final aTurn = (await database.getTurnsByGroup(a.id!)).single;
      expect(aTurn.id, originalRun.turnId);
      final events = await database.getEventsByTurn(aTurn.id!);
      final results = events.where(
          (event) => event.eventType == ChatEventType.userInteractionResult);
      expect(results, hasLength(1));
      expect(results.single.payloadJson?['freeTextAnswersByQuestionId'],
          {'choice': 'Only in A'});
      expect(
          (await database.getMessagesByGroup(a.id!)).last.text, 'A complete');
    });

    test(
        'manual stop keeps verified progress for the next request in this chat only',
        () async {
      final database = _createTestDatabaseHelper();
      final a = await database.insertGroup(ChatGroup(title: '路线'));
      final b = await database.insertGroup(ChatGroup(title: '书单'));
      const goal = '找出我定的集合地点，再创建出发提醒。';
      const evidence = '集合点定在银杏路 17 号。';
      const followUp = '刚刚查到了什么？提醒已经建好了吗？';
      const unrelated = '推荐几本科幻小说。';
      const ignoredAnswer = '已创建出发提醒。';
      const calls = [
        ModelToolCall(
          sequence: 0,
          providerCallId: 'lookup',
          toolName: 'search_chat_history',
          arguments: {'query': '集合地点'},
        ),
        // This tool isn't exposed. The real planner must close the call as
        // not executed and the next request must not turn it into success.
        ModelToolCall(
          sequence: 1,
          providerCallId: 'reminder',
          toolName: 'create_reminder',
          arguments: {'title': '出发'},
        ),
      ];
      final ready = Completer<void>();
      final llm = _QueuedDecisionLLM([
        ModelTurnDecision(
          toolCalls: calls,
          assistantMessage: '我先核对地点。',
          providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
          providerState: {
            'raw_assistant_message': {
              'role': 'assistant',
              'content': '我先核对地点。',
              'tool_calls': [
                for (final call in calls)
                  {
                    'id': call.providerCallId,
                    'type': 'function',
                    'function': {
                      'name': call.toolName,
                      'arguments': jsonEncode(call.arguments),
                    },
                  },
              ],
            },
          },
          isTerminal: false,
        ),
        for (final text in [ignoredAnswer, '书单', '进展说明'])
          ModelTurnDecision(
            toolCalls: const [],
            assistantMessage: text,
            providerState: const {},
            isTerminal: true,
          ),
      ]);
      llm.beforeReply = (config) async {
        if (llm.capturedMessages.length != 2) return;
        ready.complete();
        await config.run!.cancellationRequested;
      };
      final policy = await _createToolPolicyService();
      late ProviderContainer container;
      container = await _createContainer(
        databaseHelper: database,
        runtimeContext: RuntimeUserContextService(),
        harnessFactory: (_) => _createHarness(
          databaseHelper: database,
          sessionContextService: container.read(sessionContextServiceProvider),
          planner: AgentPlannerService(
            llm: llm,
            toolPolicyService: policy,
            availableTools: const [_searchChatHistoryDefinition],
          ),
          toolCallService: _QueuedToolCallService(
            chatStorage: database,
            definitions: const {
              'search_chat_history': _searchChatHistoryDefinition,
            },
            queuedResultsByTool: {
              'search_chat_history': Queue.of([
                const ToolPreparationResult(
                  toolResult: ToolResult(
                    toolName: 'search_chat_history',
                    status: ToolExecutionStatus.success,
                    summary: '查到一条记录',
                    data: {
                      'query': '集合地点',
                      'matches': [
                        {'text': evidence},
                      ],
                    },
                  ),
                ),
              ]),
            },
          ),
        ),
      );
      addTearDown(container.dispose);
      final chat = container.read(chatControllerProvider);
      await chat.selectGroup((await database.getGroupById(a))!);
      final active = chat.sendMessage(goal);
      await ready.future.timeout(const Duration(seconds: 5));
      chat.cancelStreamSubscription();
      await active;
      final stopped = (await database.getTurnsByGroup(a)).single;
      expect(stopped.status, ChatTurnStatus.cancelled);
      expect(stopped.stopReason, 'cancelled_by_user');
      final events = await database.getEventsByTurn(stopped.id!);
      expect(events.where((e) => e.eventType == ChatEventType.finalAnswer),
          isEmpty);
      expect(
          events
              .where((e) => e.eventType == ChatEventType.toolResult)
              .single
              .payloadJson?['providerCallId'],
          'lookup');
      expect(
          events
              .where((e) => e.eventType == ChatEventType.toolError)
              .single
              .payloadJson?['errorMessage'],
          'tool_not_executed');

      await chat.selectGroup((await database.getGroupById(b))!);
      await chat.sendMessage(unrelated);
      await chat.selectGroup((await database.getGroupById(a))!);
      await chat.sendMessage(followUp);

      // The live planner had a native call and both paired results. After
      // stop, this evidence belongs in history only, never a live tool chain.
      final requests = llm.capturedCarriers;
      expect(requests, hasLength(4));
      final live = requests[1];
      expect(live.whereType<RawAssistantCarrier>(), hasLength(1));
      expect(
        live.whereType<SyntheticCarrier>().map((c) => c.toolCallId).nonNulls,
        ['lookup', 'reminder'],
      );
      final other = requests[2]
          .whereType<SyntheticCarrier>()
          .map((c) => c.content)
          .join('\n');
      expect(other, contains(unrelated));
      expect(other, isNot(contains(goal)));
      expect(other, isNot(contains(evidence)));
      expect(other, isNot(contains('<interrupted-turn')));

      final next = requests[3];
      expect(next.whereType<RawAssistantCarrier>(), isEmpty);
      final synthetic = next.whereType<SyntheticCarrier>();
      expect(
          synthetic.where((c) => c.role == SyntheticRole.toolResult), isEmpty);
      final text = synthetic.map((c) => c.content).toList();
      expect(text.join('\n'), isNot(contains(unrelated)));
      expect(text.join('\n'), isNot(contains(ignoredAnswer)));
      expect(text, contains(followUp));
      final history = text.where((part) => part.contains('<interrupted-turn'));
      expect(history, hasLength(1));
      expect(history.single, contains('</interrupted-turn>'));
      expect(history.single, contains(goal));
      expect(history.single, contains(evidence));
      expect(history.single, contains('tool_not_executed'));
      expect(history.single, isNot(contains(followUp)));
      expect(text.indexOf(history.single), lessThan(text.indexOf(followUp)));
      expect(text.where((part) => part.contains(goal)), hasLength(1));
      final turns = await database.getTurnsByGroup(a);
      expect(turns.map((turn) => turn.status),
          [ChatTurnStatus.cancelled, ChatTurnStatus.completed]);
      final freshEvents = await database.getEventsByTurn(turns.last.id!);
      expect(
          freshEvents.where((event) =>
              event.eventType == ChatEventType.assistantToolCall ||
              event.eventType == ChatEventType.toolExecutionStarted),
          isEmpty);
    });

    test('sessions overlap, switching retains preview and stop targets one run',
        () async {
      final database = _createTestDatabaseHelper();
      final a = ChatGroup(title: 'A');
      final b = ChatGroup(title: 'B');
      final c = ChatGroup(title: 'C');
      final aId = await database.insertGroup(a);
      final bId = await database.insertGroup(b);
      final cId = await database.insertGroup(c);
      final llm = _GatedDecisionLLM([aId, bId, cId]);
      late ProviderContainer container;
      final policy = await _createToolPolicyService();
      final harnesses = <int, TurnHarness>{};
      TurnHarness createHarness(int groupId) {
        final planner = AgentPlannerService(
          llm: llm,
          toolPolicyService: policy,
          onPlannerRuntimeStream: (event) {
            final metadata = event.runtimeMetadata!;
            unawaited(container
                .read(turnProjectionDispatcherProvider(
                    metadata['streamGroupId'] as int))
                .dispatchPreviewEvent(event,
                    runId: metadata['streamRunId'] as int));
          },
        );
        final harness = _createHarness(
          databaseHelper: database,
          planner: planner,
          toolCallService: _QueuedToolCallService(
            chatStorage: database,
            definitions: {},
            queuedResultsByTool: {},
          ),
        );
        harnesses[groupId] = harness;
        return harness;
      }

      container = await _createContainer(
        databaseHelper: database,
        harnessFactory: createHarness,
      );
      addTearDown(container.dispose);
      final chat = container.read(chatControllerProvider);

      await chat.selectGroup(a.copyWith(id: aId));
      final sendA = chat.sendMessage('request A');
      await llm.started[aId]!.future;
      await chat.selectGroup(b.copyWith(id: bId));
      final sendB = chat.sendMessage('request B');
      await llm.started[bId]!.future;
      expect(harnesses[aId], isNot(same(harnesses[bId])));
      expect(llm.finish[aId]!.isCompleted, isFalse);

      await chat.selectGroup(c.copyWith(id: cId));
      final sendC = chat.sendMessage('request C');
      expect(container.read(sendPhaseProvider), ChatSendPhase.queued);
      chat.cancelStreamSubscription();
      await sendC;
      expect(llm.started[cId]!.isCompleted, isFalse);
      expect(harnesses.containsKey(cId), isFalse);

      await chat.selectGroup(a.copyWith(id: aId));
      expect(
          container
              .read(runtimeStreamingPreviewStateProvider)
              .messages
              .single
              .messageId,
          'preview-$aId');
      chat.cancelStreamSubscription();
      await sendA;
      expect(
          container
              .read(agentRunManagerProvider)
              .mainTurnForGroup(bId)
              ?.isCancellationRequested,
          isFalse);

      await chat.selectGroup(b.copyWith(id: bId));
      expect(
          container
              .read(runtimeStreamingPreviewStateProvider)
              .messages
              .single
              .messageId,
          'preview-$bId');
      await chat.selectGroup(a.copyWith(id: aId));
      llm.finish[bId]!.complete();
      await sendB;

      final aTurn = (await database.getTurnsByGroup(aId)).single;
      final bTurn = (await database.getTurnsByGroup(bId)).single;
      expect(aTurn.status, ChatTurnStatus.cancelled);
      expect(bTurn.status, ChatTurnStatus.completed);
      expect(await database.getTurnsByGroup(cId), isEmpty);
      expect((await database.getMessagesByGroup(aId)).last.status,
          MessageStatus.interrupted);
      final bAnswer = (await database.getMessagesByGroup(bId)).last;
      expect(bAnswer.text, 'answer $bId');
      expect(container.read(currentGroupProvider)?.id, aId);
      final notice = container.read(inAppTaskNoticesProvider).single;
      expect(notice.kind, InAppTaskNoticeKind.chatCompleted);
      expect(notice.groupId, bId);
      expect(notice.turnId, bTurn.id);
      expect(notice.messageId, bAnswer.id);
      expect(
          (await database.getEventsByTurn(bTurn.id!))
              .every((event) => event.groupId == bId),
          isTrue);
    });

    test(
        'multi-iteration ask-user-question loop projects waiting state and clears it after resume',
        () async {
      final databaseHelper = _createTestDatabaseHelper();
      final toolPolicyService = await _createToolPolicyService();
      final planner = AgentPlannerService(
        llm: _QueuedDecisionLLM([
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'search_chat_history',
                arguments: {'query': 'SQLite', 'maxResults': 3},
                sequence: 0,
              ),
            ],
            assistantMessage: null,
            diagnosticCode: 'planner_action_call_tool',
            providerState: {'response_id': 'resp_search_1'},
            isTerminal: false,
          ),
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'ask_user_question',
                arguments: {
                  'questions': [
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
                },
                sequence: 0,
                providerCallId: 'ask_call_1',
              ),
            ],
            assistantMessage: null,
            diagnosticCode: 'planner_action_call_tool',
            providerState: {'response_id': 'resp_ask_1'},
            isTerminal: false,
          ),
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: '建议采用 SQLite 方案。',
            diagnosticCode: 'planner_action_respond',
            providerState: {'response_id': 'resp_final_1'},
            isTerminal: true,
          ),
        ]),
        availableTools: [
          _searchChatHistoryDefinition,
          AskUserQuestionToolHandler().definition,
        ],
        toolPolicyService: toolPolicyService,
      );
      final toolCallService = _QueuedToolCallService(
        chatStorage: databaseHelper,
        definitions: {
          'search_chat_history': _searchChatHistoryDefinition,
          'ask_user_question': AskUserQuestionToolHandler().definition,
        },
        queuedResultsByTool: {
          'search_chat_history': Queue.of([
            const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'search_chat_history',
                arguments: {'query': 'SQLite', 'maxResults': 3},
                status: ToolInvocationStatus.running,
                summary: '正在执行工具：搜索历史记录',
                requiresConfirmation: false,
              ),
              toolResult: ToolResult(
                toolName: 'search_chat_history',
                status: ToolExecutionStatus.success,
                summary: '已执行：搜索历史记录',
                data: {
                  'query': 'SQLite',
                  'matchCount': 1,
                },
              ),
            ),
          ]),
        },
      );
      final harness = _createHarness(
        databaseHelper: databaseHelper,
        planner: planner,
        toolCallService: toolCallService,
      );
      final container = await _createContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId = await databaseHelper
          .insertGroup(ChatGroup(title: 'projection group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'projection group');

      final turnRepository = ChatTurnRepository(databaseHelper);
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '先搜索历史，再问我该用哪种存储。',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;

      await _consumeEventStream(
        container: container,
        groupId: groupId,
        traceTurnId: 'trace-ask-loop',
        agentTurnId: turnId,
        stream: harness.runTurn(
          turn: turn,
          config: ChatConfig(systemPrompt: ''),
        ),
      );

      final activePrompt = container.read(activeAskUserQuestionMessageProvider);
      expect(activePrompt, isNotNull);
      expect(container.read(activePendingToolConfirmationProvider), isNull);
      final waitingProjection = container.read(chatTimelineProjectionProvider);
      expect(
        waitingProjection.assistantBlocks.any(
          (block) =>
              block.type == AssistantTurnBlockType.toolResultSummary &&
              block.toolResult?.toolName == 'search_chat_history' &&
              block.toolResult?.status == ToolExecutionStatus.success,
        ),
        isTrue,
      );
      expect(
        waitingProjection.assistantBlocks.any(
          (block) => block.askUserQuestionRequest != null,
        ),
        isTrue,
      );

      await container.read(chatSendCoordinatorProvider).submitQuestionAnswers(
            activePrompt!,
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

      expect(container.read(activeAskUserQuestionMessageProvider), isNull);
      final resolvedProjection = container.read(chatTimelineProjectionProvider);
      expect(
        resolvedProjection.assistantBlocks.any(
          (block) => block.askUserQuestionResponse != null,
        ),
        isTrue,
      );
      expect(
        resolvedProjection.assistantBlocks.any(
          (block) => block.type == AssistantTurnBlockType.finalResponse,
        ),
        isTrue,
      );
      expect(
        container
            .read(messagesProvider)
            .where((message) =>
                message.role == MessageRole.assistant &&
                message.contentType == MessageContentType.plainText)
            .last
            .text,
        '建议采用 SQLite 方案。',
      );
      expect((await turnRepository.getTurn(turnId))!.status,
          ChatTurnStatus.completed);
    });

    test('another session completes while A waits for tool confirmation',
        () async {
      final databaseHelper = _createTestDatabaseHelper();
      final toolPolicyService = await _createToolPolicyService();
      final planner = AgentPlannerService(
        llm: _QueuedDecisionLLM([
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'search_chat_history',
                arguments: {'query': '周报', 'maxResults': 3},
                sequence: 0,
              ),
            ],
            assistantMessage: null,
            diagnosticCode: 'planner_action_call_tool',
            providerState: {'response_id': 'resp_search_2'},
            isTerminal: false,
          ),
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'create_reminder',
                arguments: {'title': '交周报'},
                sequence: 0,
              ),
            ],
            assistantMessage: null,
            diagnosticCode: 'planner_action_call_tool',
            providerState: {'response_id': 'resp_confirm_1'},
            isTerminal: false,
          ),
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: 'B complete',
            providerState: {},
            isTerminal: true,
          ),
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: '提醒已经安排好了。',
            diagnosticCode: 'planner_action_respond',
            providerState: {'response_id': 'resp_final_2'},
            isTerminal: true,
          ),
        ]),
        availableTools: [
          _searchChatHistoryDefinition,
          _createReminderDefinition,
        ],
        toolPolicyService: toolPolicyService,
      );
      final toolCallService = _QueuedToolCallService(
        chatStorage: databaseHelper,
        definitions: {
          'search_chat_history': _searchChatHistoryDefinition,
          'create_reminder': _createReminderDefinition,
        },
        queuedResultsByTool: {
          'search_chat_history': Queue.of([
            const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'search_chat_history',
                arguments: {'query': '周报', 'maxResults': 3},
                status: ToolInvocationStatus.running,
                summary: '正在执行工具：搜索历史记录',
                requiresConfirmation: false,
              ),
              toolResult: ToolResult(
                toolName: 'search_chat_history',
                status: ToolExecutionStatus.success,
                summary: '已执行：搜索历史记录',
                data: {
                  'query': '周报',
                  'matchCount': 2,
                },
              ),
            ),
          ]),
          'create_reminder': Queue.of([
            const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'create_reminder',
                arguments: {'title': '交周报'},
                status: ToolInvocationStatus.awaitingConfirmation,
                summary: '请确认执行工具：创建提醒',
                requiresConfirmation: true,
              ),
              toolResult: null,
            ),
            const ToolPreparationResult(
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
              ),
            ),
          ]),
        },
      );
      final harness = _createHarness(
        databaseHelper: databaseHelper,
        planner: planner,
        toolCallService: toolCallService,
      );
      final container = await _createContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId = await databaseHelper
          .insertGroup(ChatGroup(title: 'projection group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'projection group');

      final turnRepository = ChatTurnRepository(databaseHelper);
      final chat = container.read(chatControllerProvider);
      await chat.sendMessage('先搜索历史，再帮我创建交周报提醒。');
      final turnId = (await turnRepository.getTurnsByGroup(groupId)).single.id!;

      final pending = container.read(activePendingToolConfirmationProvider);
      expect(pending, isNotNull);
      expect(
        pending!.invocation.status,
        ToolInvocationStatus.awaitingConfirmation,
      );
      final waitingProjection = container.read(chatTimelineProjectionProvider);
      expect(
        waitingProjection.assistantBlocks.any(
          (block) =>
              block.type == AssistantTurnBlockType.toolResultSummary &&
              block.toolResult?.toolName == 'search_chat_history' &&
              block.toolResult?.status == ToolExecutionStatus.success,
        ),
        isTrue,
      );

      final bId = await databaseHelper.insertGroup(ChatGroup(title: 'B'));
      await chat.selectGroup(ChatGroup(id: bId, title: 'B'));
      await chat.confirmToolInvocation(pending.message);
      await chat.sendMessage('Start B');
      expect((await databaseHelper.getMessagesByGroup(bId)).last.text,
          'B complete');
      expect((await turnRepository.getTurn(turnId))!.status,
          ChatTurnStatus.awaitingToolConfirmation);
      await chat.selectGroup(ChatGroup(id: groupId, title: 'projection group'));
      await Future.wait([
        chat.confirmToolInvocation(pending.message, trustTool: true),
        chat.confirmToolInvocation(pending.message, trustTool: true),
      ]);

      expect(container.read(activePendingToolConfirmationProvider), isNull);
      expect(
        container.read(messagesProvider).any(
              (message) =>
                  message.contentType == MessageContentType.toolResult &&
                  message.payloadJson?['toolName'] == 'create_reminder' &&
                  message.text == '已创建提醒：交周报',
            ),
        isTrue,
      );
      expect(
        container.read(chatTimelineProjectionProvider).assistantBlocks.any(
              (block) =>
                  block.type == AssistantTurnBlockType.toolResultSummary &&
                  block.toolResult?.toolName == 'create_reminder' &&
                  block.toolResult?.status == ToolExecutionStatus.success,
            ),
        isTrue,
      );
      expect(
        container.read(messagesProvider).where((message) =>
            message.contentType == MessageContentType.actionConfirmation),
        isEmpty,
      );
      expect(
        container
            .read(messagesProvider)
            .where((message) =>
                message.role == MessageRole.assistant &&
                message.contentType == MessageContentType.plainText)
            .last
            .text,
        '提醒已经安排好了。',
      );
      expect((await turnRepository.getTurn(turnId))!.status,
          ChatTurnStatus.completed);
    });

    test(
        'resumed confirmation loop can surface a new pending confirmation in the same turn',
        () async {
      final databaseHelper = _createTestDatabaseHelper();
      final toolPolicyService = await _createToolPolicyService();
      final planner = AgentPlannerService(
        llm: _QueuedDecisionLLM([
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'search_chat_history',
                arguments: {'query': '会议', 'maxResults': 2},
                sequence: 0,
              ),
            ],
            assistantMessage: null,
            diagnosticCode: 'planner_action_call_tool',
            providerState: {'response_id': 'resp_search_3'},
            isTerminal: false,
          ),
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'create_reminder',
                arguments: {'title': '准备会前材料'},
                sequence: 0,
              ),
            ],
            assistantMessage: null,
            diagnosticCode: 'planner_action_call_tool',
            providerState: {'response_id': 'resp_confirm_2'},
            isTerminal: false,
          ),
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'create_calendar_event',
                arguments: {
                  'title': '项目例会',
                  'startAt': '2026-04-29T10:00:00+08:00',
                },
                sequence: 0,
              ),
            ],
            assistantMessage: null,
            diagnosticCode: 'planner_action_call_tool',
            providerState: {'response_id': 'resp_confirm_3'},
            isTerminal: false,
          ),
        ]),
        availableTools: [
          _searchChatHistoryDefinition,
          _createReminderDefinition,
          _createCalendarEventDefinition,
        ],
        toolPolicyService: toolPolicyService,
      );
      final toolCallService = _QueuedToolCallService(
        chatStorage: databaseHelper,
        definitions: {
          'search_chat_history': _searchChatHistoryDefinition,
          'create_reminder': _createReminderDefinition,
          'create_calendar_event': _createCalendarEventDefinition,
        },
        queuedResultsByTool: {
          'search_chat_history': Queue.of([
            const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'search_chat_history',
                arguments: {'query': '会议', 'maxResults': 2},
                status: ToolInvocationStatus.running,
                summary: '正在执行工具：搜索历史记录',
                requiresConfirmation: false,
              ),
              toolResult: ToolResult(
                toolName: 'search_chat_history',
                status: ToolExecutionStatus.success,
                summary: '已执行：搜索历史记录',
                data: {
                  'query': '会议',
                  'matchCount': 1,
                },
              ),
            ),
          ]),
          'create_reminder': Queue.of([
            const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'create_reminder',
                arguments: {'title': '准备会前材料'},
                status: ToolInvocationStatus.awaitingConfirmation,
                summary: '请确认执行工具：创建提醒',
                requiresConfirmation: true,
              ),
              toolResult: null,
            ),
            const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'create_reminder',
                arguments: {'title': '准备会前材料'},
                status: ToolInvocationStatus.running,
                summary: '正在执行工具：创建提醒',
                requiresConfirmation: false,
              ),
              toolResult: ToolResult(
                toolName: 'create_reminder',
                status: ToolExecutionStatus.success,
                summary: '已创建提醒：准备会前材料',
              ),
            ),
          ]),
          'create_calendar_event': Queue.of([
            const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'create_calendar_event',
                arguments: {
                  'title': '项目例会',
                  'startAt': '2026-04-29T10:00:00+08:00',
                },
                status: ToolInvocationStatus.awaitingConfirmation,
                summary: '请确认执行工具：创建日历事件',
                requiresConfirmation: true,
              ),
              toolResult: null,
            ),
          ]),
        },
      );
      final harness = _createHarness(
        databaseHelper: databaseHelper,
        planner: planner,
        toolCallService: toolCallService,
      );
      final container = await _createContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId = await databaseHelper
          .insertGroup(ChatGroup(title: 'projection group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'projection group');

      final turnRepository = ChatTurnRepository(databaseHelper);
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '先准备提醒，再看是否还需要建个日历事件。',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;

      await _consumeEventStream(
        container: container,
        groupId: groupId,
        traceTurnId: 'trace-followup-confirm',
        agentTurnId: turnId,
        stream: harness.runTurn(
          turn: turn,
          config: ChatConfig(systemPrompt: ''),
        ),
      );

      final firstPending =
          container.read(activePendingToolConfirmationProvider);
      expect(firstPending, isNotNull);
      expect(firstPending!.invocation.toolName, 'create_reminder');

      await container.read(chatSendCoordinatorProvider).confirmToolInvocation(
            firstPending.message,
            trustTool: true,
          );

      final nextPending = container.read(activePendingToolConfirmationProvider);
      expect(nextPending, isNotNull);
      expect(nextPending!.invocation.toolName, 'create_calendar_event');
      expect(container.read(sendPhaseProvider),
          ChatSendPhase.awaitingConfirmation);
      expect(
        container
            .read(messagesProvider)
            .where((message) =>
                message.contentType == MessageContentType.actionConfirmation)
            .length,
        1,
      );
      expect((await turnRepository.getTurn(turnId))!.status,
          ChatTurnStatus.awaitingToolConfirmation);
    });

    test(
        'resumed confirmation loop appends visible failure when max iterations are already exhausted',
        () async {
      final databaseHelper = _createTestDatabaseHelper();
      final toolPolicyService = await _createToolPolicyService();
      final planner = AgentPlannerService(
        llm: _QueuedDecisionLLM([
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'search_chat_history',
                arguments: {'query': '提醒', 'maxResults': 2},
                sequence: 0,
              ),
            ],
            assistantMessage: null,
            diagnosticCode: 'planner_action_call_tool',
            providerState: {'response_id': 'resp_search_4'},
            isTerminal: false,
          ),
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'create_reminder',
                arguments: {'title': '提醒测试'},
                sequence: 0,
              ),
            ],
            assistantMessage: null,
            diagnosticCode: 'planner_action_call_tool',
            providerState: {'response_id': 'resp_confirm_4'},
            isTerminal: false,
          ),
        ]),
        availableTools: [
          _searchChatHistoryDefinition,
          _createReminderDefinition,
        ],
        toolPolicyService: toolPolicyService,
      );
      final toolCallService = _QueuedToolCallService(
        chatStorage: databaseHelper,
        definitions: {
          'search_chat_history': _searchChatHistoryDefinition,
          'create_reminder': _createReminderDefinition,
        },
        queuedResultsByTool: {
          'search_chat_history': Queue.of([
            const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'search_chat_history',
                arguments: {'query': '提醒', 'maxResults': 2},
                status: ToolInvocationStatus.running,
                summary: '正在执行工具：搜索历史记录',
                requiresConfirmation: false,
              ),
              toolResult: ToolResult(
                toolName: 'search_chat_history',
                status: ToolExecutionStatus.success,
                summary: '已执行：搜索历史记录',
                data: {
                  'query': '提醒',
                  'matchCount': 1,
                },
              ),
            ),
          ]),
          'create_reminder': Queue.of([
            const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'create_reminder',
                arguments: {'title': '提醒测试'},
                status: ToolInvocationStatus.awaitingConfirmation,
                summary: '请确认执行工具：创建提醒',
                requiresConfirmation: true,
              ),
              toolResult: null,
            ),
            const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'create_reminder',
                arguments: {'title': '提醒测试'},
                status: ToolInvocationStatus.running,
                summary: '正在执行工具：创建提醒',
                requiresConfirmation: false,
              ),
              toolResult: ToolResult(
                toolName: 'create_reminder',
                status: ToolExecutionStatus.success,
                summary: '已创建提醒：提醒测试',
              ),
            ),
          ]),
        },
      );
      final harness = _createHarness(
        databaseHelper: databaseHelper,
        planner: planner,
        toolCallService: toolCallService,
        limits: const AgentLoopLimits(maxIterations: 2),
      );
      final container = await _createContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId = await databaseHelper
          .insertGroup(ChatGroup(title: 'projection group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'projection group');

      final turnRepository = ChatTurnRepository(databaseHelper);
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '先搜索，再准备一个需要确认的提醒。',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;

      await _consumeEventStream(
        container: container,
        groupId: groupId,
        traceTurnId: 'trace-max-iteration-after-confirm',
        agentTurnId: turnId,
        stream: harness.runTurn(
          turn: turn,
          config: ChatConfig(systemPrompt: ''),
        ),
      );

      final pending = container.read(activePendingToolConfirmationProvider);
      expect(pending, isNotNull);
      await container.read(chatSendCoordinatorProvider).confirmToolInvocation(
            pending!.message,
            trustTool: true,
          );

      expect(container.read(activePendingToolConfirmationProvider), isNull);
      final failedAssistant = container
          .read(messagesProvider)
          .where((message) =>
              message.role == MessageRole.assistant &&
              message.status == MessageStatus.failed)
          .last;
      expect(failedAssistant.text, contains('已达到工具探索上限'));
      expect(container.read(sendPhaseProvider), ChatSendPhase.idle);
      expect((await turnRepository.getTurn(turnId))!.status,
          ChatTurnStatus.failed);
      expect(
        (await turnRepository.getTurn(turnId))!.errorMessage,
        'max_iterations_reached',
      );
    });

    test(
        'resumed confirmation loop preserves tool error payload and still reaches final response',
        () async {
      final databaseHelper = _createTestDatabaseHelper();
      final toolPolicyService = await _createToolPolicyService();
      final planner = AgentPlannerService(
        llm: _QueuedDecisionLLM([
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'search_chat_history',
                arguments: {'query': '历史', 'maxResults': 2},
                sequence: 0,
              ),
            ],
            assistantMessage: null,
            diagnosticCode: 'planner_action_call_tool',
            providerState: {'response_id': 'resp_search_5'},
            isTerminal: false,
          ),
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'search_chat_history',
                arguments: {'query': ''},
                sequence: 0,
              ),
            ],
            assistantMessage: null,
            diagnosticCode: 'planner_action_call_tool',
            providerState: {'response_id': 'resp_confirm_5'},
            isTerminal: false,
          ),
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: '我改用直接回答继续完成本轮。',
            diagnosticCode: 'planner_action_respond',
            providerState: {'response_id': 'resp_final_5'},
            isTerminal: true,
          ),
        ]),
        availableTools: [
          _searchChatHistoryDefinition,
        ],
        toolPolicyService: toolPolicyService,
      );
      final toolCallService = _QueuedToolCallService(
        chatStorage: databaseHelper,
        definitions: {
          'search_chat_history': _searchChatHistoryDefinition,
        },
        queuedResultsByTool: {
          'search_chat_history': Queue.of([
            const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'search_chat_history',
                arguments: {'query': '历史', 'maxResults': 2},
                status: ToolInvocationStatus.running,
                summary: '正在执行工具：搜索历史记录',
                requiresConfirmation: false,
              ),
              toolResult: ToolResult(
                toolName: 'search_chat_history',
                status: ToolExecutionStatus.success,
                summary: '已执行：搜索历史记录',
                data: {
                  'query': '历史',
                  'matchCount': 1,
                },
              ),
            ),
            const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'search_chat_history',
                arguments: {'query': ''},
                status: ToolInvocationStatus.awaitingConfirmation,
                summary: '请确认执行工具：搜索历史记录',
                requiresConfirmation: true,
              ),
              toolResult: null,
            ),
            const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'search_chat_history',
                arguments: {'query': ''},
                status: ToolInvocationStatus.running,
                summary: '正在执行工具：搜索历史记录',
                requiresConfirmation: false,
              ),
              toolResult: ToolResult(
                toolName: 'search_chat_history',
                status: ToolExecutionStatus.failure,
                summary: '搜索历史记录失败',
                data: {
                  'query': '',
                  'reason': 'empty_query',
                },
                errorMessage: 'empty_query',
                executionPolicy: 'blocked',
                toolAccess: {
                  'toolName': 'search_chat_history',
                  'executionDecision': 'blocked',
                  'executionPolicy': 'blocked',
                  'isVisibleToPlanner': false,
                },
              ),
            ),
          ]),
        },
      );
      final harness = _createHarness(
        databaseHelper: databaseHelper,
        planner: planner,
        toolCallService: toolCallService,
      );
      final container = await _createContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId = await databaseHelper
          .insertGroup(ChatGroup(title: 'projection group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'projection group');

      final turnRepository = ChatTurnRepository(databaseHelper);
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '先搜一次，再确认一次空查询。',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;

      await _consumeEventStream(
        container: container,
        groupId: groupId,
        traceTurnId: 'trace-tool-error-after-confirm',
        agentTurnId: turnId,
        stream: harness.runTurn(
          turn: turn,
          config: ChatConfig(systemPrompt: ''),
        ),
      );

      final pending = container.read(activePendingToolConfirmationProvider);
      expect(pending, isNotNull);

      await container.read(chatSendCoordinatorProvider).confirmToolInvocation(
            pending!.message,
            trustTool: true,
          );

      final errorMessage = container
          .read(messagesProvider)
          .where((message) =>
              message.contentType == MessageContentType.toolResult &&
              message.text == '搜索历史记录失败')
          .last;
      expect(
        errorMessage.payloadJson?['toolAccess']?['executionPolicy'],
        'blocked',
      );
      expect(errorMessage.payloadJson?['errorMessage'], 'empty_query');
      expect(container.read(activePendingToolConfirmationProvider), isNull);
      expect(
        container
            .read(messagesProvider)
            .where((message) =>
                message.role == MessageRole.assistant &&
                message.contentType == MessageContentType.plainText)
            .last
            .text,
        '我改用直接回答继续完成本轮。',
      );
      expect((await turnRepository.getTurn(turnId))!.status,
          ChatTurnStatus.completed);
    });

    test(
        'chat send flow projects visible failure for planner_no_terminal_decision',
        () async {
      final databaseHelper = _createTestDatabaseHelper();
      final toolPolicyService = await _createToolPolicyService();
      final planner = AgentPlannerService(
        llm: _QueuedDecisionLLM([
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'search_chat_history',
                arguments: {'query': '数据库版本', 'maxResults': 2},
                sequence: 0,
              ),
            ],
            assistantMessage: null,
            diagnosticCode: 'planner_action_call_tool',
            providerState: {'response_id': 'resp_search_6'},
            isTerminal: false,
          ),
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: '我已经拿到结果了，开始整理最终答复。',
            diagnosticCode: 'planner_needs_follow_up',
            providerState: {'response_id': 'resp_followup_6'},
            isTerminal: false,
          ),
        ]),
        availableTools: [
          _searchChatHistoryDefinition,
        ],
        toolPolicyService: toolPolicyService,
      );
      final toolCallService = _QueuedToolCallService(
        chatStorage: databaseHelper,
        definitions: {
          'search_chat_history': _searchChatHistoryDefinition,
        },
        queuedResultsByTool: {
          'search_chat_history': Queue.of([
            const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'search_chat_history',
                arguments: {'query': '数据库版本', 'maxResults': 2},
                status: ToolInvocationStatus.running,
                summary: '正在执行工具：搜索历史记录',
                requiresConfirmation: false,
              ),
              toolResult: ToolResult(
                toolName: 'search_chat_history',
                status: ToolExecutionStatus.success,
                summary: '已执行：搜索历史记录',
                data: {
                  'query': '数据库版本',
                  'matchCount': 1,
                },
              ),
            ),
          ]),
        },
      );
      final harness = _createHarness(
        databaseHelper: databaseHelper,
        planner: planner,
        toolCallService: toolCallService,
      );
      final container = await _createContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId = await databaseHelper
          .insertGroup(ChatGroup(title: 'projection group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'projection group');

      await container.read(chatControllerProvider).sendMessage('先查数据库版本，再继续');
      await Future<void>.delayed(const Duration(milliseconds: 40));

      final toolResultMessage = container
          .read(messagesProvider)
          .where((message) =>
              message.contentType == MessageContentType.toolResult &&
              message.text == '已执行：搜索历史记录')
          .last;
      expect(toolResultMessage.payloadJson?['data']?['query'], '数据库版本');

      final failureMessage = container
          .read(messagesProvider)
          .where((message) =>
              message.role == MessageRole.assistant &&
              message.status == MessageStatus.failed)
          .last;
      expect(
        failureMessage.text,
        '这轮工具执行已经结束，但模型没有产出最终答复，所以我先停在这里。你可以让我基于当前结果继续总结，或换一种更聚焦的问法再试一次。',
      );
      expect(container.read(sendPhaseProvider), ChatSendPhase.idle);
      expect(container.read(chatSendStateProvider).isGenerating, isFalse);

      final turnRepository = ChatTurnRepository(databaseHelper);
      final turns = await turnRepository.getTurnsByGroup(groupId);
      expect(turns.single.status, ChatTurnStatus.failed);
      expect(turns.single.errorMessage, 'planner_no_terminal_decision');
    });

    test('tool-use visible reasoning lands in waiting timeline projection',
        () async {
      final databaseHelper = _createTestDatabaseHelper();
      final toolPolicyService = await _createToolPolicyService();
      final planner = AgentPlannerService(
        llm: _QueuedDecisionLLM([
          const ModelTurnDecision(
            toolCalls: [
              ModelToolCall(
                toolName: 'create_reminder',
                arguments: {'title': '交周报'},
                sequence: 0,
              ),
            ],
            assistantMessage: '我先整理提醒参数。',
            visibleReasoning: '先确认这一步需要用户授权，再进入工具执行。',
            diagnosticCode: 'planner_action_call_tool',
            providerState: {'response_id': 'resp_reasoning_tool'},
            isTerminal: false,
          ),
        ]),
        availableTools: [
          _createReminderDefinition,
        ],
        toolPolicyService: toolPolicyService,
      );
      final toolCallService = _QueuedToolCallService(
        chatStorage: databaseHelper,
        definitions: {
          'create_reminder': _createReminderDefinition,
        },
        queuedResultsByTool: {
          'create_reminder': Queue.of([
            const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'create_reminder',
                arguments: {'title': '交周报'},
                status: ToolInvocationStatus.awaitingConfirmation,
                summary: '请确认执行工具：创建提醒',
                requiresConfirmation: true,
              ),
              toolResult: null,
            ),
          ]),
        },
      );
      final harness = _createHarness(
        databaseHelper: databaseHelper,
        planner: planner,
        toolCallService: toolCallService,
      );
      final container = await _createContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId = await databaseHelper
          .insertGroup(ChatGroup(title: 'projection group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'projection group');

      final turnRepository = ChatTurnRepository(databaseHelper);
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '先查一下再总结。',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;

      await _consumeEventStream(
        container: container,
        groupId: groupId,
        traceTurnId: 'trace-visible-reasoning',
        agentTurnId: turnId,
        stream: harness.runTurn(
          turn: turn,
          config: ChatConfig(systemPrompt: ''),
        ),
      );

      final assistantMessages = container
          .read(messagesProvider)
          .where((message) => message.role == MessageRole.assistant)
          .toList(growable: false);
      expect(
        assistantMessages.any(
          (message) =>
              message.reasoningContent == '先确认这一步需要用户授权，再进入工具执行。' &&
              message.payloadJson?['reasoningScope'] == 'tool_use',
        ),
        isTrue,
      );

      final projection = container.read(chatTimelineProjectionProvider);
      expect(
        projection.assistantBlocks.any(
          (block) =>
              block.type == AssistantTurnBlockType.analysis &&
              block.reasoningText == '先确认这一步需要用户授权，再进入工具执行。' &&
              block.payload?['reasoningScope'] == 'tool_use',
        ),
        isTrue,
      );
      expect(
        container.read(activePendingToolConfirmationProvider),
        isNotNull,
      );
      expect((await turnRepository.getTurn(turnId))!.status,
          ChatTurnStatus.awaitingToolConfirmation);
    });

    test('final-answer visible reasoning lands in final timeline block',
        () async {
      final databaseHelper = _createTestDatabaseHelper();
      final toolPolicyService = await _createToolPolicyService();
      final planner = AgentPlannerService(
        llm: _QueuedDecisionLLM([
          const ModelTurnDecision(
            toolCalls: [],
            assistantMessage: '根据已有记录，这是整理后的最终答复。',
            visibleReasoning: '资料已经足够，可以直接汇总。',
            diagnosticCode: 'planner_action_respond',
            providerState: {'response_id': 'resp_reasoning_final'},
            isTerminal: true,
          ),
        ]),
        availableTools: const [],
        toolPolicyService: toolPolicyService,
      );
      final toolCallService = _QueuedToolCallService(
        chatStorage: databaseHelper,
        definitions: const {},
        queuedResultsByTool: const {},
      );
      final harness = _createHarness(
        databaseHelper: databaseHelper,
        planner: planner,
        toolCallService: toolCallService,
      );
      final container = await _createContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId = await databaseHelper
          .insertGroup(ChatGroup(title: 'projection group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'projection group');

      final turnRepository = ChatTurnRepository(databaseHelper);
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '直接总结一下。',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;

      await _consumeEventStream(
        container: container,
        groupId: groupId,
        traceTurnId: 'trace-visible-final-reasoning',
        agentTurnId: turnId,
        stream: harness.runTurn(
          turn: turn,
          config: ChatConfig(systemPrompt: ''),
        ),
      );

      final projection = container.read(chatTimelineProjectionProvider);
      expect(
        projection.assistantBlocks.any(
          (block) =>
              block.type == AssistantTurnBlockType.finalResponse &&
              block.reasoningText == '资料已经足够，可以直接汇总。' &&
              block.text == '根据已有记录，这是整理后的最终答复。',
        ),
        isTrue,
      );
      expect((await turnRepository.getTurn(turnId))!.status,
          ChatTurnStatus.completed);
    });

    test('skill tool result is visible to the next planner iteration',
        () async {
      final databaseHelper = _createTestDatabaseHelper();
      final toolPolicyService = await _createToolPolicyService();
      final queuedLlm = _QueuedDecisionLLM([
        const ModelTurnDecision(
          toolCalls: [
            ModelToolCall(
              toolName: 'skill',
              providerCallId: 'call_skill_1',
              arguments: {'skill': 'edge-to-edge'},
              sequence: 0,
            ),
          ],
          assistantMessage: null,
          diagnosticCode: 'planner_action_call_tool',
          providerStyle: ChatTurnProviderStyle.openaiChatCompletions,
          providerState: {
            'response_id': 'resp_skill_1',
            'raw_assistant_message': {
              'role': 'assistant',
              'tool_calls': [
                {
                  'id': 'call_skill_1',
                  'type': 'function',
                  'function': {
                    'name': 'skill',
                    'arguments': '{"skill":"edge-to-edge"}',
                  },
                },
              ],
            },
          },
          isTerminal: false,
        ),
        const ModelTurnDecision(
          toolCalls: [],
          assistantMessage: '我会按 Android edge-to-edge 指南处理。',
          diagnosticCode: 'planner_action_respond',
          providerState: {'response_id': 'resp_final_skill'},
          isTerminal: true,
        ),
      ]);
      const skillDefinition = ToolDefinition(
        name: 'skill',
        title: 'Skill',
        descriptionForModel: 'Load an installed skill.',
        argumentSchema: ToolArgumentSchema(
          properties: {
            'skill': ToolArgumentProperty.string(
              description: 'Skill name.',
            ),
          },
          required: ['skill'],
        ),
      );
      final planner = AgentPlannerService(
        llm: queuedLlm,
        availableTools: const [skillDefinition],
        toolPolicyService: toolPolicyService,
      );
      final toolCallService = _QueuedToolCallService(
        chatStorage: databaseHelper,
        definitions: const {'skill': skillDefinition},
        queuedResultsByTool: {
          'skill': Queue.of([
            const ToolPreparationResult(
              toolInvocation: ToolInvocation(
                toolName: 'skill',
                arguments: {'skill': 'edge-to-edge'},
                status: ToolInvocationStatus.running,
                summary: '正在执行工具：Skill',
                requiresConfirmation: false,
              ),
              toolResult: ToolResult(
                toolName: 'skill',
                status: ToolExecutionStatus.success,
                summary: 'Skill loaded: edge-to-edge',
                data: {
                  'skillId': 'edge-to-edge',
                  'name': 'edge-to-edge',
                  'qualifiedPath': '/skills/installed/edge-to-edge',
                  'baseDirectory': '/skills/installed/edge-to-edge',
                  'instructionBody': 'Use Android edge-to-edge guidance.',
                },
              ),
            ),
          ]),
        },
      );
      final harness = _createHarness(
        databaseHelper: databaseHelper,
        planner: planner,
        toolCallService: toolCallService,
      );
      final container = await _createContainer(
        databaseHelper: databaseHelper,
        harness: harness,
      );
      addTearDown(container.dispose);

      final groupId = await databaseHelper
          .insertGroup(ChatGroup(title: 'projection group'));
      container.read(currentGroupProvider.notifier).state =
          ChatGroup(id: groupId, title: 'projection group');

      final turnRepository = ChatTurnRepository(databaseHelper);
      final eventRepository = ChatEventRepository(databaseHelper);
      final turnId = await turnRepository.createTurn(
        ChatTurn(
          groupId: groupId,
          status: ChatTurnStatus.running,
          userInput: '启用 edge-to-edge skill 后继续。',
        ),
      );
      final turn = (await turnRepository.getTurn(turnId))!;

      await _consumeEventStream(
        container: container,
        groupId: groupId,
        traceTurnId: 'trace-skill-projection',
        agentTurnId: turnId,
        stream: harness.runTurn(
          turn: turn,
          config: ChatConfig(systemPrompt: ''),
        ),
      );

      final transcript = await eventRepository.listEventsByTurn(turnId);
      expect(
        transcript.any(
          (event) =>
              event.eventType == ChatEventType.toolResult &&
              event.payloadJson?['toolName'] == 'skill' &&
              event.payloadJson?['providerCallId'] == 'call_skill_1',
        ),
        isTrue,
      );
      expect(queuedLlm.capturedMessages, hasLength(greaterThanOrEqualTo(2)));
      final secondPlannerContext = queuedLlm.capturedMessages[1]
          .map((message) => message.text)
          .join('\n');
      expect(secondPlannerContext, contains('### Skill: edge-to-edge'));
      expect(
        secondPlannerContext,
        contains(
            'Base directory for this skill: /skills/installed/edge-to-edge'),
      );
      expect(
        container.read(messagesProvider).any(
              (message) =>
                  message.role == MessageRole.assistant &&
                  message.text == '我会按 Android edge-to-edge 指南处理。',
            ),
        isTrue,
      );
    });
  });
}

int _testDatabaseCounter = 0;

const _searchChatHistoryDefinition = ToolDefinition(
  name: 'search_chat_history',
  title: '搜索聊天记录',
  descriptionForModel: '当需要从当前对话历史中检索已有信息时使用。',
  argumentSchema: ToolArgumentSchema(
    properties: {
      'query': ToolArgumentProperty.string(description: '查询词'),
      'maxResults': ToolArgumentProperty.integer(description: '结果数量'),
    },
    required: ['query'],
  ),
);

const _createReminderDefinition = ToolDefinition(
  name: 'create_reminder',
  title: '创建提醒',
  descriptionForModel: '当用户明确要求创建提醒事项时使用。',
  argumentSchema: ToolArgumentSchema(
    properties: {
      'title': ToolArgumentProperty.string(description: '提醒标题'),
    },
    required: ['title'],
  ),
);

const _createCalendarEventDefinition = ToolDefinition(
  name: 'create_calendar_event',
  title: '创建日历事件',
  descriptionForModel: '当用户明确要求创建日历事件时使用。',
  argumentSchema: ToolArgumentSchema(
    properties: {
      'title': ToolArgumentProperty.string(description: '事件标题'),
      'startAt': ToolArgumentProperty.string(description: '开始时间'),
    },
    required: ['title', 'startAt'],
  ),
);

DatabaseHelper _createTestDatabaseHelper() {
  _testDatabaseCounter += 1;
  return DatabaseHelper(
    databaseName:
        'simulated_turn_projection_${DateTime.now().microsecondsSinceEpoch}_$_testDatabaseCounter.db',
  );
}

Future<ToolPolicyService> _createToolPolicyService() async {
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  return ToolPolicyService(
    repository: AppSettingsRepository(
      preferences,
      localDefaultsLoader: () async => null,
    ),
  );
}

TurnHarness _createHarness({
  required DatabaseHelper databaseHelper,
  required AgentPlannerService planner,
  required ToolCallService toolCallService,
  FollowUpDispatchQueue? followUps,
  SessionContextService? sessionContextService,
  AgentLoopLimits limits = const AgentLoopLimits(maxIterations: 6),
}) {
  final eventRepository = ChatEventRepository(databaseHelper);
  return TurnHarness(
    plannerService: planner,
    followUpDispatchQueue: followUps,
    sessionContextService: sessionContextService,
    turnRepository: ChatTurnRepository(databaseHelper),
    turnStepRepository: ChatTurnStepRepository(databaseHelper),
    eventRepository: eventRepository,
    transcriptBuilderService: TranscriptBuilderService(
      eventRepository: eventRepository,
    ),
    turnVerifier: _AlwaysStopVerifier(),
    toolCallService: toolCallService,
    chatStorage: databaseHelper,
    limits: limits,
  );
}

Future<ProviderContainer> _createContainer({
  required DatabaseHelper databaseHelper,
  TurnHarness? harness,
  TurnHarness Function(int groupId)? harnessFactory,
  RuntimeUserContextService? runtimeContext,
  List<ChatSessionBackend> additionalBackends = const [],
}) async {
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  final settingsRepository = AppSettingsRepository(
    preferences,
    localDefaultsLoader: () async => null,
  );
  return ProviderContainer(
    overrides: [
      databaseProvider.overrideWith((ref) => databaseHelper),
      if (runtimeContext != null)
        runtimeUserContextServiceProvider.overrideWithValue(runtimeContext),
      sharedPreferencesProvider.overrideWith((ref) => preferences),
      appSettingsRepositoryProvider.overrideWith((ref) => settingsRepository),
      turnHarnessFactoryProvider.overrideWith(
        (ref) => harnessFactory ?? (_) => harness!,
      ),
      chatServiceProvider
          .overrideWith((ref) => ChatService(llm: _NoopBaseLLM())),
      if (additionalBackends.isNotEmpty)
        chatSessionBackendRegistryProvider.overrideWith(
          (ref) => ChatBackendRegistry([
            LocalAgentSessionBackend(
              ref,
              sendCoordinatorReader: () =>
                  ref.read(chatSendCoordinatorProvider),
            ),
            ...additionalBackends,
          ]),
        ),
    ],
  );
}

class _FakeChatSessionBackend implements ChatSessionBackend {
  _FakeChatSessionBackend({this.historyPageSize = 20});

  final int historyPageSize;
  final Completer<void> executionStarted = Completer<void>();
  final Map<int, List<ChatMessage>> _history = {};
  final Map<int, ChatMessage> _activeAssistantMessages = {};
  final Map<int, Completer<void>> _completionBySession = {};
  final List<ChatBackendInteractionReference> resolvedInteractions = [];
  int _nextMessageId = -100;

  void seedHistory(int sessionId, List<ChatMessage> messages) {
    _history[sessionId] = List<ChatMessage>.from(messages);
    if (messages.isNotEmpty) {
      final minId = messages
          .map((message) => message.id ?? 0)
          .reduce((left, right) => left < right ? left : right);
      _nextMessageId = minId - 1;
    }
  }

  @override
  String get backendId => 'fake';

  @override
  ChatBackendCapabilities capabilitiesFor(ChatBackendSession session) =>
      const ChatBackendCapabilities(
        canStop: true,
        canQueueInput: false,
        canSteer: false,
        canConfirmTools: false,
        canAnswerQuestions: false,
        canPaginateHistory: true,
        canAttachFiles: false,
        hasStreamingPreview: false,
      );

  @override
  Future<ChatBackendHistoryPage> loadHistory(
    ChatBackendSession session, {
    String? cursor,
    required int limit,
  }) async {
    final messages = _history[session.appSessionId] ?? const <ChatMessage>[];
    final offset = int.tryParse(cursor ?? '0') ?? 0;
    final end = (offset + historyPageSize).clamp(0, messages.length);
    return ChatBackendHistoryPage(
      messages: List.unmodifiable(messages.sublist(offset, end)),
      nextCursor: end < messages.length ? '$end' : null,
    );
  }

  @override
  Future<void> deleteSession(ChatBackendSession session) async {
    final active = _completionBySession[session.appSessionId];
    if (active != null && !active.isCompleted) active.complete();
    _history.remove(session.appSessionId);
  }

  @override
  Future<void> sendMessage(
    ChatBackendSession session,
    SendMessageRequest request,
    ChatBackendPresentationSink presentation, {
    required void Function() onTurnCompleted,
  }) async {
    final history = _history.putIfAbsent(session.appSessionId, () => []);
    final user = ChatMessage(
      id: _nextMessageId--,
      text: request.text,
      role: MessageRole.user,
      status: MessageStatus.completed,
    );
    final assistant = ChatMessage(
      id: _nextMessageId--,
      text: 'partial external output',
      role: MessageRole.assistant,
      status: MessageStatus.generating,
    );
    history.addAll([user, assistant]);
    _activeAssistantMessages[session.appSessionId] = assistant;
    presentation.addMessage(user);
    presentation.addMessage(assistant);
    presentation.setStreamingPreview(
      RuntimeStreamingPreviewState(
        messages: [
          RuntimeStreamingPreviewMessage(
            messageId: 'fake-preview-${session.appSessionId}',
            createdAt: DateTime.utc(2025),
            updatedAt: DateTime.utc(2025),
            streamTurnId: 'fake-run-${session.appSessionId}',
            blocks: [
              RuntimeStreamingPreviewBlock(
                contentBlockId: 'fake-text-${session.appSessionId}',
                blockType: StreamingContentBlockType.text,
                createdAt: DateTime.utc(2025),
                updatedAt: DateTime.utc(2025),
                text: 'partial external output',
              ),
            ],
          ),
        ],
      ),
    );
    presentation.setExecutionState(ChatBackendExecutionState.streaming);

    final completion = Completer<void>();
    _completionBySession[session.appSessionId] = completion;
    final interaction = ChatBackendInteractionReference(
      backendId: backendId,
      appSessionId: session.appSessionId,
      executionId: 'fake-run-${session.appSessionId}',
      interactionId: 'fake-interaction-${session.appSessionId}',
      kind: 'fake_approval',
      messageId: assistant.id,
    );
    presentation.setPendingInteractions([
      ChatBackendPendingInteraction(
        reference: interaction,
        title: 'Continue fake execution?',
        prompt: 'The fake backend is holding its run for an interaction.',
        actions: const ['continue'],
      ),
    ]);
    presentation.setExecutionState(
      ChatBackendExecutionState.awaitingInteraction,
    );
    if (!executionStarted.isCompleted) executionStarted.complete();

    await completion.future;
    _completionBySession.remove(session.appSessionId);
    _activeAssistantMessages.remove(session.appSessionId);
    if (assistant.status == MessageStatus.interrupted) return;
    assistant
      ..text = 'external answer'
      ..status = MessageStatus.completed;
    presentation.replaceMessage(assistant);
    presentation.setStreamingPreview(const RuntimeStreamingPreviewState());
    presentation.setPendingInteractions(const []);
    presentation.setExecutionState(ChatBackendExecutionState.idle);
    onTurnCompleted();
  }

  @override
  Future<void> stop(
    ChatBackendSession session,
    ChatBackendPresentationSink presentation,
  ) async {
    final assistant = _activeAssistantMessages[session.appSessionId];
    if (assistant != null) {
      assistant.status = MessageStatus.interrupted;
      presentation.replaceMessage(assistant);
    }
    presentation.setStreamingPreview(const RuntimeStreamingPreviewState());
    presentation.setPendingInteractions(const []);
    presentation.setExecutionState(ChatBackendExecutionState.idle);
    final completion = _completionBySession[session.appSessionId];
    if (completion != null && !completion.isCompleted) completion.complete();
  }

  @override
  Future<void> resolveInteraction(
    ChatBackendSession session,
    ChatBackendInteractionReference interaction, {
    required String action,
    Map<String, Object?> payload = const {},
    required ChatBackendPresentationSink presentation,
  }) async {
    if (interaction.backendId != backendId ||
        interaction.appSessionId != session.appSessionId ||
        interaction.executionId != 'fake-run-${session.appSessionId}' ||
        interaction.interactionId !=
            'fake-interaction-${session.appSessionId}') {
      return;
    }
    resolvedInteractions.add(interaction);
    if (action == 'continue') {
      final completion = _completionBySession[session.appSessionId];
      if (completion != null && !completion.isCompleted) completion.complete();
    }
  }
}

Future<void> _consumeEventStream({
  required ProviderContainer container,
  required int groupId,
  required String traceTurnId,
  required int agentTurnId,
  required Stream<ChatEvent> stream,
}) async {
  final factory = container.read(_agentEventProcessorFactoryProvider);
  final processor = factory(
    groupId: groupId,
    traceTurnId: traceTurnId,
    agentTurnId: agentTurnId,
  );
  try {
    await for (final event in stream) {
      await processor.handle(event);
    }
  } finally {
    await processor.dispose();
  }
}

class _AlwaysStopVerifier extends TurnVerifier {
  @override
  Future<StopVerificationResult> verifyCanStop({
    required ChatTurn turn,
    required List<ChatEvent> transcript,
    List<ChatTurnStep> steps = const [],
    required String latestAssistantText,
    required AgentLoopLimits limits,
  }) async {
    return const StopVerificationResult(
      canStop: true,
      reason: 'assistant_completed',
    );
  }
}

class _QueuedDecisionLLM extends BaseLLM {
  _QueuedDecisionLLM(List<ModelTurnDecision> decisions)
      : _decisions = Queue.of(decisions);

  final Queue<ModelTurnDecision> _decisions;
  final List<List<PlannerContextCarrier>> capturedCarriers = [];
  final List<List<ChatMessage>> capturedMessages = [];
  Future<void> Function(ChatConfig config)? beforeReply;

  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'queued-test-llm';

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    capturedCarriers.add(List.unmodifiable(carriers));
    capturedMessages.add(List<ChatMessage>.unmodifiable([
      for (final c in carriers)
        if (c is SyntheticCarrier)
          ChatMessage(
            text: c.content,
            role: c.role == SyntheticRole.user
                ? MessageRole.user
                : c.role == SyntheticRole.system
                    ? MessageRole.system
                    : MessageRole.user,
          )
        else if (c is RawAssistantCarrier)
          ChatMessage(
            text: (c.rawJson['content'] as String?) ?? '',
            role: MessageRole.assistant,
          ),
    ]));
    await beforeReply?.call(config);
    if (_decisions.isEmpty) {
      throw StateError('No queued decisions left');
    }
    return _decisions.removeFirst();
  }

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async {
    return 'summary';
  }
}

class _QueuedToolCallService extends ToolCallService {
  _QueuedToolCallService({
    required DatabaseHelper chatStorage,
    required Map<String, ToolDefinition> definitions,
    required Map<String, Queue<ToolPreparationResult>> queuedResultsByTool,
  })  : _definitions = definitions,
        _queuedResultsByTool = queuedResultsByTool,
        super(toolExecutor: ToolExecutor(chatStorage: chatStorage));

  final Map<String, ToolDefinition> _definitions;
  final Map<String, Queue<ToolPreparationResult>> _queuedResultsByTool;

  @override
  ToolDefinition? findDefinition(String toolName) {
    return _definitions[toolName];
  }

  @override
  Future<ToolPreparationResult> executeToolInvocation({
    required int groupId,
    required ToolInvocation invocation,
    bool trustTool = false,
    String? turnId,
    List<ChatEvent> currentTurnEvents = const <ChatEvent>[],
    LLMConfig? sideRuntimeConfigOverride,
    bool sideModelUnavailable = false,
    LocalAgentToolExecution? localAgentExecution,
    bool Function()? isCancellationRequested,
    ToolExecutionStartedCallback? onExecutionStarted,
  }) async {
    final queue = _queuedResultsByTool[invocation.toolName];
    if (queue == null || queue.isEmpty) {
      throw StateError('No queued tool result for ${invocation.toolName}');
    }
    final result = queue.removeFirst();
    if (result.executionStarted &&
        onExecutionStarted != null &&
        result.toolInvocation != null &&
        result.toolAccess != null) {
      await onExecutionStarted(
        invocation: result.toolInvocation!,
        toolAccess: result.toolAccess!,
      );
    }
    return result;
  }
}

class _NoopBaseLLM extends BaseLLM {
  @override
  Map<String, dynamic> get config => const {};

  @override
  String getModelName(ChatConfig config) => 'noop';

  @override
  Future<String> summarizeConversation(List<ChatMessage> messages) async {
    return 'summary';
  }
}

class _GatedDecisionLLM extends _NoopBaseLLM {
  _GatedDecisionLLM(List<int> groups)
      : started = {for (final group in groups) group: Completer<void>()},
        finish = {for (final group in groups) group: Completer<void>()};

  final Map<int, Completer<void>> started;
  final Map<int, Completer<void>> finish;

  @override
  Future<ModelTurnDecision?> planTurnDecision({
    required List<PlannerContextCarrier> carriers,
    required ChatTurnProviderStyle activeApiStyle,
    required bool currentTurnRunning,
    required ChatConfig config,
    required List availableTools,
    void Function(LlmRetryProgress progress)? onRetryScheduled,
  }) async {
    final run = config.run!;
    final groupId = run.groupId;
    config.onPlannerRuntimeStream?.call(
      StreamingMessageStartEvent(messageId: 'preview-$groupId'),
    );
    started[groupId]!.complete();
    await Future.any([finish[groupId]!.future, run.cancellationRequested]);
    return ModelTurnDecision(
      toolCalls: const [],
      assistantMessage: 'answer $groupId',
      diagnosticCode: 'planner_action_respond',
      providerState: const {},
      isTerminal: true,
    );
  }
}
