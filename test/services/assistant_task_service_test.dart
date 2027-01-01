import 'dart:async';

import 'package:ai_chat/database/database_helper.dart';
import 'package:ai_chat/models/agent/chat_turn_step.dart';
import 'package:ai_chat/models/chat/chat_attachment.dart';
import 'package:ai_chat/models/chat_event.dart';
import 'package:ai_chat/models/chat_message.dart';
import 'package:ai_chat/models/chat_turn.dart';
import 'package:ai_chat/models/response/message_content_type.dart';
import 'package:ai_chat/models/tool/tool_invocation.dart';
import 'package:ai_chat/models/tool/tool_result.dart';
import 'package:ai_chat/repositories/assistant_task_repository.dart';
import 'package:ai_chat/repositories/chat_event_repository.dart';
import 'package:ai_chat/repositories/chat_turn_repository.dart';
import 'package:ai_chat/services/agent_run_manager.dart';
import 'package:ai_chat/services/assistant_task_service.dart';
import 'package:ai_chat/services/session_runtime_marker_service.dart';
import 'package:ai_chat/storage/chat_storage.dart';
import 'package:ai_chat/storage/web_chat_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  for (final web in [false, true]) {
    group(web ? 'Web AssistantTaskService' : 'SQLite AssistantTaskService', () {
      late ChatStorage storage;
      late AssistantTaskRepository repository;
      late ChatTurnRepository turns;
      late ChatEventRepository events;
      late AgentRunManager runs;
      late List<({int groupId, int requestId, String prompt})> dispatches;
      late Map<int, List<ChatAttachment>> dispatchedAttachments;
      late Future<void> Function(int groupId, int requestId, String prompt)
          dispatchBehavior;
      late AssistantTaskService service;

      setUp(() async {
        if (web) {
          SharedPreferences.setMockInitialValues({});
          final webStorage =
              WebChatStorage(await SharedPreferences.getInstance());
          storage = webStorage;
          repository = AssistantTaskRepository.web(webStorage);
        } else {
          final filename =
              'assistant-service-${DateTime.now().microsecondsSinceEpoch}.db';
          final sqlite = DatabaseHelper(databaseName: filename);
          final db = await sqlite.database;
          addTearDown(() async {
            if (db.isOpen) await db.close();
            await databaseFactory
                .deleteDatabase(p.join(await getDatabasesPath(), filename));
          });
          storage = sqlite;
          repository = AssistantTaskRepository(sqlite);
        }
        turns = ChatTurnRepository(storage);
        events = ChatEventRepository(storage);
        runs = AgentRunManager(maxConcurrentRuns: 2);
        dispatches = [];
        dispatchBehavior = (groupId, requestId, prompt) async {
          dispatches.add((
            groupId: groupId,
            requestId: requestId,
            prompt: prompt,
          ));
        };
        dispatchedAttachments = {};
        service = AssistantTaskService(
          repository: repository,
          turns: turns,
          events: events,
          runs: runs,
          dispatch: ({
            required groupId,
            required requestId,
            required prompt,
            attachments = const [],
          }) async {
            dispatchedAttachments[requestId] = attachments;
            await dispatchBehavior(groupId, requestId, prompt);
          },
        );
        addTearDown(service.dispose);
      });

      Future<({int taskId, int groupId, int requestId})> createDelegatedTask({
        required int homeId,
        String title = 'Research fares',
        String prompt = 'Compare weekend train passes',
      }) async {
        final originTurnId = await storage.insertTurn(ChatTurn(
          groupId: homeId,
          status: ChatTurnStatus.running,
          userInput: prompt,
        ));
        final stepId = await storage.insertTurnStep(ChatTurnStep(
          turnId: originTurnId,
          stepIndex: 0,
          toolName: 'delegate_assistant_task',
          toolArgsJson: const {},
          status: ChatTurnStepStatus.running,
        ));
        final receipt = await service.delegate(
          assistantGroupId: homeId,
          sourceTurnId: originTurnId,
          callId: '$originTurnId:$stepId',
          prompt: prompt,
          title: title,
          ownsExecution: () => true,
        );
        await pumpEventQueue();
        final task = (await repository.getTask(
          assistantGroupId: homeId,
          taskId: receipt.taskId,
        ))!;
        return (
          taskId: task.id,
          groupId: task.groupId,
          requestId: task.latestRequestId,
        );
      }

      test(
          'readResult reads durable turn output, ignores UI messages, and follows compaction',
          () async {
        expect(await service.readResult(1), isNull);
        final home = await service.openHome();
        final created = await createDelegatedTask(homeId: home.id!);

        // Insert a conflicting UI message to verify readResult never reads UI rows.
        await storage.insertMessage(
          ChatMessage(
            text: 'STALE UI MESSAGE MUST NOT BE READ',
            role: MessageRole.assistant,
            status: MessageStatus.completed,
          ),
          created.groupId,
        );

        final rootTurnId = await storage.insertTurn(ChatTurn(
          groupId: created.groupId,
          status: ChatTurnStatus.completed,
          userInput: 'Compare weekend train passes',
          stopReason: ChatTurn.compactionContinuationReason,
        ));
        await service.markDispatched(created.requestId, rootTurnId);

        // Before continuation turn exists, status is running.
        final midCompaction = await service.readResult(created.taskId);
        expect(midCompaction?.status, AssistantTaskViewStatus.running);
        expect(midCompaction?.resultText, isNull);

        await events.appendToolResult(
          turnId: rootTurnId,
          groupId: created.groupId,
          content: 'Fetched tariff page',
          payloadJson: const ToolResult(
            toolName: 'fetch_webpage',
            status: ToolExecutionStatus.success,
            summary: 'Fetched tariff page',
            data: {
              'url': 'https://rail.example/tariff',
              'title': 'Official Rail Tariff',
            },
          ).toJson(),
        );

        final continuationTurnId = await storage.insertTurn(ChatTurn(
          groupId: created.groupId,
          status: ChatTurnStatus.completed,
          userInput: 'Compare weekend train passes',
          finalResponseText: '  Weekend pass is 15 EUR.\nCovers regional rail. ',
          providerStateJson: {
            'runtime_context': {
              'compacted_user_updates': {'turnId': rootTurnId},
            },
          },
        ));
        await events.appendToolResult(
          turnId: continuationTurnId,
          groupId: created.groupId,
          content: 'Created comparison chart',
          payloadJson: const ToolResult(
            toolName: 'create_visualization',
            status: ToolExecutionStatus.success,
            summary: 'Created comparison chart',
            data: {
              'artifactId': 'art-1',
              'title': 'Fare Comparison Chart',
            },
          ).toJson(),
        );

        final result = await service.readResult(created.taskId);
        expect(result, isNotNull);
        expect(result!.taskId, created.taskId);
        expect(result.title, 'Research fares');
        expect(result.status, AssistantTaskViewStatus.completed);
        expect(
          result.resultText,
          'Weekend pass is 15 EUR.\nCovers regional rail.',
        );
        expect(result.truncated, isFalse);
        expect(result.errorReason, isNull);
        expect(
          result.sources,
          ['Official Rail Tariff', 'Fare Comparison Chart'],
        );

        final view = (await service.find(created.taskId))!;
        expect(view.status, AssistantTaskViewStatus.completed);
        expect(
          view.resultPreview,
          'Weekend pass is 15 EUR. Covers regional rail.',
        );
        expect(view.canCancel, isFalse);
        expect(view.canRetry, isFalse);

        // Deleted worker group becomes unreadable.
        await storage.deleteGroup(created.groupId);
        expect(await service.readResult(created.taskId), isNull);
      });

      test('readResult falls back to finalAnswer event and bounds long output',
          () async {
        final home = await service.openHome();
        final created = await createDelegatedTask(homeId: home.id!);
        final turnId = await storage.insertTurn(ChatTurn(
          groupId: created.groupId,
          status: ChatTurnStatus.completed,
          userInput: 'Compare weekend train passes',
        ));
        await service.markDispatched(created.requestId, turnId);
        final longText = '字' * (AssistantTaskService.maxResultRunes + 80);
        await events.appendFinalAnswer(
          turnId: turnId,
          groupId: created.groupId,
          content: longText,
        );

        final result = (await service.readResult(created.taskId))!;
        expect(result.status, AssistantTaskViewStatus.completed);
        expect(result.truncated, isTrue);
        expect(
          result.resultText!.runes.length,
          AssistantTaskService.maxResultRunes,
        );

        final view = (await service.find(created.taskId))!;
        expect(
          view.resultPreview!.runes.length,
          AssistantTaskService.maxPreviewRunes,
        );
        expect(view.resultPreview, endsWith('…'));
      });

      test(
          'cancelTask handles running, queued, awaitingUser, and terminal tasks idempotently',
          () async {
        final home = await service.openHome();
        var notifications = 0;
        service.addListener(() => notifications++);

        // 1. Queued request with no active run.
        final queuedTask = await createDelegatedTask(
          homeId: home.id!,
          title: 'Queued task',
        );
        expect((await service.find(queuedTask.taskId))!.canCancel, isTrue);
        expect((await service.find(queuedTask.taskId))!.canRetry, isFalse);
        notifications = 0;
        expect(await service.cancelTask(queuedTask.taskId), isTrue);
        expect(notifications, 1);
        final afterQueueCancel = (await service.find(queuedTask.taskId))!;
        expect(afterQueueCancel.status, AssistantTaskViewStatus.interrupted);
        expect(afterQueueCancel.canCancel, isFalse);
        expect(afterQueueCancel.canRetry, isTrue);
        expect(
          (await service.readResult(queuedTask.taskId))!.errorReason,
          'handoff_interrupted',
        );
        // Second cancel is an idempotent no-op.
        expect(await service.cancelTask(queuedTask.taskId), isFalse);
        expect(notifications, 1);

        // 2. Active running AgentRun.
        final runningTask = await createDelegatedTask(
          homeId: home.id!,
          title: 'Running task',
        );
        final runningTurnId = await storage.insertTurn(ChatTurn(
          groupId: runningTask.groupId,
          status: ChatTurnStatus.running,
          userInput: 'Compare weekend train passes',
        ));
        await service.markDispatched(runningTask.requestId, runningTurnId);
        final started = Completer<void>();
        final release = Completer<void>();
        final run = runs.start(
          groupId: runningTask.groupId,
          execute: (run) async {
            run.bindTurn(runningTurnId);
            started.complete();
            await release.future;
            return AgentRunOutcome.cancelled;
          },
        )!;
        await started.future;
        notifications = 0;
        expect((await service.find(runningTask.taskId))!.canCancel, isTrue);
        expect(await service.cancelTask(runningTask.taskId), isTrue);
        expect(run.isCancellationRequested, isTrue);
        expect(notifications, 1);
        // Cancelling again while already cancelling is a no-op.
        expect(await service.cancelTask(runningTask.taskId), isFalse);
        release.complete();
        await run.done;

        // 3. Suspended awaitingUser turn.
        final waitingTask = await createDelegatedTask(
          homeId: home.id!,
          title: 'Waiting task',
        );
        final waitingTurnId = await storage.insertTurn(ChatTurn(
          groupId: waitingTask.groupId,
          status: ChatTurnStatus.awaitingUserInteraction,
          userInput: 'Ask format',
        ));
        await service.markDispatched(waitingTask.requestId, waitingTurnId);
        runs.restoreSuspendedTurn(
          groupId: waitingTask.groupId,
          turnId: waitingTurnId,
        );
        expect((await service.find(waitingTask.taskId))!.status,
            AssistantTaskViewStatus.awaitingUser);
        expect((await service.find(waitingTask.taskId))!.canCancel, isTrue);
        expect(await service.cancelTask(waitingTask.taskId), isTrue);
        expect(runs.mainTurnForGroup(waitingTask.groupId), isNull);
        expect(
          (await turns.getTurn(waitingTurnId))!.status,
          ChatTurnStatus.cancelled,
        );
        final cancelledView = (await service.find(waitingTask.taskId))!;
        expect(cancelledView.status, AssistantTaskViewStatus.interrupted);
        expect(cancelledView.canRetry, isTrue);
        expect(
          (await service.readResult(waitingTask.taskId))!.errorReason,
          'cancelled_by_user',
        );

        // 4. Unknown task ID.
        expect(await service.cancelTask(99999), isFalse);
      });

      test('retryTask retries interrupted and failed tasks and never runs on restore',
          () async {
        final home = await service.openHome();
        final created = await createDelegatedTask(
          homeId: home.id!,
          prompt: 'Summarize rail options',
        );
        dispatches.clear();

        // Simulate startup restore: marks abandoned queued request interrupted without dispatching.
        await service.restore();
        await pumpEventQueue();
        expect(dispatches, isEmpty);
        final interrupted = (await service.find(created.taskId))!;
        expect(interrupted.status, AssistantTaskViewStatus.interrupted);
        expect(interrupted.canRetry, isTrue);

        // Explicit user retry persists new queued request and hands off.
        expect(await service.retryTask(created.taskId), isTrue);
        await pumpEventQueue();
        expect(dispatches, hasLength(1));
        expect(dispatches.single.groupId, created.groupId);
        expect(dispatches.single.prompt, 'Summarize rail options');
        expect(dispatches.single.requestId, isNot(created.requestId));

        // Cannot retry while queued.
        expect(await service.retryTask(created.taskId), isFalse);

        // Bind to a failed turn, verify failure preview/readback, then retry again.
        final failedTurnId = await storage.insertTurn(ChatTurn(
          groupId: created.groupId,
          status: ChatTurnStatus.failed,
          userInput: 'Summarize rail options',
          errorMessage: 'upstream_rate_limited',
        ));
        await service.markDispatched(
          dispatches.single.requestId,
          failedTurnId,
        );
        final failedView = (await service.find(created.taskId))!;
        expect(failedView.status, AssistantTaskViewStatus.failed);
        expect(failedView.resultPreview, 'upstream_rate_limited');
        expect(failedView.canRetry, isTrue);
        expect(
          (await service.readResult(created.taskId))!.errorReason,
          'upstream_rate_limited',
        );

        // Active run blocks retry even if turn was previously failed.
        final blocker = Completer<void>();
        final activeRun = runs.start(
          groupId: created.groupId,
          execute: (_) async {
            await blocker.future;
            return AgentRunOutcome.completed;
          },
        )!;
        expect(await service.retryTask(created.taskId), isFalse);
        blocker.complete();
        await activeRun.done;

        // Dispatch failure transitions the retry back to interrupted.
        dispatchBehavior = (groupId, requestId, prompt) async {
          throw StateError('transient dispatch failure');
        };
        expect(await service.retryTask(created.taskId), isTrue);
        await pumpEventQueue();
        expect(
          (await service.find(created.taskId))!.status,
          AssistantTaskViewStatus.interrupted,
        );

        // Completed task cannot be retried.
        dispatchBehavior = (groupId, requestId, prompt) async {
          dispatches.add((
            groupId: groupId,
            requestId: requestId,
            prompt: prompt,
          ));
        };
        expect(await service.retryTask(created.taskId), isTrue);
        await pumpEventQueue();
        final doneTurnId = await storage.insertTurn(ChatTurn(
          groupId: created.groupId,
          status: ChatTurnStatus.completed,
          userInput: 'Summarize rail options',
          finalResponseText: 'All rail options summarized.',
        ));
        await service.markDispatched(dispatches.last.requestId, doneTurnId);
        expect(await service.retryTask(created.taskId), isFalse);
      });

      test(
          'forwards current-turn image and document attachments and preserves them across manual retry',
          () async {
        final home = await service.openHome();
        final homeId = home.id!;
        final imageAttachment = ChatAttachment.image(
          localId: 'home_img_1',
          fileName: 'chart.png',
          mimeType: 'image/png',
          status: ChatAttachmentStatus.ready,
          localPath: '/workspaces/.default/attachments/persisted/chart.png',
        );
        final pdfAttachment = ChatAttachment(
          localId: 'home_pdf_1',
          kind: ChatAttachmentKind.document,
          source: ChatAttachmentSource.localFile,
          fileName: 'report.pdf',
          mimeType: 'application/pdf',
          status: ChatAttachmentStatus.ready,
          providerFileRefJson: const {
            'text': 'Q4 revenue grew 24% year-over-year.',
            'truncated': false,
          },
        );
        final originTurnId = await storage.insertTurn(ChatTurn(
          groupId: homeId,
          status: ChatTurnStatus.running,
          userInput: '帮我后台分析这份财报和图表',
          providerStateJson: {
            SessionRuntimeMarkerService.runtimeContextKey: {
              'user_attachments': [
                imageAttachment.toJson(),
                pdfAttachment.toJson(),
              ],
            },
          },
        ));
        final stepWithAttachments = await storage.insertTurnStep(ChatTurnStep(
          turnId: originTurnId,
          stepIndex: 0,
          toolName: 'delegate_assistant_task',
          toolArgsJson: const {},
          status: ChatTurnStepStatus.running,
        ));
        final stepWithoutAttachments =
            await storage.insertTurnStep(ChatTurnStep(
          turnId: originTurnId,
          stepIndex: 1,
          toolName: 'delegate_assistant_task',
          toolArgsJson: const {},
          status: ChatTurnStepStatus.running,
        ));

        final withFiles = await service.delegate(
          assistantGroupId: homeId,
          sourceTurnId: originTurnId,
          callId: '$originTurnId:$stepWithAttachments',
          title: '财报深度分析',
          prompt: '结合附件中的财报和图表给出关键指标摘要',
          ownsExecution: () => true,
        );
        await pumpEventQueue();
        final firstDispatch = dispatches.last;
        final forwarded = dispatchedAttachments[firstDispatch.requestId]!;
        expect(forwarded, hasLength(2));
        expect(forwarded[0].kind, ChatAttachmentKind.image);
        expect(forwarded[0].localId, isNot('home_img_1'));
        expect(forwarded[0].localPath, imageAttachment.localPath);
        expect(forwarded[1].kind, ChatAttachmentKind.document);
        expect(forwarded[1].documentText, contains('Q4 revenue grew 24%'));

        // Explicit opt-out omits current-turn attachments.
        await service.delegate(
          assistantGroupId: homeId,
          sourceTurnId: originTurnId,
          callId: '$originTurnId:$stepWithoutAttachments',
          title: '独立调研',
          prompt: '顺便查一下明天北京天气',
          includeAttachments: false,
          ownsExecution: () => true,
        );
        await pumpEventQueue();
        expect(dispatchedAttachments[dispatches.last.requestId], isEmpty);

        // Retrying an interrupted task re-dispatches its saved attachments.
        await service.markInterrupted(firstDispatch.requestId);
        expect(await service.retryTask(withFiles.taskId), isTrue);
        await pumpEventQueue();
        final retriedRequestId = dispatches.last.requestId;
        expect(retriedRequestId, isNot(firstDispatch.requestId));
        final retriedAttachments = dispatchedAttachments[retriedRequestId]!;
        expect(retriedAttachments, hasLength(2));
        expect(retriedAttachments[0].localId, isNot(forwarded[0].localId));
        expect(
            retriedAttachments[1].documentText, contains('Q4 revenue grew 24%'));
      });

      test(
          'cancelTask settles suspended worker turn steps, events, prompt card, and notifies hooks',
          () async {
        final home = await service.openHome();
        final created = await createDelegatedTask(
          homeId: home.id!,
          title: 'Confirm write task',
        );
        final turnId = await storage.insertTurn(ChatTurn(
          groupId: created.groupId,
          status: ChatTurnStatus.awaitingToolConfirmation,
          userInput: 'Compare weekend train passes',
        ));
        await service.markDispatched(created.requestId, turnId);
        final stepId = await storage.insertTurnStep(ChatTurnStep(
          turnId: turnId,
          stepIndex: 1,
          providerCallId: 'call_confirm_1',
          toolName: 'Write',
          toolArgsJson: const {'file_path': '/workspaces/.default/out.md'},
          status: ChatTurnStepStatus.planned,
        ));
        final cardId = await storage.insertMessage(
          ChatMessage(
            text: '等待工具确认',
            role: MessageRole.assistant,
            status: MessageStatus.completed,
            contentType: MessageContentType.actionConfirmation,
            payloadJson: {
              'agentTurnId': turnId,
              'stepId': stepId,
              'providerCallId': 'call_confirm_1',
              'toolName': 'Write',
              'arguments': const {'file_path': '/workspaces/.default/out.md'},
              'status': ToolInvocationStatus.awaitingConfirmation.name,
              'summary': '写入文件',
              'requiresConfirmation': true,
            },
          ),
          created.groupId,
        );
        runs.restoreSuspendedTurn(groupId: created.groupId, turnId: turnId);

        final hookCalls =
            <({int groupId, int turnId, ChatMessage? updatedCard})>[];
        final detach = service.registerCancellationHooks(
          onSuspendedTurnCancelled: ({
            required groupId,
            required turnId,
            updatedCard,
          }) {
            hookCalls.add((
              groupId: groupId,
              turnId: turnId,
              updatedCard: updatedCard,
            ));
          },
        );
        addTearDown(detach);

        expect(await service.cancelTask(created.taskId), isTrue);
        expect(runs.mainTurnForGroup(created.groupId), isNull);
        expect((await turns.getTurn(turnId))!.status, ChatTurnStatus.cancelled);
        final settledStep = (await storage.getTurnStep(stepId))!;
        expect(settledStep.status, ChatTurnStepStatus.skipped);
        expect(settledStep.errorCode, 'tool_cancelled');
        final turnEvents = await events.listEventsByTurn(turnId);
        expect(
          turnEvents.any((e) =>
              e.eventType == ChatEventType.toolError &&
              e.status == 'tool_cancelled' &&
              e.payloadJson?['providerCallId'] == 'call_confirm_1'),
          isTrue,
        );
        expect(hookCalls, hasLength(1));
        expect(hookCalls.single.groupId, created.groupId);
        expect(hookCalls.single.turnId, turnId);
        expect(hookCalls.single.updatedCard?.id, cardId);
        expect(
          hookCalls.single.updatedCard?.payloadJson?['status'],
          ToolInvocationStatus.cancelled.name,
        );
        final persistedCard = (await storage.getMessagesByGroup(created.groupId))
            .singleWhere((m) => m.id == cardId);
        expect(
          persistedCard.payloadJson?['status'],
          ToolInvocationStatus.cancelled.name,
        );
      });

      test('onGroupDeleted clears worker and home caches and notifies listeners',
          () async {
        final home = await service.openHome();
        final created = await createDelegatedTask(homeId: home.id!);
        expect(service.homeGroupId, home.id);
        expect(service.isWorkerGroup(created.groupId), isTrue);

        var notifications = 0;
        service.addListener(() => notifications++);

        // Unrelated group does not notify.
        service.onGroupDeleted(99999);
        expect(notifications, 0);

        // Deleting a worker group clears only that worker id.
        service.onGroupDeleted(created.groupId);
        expect(service.isWorkerGroup(created.groupId), isFalse);
        expect(service.homeGroupId, home.id);
        expect(notifications, 1);

        // Deleting the assistant home clears homeGroupId and all worker ids.
        final second = await createDelegatedTask(
          homeId: home.id!,
          title: 'Second task',
        );
        expect(service.isWorkerGroup(second.groupId), isTrue);
        notifications = 0;
        service.onGroupDeleted(home.id!);
        expect(service.homeGroupId, isNull);
        expect(service.isWorkerGroup(second.groupId), isFalse);
        expect(notifications, 1);
      });
    });
  }
}
